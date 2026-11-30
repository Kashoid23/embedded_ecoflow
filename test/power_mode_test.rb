# frozen_string_literal: true

require 'test_helper'

# Against real values from two stations on battery and on grid (test/fixtures/stations.json):
# station_a reports its AC input voltage, station_b doesn't
class PowerModeTest < Minitest::Test
  include TestSupport

  def detect(values) = EcoflowDashboard::PowerMode.detect(values)

  def test_voltage_station_on_grid
    assert_equal :grid, detect(fixture(:station_a, :grid_live)) # 217 V, 50 Hz, full, nothing flowing
  end

  # The 5-minute full report during an outage: the AC input floats at 101.9 V / 38 Hz.
  # A 100 V threshold would read that as grid.
  def test_voltage_station_in_an_outage
    values = fixture(:station_a, :battery_full_report)
    assert_in_delta 101.9, values['inv.acInVol'] / 1000.0, 0.1

    assert_equal :battery, detect(values)
  end

  # Between full reports the station only sends what changed (output power, inverter):
  # nothing that tells the power source yet
  def test_voltage_station_before_its_first_full_report
    assert_nil detect(fixture(:station_a, :battery_live))
  end

  # Cable pulled out of the station: it keeps reporting the last mains reading (217.6 V, 50 Hz) even in
  # its full report and to the cloud, while the discharge timer counts down (940 min) and 103 W go out
  def test_unplugged_station_keeps_the_last_mains_voltage
    values = fixture(:station_a, :unplugged_full_report)
    assert_in_delta 217.6, values['inv.acInVol'] / 1000.0, 0.1

    assert_equal :battery, detect(values)
  end

  # So a mains voltage alone, without the timer, proves nothing: unknown until the timer is heard
  def test_mains_voltage_alone_is_unknown
    assert_nil detect('inv.acInVol' => 215_000, 'inv.acInFreq' => 50)
  end

  def test_voltage_off_the_mains_is_battery
    assert_equal :battery, detect('inv.acInVol' => 215_000, 'inv.acInFreq' => 38)
    assert_equal :battery, detect('inv.acInVol' => 101_879, 'bms_emsStatus.dsgRemainTime' => 5999)
  end

  # Without AC voltage, on grid, full and with nothing to pass through, the input is 0 W too:
  # only the discharge timer differs (5999 on grid, counting down on battery)
  def test_timer_station_on_grid
    assert_equal 0, fixture(:station_b, :grid_live)['inv.inputWatts']
    assert_equal :grid, detect(fixture(:station_b, :grid_live))
  end

  def test_timer_station_on_battery
    assert_equal :battery, detect(fixture(:station_b, :battery_live))
  end

  def test_power_on_the_ac_input_is_grid
    assert_equal :grid, detect('inv.inputWatts' => 19, 'bms_emsStatus.dsgRemainTime' => 1500)
  end

  # The cloud snapshot lags: minutes after the grid came back it still showed the outage.
  # Only live values may decide, which is why the snapshot is kept apart (see Stream).
  def test_stale_snapshots_would_mislead
    assert_equal :battery, detect(fixture(:station_a, :grid_stale_snapshot))
    assert_equal :grid, detect(fixture(:station_b, :battery_stale_snapshot))
  end

  def test_nothing_known
    assert_nil detect({})
  end

  # 30.11, DELTA 2 Max: power gone at 16:05, but its last inputWatts (487 W, from charging) was never
  # replaced, so rule 1 said grid until 17:38. Only its timer, sent when asked, was fresh.
  def test_stale_input_power_does_not_count
    mode = EcoflowDashboard::PowerMode
    live = { 'inv.inputWatts' => 487, 'inv.acInVol' => 214_418, 'inv.acInFreq' => 50,
             'bms_emsStatus.dsgRemainTime' => 3832 }
    stale = mode::FRESH_FOR + 1
    ages = { 'inv.inputWatts' => 90 * 60, 'inv.acInVol' => stale, 'inv.acInFreq' => stale,
             'bms_emsStatus.dsgRemainTime' => 5 }

    assert_equal :grid, mode.detect(live) # what it showed
    assert_equal :battery, mode.detect(live, ages)
    assert_equal :grid, mode.detect(live, ages.merge('inv.inputWatts' => mode::FRESH_FOR)) # still fresh
    assert_nil mode.detect(live, ages.merge('bms_emsStatus.dsgRemainTime' => stale)) # nothing fresh: unknown
  end
end
