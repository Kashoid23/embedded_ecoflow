# frozen_string_literal: true

module EcoflowDashboard
  # Reads every station once per call to #tick: keeps the latest Station in memory (for the
  # dashboard) and appends one sample per station to the SampleStore:
  #   { sn:, soc:, in:, out:, mode: "grid" | "battery", grid: true | false | "idle" }
  # in/out: AC input and total output power, W. mode: the station's own power source.
  # grid: the station's vote on the house's power for DayStats; "idle" while the mode is still
  # unknown, so the state before carries on.
  # Values come from `source` (Ecoflow::Stream); the station list from the HTTP client.
  class Sampler
    DEVICE_LIST_TTL = 3600

    def initialize(client:, source:, store:, settings:)
      @client   = client
      @source   = source
      @store    = store
      @settings = settings
      @mutex    = Mutex.new
      @stations = []
    end

    def devices = @mutex.synchronize { @stations.dup }

    def tick(now = Time.now)
      refresh_station_list(now)

      updated = devices.map { |station| poll(station, now) } # in-memory reads, no round trips
      @mutex.synchronize { @stations = updated.map(&:first) }
      @store.append(now, updated.filter_map(&:last))
    end

    private

    # Returns [station_with_latest_values, sample_row_or_nil].
    # Never raises: one station's failure must not lose the other stations' samples.
    def poll(station, now)
      values, live, ages = @source.read(station.sn, now)
      raise Ecoflow::Client::Error, "no data (#{values.class})" unless values.is_a?(Hash) && live.is_a?(Hash)

      updated = station.with(values: values, live: live.keys, mode: PowerMode.detect(live, ages), error: nil)
      return [updated, nil] if values.empty? # nothing heard yet: shown as "—"

      [updated, row(updated)]
    rescue StandardError => e
      message = e.is_a?(Ecoflow::Client::Error) ? e.message : "#{e.class}: #{e.message}"
      [station.with(error: message), nil]
    end

    def row(station)
      row = { sn: station.sn, soc: station.soc, in: station.ac_input_watts, out: station.output_watts,
              mode: station.mode&.to_s }.compact
      row[:grid] = station.mode.nil? ? DayStats::IDLE : station.mode == :grid
      row
    end

    def refresh_station_list(now)
      return if @listed_at && now - @listed_at < DEVICE_LIST_TTL

      from_api = @client.devices.to_h { |d| [d['sn'], d] }
      sns      = @settings.station_sns { from_api.keys }
      previous = devices.to_h { |s| [s.sn, s] }

      list = sns.map do |sn|
        fresh = Station.from_api(from_api.fetch(sn, {}), sn)
        previous.key?(sn) ? previous[sn].with(name: fresh.name, online: fresh.online) : fresh
      end

      @mutex.synchronize { @stations = list }
      @listed_at = now
    end
  end
end
