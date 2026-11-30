# frozen_string_literal: true

require 'test_helper'

class UsbControlTest < Minitest::Test
  include TestSupport
  include EcoflowDashboard

  class RecordingClient < FakeClient
    attr_accessor :refusing # serial numbers that answer with an API error

    def initialize
      super
      @refusing = []
    end

    def set_quota(sn, body)
      raise EcoflowDashboard::Ecoflow::Client::Error, 'API 1006: not allowed' if refusing.include?(sn)

      super
    end
  end

  def station(sn, name, values = {})
    Station.new(sn: sn, name: name, online: true, values: values, live: [], mode: nil, error: nil)
  end

  def setup
    @client   = RecordingClient.new
    @log      = StringIO.new
    @usb      = UsbControl.new(client: @client, logger: Logger.new(@log))
    @stations = [station('D1', 'Station D', 'pd.dcOutState' => 1), station('R1', 'Station R', 'pd.dcOutState' => 0),
                 station('N1', 'Station N')]
  end

  def test_state_from_the_stations
    assert @usb.state(@stations, NOW) # one station has USB on
    refute @usb.state([station('D1', 'Station D', 'pd.dcOutState' => 0)], NOW)
    assert_nil @usb.state([station('N1', 'Station N')], NOW) # no station reports the USB state: no button
  end

  def test_switch_sends_to_supported_stations_and_logs_successes_only
    @client.refusing = %w[R1]
    @usb.switch(@stations, false, NOW)

    assert_equal [['D1', 0]], @client.usb_sent
    assert_match 'Station D (D1) USB off', @log.string
    refute_match 'R1', @log.string
    refute_match 'N1', @log.string
  end

  def test_shows_the_press_until_the_stations_report_it
    @usb.switch(@stations, false, NOW)

    refute @usb.state(@stations, NOW + 60) # dcOutState still says 1
    assert @usb.state(@stations, NOW + UsbControl::PRESS_SHOWN_FOR + 1)
  end

  def test_press_that_switched_nothing_is_not_shown
    @client.refusing = %w[D1 R1]
    @usb.switch(@stations, false, NOW)

    assert @usb.state(@stations, NOW)
  end
end
