# frozen_string_literal: true

require 'test_helper'

class AppTest < Minitest::Test
  include TestSupport
  include EcoflowDashboard

  def setup
    @tmp      = Dir.mktmpdir
    @settings = settings('OUTAGE_GROUP' => '1.1')
    @client   = FakeClient.new
    @store    = SampleStore.new(File.join(@tmp, 'samples'))
    @schedule = Outages::Schedule.new
    @sampler  = Sampler.new(client: @client, source: @client, store: @store, settings: @settings)

    # 10:00–12:00, power lost at 11:00
    (600...720).each do |minute|
      @client.grid = minute < 660
      @sampler.tick(Time.new(2026, 11, 26) + minute * 60)
    end

    @weather = Latest.new
    @app = Web::App.new(settings: @settings, client: @client, sampler: @sampler, store: @store,
                        schedule: @schedule, weather: @weather, views: File.join(ROOT, 'views'), clock: -> { NOW })
  end

  def production_app
    Web::App.new(settings: settings('OUTAGE_GROUP' => '1.1', 'APP_ENV' => 'production'),
                 client: @client, sampler: @sampler, store: @store,
                 schedule: @schedule, weather: @weather, clock: -> { NOW })
  end

  def test_station_without_live_data_yet
    @client.missing = :all # the station hasn't sent anything since the start
    @sampler.tick(NOW)
    body = @app.call('/')[2]

    refute_match 'class="station"', body # no card full of dashes: hidden until a station has readings
    refute_match 'no live data', body
  end

  def test_production_hides_stations_table
    body = production_app.call('/')[2]

    refute_match '<th>AC in</th>', body  # table header
    refute_match '/device/AAA1', body    # links to the raw-values pages are in the table only
    assert_match 'Station A', body       # the station cards stay
    assert_match '<th>AC in</th>', @app.call('/')[2] # development still shows it
  end

  def test_production_has_no_raw_data_pages
    app = production_app
    def @client.quota_all(_sn) = raise('must not reach the EcoFlow API')

    status, = app.call('/device/AAA1')
    assert_equal 404, status

    status, = app.call('/api/status.json') # the same raw values and serial numbers
    assert_equal 404, status
  end

  def test_dashboard
    status, headers, body = @app.call('/')

    assert_equal 200, status
    assert_match 'text/html', headers['Content-Type']
    assert_match(/class="card banner bad">/, body) # status banner
    assert_match '<strong>No power</strong>', body
    assert_match 'since 11:00', body
    refute_match 'unplanned', body
    assert_match %r{Without power today</div>\s*<div class="value bad">1h 00m</div>}, body
    assert_match 'now 100 W', body
    refute_match 'backup', body
    assert_match '2h 05m left', body # its own discharge timer
    assert_match '<span class="chip caps bad">on battery</span>', body
    assert_match 'API 1006: not allowed', body # station that can't be read
    # left out of the card, only the table shows why
    refute_match '<span class="name">Station B</span>', body
    assert_match '<span class="name">Station A</span>', body
    assert_match 'Station A', body
    refute_match 'row-label', body # timeline rows have no labels
    refute_match 'Total output', body
  end

  # The station page marks what the station itself sent apart from the cloud snapshot
  def test_device_page_shows_sources
    @sampler.tick(NOW)
    body = @app.call('/device/AAA1')[2]

    assert_match '<td class="key">inv.acInVol</td><td class="val">101.9 V</td><td class="muted">live</td>', body
    assert_match '· battery', body
  end

  def test_one_page_for_both_screens
    _, _, body = @app.call('/')

    assert_match '@media (max-width: 520px) and (max-height: 520px)', body # compact 480×480 layout
  end

  def test_weather_in_the_header
    refute_match 'class="weather"', @app.call('/')[2] # nothing until the first fetch

    @weather.value = Weather::Report.new(temp: -2.6)
    body = @app.call('/')[2]

    assert_match '<strong>−3</strong>', body
    assert_match 'class="weather cold"', body
    refute_match 'title=', body # no tooltips anywhere
    assert_match Web::WeatherIcons::CELSIUS, body
    refute_match 'Power control room</a>', body # the title is gone
  end

  def test_air_raid_siren
    assert_match 'class="siren unknown"', @app.call('/')[2] # grey without AIR_RAID_TOKEN
    assert_match 'href="https://alerts.in.ua/"', @app.call('/')[2]

    air_raid = Latest.new
    env = { 'AIR_RAID_TOKEN' => 't', 'AIR_RAID_REGION' => '7' }
    app = Web::App.new(settings: settings(env), client: @client, sampler: @sampler,
                       store: @store, schedule: @schedule, air_raid: air_raid, clock: -> { NOW })

    assert_match 'class="siren unknown"', app.call('/')[2] # nothing fetched yet

    air_raid.value = AirRaid::Status.new(state: :partial, at: NOW - 30)

    assert_match 'class="siren partial"', app.call('/')[2]

    air_raid.value = AirRaid::Status.new(state: :yellow, at: NOW - 30)

    assert_match 'class="siren yellow"', app.call('/')[2]
  end

  def test_exchange_rate
    refute_match 'class="fx', @app.call('/')[2] # off without EXCHANGE_RATE

    rate = Latest.new
    app  = Web::App.new(settings: settings('EXCHANGE_RATE' => 'privatbank'), client: @client, sampler: @sampler,
                        store: @store, schedule: @schedule, exchange_rate: rate, clock: -> { NOW })
    body = app.call('/')[2]

    assert_match 'class="fx unknown"', body # nothing fetched yet: grey icon, no numbers
    refute_match '44.80', body

    rate.value = ExchangeRate::Quote.new(buy: 44.8, sale: 45.4, previous: 44.7, at: NOW - 60)
    body = app.call('/')[2]

    assert_match 'class="fx up"', body
    assert_match '<strong>44.80</strong>', body # the bank's buying rate: what a sold dollar brings

    rate.value = rate.value.with(previous: 45.0) # still below the sale rate: compared by buy

    assert_match 'class="fx down"', app.call('/')[2]

    rate.value = rate.value.with(at: NOW - ExchangeRate::STALE_AFTER - 1)

    assert_match 'class="fx unknown"', app.call('/')[2] # the last fetch is too old
  end

  def test_usb_button
    refute_match 'class="usb', @app.call('/')[2] # no station reports the USB state

    @client.devices_list = [{ 'sn' => 'AAA1', 'productName' => 'Station A', 'online' => 1 }]
    @client.extra = { 'pd.dcOutState' => 0 }
    sampler = Sampler.new(client: @client, source: @client, store: @store, settings: @settings)
    sampler.tick(NOW)
    app = Web::App.new(settings: @settings, client: @client, sampler: sampler, store: @store,
                       schedule: @schedule, clock: -> { NOW })

    assert_match 'action="/usb/on"', app.call('/')[2] # dcOutState 0: off
    assert_equal 404, app.call('/usb/on')[0] # a GET changes nothing

    status, headers, = app.call('/usb/on', 'POST')

    assert_equal [303, '/'], [status, headers['Location']]
    assert_equal [['AAA1', 1]], @client.usb_sent
    assert_match 'class="usb on"', app.call('/')[2]
  end

  def test_device_page
    status, _, body = @app.call('/device/AAA1')

    assert_equal 200, status
    assert_match 'inv.acInVol', body
  end

  def test_status_json
    _, _, body = @app.call('/api/status.json')
    json = JSON.parse(body)

    assert_equal 60, json.dig('today', 'off_minutes')
    assert_equal 60, json.dig('month', 'off_minutes')
    assert_equal 2, json['devices'].size
  end

  def test_not_found
    assert_equal 404, @app.call('/nope').first
  end

  def test_html_is_escaped
    status, _, body = @app.call('/<b>x</b>')

    assert_equal 404, status
    assert_match '&lt;b&gt;x&lt;/b&gt;', body
    refute_match '<b>x</b>', body
  end

  def test_health_check
    assert_equal [200, 'ok'], @app.call('/healthz').values_at(0, 2)
  end

  def test_icons_and_manifest
    status, headers, body = @app.call('/apple-touch-icon.png')
    assert_equal 200, status
    assert_equal 'image/png', headers['Content-Type']
    assert body.start_with?("\x89PNG".b)

    assert_equal 200, @app.call('/icon-512.png').first

    status, headers, body = @app.call('/manifest.webmanifest')
    assert_equal 200, status
    assert_equal 'application/manifest+json', headers['Content-Type']
    assert_equal '/icon-512.png', JSON.parse(body)['icons'].first['src']
  end
end
