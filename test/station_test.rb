# frozen_string_literal: true

require 'test_helper'

class StationTest < Minitest::Test
  include TestSupport

  Station = EcoflowDashboard::Station
  def station(values, mode: EcoflowDashboard::PowerMode.detect(values))
    Station.from_api({ 'productName' => 'Station', 'online' => 1 }, 'X')
           .with(values: values, mode: mode)
  end

  def test_charge_is_what_the_screen_shows
    a = station(fixture(:station_a, :battery_full_report))
    assert_equal [100, 99], [a.values['pd.soc'], a.soc] # pd.soc rounds up

    assert_equal 90, station(fixture(:station_b, :battery_live)).soc
  end

  def test_time_left_on_battery
    assert_equal 3929, station(fixture(:station_a, :battery_full_report)).minutes_left
    assert_equal 1503, station(fixture(:station_b, :battery_live)).minutes_left
  end

  def test_no_time_left_on_grid
    assert_nil station(fixture(:station_b, :grid_live)).minutes_left
  end

  # Charging from the grid: 487 W in, full in 3 min
  def test_charging
    a = station(fixture(:station_a, :grid_live).merge('inv.inputWatts' => 487, 'bms_emsStatus.chgRemainTime' => 3))

    assert a.charging?
    assert_equal 3, a.minutes_to_full
    refute station(fixture(:station_a, :grid_live)).charging? # full: 5999
  end

  # Passing 19 W through to the load is not charging
  def test_passing_power_through_is_not_charging
    b = station(fixture(:station_b, :grid_live).merge('inv.inputWatts' => 19))

    assert_equal :grid, b.mode
    refute b.charging?
  end

  def test_problems
    base = Station.from_api({ 'productName' => 'Station', 'online' => 1 }, 'X')

    assert_equal 'unavailable', base.with(error: 'API 1006').problem
    assert_equal 'offline', base.with(online: false).problem
    refute base.readable? # no values yet
  end
end
