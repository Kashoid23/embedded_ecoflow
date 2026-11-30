# frozen_string_literal: true

module EcoflowDashboard
  module Web
    # Header weather: a "°C" glyph (24×24 inline SVG, stroked) next to the number, so it looks the same
    # on any display — no emoji font or internet access needed. Same box and stroke as the other header icons.
    module WeatherIcons
      CELSIUS = '<circle cx="6.3" cy="8.3" r="1.9"/><path d="M19.5 7.9a5.8 5.8 0 1 0 0 8.2"/>'

      def weather_icon
        %(<svg viewBox="0 0 24 24" aria-hidden="true">#{CELSIUS}</svg>)
      end

      # Colour class for the header: by the shown (rounded) value, so "0" is cold and "25" is not hot yet
      def temperature_tone(celsius)
        degrees = celsius.round
        if degrees <= 0 then :cold
        elsif degrees > 25 then :hot
        end
      end

      # 3.4 -> "3", -2.6 -> "−3" (typographic minus); the unit is in the icon
      def temperature(celsius)
        degrees = celsius.round
        "#{'−' if degrees.negative?}#{degrees.abs}"
      end
    end
  end
end
