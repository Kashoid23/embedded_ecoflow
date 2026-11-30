# frozen_string_literal: true

module EcoflowDashboard
  # Current weather from Open-Meteo (open-meteo.com: free, no API key).
  module Weather
    Error = Class.new(EcoflowDashboard::Error)

    # temp in °C
    Report = Data.define(:temp)

    # Current weather at the given coordinates from Open-Meteo (free, no API key)
    class OpenMeteoSource
      URL = 'https://api.open-meteo.com/v1/forecast?latitude=%s&longitude=%s' \
            '&current=temperature_2m'

      def initialize(lat:, lon:)
        @uri = URI(format(URL, lat, lon))
      end

      def fetch = parse(HttpJson.get(@uri, error: Error))

      def parse(json)
        now  = json['current'] if json.is_a?(Hash)
        temp = now['temperature_2m'] if now.is_a?(Hash)
        # Without a temperature there is nothing to show; keep the last report instead
        raise Error, 'open-meteo: no current temperature in the response' unless temp.is_a?(Numeric)

        Report.new(temp: temp)
      end
    end
  end
end
