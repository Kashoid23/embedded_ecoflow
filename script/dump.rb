#!/usr/bin/env ruby
# frozen_string_literal: true

# Captures everything the EcoFlow API says about each station, to check the dashboard's
# assumptions against real data. Run once on battery and once on grid power:
#
#   bundle exec ruby script/dump.rb battery        # 120 s by default
#   bundle exec ruby script/dump.rb grid 180
#
# Writes dumps/<mode>-<date>-<time>.json with, per station:
#   http_quota_all  — the cloud's snapshot (GET /iot-open/sign/device/quota/all)
#   mqtt_messages   — every live message the station sent during the capture, in order
#   mqtt_latest     — the reply to a "latestQuotas" request, if the station answers it
#   mqtt_merged     — all live values, last one wins, under the HTTP names ("inv.inputWatts")
# No keys or passwords are written.

require 'bundler/setup'
require 'dotenv/load'
require 'fileutils'
require_relative '../lib/ecoflow_dashboard'

mode     = ARGV[0] or abort 'usage: script/dump.rb MODE [SECONDS]   (MODE: battery or grid)'
duration = Integer(ARGV[1] || 120)

settings = EcoflowDashboard::Settings.from_env
client   = EcoflowDashboard::Ecoflow::Client.new(access_key: settings.access_key, secret_key: settings.secret_key,
                                                 region: settings.region)
modules  = EcoflowDashboard::Ecoflow::Stream::MODULES

devices = client.devices
sns     = settings.station_sns { devices.map { |d| d['sn'] } }
result  = { mode: mode, captured_at: Time.now.iso8601, duration_s: duration, stations: {} }

sns.each do |sn|
  info = devices.find { |d| d['sn'] == sn } || {}
  entry = { name: EcoflowDashboard::Station.from_api(info, sn).name, online: info['online'],
            mqtt_messages: [], mqtt_latest: nil, mqtt_merged: {} }
  begin
    entry[:http_quota_all] = client.quota_all(sn)&.sort.to_h
  rescue EcoflowDashboard::Ecoflow::Client::Error => e
    entry[:http_error] = e.message
  end
  result[:stations][sn] = entry
end

cert    = client.certification
account = cert['certificateAccount']
topics  = sns.flat_map { |sn| %w[quota status get_reply].map { |k| "/open/#{account}/#{sn}/#{k}" } }
started = Time.now

# Files one live message under its station
record = lambda do |topic, payload|
  sn, kind = topic.split('/').last(2)
  entry = result[:stations][sn] or return
  data  = begin
    JSON.parse(payload)
  rescue StandardError
    { 'raw' => payload }
  end
  at = (Time.now - started).round(1)

  if kind == 'get_reply'
    entry[:mqtt_latest] = data
  else
    entry[:mqtt_messages] << { t: at, kind: kind, typeCode: data['typeCode'], params: data['params'] }
    if kind == 'quota' && data['typeCode'] && data['params'].is_a?(Hash)
      prefix = modules.fetch(data['typeCode'], data['typeCode'])
      data['params'].each { |k, v| entry[:mqtt_merged]["#{prefix}.#{k}"] = v }
    end
  end
  print '.'
end

puts "Listening #{duration} s to #{sns.size} stations (#{mode})..."
client_id = EcoflowDashboard::Ecoflow::Stream.client_id(account, 'dump')
MQTT::Client.connect(host: cert['url'], port: cert['port'].to_i, ssl: true, username: account,
                     password: cert['certificatePassword'], client_id: client_id) do |mqtt|
  mqtt.subscribe(*topics)
  sns.each do |sn|
    request = { id: rand(10**9), version: '1.0', sn: sn, operateType: 'latestQuotas', params: {} }
    mqtt.publish("/open/#{account}/#{sn}/get", JSON.generate(request))
  end

  reader = Thread.new { mqtt.get(&record) }
  sleep duration
  reader.kill
end

result[:stations].each_value { |e| e[:mqtt_merged] = e[:mqtt_merged].sort.to_h }
FileUtils.mkdir_p('dumps')
file = File.join('dumps', "#{mode}-#{Time.now.strftime('%Y%m%d-%H%M')}.json")
File.write(file, JSON.pretty_generate(result))
puts "\nSaved #{file}"
result[:stations].each do |sn, e|
  puts "  #{sn} #{e[:name]}: #{e[:mqtt_messages].size} live messages, " \
       "#{e[:http_quota_all]&.size || 0} HTTP values#{" (#{e[:http_error]})" if e[:http_error]}"
end
