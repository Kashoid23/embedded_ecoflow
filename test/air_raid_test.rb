# frozen_string_literal: true

require 'test_helper'

class AirRaidTest < Minitest::Test
  include TestSupport
  include EcoflowDashboard

  def alerts_in_ua = AirRaid::AlertsInUa.new(token: 't', region: '7')

  def test_alerts_in_ua_letters_map_to_states
    assert_equal(%i[red yellow partial none], %w[R Y P N].map { |letter| alerts_in_ua.parse(letter, NOW).state })
  end

  def test_alerts_in_ua_unexpected_answer
    assert_raises(AirRaid::Error) { alerts_in_ua.parse('X', NOW) }
    assert_raises(AirRaid::Error) { alerts_in_ua.parse('A', NOW) } # v1 letter: we read v2
  end

  def test_needs_token_and_region
    assert_raises(Error) { settings('AIR_RAID_REGION' => '7') }
    assert_raises(Error) { settings('AIR_RAID_TOKEN' => 't') }
    refute_predicate settings, :air_raid?
    assert_predicate settings('AIR_RAID_TOKEN' => 't', 'AIR_RAID_REGION' => '7'), :air_raid?
  end

  def test_old_status_is_unknown
    status = AirRaid::Status.new(state: :red, at: NOW)

    assert_equal :red, status.state_at(NOW + 60)
    assert_equal :unknown, status.state_at(NOW + AirRaid::STALE_AFTER + 1)
  end
end
