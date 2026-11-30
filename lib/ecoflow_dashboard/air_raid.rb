# frozen_string_literal: true

module EcoflowDashboard
  # Air-raid state for one region (oblast, raion, hromada or city), from alerts.in.ua.
  module AirRaid
    Error = Class.new(EcoflowDashboard::Error)

    # A status older than this is shown as unknown: the state may have changed since
    STALE_AFTER = 180

    # state: :red / :yellow (alert level in the whole region) / :partial (part of it) / :none, at: when it was fetched
    Status = Data.define(:state, :at) do
      def state_at(now) = now - at > STALE_AFTER ? :unknown : state
    end

    # alerts.in.ua — free token on request (api@alerts.in.ua). Region: uid of an oblast, raion, hromada or city.
    class AlertsInUa
      URL = 'https://api.alerts.in.ua/v2/iot/active_air_raid_alerts/%s.json'

      # v2 answers one letter: R — red alert in the whole region, Y — yellow (preliminary threat),
      # P — alert in part of it (no level given), N — none. v1 sent A for both levels.
      STATES = { 'R' => :red, 'Y' => :yellow, 'P' => :partial, 'N' => :none }.freeze

      def initialize(token:, region:)
        @uri     = URI(format(URL, region))
        @headers = { 'Authorization' => "Bearer #{token}" }
      end

      def fetch(now = Time.now) = parse(HttpJson.get(@uri, error: Error, headers: @headers), now)

      def parse(letter, now)
        Status.new(state: STATES.fetch(letter) { raise Error, "alerts.in.ua: unexpected answer #{letter.inspect}" },
                   at: now)
      end
    end
  end
end
