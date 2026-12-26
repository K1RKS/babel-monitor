# Request: continuous log push, catch-up API, and pre-stop flush

**Audience:** babel-monitor implementers  
**Status:** node side shipped in `0.1.104-r0` (`api_version` 20, `schema_version` 13). Vault ingest/retention is still follow-on work.  
**Shipped from:** `0.1.103-r0`, `api_version` 19  
**Live contract:** [`babel-vault-push-ingest.md`](babel-vault-push-ingest.md), [`babel-vault-update-api.md`](babel-vault-update-api.md)  
**Target (done on node):** bump **`api_version` to 20**. Do **not** bump `schema_version` / `SAMPLE_WIDTH`.

This is the node-side half of continuous vault log collection. babel-vault will later store these chunks with a log-only retention policy. Until that vault work lands, keep the wire compatible with api 19 ingest: syslog `string[]` is already archived; dict chunks with `encoding` + `bytes` are already archived. Node `0.1.104-r0` sends the §5.1 chunk objects and advances log cursors on HTTP 200 + `ok` when the vault omits `ack_log_cursors`.

Cleartext HTTP only. No TLS. No CDN. Keep existing popen timeouts so `logread` / `dmesg` cannot freeze monitord.

---

## 1. Why

Live `?api=logs` is RAM-only on the node. After reboot those lines are gone. The vault currently does not get logs unless a node is registered with `include_logs` (today always false on the live vault) or a pre-update flush runs.

When logs *are* enabled, monitord currently attaches **the last 200 syslog lines on every push** (`syslogTailLines(200)`). That resends overlap every interval and ignores `log_sources`.

Measured generation (for sizing, not a protocol field):

- Quiet x86: ~3–11 bytes/min uncompressed syslog.
- Noisy AC3 (Salem): ~2.5 KiB/min uncompressed; full ring ~68 KiB gzip-1 ~5 KiB.
- Babel dumps on x86: ~175–180 KiB. Do **not** send dumps on the continuous path.

Goal: send **new** syslog/dmesg lines on the existing gzip sample POST, expose a since-cursor for vault catch-up when push is down, and flush remaining samples, events, and logs before an orderly stop/reboot.

---

## 2. Goals

1. Honor `include_logs` **and** `log_sources` from `push-register`. Persist both in the vault UCI section.
2. Continuous sources: `syslog` and `dmesg`. Send only lines after the last acked cursor for the current `boot_id`.
3. Batch those deltas into the existing ingest POST (same gzip body as samples/events). No second HTTP channel.
4. Cap each continuous push so a noisy node cannot stall `POPEN_TIMEOUT_PUSH_S` (20s).
5. Advance log cursors only after a successful ingest ACK (same rule as sample/event seq). If the vault omits log ACK fields, treat HTTP 200 + `ok` as success and advance locally so this package can ship before vault ACK support.
6. Add vault catch-up on `?api=logs` with a since-cursor / higher limit. Keep the live UI default/cap behavior.
7. Before package stop, reboot, or APK update: flush unacked samples/events plus remaining logs (and flush-only snapshots) while monitord is still running.
8. Never resend the last-N tail on every interval.

## 3. Non-goals

- Vault storage, retention purge, UI, or enabling archive on vault nodes.
- TLS, authentication beyond the existing push token.
- Continuous `lqm` or `dumps` push.
- Filtering noisy syslog tags (optional later).
- Changing Prometheus `/cgi-bin/metrics`.
- Writing logs to flash on the node. Cursors stay in monitord RAM (UCI may keep register flags only).

---

## 4. Register and config

`push-register` already accepts `include_logs`. Add `log_sources`.

CGI [`src/www/cgi-bin/babel-monitor`](../src/www/cgi-bin/babel-monitor) must forward `log_sources` to monitord (JSON array or comma list). Today it only forwards `include_logs`.

Example vault register body (vault will send this after its own change; node should accept it now):

```json
{
  "callback_base": "http://10.x.y.z:8080",
  "ingest_path": "/api/ingest/v1",
  "token": "<opaque>",
  "mac": "aa:bb:cc:dd:ee:ff",
  "interval_s": 60,
  "include_events": true,
  "include_logs": true,
  "log_sources": ["syslog", "dmesg"],
  "vault_name": "babel-vault",
  "vault_id": "babel-vault"
}
```

| Field | Default | Notes |
| --- | --- | --- |
| `include_logs` | false | Unchanged. When false, continuous pushes omit logs. Flush may still send logs (see §8). |
| `log_sources` | `["syslog"]` if omitted | Subset of `syslog`, `dmesg`, `lqm`, `dumps`. Unknown names ignored. Continuous path uses only `syslog` and `dmesg`. `lqm`/`dumps` are flush-only even if listed. |

Persist on `config vault`:

- `include_logs` (already)
- `log_sources` as a space-separated list, e.g. `syslog dmesg`

`push-status` / register response `push` object should echo `include_logs` and `log_sources`, plus per-source cursors if easy (`log_cursors`).

