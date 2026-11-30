# frozen_string_literal: true

module EcoflowDashboard
  module Ecoflow
    # Live station values from EcoFlow's MQTT broker (IoT Open Platform).
    #
    # Two sources per station, kept apart:
    #   live     — what the station itself sent since the app started. Each message carries one
    #              module: { "typeCode": "invStatus", "params": { "inputWatts": 40 } }, stored under
    #              the HTTP names ("inv.inputWatts"). Only these decide the power mode.
    #   snapshot — the cloud's copy (GET quota/all), fetched once on connect so the cards aren't empty
    #              until every module has been heard. It lags by minutes: right after the grid came back
    #              it can still show the outage (low AC input voltage, discharging), and the other way round.
    #
    # How often stations talk differs by model:
    #   - some send a full report every 5 min (setReportCfg pdInfoFull 300000 ms) and only changes in between
    #   - others send each module on a fixed cadence (e.g. inverter every 3 s, battery every 15 s,
    #     energy management every 60 s)
    # Left alone, a DELTA 2 Max sends neither: for 90 min of an outage it sent only temperatures and
    # targetSoc, no input power, voltage or timer (the cloud kept its last charging values too). A new
    # subscriber gets one full report; a "latestQuotas" request makes it send its changes every few
    # seconds for a while. So every POKE_EVERY the stations are asked for their values (see #poke).
    #
    # Topics: /open/{account}/{sn}/quota (values) and /open/{account}/{sn}/status (online 1 / offline 0).
    class Stream
      MODULES = { 'pdStatus' => 'pd', 'invStatus' => 'inv', 'bmsStatus' => 'bms_bmsStatus',
                  'emsStatus' => 'bms_emsStatus', 'mpptStatus' => 'mppt', 'kitInfo' => 'bms_kitInfo' }.freeze

      # Without a message from a station for this long its values are no longer trusted:
      # an idle station may report only every ~15 min (seen in production), plus a margin.
      # At 11 min such stations dropped out for ~5 min of every 15, leaving gaps in the timeline
      STALE_AFTER = 20 * 60
      RETRY_AFTER = 10 # s, before reconnecting after a broken connection
      # s, before reconnecting after the broker refused the account: every try counts against
      # EcoFlow's limits, so don't hammer it
      REFUSED_WAIT = 5 * 60
      # s, between "latestQuotas" requests that keep the stations reporting
      POKE_EVERY = 5 * 60

      # error: why the cloud refused the station's snapshot (e.g. API 1006 for a station shared from
      # another account); such a station sends nothing over MQTT either
      # heard: { key => Time } when each live value last came
      Feed = Struct.new(:snapshot, :live, :heard, :heard_at, :online, :error)

      # sns: the stations' serial numbers, or a callable returning them (asked on every connect)
      # A client ID that stays the same across reconnects and restarts on this host. EcoFlow reportedly
      # allows an account only a few distinct client IDs a day and then refuses it ("not authorised")
      # until the next day, so a random ID per connect soon locks the account out. The host is part of it
      # so two machines on one account don't knock each other off; purpose keeps scripts apart from the server.
      def self.client_id(account, purpose = 'dashboard')
        "#{purpose}_#{Digest::SHA256.hexdigest("#{account}|#{Socket.gethostname}")[0, 12]}"
      end

      def initialize(client:, sns:, logger:, refused_wait: REFUSED_WAIT)
        @client = client
        @sns    = sns
        @logger = logger
        @refused_wait = refused_wait
        @mutex  = Mutex.new
        @feeds  = {}
        watch(sns) unless sns.respond_to?(:call)
      end

      # Connects in a background thread and keeps reconnecting
      def start = Periodic.start('mqtt', RETRY_AFTER, logger: @logger) { listen }

      # Blocks until every station has sent something or been refused, at most `timeout` seconds,
      # so the first sample after a start doesn't find every station still silent
      def wait_for_data(timeout, step: 0.5)
        deadline = Time.now + timeout
        sleep step until ready? || Time.now >= deadline
      end

      # [values, live, ages]: all known values (live over snapshot), the live ones alone, and how long ago
      # each live value came, s. A value a station sends only on change may be hours old (see PowerMode).
      # [{}, {}, {}] when the station hasn't sent anything since the start; raises Client::Error when the
      # station was refused, is offline or hasn't sent anything for STALE_AFTER.
      def read(sn, now = Time.now)
        @mutex.synchronize do
          feed = @feeds[sn]
          unless feed&.heard_at
            raise Client::Error, feed.error if feed&.error

            return [{}, {}, {}]
          end
          raise Client::Error, 'offline' unless feed.online

          quiet = now - feed.heard_at
          raise Client::Error, "no live data for #{(quiet / 60).round} min" if quiet > STALE_AFTER

          [feed.snapshot.merge(feed.live), feed.live.dup, feed.heard.transform_values { |at| now - at }]
        end
      end

      # One broker message
      def receive(topic, payload, now = Time.now)
        sn, kind = topic.split('/').last(2)
        data = JSON.parse(payload)
        return unless data.is_a?(Hash) && data['params'].is_a?(Hash)

        @mutex.synchronize do
          feed = @feeds[sn] or return
          next status(feed, data['params']) if kind == 'status'

          # Any quota message means the station is there. Values always come with a typeCode:
          # without one it's the report settings (setReportCfg, sent on subscribe), no readings
          feed.heard_at = now
          update(feed, data, now) if data['typeCode']
        end
      rescue JSON::ParserError
        nil
      end

      # Fetches the cloud snapshot of a station. Doesn't count as hearing from it.
      def seed(sn)
        snapshot = @client.quota_all(sn)
        return unless snapshot.is_a?(Hash)

        @mutex.synchronize do
          feed = @feeds[sn] or return
          feed.snapshot = snapshot
          feed.error    = nil
        end
      rescue Client::Error => e
        @logger.warn("mqtt: snapshot of #{sn}: #{e.message}")
        @mutex.synchronize { @feeds[sn]&.error = e.message }
      end

      private

      def ready?
        @mutex.synchronize { !@feeds.empty? && @feeds.each_value.all? { |f| f.heard_at || f.error } }
      end

      def watch(sns)
        @mutex.synchronize { sns.each { |sn| @feeds[sn] ||= Feed.new({}, {}, {}, nil, true, nil) } }
        sns
      end

      def listen
        sns  = watch(@sns.respond_to?(:call) ? @sns.call : @sns)
        cert = @client.certification
        broker(cert).connect do |connection|
          connection.subscribe(*topics(cert['certificateAccount'], sns))
          # Only the first time: after a reconnect the live values are already in memory
          sns.each { |sn| seed(sn) if @mutex.synchronize { @feeds[sn].snapshot.empty? } }
          @logger.info("mqtt: connected, #{sns.size} stations")
          poker = Thread.new { poke(connection, cert['certificateAccount'], sns) }
          begin
            connection.get { |topic, payload| receive(topic, payload) }
          ensure
            poker.kill
          end
        end
      rescue MQTT::Exception => e
        sleep @refused_wait if e.message.include?('not authorised')
        # Not a StandardError: unwrapped, it would end the reconnect loop for good
        raise Client::Error, "MQTT: #{e.message}"
      end

      def broker(cert)
        MQTT::Client.new(host: cert['url'], port: cert['port'].to_i, ssl: true,
                         username: cert['certificateAccount'], password: cert['certificatePassword'],
                         client_id: self.class.client_id(cert['certificateAccount']))
      end

      # Asks every station for its values now and every POKE_EVERY after, until the connection drops.
      # Answers come as ordinary quota messages; a failed publish ends it (the connection is gone too).
      def poke(connection, account, sns, every: POKE_EVERY)
        loop do
          sns.each do |sn|
            request = { id: rand(10**9), version: '1.0', sn: sn, operateType: 'latestQuotas', params: {} }
            connection.publish("/open/#{account}/#{sn}/get", JSON.generate(request))
          end
          sleep every
        end
      rescue StandardError, MQTT::Exception => e
        @logger.warn("mqtt: asking for values: #{e.message}")
      end

      def topics(account, sns) = sns.flat_map { |sn| ["/open/#{account}/#{sn}/quota", "/open/#{account}/#{sn}/status"] }

      # { "status": 1 } online, 0 offline
      def status(feed, params)
        feed.online = params['status'].to_i == 1 if params.key?('status')
      end

      # { "typeCode": "invStatus", "params": { "inputWatts": 40 } } -> "inv.inputWatts" => 40
      def update(feed, data, now)
        prefix = MODULES.fetch(data['typeCode'].to_s, data['typeCode'])
        data['params'].each do |key, value|
          name = "#{prefix}.#{key}"
          feed.live[name]  = value
          feed.heard[name] = now
        end
      end
    end
  end
end
