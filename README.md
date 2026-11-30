# EcoFlow Dashboard

Ruby 3.2+, WEBrick, `mqtt` gem.

## Architecture

```
EcoFlow MQTT broker ──> Ecoflow::Stream ──> Sampler ──> SampleStore (data/samples/<date>.jsonl)
EcoFlow HTTP API ─────> (snapshot on start)    │
                                               └──> Web::App ──> views/*.erb
```

- `Ecoflow::Stream` — subscribes to `/open/{account}/{sn}/quota|status`, keeps `live` values apart
  from the cloud `snapshot` (lags by minutes). A station silent for 20 min is marked stale.
- `PowerMode.detect(live)` — first rule that answers wins:
  1. `inv.inputWatts` ≥ 5 W → grid
  2. `inv.acInVol` < 180 V or `inv.acInFreq` outside 45–65 Hz → battery
  3. `bms_emsStatus.dsgRemainTime`: 5999 → grid, else → battery
  4. otherwise `nil`

  A mains voltage alone is not trusted: an unplugged station may keep reporting the last reading.
- `Sampler` — every `ECOFLOW_SAMPLE_INTERVAL` s reads `Stream` from memory, builds `Station`s, appends a sample.
- `DayStats` / `History` — energy used and time without power, from the samples.

Stations report on a fixed cadence (every 3–60 s per module) or on change plus a full report
every 5 min, depending on the model. Until the discharge timer arrives after a restart, the mode is `—`.

## Run

```bash
bundle install
cp .env.example .env              # ECOFLOW_ACCESS_KEY / ECOFLOW_SECRET_KEY required
bundle exec bin/server            # :4567
docker compose up --build         # same, samples in ./data
```

Dev-only routes (off with `APP_ENV=production`): `/device/<sn>`, `/api/status.json`. Health check: `/healthz`.

## Data capture

```bash
bundle exec ruby script/dump.rb battery|grid [seconds]   # -> dumps/*.json, contains serial numbers
```

## Tests

```bash
bundle exec rake    # fixtures: test/fixtures/stations.json (real values, serials removed)
```
