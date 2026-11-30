# frozen_string_literal: true

module EcoflowDashboard
  module Web
    # Everything the dashboard shows for today, from samples and the schedule.
    class Dashboard
      include Helpers

      GRID_TONE = { on: :ok, off: :bad }.freeze

      # weather: Weather::Report, nil until the first fetch; usb: true / false, nil without a USB station
      attr_reader :now, :devices, :settings, :weather, :usb

      def initialize(now:, devices:, history:, schedule:, settings:, weather: nil, air_raid: nil,
                     exchange_rate: nil, usb: nil)
        @now      = now
        @devices  = devices
        @history  = history
        @schedule = schedule
        @settings = settings
        @weather  = weather
        @air_raid = air_raid
        @exchange_rate = exchange_rate
        @usb = usb
      end

      # :red / :yellow / :partial / :none; :unknown (grey) when not fetched yet, stale or no AIR_RAID_TOKEN is set
      def air_raid
        @air_raid && settings.air_raid? ? @air_raid.state_at(now) : :unknown
      end

      # ExchangeRate::Quote; :unknown when not fetched yet, failing or stale; nil when EXCHANGE_RATE is off
      def exchange_rate
        return unless settings.exchange_rate?

        @exchange_rate && !@exchange_rate.stale?(now) ? @exchange_rate : :unknown
      end

      def today = now.to_date

      def now_minute = now.hour * 60 + now.min + now.sec / 60.0

      def stats = @stats ||= @history.day(today, now: now)

      # This month so far, today included: consumed_wh, off_minutes, days
      def month = @month ||= @history.month(now, today_stats: stats)

      # ----- tiles: { label:, value:, tone:, sub:, sub_tone: } -----

      def off_tile
        { label: 'Without power today', value: short_duration(stats.off_minutes), tone: 'bad',
          sub: ("of #{short_duration(@schedule.planned_minutes(today))}" if schedule? && @schedule.known?(today)) }
      end

      def consumed_tile
        { label: 'Consumed today', value: energy(stats.consumed_wh),
          sub: "now #{load_watts.round} W", sub_tone: 'accent' }
      end

      # Total output of the stations that answered, W
      def load_watts = @load_watts ||= readable.sum { |s| s.output_watts.to_f }

      def schedule? = settings.schedule?

      # ----- grid -----

      # :on / :off, or nil when there is no recent sample
      def grid = current&.fetch(:state)

      # The grid state now and when it began: { state: :on / :off, since: Time }, nil without a recent
      # sample. A state that began yesterday is carried over midnight from yesterday's samples.
      def current
        return @current if defined?(@current)

        last = stats.segments.last
        prev = yesterday_tail if last.nil? || last[:from] < 0.01 # only a state from midnight can carry over
        @current =
          if last
            since = time_at(today, last[:from])
            since = prev[:since] if prev && prev[:state] == last[:state] && since - prev[:until] < 1
            { state: last[:state], since: since } if now - time_at(today, last[:to]) <= max_gap
          elsif prev && now - prev[:until] <= max_gap # no sample today yet, right after midnight
            prev.slice(:state, :since)
          end
      end

      # The status banner at the top:
      #   title, tone — power on / no power / waiting for data
      #   detail      — "since 10:00" while there is no power, nil when it is on
      #   next        — right column: { label:, value:, sub:, icon: } countdown to the next change by the schedule
      #   progress    — % of the scheduled outage passed, only while there is no power during one
      def banner
        { title: { on: 'Power on', off: 'No power' }.fetch(grid, 'Waiting for data'),
          tone: GRID_TONE.fetch(grid, :muted),
          detail: banner_detail, next: banner_next,
          progress: (outage_pct if grid == :off && scheduled_off?) }
      end

      # ----- schedule -----

      def next_change
        return @next_change if defined?(@next_change)

        @next_change = @schedule.next_change(now)
      end

      # A scheduled outage is in progress right now
      def scheduled_off? = next_change&.fetch(:state) == :off

      # Today's planned outages: [{ from:, to:, when: :past / :now / :next / :later }]
      def outages_today
        @outages_today ||= begin
          list = @schedule.outages(today)
          coming = list.index { |from, _| from > now_minute }
          list.each_with_index.map do |(from, to), i|
            phase = if to <= now_minute then :past
                    elsif from <= now_minute then :now
                    elsif i == coming then :next
                    else :later
                    end
            { from: from, to: to, when: phase }
          end
        end
      end

      # ----- timeline -----

      # One track for the day: planned outages, then what the stations saw drawn over them —
      # so history replaces the plan up to now and the schedule shows for the rest of the day.
      #   { segments: [{ from:, to:, css: "plan" | "maybe" | "on" | "off" }], note: }
      # note explains an empty track ("no data yet") or a missing schedule.
      def timeline
        plan   = planned_segments
        actual = stats.segments.map { |s| { from: s[:from], to: s[:to], css: s[:state].to_s } }
        note   = (['no data yet', (schedule_note(plan) if schedule?)].compact.join(' · ') if actual.empty?)
        { segments: plan + actual, note: note }
      end

      # ----- stations -----

      # Stations with readings: the only ones on the card, so failing or silent ones (e.g. while the
      # MQTT broker refuses the account) don't fill it with dashes; the card is hidden when none have any
      def readable = @readable ||= devices.select(&:readable?)

      # [text, tone] for a station's status chip: what the station itself runs from
      def status(station)
        issue = station.problem
        return [issue, :muted] if issue
        return ['—', :muted] if station.values.empty? # nothing heard yet

        case station.mode
        when :battery then ['on battery', :bad]
        when :grid then [station.charging? ? 'charging' : 'on grid', :ok]
        else ['—', :muted]
        end
      end

      private

      # s
      def max_gap = DayStats.max_gap(settings.sample_interval)

      # DayStats minutes are elapsed since midnight (not wall clock), so this is right on DST change days
      def time_at(date, minutes) = date.to_time + minutes * 60

      # Yesterday's last segment when it ran up to midnight: { state:, since:, until: } with Times
      def yesterday_tail
        date = today - 1
        last = @history.day(date, now: now).segments.last
        return unless last

        ends = time_at(date, last[:to])
        { state: last[:state], since: time_at(date, last[:from]), until: ends } if today.to_time - ends < 1
      end

      def banner_detail
        return 'no data from the stations' unless grid
        return if grid == :on

        started = current[:since]
        "since #{'yesterday ' if started.to_date < today}#{clock(started)}"
      end

      def banner_next
        change = next_change
        return { label: 'No outages' } unless change

        left = countdown(change[:until] - now)
        if change[:state] == :off && grid == :on
          { label: 'Scheduled off', sub: "#{clock(change[:from])}–#{clock(change[:until])}" }
        elsif change[:state] == :off
          { label: "Back at #{clock(change[:until])}", value: left, icon: :hourglass }
        else
          { label: "Next off #{clock(change[:until])}", value: left, icon: :hourglass }
        end
      end

      # How much of the scheduled outage in progress has passed, 0–100
      def outage_pct
        change = next_change
        ((now - change[:from]) * 100.0 / (change[:until] - change[:from])).clamp(0, 100).round(1)
      end

      def planned_segments
        @schedule.outages(today).map { |from, to| { from: from, to: to, css: 'plan' } } +
          @schedule.possible(today).map { |from, to| { from: from, to: to, css: 'maybe' } }
      end

      def schedule_note(plan)
        if !@schedule.known?(today) then 'no schedule yet'
        elsif plan.empty? then 'no outages'
        end
      end
    end
  end
end
