# frozen_string_literal: true

require 'test_helper'

class WeatherTest < Minitest::Test
  include EcoflowDashboard

  # Shape of an Open-Meteo /v1/forecast response with `current=...`
  RESPONSE = {
    'latitude' => 10.0, 'longitude' => 20.0,
    'current' => { 'time' => '2026-11-26T12:00', 'temperature_2m' => 3.4 }
  }.freeze

  def source = Weather::OpenMeteoSource.new(lat: '10.0', lon: '20.0')

  def test_parses_current_weather
    assert_equal Weather::Report.new(temp: 3.4), source.parse(RESPONSE)
  end

  def test_response_without_current_weather
    assert_raises(Weather::Error) { source.parse({}) }
    assert_raises(Weather::Error) { source.parse({ 'current' => nil }) }
    assert_raises(Weather::Error) { source.parse({ 'current' => { 'temperature_2m' => nil } }) }
  end

  class Icons
    include EcoflowDashboard::Web::WeatherIcons
  end

  def test_icon_is_a_celsius_svg
    assert_match(%r{\A<svg .*</svg>\z}m, Icons.new.weather_icon)
  end

  def test_temperature_tone_by_shown_value
    icons = Icons.new

    assert_equal([:cold, :cold, nil, nil, :hot], [-5, 0.4, 0.6, 25.4, 25.6].map { icons.temperature_tone(_1) })
  end

  def test_temperature_uses_a_real_minus
    icons = Icons.new

    assert_equal ['3', '−3', '0'], [icons.temperature(3.4), icons.temperature(-2.6), icons.temperature(-0.2)]
  end
end
