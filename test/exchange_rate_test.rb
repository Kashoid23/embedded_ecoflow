# frozen_string_literal: true

require 'test_helper'

class ExchangeRateTest < Minitest::Test
  include TestSupport
  include EcoflowDashboard

  RESPONSE = [{ 'ccy' => 'EUR', 'base_ccy' => 'UAH', 'buy' => '49.20000', 'sale' => '50.00000' },
              { 'ccy' => 'USD', 'base_ccy' => 'UAH', 'buy' => '44.95000', 'sale' => '45.45455' }].freeze

  def setup = @tmp = Dir.mktmpdir

  # buy: the bank's buying rate, the one shown and compared
  def quote(buy, at: NOW, previous: nil)
    ExchangeRate::Quote.new(buy: buy, sale: buy + 0.6, previous: previous, at: at)
  end

  def log = ExchangeRate::DailyLog.new(File.join(@tmp, 'exchange_rate.json'))

  def test_parses_usd_rate
    rate = ExchangeRate::PrivatBank.new.parse(RESPONSE, NOW)

    assert_equal ExchangeRate::Quote.new(buy: 44.95, sale: 45.45455, previous: nil, at: NOW), rate
  end

  def test_response_without_usd
    source = ExchangeRate::PrivatBank.new
    assert_raises(ExchangeRate::Error) { source.parse(RESPONSE.take(1), NOW) }
    assert_raises(ExchangeRate::Error) { source.parse({ 'error' => 'x' }, NOW) }
    assert_raises(ExchangeRate::Error) { source.parse([{ 'ccy' => 'USD', 'buy' => '', 'sale' => '45.1' }], NOW) }
  end

  def test_trend_against_previous_day
    assert_equal :up,   quote(45.5, previous: 45.1).trend
    assert_equal :down, quote(45.0, previous: 45.1).trend
    assert_equal :flat, quote(45.1, previous: 45.1).trend
    assert_equal :flat, quote(45.1).trend
  end

  def test_stale_after_an_hour
    refute quote(45.1, at: NOW - 600).stale?(NOW)
    assert quote(45.1, at: NOW - ExchangeRate::STALE_AFTER - 1).stale?(NOW)
  end

  def test_daily_log_compares_with_the_last_earlier_day
    assert_nil log.record(quote(45.0, at: NOW - 2 * 86_400)).previous # nothing saved yet
    log.record(quote(45.2, at: NOW - 86_400 - 3600))
    log.record(quote(45.3, at: NOW - 86_400)) # yesterday's last rate wins

    assert_in_delta 45.3, log.record(quote(45.6)).previous
    assert_in_delta 45.3, log.record(quote(45.1, at: NOW + 600)).previous # today's own rates don't count
  end

  def test_daily_log_keeps_a_week
    10.times { |i| log.record(quote(45.0 + i, at: NOW - (10 - i) * 86_400)) }

    assert_equal ExchangeRate::DailyLog::KEEP_DAYS, JSON.parse(File.read(File.join(@tmp, 'exchange_rate.json'))).size
  end

  def test_damaged_log_only_loses_the_comparison
    File.write(File.join(@tmp, 'exchange_rate.json'), '{oops')

    assert_nil log.record(quote(45.1)).previous
  end

  def test_provider_from_settings
    assert_instance_of ExchangeRate::PrivatBank, ExchangeRate.source('privatbank')
    assert_raises(ExchangeRate::Error) { ExchangeRate.source('nope') }
    refute_predicate settings, :exchange_rate?
    assert_predicate settings('EXCHANGE_RATE' => 'privatbank'), :exchange_rate?
  end
end
