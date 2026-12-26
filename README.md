# babel-monitor

Side-loaded AREDN APK that keeps Babel / LQM / arednlink metrics in RAM, exposes a
stateless JSON pull API for external historians, a public status page, and a
live-config CLI.

- Package: `babel-monitor-0.1.104-r0.apk`
- Daemon: `babel-monitord`
- CLI: `babel-monitor`
- Status UI: `/babel-monitor/`
- Sync API: `/cgi-bin/babel-monitor?api=…`
- Does **not** touch stock Prometheus (`/cgi-bin/metrics`)

## Build

```sh
./build.sh
```

APK lands in `dist/babel-monitor-0.1.104-r0.apk`.

## Install on a node

From the work-area root (after configuring `install_package_remotely.conf`):

```sh
./install_package_remotely -apk babel-monitor
```

Or copy the APK and:

```sh
apk add --allow-untrusted /tmp/babel-monitor-0.1.104-r0.apk
```

## Push API (api_version 20)

Vault-initiated enroll for babel-vault (cleartext HTTP only). **Multiple vaults** may register; each upserts by `vault_id` / `vault_name`.

| Query | Purpose |
|------|---------|
| `?api=push-register` | Upsert one vault (POST JSON or query): `callback_base`, `token`, `mac`, optional `vault_id` / `vault_name` / `ingest_path` / `interval_s` / `include_events` / `include_logs` / `log_sources` (`syslog`,`dmesg`,`lqm`,`dumps`) / `babel_monitor_update` (`stable` and/or `nightly`) |
| `?api=push-status` | Per-vault arming/retry state + `active_count` + update offer summary (token not echoed) |
| `?api=push-clear` | Disarm one vault (`vault_id` / `vault_name`) or all |
| `?api=update-status` | Current APK update offer / install state for the node’s `update_track` |
| `?api=update-install` | Admin-only: download+install the track’s offered APK (same path as auto-update) |
| `?api=setup` | Ring options + `auto_update` + `update_track`; `?auto_update=` / `?update_track=stable\|nightly` require admin `authV1` |

Node POSTs sample/event batches to each vault’s `{callback_base}{ingest_path}` using **dense** schema-aligned int rows (`sample_encoding: "dense"`) plus a shared `labels[]` dictionary, optionally **gzip**-compressed (`Content-Encoding: gzip` when body ≥ `compress_min_bytes`). When a vault registers `include_logs`, interval POSTs also carry **new** `syslog` / `dmesg` lines since the last ACK (per-vault RAM cursors; never a repeating last-200 tail). `lqm` / `dumps` are flush-only. On continuous failure a vault retries up to **30 minutes**, then that session is dropped until re-registered. Optional `babel_monitor_update` on register or ingest ACK may advertise independent **stable** and **nightly** APKs. UCI `update_track` (`stable` default) and `auto_update` (default off) control APK updates. On stop/reboot/upgrade, monitord flushes remaining samples, events, and logs while still running. Contracts: [`docs/babel-vault-push-ingest.md`](docs/babel-vault-push-ingest.md), [`docs/babel-vault-update-api.md`](docs/babel-vault-update-api.md).

## On-node storage

- Configurable in-RAM sample ring via UCI `ring_size`: `none` | `5m` | `30m` | `1h` | `4h` | `24h` (slots @ 10s: 0 / 30 / 180 / 360 / 1440 / 8640) + event ring (`512`)
- `.post-install` picks `ring_size` from `MemAvailable`: `<2MB→none`, `≤4MB→5m`, `≤6MB→1h`, `≤60MB→4h`, else `24h` (30m is manual-only)
- Each sample slot is a slice of one **flat int buffer** (schema 13), overwritten in place via a rolling head index; resizing clears history
- `none` keeps live KPIs/neighbors but disables History metric tabs that need the ring (Logs / Top stay available)
- RF/link **names** live in a shared label dictionary (cap 64); the buffer stores indices + values only
- Series expands at most **5 minutes** of samples per API call (UI stitches longer windows; shortcut buttons above retention are disabled; pan uses `end_age`)
- Expanded named objects are built only for the response — never retained on the store
- Daemon runs ucode mark-and-sweep GC periodically and after each sample / API reply (refcount alone leaves temps)
- API socket handlers are deleted on client close (avoids uloop handle leak while the status page polls)
- `mem_total_kb` lives in meta only; flash/UCI holds **config only** — never metrics
- Reboot / daemon restart clears history