Re-register resets sample/event seq to 0 today. Also reset in-RAM log cursors for that vault so the vault can catch up; vault de-dupe will drop repeats later. Do **not** reset other vaults’ state.

---

## 5. Continuous push payload (`api_version` 20)

Keep the existing envelope (`mac`, `boot_id`, dense `samples`, `events`, gzip, token). Change `logs`.

### 5.1 Preferred shape

`logs` is `null` or an array of chunk objects:

```json
"logs": [
  {
    "source": "syslog",
    "boot_id": "…",
    "cursor_before": "<opaque or empty>",
    "cursor_after": "<opaque>",
    "gap": false,
    "lines": [
      "Sat Dec 26 14:53:15 2026 kern.warn kernel: [327005.900431] ath10k_ahb …"
    ]
  },
  {
    "source": "dmesg",
    "boot_id": "…",
    "cursor_before": "<opaque or empty>",
    "cursor_after": "<opaque>",
    "gap": false,
    "lines": [
      "[327005.900431] ath10k_ahb a000000.wifi: failed to send pdev bss chan info request: -108"
    ]
  }
]
```

Rules:

- Omit a source when it has no new lines.
- If every enabled continuous source is empty and there are no samples/events, skip the POST (same as today).
- `lines` are raw source lines, no extra vault timestamps required. Syslog already has wall time on current AREDN; dmesg keeps BusyBox `[seconds.microseconds]`.
- Rely on **outer** `Content-Encoding: gzip` of the whole JSON body. Do **not** nest gzip-base64 inside `logs` for the continuous path.
- `gap: true` when the previous cursor line is no longer in the ring (wrap). Then send from the oldest remaining line and set `cursor_before` empty or the oldest line.
- `cursor_after` identifies the last line in this chunk (see §6).

### 5.2 Compatibility with current vault (api 19 ingest)

Today’s vault ingest:

- `logs` as `string[]` → stored as one syslog chunk.
- `logs` as list of dicts with `source`, `encoding` (`gzip-base64` or `base64`), and `bytes` → stored as that source.

Until vault understands api 20 chunks, **also** accept that a mixed fleet exists. For this package:

- Prefer the §5.1 object form (vault will be updated next).
- If you need a temporary fallback for an old vault, you may send syslog deltas as `string[]` **only when** the vault has never returned `ack_log_cursors`. Do not send last-200 overlap.

Do not keep calling `syslogTailLines(200)` on the interval path.

### 5.3 Caps (continuous)

Suggested defaults (constants are fine):

- At most **200 lines** total across sources per interval push.
- At most **~32 KiB** uncompressed log text per interval push.
- If more is pending, send the oldest pending slice and leave the rest for the next interval. Do not drop silently without `gap` or a later chunk.

Use existing timed popen helpers (`POPEN_TIMEOUT_LOG_S`). If gather fails, still send samples/events with `logs: null`.

---

## 6. Cursors

Syslog and dmesg have no sequence numbers. Cursor is opaque to the vault; node must be able to find “lines after this” in the current ring.

Recommended cursor string (UTF-8, stable, no JSON):

- syslog: last full line text (includes BusyBox timestamp + tag + message).
- dmesg: last full line text (includes `[seconds.microseconds]`).

Match from the **end** of the ring: find the last occurrence of the cursor line, then take following lines. If not found, `gap: true` and send the current ring (subject to caps).

`boot_id` change (monitord restart or node reboot) clears cursors. First push after start may send a capped slice of the current ring so the vault is not empty, then deltas after that.

Keep cursors **per vault_id**, RAM only.

---

## 7. Ingest ACK

Current ACK: `ok`, `ack_sample_seq`, `ack_event_seq`, optional `logs_ok: false`, optional `babel_monitor_update`.

api 20 vault will add:

```json
{
  "ok": true,
  "ack_sample_seq": 200,
  "ack_event_seq": 50,
  "ack_log_cursors": {
    "syslog": "<cursor_after from the chunk>",
    "dmesg": "<cursor_after from the chunk>"
  }
}
```

Node rules:

- If `logs_ok === false`, do not advance log cursors.
- Else if `ack_log_cursors` is present, set each listed source to that value.
- Else if HTTP succeeded and `ok` is not false, advance to the `cursor_after` just sent (needed until vault ACK ships).
- Sample/event ACK handling stays as it is.

---

## 8. Pre-stop / reboot / pre-update flush

Ordered stop can still reach the vault. Power loss cannot; continuous deltas are the hedge.

OpenWrt `rc.common` with `USE_PROCD=1` calls `stop_service` **before** `procd_kill`. Today [`src/etc/init.d/babel-monitor`](../src/etc/init.d/babel-monitor) `stop_service` only deletes the sock/pid. Flush there **while monitord is still alive**.

`.post-upgrade` already runs `/etc/init.d/babel-monitor stop`, so a correct stop flush also covers upgrades. Pre-update currently calls `pushOneVault(vault, true)`, which only attaches the last 200 syslog lines. Replace that with the same full flush.

### 8.1 Flush contents (best effort, bounded)

