# frozen_string_literal: true

require 'test_helper'

class StreamTest < Minitest::Test
  include TestSupport
  include EcoflowDashboard

  Stream = Ecoflow::Stream

  # The cloud's snapshot (quota_all), fetched once on connect
  class SnapshotClient < FakeClient
    def quota_all(_sn) = { 'pd.soc' => 99, 'inv.inputWatts' => 0, 'bms_emsStatus.dsgRemainTime' => 5999 }
  end

  def setup
    @stream = Stream.new(client: SnapshotClient.new, sns: %w[SN1], logger: Logger.new(nil))
  end

  def mqtt(type, params) = JSON.generate('typeCode' => type, 'params' => params)

  def quota(type, params, at = NOW) = @stream.receive('/open/acc/SN1/quota', mqtt(type, params), at)

  # On battery: the station sends its timer and power, while the lagging snapshot had
  # 5999 (on grid) — live values win, and only they are reported as live
  def test_live_values_over_the_snapshot
    @stream.seed('SN1')
    quota('emsStatus', 'dsgRemainTime' => 1512, 'maxChargeSoc' => 100)
    quota('invStatus', 'inputWatts' => 0, 'outputWatts' => 15)
    values, live = @stream.read('SN1', NOW + 1)

    assert_equal 1512, values['bms_emsStatus.dsgRemainTime']
    assert_equal 99, values['pd.soc'] # from the snapshot, not sent yet
    assert_equal({ 'bms_emsStatus.dsgRemainTime' => 1512, 'bms_emsStatus.maxChargeSoc' => 100,
                   'inv.inputWatts' => 0, 'inv.outputWatts' => 15 }, live)
  end

  def test_all_modules
    { 'pdStatus' => 'pd.x', 'invStatus' => 'inv.x', 'bmsStatus' => 'bms_bmsStatus.x',
      'emsStatus' => 'bms_emsStatus.x', 'mpptStatus' => 'mppt.x', 'kitInfo' => 'bms_kitInfo.x' }.each do |type, key|
      quota(type, 'x' => 1)
      assert_equal 1, @stream.read('SN1', NOW)[1][key]
    end
  end

  def test_no_message_yet
    @stream.seed('SN1')
    assert_equal [{}, {}, {}], @stream.read('SN1', NOW) # the snapshot alone doesn't count as hearing from it
  end

  def test_station_gone_quiet
    quota('pdStatus', 'soc' => 99)

    assert @stream.read('SN1', NOW + Stream::STALE_AFTER)
    error = assert_raises(Ecoflow::Client::Error) { @stream.read('SN1', NOW + Stream::STALE_AFTER + 1) }
    assert_match 'no live data for', error.message
  end

  # A station with a full report every 300 s and only changes in between
  def test_idle_station_between_full_reports_is_still_live
    quota('pdStatus', 'soc' => 99)
    assert_equal({ 'pd.soc' => 99 }, @stream.read('SN1', NOW + 330)[1])
  end

  # Some stations report only every ~15 min while idle
  def test_idle_station_with_15_minute_reports_is_still_live
    quota('pdStatus', 'soc' => 99)
    assert_equal({ 'pd.soc' => 99 }, @stream.read('SN1', NOW + (15 * 60) + 30)[1])
  end

  # How long ago each live value came, so a value sent only on change can be told from a fresh one
  def test_ages_of_live_values
    quota('invStatus', 'inputWatts' => 487)
    quota('emsStatus', { 'dsgRemainTime' => 3832 }, NOW + 600)

    assert_equal({ 'inv.inputWatts' => 660.0, 'bms_emsStatus.dsgRemainTime' => 60.0 },
                 @stream.read('SN1', NOW + 660)[2])
  end

  # Left alone, a DELTA 2 Max stops sending its input power: each station is asked for its values
  # right away and again every POKE_EVERY, until a publish fails with the connection
  def test_poke_asks_every_station_for_its_values
    stream = Stream.new(client: SnapshotClient.new, sns: %w[SN1 SN2], logger: Logger.new(nil))
    connection = Object.new
    def connection.sent = @sent ||= []

    def connection.publish(topic, payload)
      raise MQTT::Exception, 'gone' if sent.size == 4

      sent << [topic, JSON.parse(payload)]
    end

    stream.send(:poke, connection, 'acc', %w[SN1 SN2], every: 0)

    assert_equal %w[/open/acc/SN1/get /open/acc/SN2/get] * 2, connection.sent.map(&:first)
    assert_equal %w[latestQuotas], connection.sent.map { |_, request| request['operateType'] }.uniq
    assert_equal 'SN2', connection.sent[1].last['sn']
  end

  # The report settings (sent on subscribe) carry no typeCode: the station is there, but no readings
  def test_report_settings_mean_alive_but_are_not_data
    @stream.seed('SN1')
    @stream.receive('/open/acc/SN1/quota', JSON.generate('params' => { 'pdInfoFull' => 300_000 }), NOW)
    values, live = @stream.read('SN1', NOW)

    assert_equal 99, values['pd.soc']
    assert_empty live
  end

  def test_offline_status
    quota('pdStatus', 'soc' => 99)
    @stream.receive('/open/acc/SN1/status', JSON.generate('params' => { 'status' => 0 }), NOW)

    error = assert_raises(Ecoflow::Client::Error) { @stream.read('SN1', NOW) }
    assert_match 'offline', error.message

    @stream.receive('/open/acc/SN1/status', JSON.generate('params' => { 'status' => 1 }), NOW)
    quota('pdStatus', 'soc' => 98)
    assert_equal 98, @stream.read('SN1', NOW)[1]['pd.soc']
  end

  def test_ignores_garbage
    @stream.receive('/open/acc/SN1/quota', 'not json', NOW)
    @stream.receive('/open/acc/SN1/quota', JSON.generate('typeCode' => 'pdStatus'), NOW)
    @stream.receive('/open/acc/OTHER/quota', mqtt('pdStatus', 'soc' => 1), NOW)

    assert_equal [{}, {}, {}], @stream.read('SN1', NOW)
  end

  class FailingClient < FakeClient
    def quota_all(_sn) = raise(EcoflowDashboard::Ecoflow::Client::Error, 'API 1006: not allowed')
  end

  def test_failing_snapshot_is_skipped
    stream = Stream.new(client: FailingClient.new, sns: %w[BBB2], logger: Logger.new(nil))
    stream.seed('BBB2') # logged, not raised
    stream.receive('/open/acc/BBB2/quota', mqtt('pdStatus', 'soc' => 50), NOW)

    assert_equal({ 'pd.soc' => 50 }, stream.read('BBB2', NOW).first)
  end

  # A station shared from another account: the cloud refuses it and the broker sends nothing
  def test_refused_station_shows_why
    stream = Stream.new(client: FailingClient.new, sns: %w[BBB2], logger: Logger.new(nil))
    stream.seed('BBB2')

    error = assert_raises(Ecoflow::Client::Error) { stream.read('BBB2', NOW) }
    assert_equal 'API 1006: not allowed', error.message
  end

  def test_wait_for_data_returns_once_every_station_answered_or_was_refused
    stream = Stream.new(client: FailingClient.new, sns: %w[SN1 BBB2], logger: Logger.new(nil))
    stream.seed('BBB2')
    stream.receive('/open/acc/SN1/quota', mqtt('pdStatus', 'soc' => 50))

    started = Time.now
    stream.wait_for_data(5, step: 0.01)
    assert_operator Time.now - started, :<, 1
  end

  def test_wait_for_data_gives_up_after_timeout
    started = Time.now
    @stream.wait_for_data(0.05, step: 0.01) # SN1 never heard from
    assert_operator Time.now - started, :>=, 0.05
  end

  # The mqtt gem's errors aren't StandardErrors: a refused connect ("not authorised") used to kill
  # the reconnect thread for good, leaving every station without live data
  def test_refused_connect_is_a_client_error
    stream = Stream.new(client: SnapshotClient.new, sns: %w[SN1], logger: Logger.new(nil), refused_wait: 0)
    def stream.broker(_cert) = Object.new.tap do |b|
      def b.connect
        raise(MQTT::ProtocolException,
              'Connection refused: not authorised')
      end
    end
    client = stream.instance_variable_get(:@client)
    def client.certification = { 'certificateAccount' => 'acc' }

    error = assert_raises(Ecoflow::Client::Error) { stream.send(:listen) }
    assert_equal 'MQTT: Connection refused: not authorised', error.message
  end

  # EcoFlow limits how many client IDs an account may use per day and then refuses it:
  # the same one is reused on every reconnect and restart, a different one per purpose
  def test_client_id_is_stable
    id = Stream.client_id('open-acc')
    assert_equal id, Stream.client_id('open-acc')
    assert_match(/\Adashboard_\h{12}\z/, id)
    refute_equal id, Stream.client_id('open-other')
    refute_equal id, Stream.client_id('open-acc', 'dump')
  end
end