## CLI

```sh
babel-monitor                  # show live settings + status
babel-monitor -h
babel-monitor -interval 30 -compress off
babel-monitor -enabled off     # pause sampling; API still serves RAM
babel-monitor -ring-size 1h    # resize sample ring (clears history)
babel-monitor -flush-vaults    # remaining samples/events/logs to armed vaults
```

| Flag | UCI | Default |
|------|-----|---------|
| `-interval` | `sample_interval` | 10 (5–300) |
| `-compress` | `compress` | on |
| `-enabled` | `enabled` | on |
| `-sync-limit` | `sync_limit` | 500 |
| `-compress-min` | `compress_min_bytes` | 1024 |
| `-ring-size` | `ring_size` | set at install from free RAM (`none`/`5m`/`30m`/`1h`/`4h`/`24h`) |
| `-auto-update` | `auto_update` | off |
| `-update-track` | `update_track` | stable (`stable` \| `nightly`) |
| `-flush-vaults` | — | one-shot flush of remaining samples/events/logs (lab / stop path) |

Changes apply via the control socket and persist to `/etc/config/babel-monitor` without restarting the daemon.

## Sync API (pull-only)

Base: `/cgi-bin/babel-monitor`

| Query | Purpose |
|-------|---------|
| `?api=meta` (alias `hello`) | Identity + versions: `api_version` (wire contract), `schema_version` (sample layout), `package_version`, `node_id`, mac, hostname, boot_id, `ring_size`, retention, `vaults_active`, `auto_update`, `update` offer summary. Optional `vault_name` / `vault_id` marks that vault active |
| `?api=ring` | Sample-ring options + estimates; `?api=ring&set=SIZE` requires admin `authV1` cookie |
| `?api=sync&since_seq=N&limit=M` | Samples with `seq > N` for current `boot_id` (central pollers + UI live chart tip) |
| `?api=events&since_seq=N` | Event ring |
| `?api=live` | Current neighbors + latest sample + optional `wg` tunnel counts |
| `?api=series&seconds=S&end_age=A` | Samples in `[now-A-S, now-A]` (S capped at **300**/5m per request; UI fetches longer windows as slices) |
| `?api=logs&source=S&filters=F&limit=N` | Log panel: `syslog` (filters match OpenWrt service tag `name[pid]:` — e.g. babel-monitord,babeld_wrapper,babel_monitor,uhttpd,netifd,dropbear,procd,update-time,dnsmasq,arednlink), `dumps`, `lqm`, `dmesg`, `apks` (same package list as `?api=apks`). Live UI default `limit` 50 / max 200. Vault catch-up: `since=<cursor>` returns later lines plus `cursor` / `gap`; `limit` may be up to 1000 when `since` or `vault_id` is present |
| `?api=download&source=S` | Full raw download (no filters/tail): `syslog`, `lqm`, `dmesg`, `dumps` — streamed attachment named `{hostname}-{source}-yyyymmdd.ext` |
| `?api=syslog&limit=N&filters=F` | Alias of logs source=syslog |
| `?api=apks` | Installed APK inventory from `/lib/apk/db/installed` (sorted by name; not stored in the ring): `count`, `packages[]` with `name`, `version`, `arch`, `size` (installed bytes), `description`, `license`, `origin`, `installed` (unix time when present) |
| `?api=top` | One-shot `top -bn1` process table (not stored in the ring) |

Optional `compress=1|0|on|off` (default from UCI; gzip level 1 when body ≥ `compress_min_bytes` and client sends `Accept-Encoding: gzip`).

Gap-tolerant: HTTP 200 when the daemon is up; responses include `truncated`, `gap_before`, `next_seq`, `complete`, `boot_id`. No per-poller state on the node.

