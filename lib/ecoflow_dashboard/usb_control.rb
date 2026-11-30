# frozen_string_literal: true

module EcoflowDashboard
  # The USB button in the header: switches USB on every station that supports it.
  # A station that refuses the command (or has no USB button) is skipped quietly;
  # only successful switches are logged.
  class UsbControl
    # Stations report the new state over MQTT and the dashboard reads it on the next sample,
    # so for this long after a press the button shows what was asked for
    PRESS_SHOWN_FOR = 120

    def initialize(client:, logger: Logger.new(nil))
      @client  = client
      @logger  = logger
      @pressed = nil # [enabled, Time] of the last press that switched at least one station
    end

    # true / false; nil when no station has the USB button (no button)
    def state(stations, now)
      supported = stations.select { |station| supported?(station) }
      return if supported.empty?

      enabled, at = @pressed
      return enabled if at && now - at < PRESS_SHOWN_FOR

      supported.any? { |station| station.values[Ecoflow::Commands::USB_STATE_KEY].to_i == 1 }
    end

    def switch(stations, enabled, now)
      switched = stations.count { |station| switch_one(station, enabled) }
      @pressed = [enabled, now] if switched.positive?
    end

    private

    def switch_one(station, enabled)
      return false unless supported?(station)

      @client.set_quota(station.sn, Ecoflow::Commands.usb(enabled))
      @logger.info("usb: #{station.name} (#{station.sn}) USB #{enabled ? 'on' : 'off'}")
      true
    rescue Ecoflow::Client::Error
      false # not supported by this station
    end

    # Stations with the USB button report its state
    def supported?(station) = station.values.key?(Ecoflow::Commands::USB_STATE_KEY)
  end
end