For each armed vault, one POST (or a short series if caps require) containing:

1. All unacked samples and events (RAM rings die with the process).
2. Remaining syslog and dmesg since cursor. If the cursor is behind or missing, include as much of the current rings as the flush cap allows.
3. `lqm` snapshot (`/tmp/lqm.info`) if present.
4. `dumps` snapshot, size-capped (e.g. 64–96 KiB uncompressed). Full x86 dumps are ~175 KiB; truncate with a final `… truncated` line rather than stalling shutdown.

Flush even if `include_logs` is false, same spirit as today’s pre-update `force_logs`. Samples/events always flush.

Flush log chunks may use the §5.1 `lines` form. `lqm` / `dumps` use `source` + `lines` (or a single text blob split into lines).

### 8.2 Mechanics

- Socket command, e.g. `flush-vaults`, that runs the flush and returns JSON `{ok, vaults:[…]}`.
- `stop_service`: if the sock exists, invoke flush with a hard timeout (suggest **8–12s total**), then remove sock/pid as today. Do not hang reboot on the normal 20s push timeout × retries.
- CLI optional: `babel-monitor -flush-vaults` for lab use.
- After flush, process exit is fine; procd will kill if needed.
- If the vault is unreachable, log and continue shutdown. Do not retry for the 30-minute push window during stop.

Power cut / kernel panic: last successful interval push is what the vault will have.

---

## 9. Vault catch-up: `?api=logs`

Live UI may keep `limit` default 50 and max 200.

Add optional query params for vault pollers (ignored by old UIs):

| Param | Meaning |
| --- | --- |
| `source` | `syslog`, `dmesg`, `lqm`, `dumps` (unchanged) |
| `limit` | For vault catch-up, allow up to **1000** when `since` or `vault_id` is present. Keep max 200 for ordinary live UI calls if you need to preserve current clamp. |
| `since` | Opaque cursor from §6. Return lines **after** that cursor. |
| `filters` | syslog only, unchanged |

Response additions:

```json
{
  "boot_id": "…",
  "source": "syslog",
  "since": "<request since or empty>",
  "cursor": "<last returned line>",
  "gap": false,
  "lines": ["…"]
}
```

Prefer this JSON API over `?api=download` for vault catch-up. On a slow mesh path, vault→Salem `download&source=syslog` timed out at 20s with 0 bytes, while `api=logs&limit=200` returned ~23 KiB in ~5s.

Do not require vault identity for live UI. If `vault_id` / `vault_name` is present, existing `touch-vault` behavior stays.

---

## 10. Files likely to change

- [`src/usr/sbin/babel-monitord`](../src/usr/sbin/babel-monitord) — delta gather, cursors, ACK, full flush, honor `log_sources`
- [`src/www/cgi-bin/babel-monitor`](../src/www/cgi-bin/babel-monitor) — forward `log_sources`; `api=logs` since/cursor
- [`src/usr/share/ucode/babel_monitor/config.uc`](../src/usr/share/ucode/babel_monitor/config.uc) — persist `log_sources`
- [`src/etc/init.d/babel-monitor`](../src/etc/init.d/babel-monitor) — flush in `stop_service` before sock removal
- [`src/usr/share/ucode/babel_monitor/common.uc`](../src/usr/share/ucode/babel_monitor/common.uc) — `API_VERSION = 20`, package version bump
- [`docs/babel-vault-push-ingest.md`](babel-vault-push-ingest.md) and [`docs/babel-vault-update-api.md`](babel-vault-update-api.md) — replace last-200 / string[] notes
- README / `build.sh` version, per existing bump rule

Reuse `common.popenReadLines` / `popenReadAll` with the log timeout. Do not add a new unbounded `logread` on the control socket path.

---

## 11. Acceptance

Node package `0.1.104-r0` implements this list. Remaining vault-side checks belong with §12.

On a lab node with a vault callback (or a stub HTTP server that records POSTs):

1. Register `include_logs=true`, `log_sources=["syslog","dmesg"]`. Interval pushes contain **only new** lines, not a repeating 200-line tail.
2. Second push with no new syslog/dmesg omits `logs` (or sends empty chunks) and still sends samples.
3. `include_logs=false` interval pushes omit logs; `?api=logs` live UI still works.
4. `?api=logs&source=syslog&since=<cursor>` returns only later lines and a new `cursor`.
5. `/etc/init.d/babel-monitor stop` produces a flush POST with remaining samples/events and logs **before** the process disappears. Mesh HTTP still works at `STOP=10`.
6. Pre-update path uses the full flush, not `syslogTailLines(200)`.
7. Hung `logread` still times out; CGI/control socket stays responsive.
8. `api_version` is 20; `schema_version` stays 13; dense sample layout unchanged.
9. Package builds and installs; version is bumped from `0.1.103-r0`.

---

## 12. After this lands

babel-vault will: register `include_logs` + `log_sources`, store api 20 chunks, ACK `ack_log_cursors`, poll `api=logs&since=` only when push is stale, and purge archives by `log_keep_days`. That work is out of scope for this request.