`api_version` is the stable pull-API contract for central servers (also on `live.meta` / CLI status). Bump it when clients must change how they talk to a node; do not conflate with `schema_version` (in-RAM sample layout) or `package_version` (APK). Current value: **20**.

### Sample host / RF / link fields (schema 13)

Wire samples (sync/series/live) use named fields. Internally the ring is one **flat int buffer** (schema 13; slots overwritten in place). RF/link/cost **labels live once** in a shared dictionary (`LABEL_CAP=64`); each sample stores label indices + values only.

| Field | Meaning |
|-------|---------|
| `uptime_s` | Seconds since boot (`/proc/uptime`) — drops on reboot |
| `reboot_delta` | `1` if uptime decreased since the previous sample |
| `t` | Sample time as wall-clock Unix seconds (`clock()`); hover/history use this |
| `mem_available_kb` / `mem_used_pct` | RAM from `/proc/meminfo` `MemAvailable` (unused + reclaimable cache); `mem_used_pct` is based on this |
| `mem_free_kb` | RAM from `/proc/meminfo` `MemFree` (completely unused). AREDN UIs have shown either number as "free memory", so both are tracked |
| `daemon_rss_kb` | babel-monitord VmRSS (kB) from `/proc/self` at sample time |
| `uhttpd_conn` | ESTABLISHED TCP sockets on uhttpd listen ports (from `/proc/net/tcp{,6}`; UCI `listen_http`/`listen_https`) |
| `cpu_pct` | Busy % over the full sample interval (`/proc/stat`) |
| `cpu_peak_pct` | Peak busy % from 1s windows within the interval |
| `mean_snr` | Average SNR across RF LQM trackers (AVG on the RF graph) |
| `rf` | Present only when RF neighbors exist: label → SNR (hostname when known; capped at 12) |
| `rfx` | Same keys as `rf`: per-link detail `{rev_snr, signal, noise, tx_mbps, rx_mbps, tx_mcs, rx_mcs, lq, rev_lq, ping_ms, ping_q}` (dB, dBm, Mb/s, %, ms; unknown fields omitted). Signal/bitrate/LQ/ping from LQM; noise floor and MCS from the newest `/tmp/snrlog/<mac>` line (same source as AREDN's neighbor signal chart). Schema 13 |
| `tx_packets_delta` / `rx_packets_delta` | Node-wide packet Δ since last sample (unique mesh ifaces via sysfs) |
| `net_tx_bps` / `net_rx_bps` | Mesh up/down bitrate in **bits/s**, averaged over the sample interval (sysfs `tx_bytes`/`rx_bytes` Δ on the same mesh ifaces as the packet Δ) |
| `tx_retries_delta` / `tx_fail_delta` | LQM TX retry/fail Δ (mainly RF) |
| `links` | Present when link I/O exists: label → `[tx_delta, rx_delta]` (capped at 12; `br0.N` labeled `XLink(N)`) |
| `stuck_neighbor_count` | Neighbors with cost 65535 and LQ ≥ 50 (firmware hard-reset candidate; observe only) |
| `bad_cost_count` | Neighbors with cost 65535 (any LQ) |
| `costs` | Present when Babel neighbors exist: label → cost (hostname when known; capped at 12) |

`mem_total_kb` is on `?api=meta` / live `meta` only (nearly constant); `meta` also carries current `mem_available_kb` and `mem_free_kb`. Live `meta.daemon_rss_kb` is the current reading; per-sample `daemon_rss_kb` is in the ring for history. `meta.label_count` is the shared label dictionary size. `rss_estimate_bytes` estimates the dense ring.

Live neighbors use `type` (DtD, RF, WG-S/WG-C, XLink(N), …) instead of raw iface — not stored in the sample ring. Xlink ifaces `br0.N` display as `XLink(N)`. Live neighbors include `stuck: true` when they match the cost/LQ candidate rule. Events `babel_stuck` / `babel_unstuck` edge-trigger with host/type/ipv6 detail; `babel_hard` includes `prior_stuck=[…]` when known. This package never restarts Babel.

Central pollers should treat a falling `uptime_s` (or `reboot_delta=1` / new `boot_id`) as a reboot gap.

## Example poller

Workstation script (not part of the on-node APK runtime requirement):

```sh
./tools/babel-monitor-poller hello k1rks-node.local.mesh
./tools/babel-monitor-poller pull  k1rks-node.local.mesh
./tools/babel-monitor-poller status k1rks-node.local.mesh
```

State/logs: `~/.babel-monitor/` (override with `BABEL_MONITOR_STATE`).

## Status page

Open `http://<node>/babel-monitor/` — live neighbors, KPIs, routing events, and a history graph with metric tabs (LQ, Cost, Neighbors, Routes, Packets, Link I/O, Hosts, HTTP, CPU, RAM, Self RSS, RF, Logs, Top). The RAM tab plots used % from both `MemAvailable` and `MemFree` (hover shows both amounts); KPIs include **RAM avail** and **RAM free**. The Packets tab plots packet/retry/fail Δ on top and mesh up/down bitrate (bits/s) in a lower panel on the same time axis; KPIs include **Up** and **Down**. History opens at the full ring window (browser `localStorage` remembers the last Zoom/shortcut span). The chart X axis shows wall-clock time (HH:MM) on a minute-aligned viewport (Zoom±: 1m / 2m / 5m / 10m / 15m / 30m / 1h / 2h / 4h / 6h / 12h / 24h, capped at ring). Shortcut ranges are 5m / 30m / 1h / 4h / 24h (disabled when longer than `ring_size`); each shortcut snaps to the live edge. Zoom−/Zoom+/Oldest/Live sit on the same toolbar row (right-justified). Side scroll and an overview bar (click to center, drag to pan) pan within the ring. Header **Setup** opens ring-size, **auto-update**, and **update track** (Stable / Nightly; prompts for admin password if needed; estimates + 50% free-RAM guard). KPI **Vaults** shows actively connected babel-vault count. When the selected track has a newer vault APK and auto-update is off, a banner offers admin-only **Install update**. The browser caches history samples and fetches only missing 5m slices (parallel); live refresh uses `api=sync` for new points. Optional header **Background update** slowly fills the rest of the ring while idle. A fixed-size history icon spins while loading (idle ring otherwise, no layout shift); sent/recv totals (60s) sit beside uptime with a 5-minute browser-side traffic sparkline; boot id and package version are on the title tooltip. Optional **WG Server** / **WG Client** / **WG Mobile** KPIs show `live/active/total` when that config has entries. When present, bottom **WireGuard Server** (inbound AREDN tunnels), **WireGuard Client** (outbound AREDN tunnels), and **WireGuard Mobile** (if the wireguard-mobile package is installed) tables list connections (name, neighbor MAC and IPs for WG Server/Client — LQM tracker MAC; mesh `canonical_ip` (br-mesh `10.*`) with tunnel `172.*` under it when encoded in a `00:00:…` MAC; type/platform for WG-M, last heard, RX/TX, rate, MTU, port; WG-M also address + established icon) with per-table Enabled-only filters and sortable columns (default name); contact/notes are omitted from the public page. Detail is live-only and not stored in the sample ring. Install/upgrade defers sample-ring RAM allocation for ~10s after apk finishes so the package GUI can show “completed” before the history buffer is malloc’d (helps low-RAM nodes). Viewing the UI does not write flash. An **Activity monitor** icon appears in the left admin bar (above Tools) via the app launcher and opens this page.

## Layout

```
.
  build.sh / tools/mkapk.py / README.md
  docs/babel-vault-update-api.md
  docs/babel-vault-push-ingest.md
  docs/vault-continuous-logs-request.md
  tools/babel-monitor-poller
  src/
    etc/init.d/babel-monitor
    etc/config/babel-monitor
    usr/sbin/babel-monitord
    usr/bin/babel-monitor
    usr/share/ucode/babel_monitor/
    www/babel-monitor/index.html
    www/cgi-bin/babel-monitor
    www/cgi-bin/apps/babel-monitor/{user,admin}   # admin-bar launcher
    www/apps/babel-monitor/icon.svg
    .post-install / .post-upgrade / .pre-deinstall
```