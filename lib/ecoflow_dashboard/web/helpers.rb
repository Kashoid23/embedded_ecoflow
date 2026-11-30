# frozen_string_literal: true

module EcoflowDashboard
  module Web
    # Formatting helpers available in every template.
    module Helpers
      # How a quota value is shown on the station page: a unit suffix, or a helper's name (Symbol).
      # Units as the stations send them.
      FORMATS = {
        'pd.soc' => '%', 'bms_emsStatus.lcdShowSoc' => '%', 'bms_bmsStatus.soc' => '%',
        'pd.wattsInSum' => 'W', 'pd.wattsOutSum' => 'W', 'pd.invInWatts' => 'W', 'pd.invOutWatts' => 'W',
        'inv.inputWatts' => 'W', 'inv.outputWatts' => 'W', 'mppt.inWatts' => 'W',
        'bms_bmsStatus.inputWatts' => 'W', 'bms_bmsStatus.outputWatts' => 'W',
        'bms_bmsStatus.temp' => '°C', 'inv.acInFreq' => 'Hz', 'bms_bmsStatus.remainCap' => 'mAh',
        'bms_bmsStatus.amp' => 'mA',
        'inv.acInVol' => :millivolts, 'inv.invOutVol' => :millivolts, 'bms_bmsStatus.vol' => :millivolts,
        'bms_emsStatus.dsgRemainTime' => :remaining, 'bms_emsStatus.chgRemainTime' => :remaining,
        'pd.remainTime' => :remaining
      }.freeze

      def format_value(key, value)
        return '—' if value.nil?

        format = FORMATS[key]
        return send(format, value) if format.is_a?(Symbol)

        text = value.is_a?(Hash) || value.is_a?(Array) ? JSON.generate(value) : value.to_s
        [text, format].compact.join(' ')
      end

      # A power value in W, "—" when unknown
      def watts(value) = value.nil? ? '—' : "#{value.round} W"

      def millivolts(value) = format('%.1f V', value.to_f / 1000)

      def remaining(minutes)
        PowerMode.timer_minutes(minutes) ? short_duration(minutes) : '—'
      end

      # A station's timer for the table: time left on battery, or time to full while charging
      def station_time(station)
        if (left = station.minutes_left) then "#{short_duration(left)} left"
        elsif station.charging? && (full = station.minutes_to_full) then "full in #{short_duration(full)}"
        else '—'
        end
      end

      # "1h 50m", "6h 00m"
      def short_duration(minutes)
        hours, rest = minutes.round.divmod(60)
        format('%<h>dh %<m>02dm', h: hours, m: rest)
      end

      # Seconds to go -> "3:39" (hours:minutes, rounded up so it never reads 0:00 early)
      def countdown(seconds)
        hours, rest = (seconds / 60.0).ceil.clamp(0..).divmod(60)
        format('%<h>d:%<m>02d', h: hours, m: rest)
      end

      # Charge bar tone by level (CSS class, coloured by the theme)
      def soc_tone(soc)
        if soc > 50 then 'ok'
        elsif soc >= 20 then 'warn'
        else 'bad'
        end
      end

      def energy(wh)
        wh >= 1000 ? format('%.2f kWh', wh / 1000.0) : format('%d Wh', wh.round)
      end

      # Minutes since midnight -> percent of the day, for CSS positions
      def day_pct(minutes) = format('%.2f', minutes / 14.4)

      # Time -> "14:30"
      def clock(time) = time.strftime('%H:%M')

      # Minutes since midnight -> "14:30"
      def hhmm(minutes)
        minutes = minutes.round
        format('%<h>02d:%<m>02d', h: (minutes / 60) % 24, m: minutes % 60)
      end
    end
  end
end
