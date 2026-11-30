# frozen_string_literal: true

module EcoflowDashboard
  # One station as the dashboard shows it: its latest values and what they mean.
  #   values — every value known: the live MQTT ones over the cloud snapshot
  #   live   — the keys the station itself sent since the app started (see Ecoflow::Stream)
  #   mode   — :grid / :battery / nil, from the live values only (see PowerMode)
  #   error  — why there are no values (API refusal such as 1006, offline, gone quiet)
  Station = Data.define(:sn, :name, :online, :values, :live, :mode, :error) do
    def self.from_api(hash, sn)
      new(sn: sn, name: hash['productName'] || hash['deviceName'] || sn, online: hash['online'].to_i == 1,
          values: {}, live: [], mode: nil, error: nil)
    end
  end

  # Reopened rather than given as a Data.define block, so the constants land on Station.
  class Station
    # The charge the station's own screen and the EcoFlow app show. Where both exist, pd.soc can
    # round up (100 % while the screen shows 99 %); some models report pd.soc only.
    SOC_KEYS = %w[bms_emsStatus.lcdShowSoc pd.soc].freeze

    def problem
      if error then 'unavailable'
      elsif !online then 'offline'
      end
    end

    def readable? = problem.nil? && values.any?

    # 0–100, nil before the first value
    def soc = SOC_KEYS.lazy.filter_map { |k| values[k] }.first&.to_f&.round&.clamp(0, 100)

    # Power to everything plugged into the station (AC, USB, 12 V), W
    def output_watts = values['pd.wattsOutSum']&.to_f

    # Power on the AC input (charging, or the load passed through on grid), W
    def ac_input_watts = values[PowerMode::AC_IN_KEY]&.to_f

    def on_battery? = mode == :battery

    # On grid with energy going into the battery: either a countdown to full (some models keep the
    # battery's own inputWatts at 0 while charging), or the battery's input power
    def charging?
      mode == :grid && (!minutes_to_full.nil? || values['bms_bmsStatus.inputWatts'].to_f >= PowerMode::MIN_AC_WATTS)
    end

    # On battery: minutes until empty, by the station's own forecast
    def minutes_left
      PowerMode.timer_minutes(values['bms_emsStatus.dsgRemainTime']) if on_battery?
    end

    # Charging: minutes until full (not every model reports it)
    def minutes_to_full = PowerMode.timer_minutes(values['bms_emsStatus.chgRemainTime'])
  end
end
