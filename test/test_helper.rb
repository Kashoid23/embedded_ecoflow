# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'ecoflow_dashboard'

module TestSupport
  ENV_BASE = { 'ECOFLOW_ACCESS_KEY' => 'ak', 'ECOFLOW_SECRET_KEY' => 'sk', 'OBLENERGO' => 'Exampleoblenergo' }.freeze

  NOW = Time.new(2026, 11, 26, 12, 0)

  # Tests that need a data directory create it as @tmp in setup; it is removed here
  def teardown = (FileUtils.rm_rf(@tmp) if @tmp)

  def settings(env = {})
    EcoflowDashboard::Settings.from_env(ENV_BASE.merge('DATA_DIR' => @tmp || Dir.tmpdir).merge(env))
  end

  FIXTURES = JSON.parse(File.read(File.join(__dir__, 'fixtures', 'stations.json')))

  # Real station values (script/dump.rb captures), e.g. fixture(:station_b, :battery_live)
  def fixture(station, capture) = FIXTURES.fetch(station.to_s).fetch(capture.to_s)

  # Stands in for Ecoflow::Client (devices, quota_all) and Ecoflow::Stream (read).
  # Values shaped like a station with AC input sensing: 230 V / 50 Hz on grid, floating 101.9 V / 38 Hz off it.
  # Battery: 32 000 mAh × 50 V = 1600 Wh in store.
  class FakeClient
    # missing: keys this station doesn't report, :all for silence; extra: more keys it does report
    attr_accessor :grid, :out, :missing, :extra, :devices_list
    attr_reader :usb_sent

    def initialize
      @grid    = true
      @out     = 100
      @missing = []
      @extra   = {}
      @usb_sent = []
    end

    def set_quota(sn, body) = @usb_sent << [sn, body[:params][:enabled]]

    def devices
      return devices_list if devices_list

      [{ 'sn' => 'AAA1', 'productName' => 'Station A', 'online' => 1 },
       { 'sn' => 'BBB2', 'productName' => 'Station B', 'online' => 1 }]
    end

    # [values, live], as Ecoflow::Stream#read
    def read(sn, _now = nil)
      raise EcoflowDashboard::Ecoflow::Client::Error, 'API 1006: not allowed' if sn == 'BBB2'
      return [{}, {}] if missing == :all # nothing heard since the start

      live = { 'bms_emsStatus.lcdShowSoc' => 80, 'pd.soc' => 80,
               'inv.acInVol' => grid ? 230_000 : 101_879, 'inv.acInFreq' => grid ? 50 : 38,
               'inv.inputWatts' => 0, 'pd.wattsOutSum' => out,
               'bms_bmsStatus.remainCap' => 32_000, 'bms_bmsStatus.vol' => 50_000,
               'bms_emsStatus.dsgRemainTime' => grid ? 5999 : 125 }.merge(extra).except(*missing)
      [live, live]
    end

    def quota_all(_sn) = { 'pd.soc' => 80, 'inv.acInVol' => 230_000 }
  end
end
