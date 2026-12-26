# babel-vault ↔ babel-monitor update & multi-vault API

Wire contract: **api_version 20** (babel-monitor package ≥ 0.1.104).

Cleartext HTTP only (`http://…`). Same Bearer token as push ingest.

**Ingest payload (dense samples + optional gzip):** see [`babel-vault-push-ingest.md`](babel-vault-push-ingest.md).

## Multi-vault push sessions

A node may have **multiple** concurrent vault push sessions. Each session is keyed by `vault_id`.

### `POST /cgi-bin/babel-monitor?api=push-register`

Upserts one vault session (does **not** remove others).

```json
{
  "callback_base": "http://vault.example.local.mesh",
  "ingest_path": "/api/ingest/v1",
  "token": "<opaque>",
  "mac": "<node-mac>",
  "vault_name": "site-vault-a",
  "vault_id": "site-vault-a",
  "interval_s": 10,
  "include_events": true,
  "include_logs": false,
  "log_sources": ["syslog"],
  "babel_monitor_update": {
    "stable": {
      "version": "0.1.90-r0",
      "download_path": "/api/packages/babel-monitor/stable/0.1.90-r0.apk",
      "sha256": "<64-hex>",
      "size": 120000
    },
    "nightly": {
      "version": "0.1.97-r0",
      "download_path": "/api/packages/babel-monitor/nightly/0.1.97-r0.apk",
      "sha256": "<64-hex>",
      "size": 123456
    }
  }
}
```

| Field | Required | Notes |
|-------|----------|--------|
| `callback_base` | yes | Must start with `http://` (no HTTPS) |
| `token` | yes | Returned on push POSTs as `Authorization: Bearer` |
| `mac` | yes | Must match the node’s mesh MAC |
| `vault_name` | recommended | Human label; used to derive `vault_id` if omitted |
| `vault_id` | optional | Stable id; default = sanitized `vault_name` or hash of `callback_base` |
| `ingest_path` | optional | Default `/api/ingest/v1` |
| `include_logs` | optional | Default false. When true, interval POSTs include new log lines |
| `log_sources` | optional | JSON array or comma list: `syslog`, `dmesg`, `lqm`, `dumps`. Default `["syslog"]`. Continuous path uses only `syslog`/`dmesg`; `lqm`/`dumps` are flush-only. Persisted as a space-separated UCI list |
| `babel_monitor_update` | optional | Stable and/or nightly APK offers (see below) |

Response includes `vault_id` and `push.vaults[]` / `push.active_count` / `push.update`.

### `?api=push-clear`

- No vault selector → clear **all** sessions.
- `vault_id` or `vault_name` → clear that session only.

### `?api=push-status`

Returns:

```json
{
  "ok": true,
  "push": {
    "vaults": [ { "vault_id": "...", "armed": true, "active": true, "update_offer": { "stable": null, "nightly": null }, "...": "..." } ],
    "active_count": 1,
    "update": { "available": false, "auto_update": false, "update_track": "stable", "...": "..." }
  }
}
```

Tokens are never echoed (`has_token` only).

### Active vault counting

A vault counts as **active** when it had a successful push **or** an identified poll within `max(60, 3 × interval_s)` seconds.

Pollers (hello/meta/sync/live) may identify with:

```
/cgi-bin/babel-monitor?api=hello&vault_name=site-vault-a
```

or `vault_id=…`.

## Update offer (`babel_monitor_update`)

Vaults may advertise babel-monitor APKs on two independent tracks:

| Track | Meaning |
|-------|---------|
| `stable` | Last known-good / release the vault wants nodes on by default |
| `nightly` | Latest test build (may be newer than stable) |

A vault may hold an **older** package as its latest `stable` while also publishing a newer `nightly`. Either channel may be omitted if the vault does not have that APK.

### Where to send it

1. **`push-register`** body (field `babel_monitor_update`)
2. **Ingest ACK** JSON response to node push POSTs — same object shape

```json
{
  "ok": true,
  "ack_sample_seq": 120,
  "ack_event_seq": 40,
  "babel_monitor_update": {
    "stable": {
      "version": "0.1.90-r0",
      "download_path": "/api/packages/babel-monitor/stable/0.1.90-r0.apk",
      "sha256": "abc…",
      "size": 120000
    },
    "nightly": {
      "version": "0.1.97-r0",
      "download_path": "/api/packages/babel-monitor/nightly/0.1.97-r0.apk",
      "sha256": "def…",
      "size": 123456
    }
  }
}
```

Partial updates merge per channel (an ACK that only includes `nightly` keeps the previously stored `stable` for that vault).

| Field (per channel) | Required | Notes |
|---------------------|----------|--------|
| `version` | yes | `X.Y.Z-rN` |
| `download_path` | yes | Path relative to `callback_base`, or absolute `http://…` URL |
| `sha256` | yes | Hex digest; node verifies before install |
| `size` | optional | If set, node also checks file size |

**Legacy:** a flat `{ "version", "download_path", "sha256" }` (no `stable`/`nightly` keys) is accepted and applied to **both** tracks for compatibility with older vaults.

### Tracks and highest version

Each node selects a UCI **`update_track`**: `stable` (default) or `nightly`.

- Auto-update and the status-page banner only consider offers on **that** track.
- A stable-track node **ignores** nightly offers (and vice versa).
- Across vaults, for the selected track, the monitor keeps the **highest** version that is **newer** than the installed `package_version`. Download uses the vault that offered that winning channel.

### Download endpoint (vault implements)

```
GET {callback_base}{download_path}
Authorization: Bearer <push-token>
```

- Response body: raw `.apk` bytes
- Prefer `Content-Type: application/octet-stream`
- Checksum of body **must** match `sha256` in the offer

## Monitor install behavior

Exposed on `?api=meta` / live `meta.update` / `push.update`:

```json
{
  "auto_update": false,
  "update_track": "stable",
  "current_version": "0.1.94-r0",
  "available_version": "0.1.90-r0",
  "available": true,
  "source_vault": "site-vault-a",
  "sha256": "…",
  "stable_version": "0.1.90-r0",
  "nightly_version": "0.1.97-r0",
  "status": "idle",
  "attempts": 0,
  "last_error": ""
}
```

`status`: `idle` | `pending` | `downloading` | `installing` | `failed` | `done`.  
`stable_version` / `nightly_version` are the highest advertised versions across vaults (informational; may be null).

### Auto-update (UCI `auto_update`, default **off**)

When on and the **selected track** has a newer offer:

1. Logs the start (`logger -t babel-monitord`)
2. Flushes remaining samples, events, and logs to armed vaults (same full flush as stop/pre-update)
3. Downloads that track’s APK (up to **5** attempts, with backoff)
4. Verifies **sha256** (and optional size)
5. Runs `apk add --allow-untrusted` detached
6. After 5 failures for that version, stops until a **newer** offer on the same track appears (or an admin triggers manual install)

### Manual install (auto-update off)

Banner appears only when the **selected track** has a newer version:  
“babel-monitor *version* (*track*) is available” + **Install update** (admin `authV1`).

```
GET /cgi-bin/babel-monitor?api=update-install   # admin only → 401 otherwise
GET /cgi-bin/babel-monitor?api=update-status
```

### Setup

```
GET  /cgi-bin/babel-monitor?api=setup
GET  /cgi-bin/babel-monitor?api=setup&auto_update=on|off          # admin only
GET  /cgi-bin/babel-monitor?api=setup&update_track=stable|nightly # admin only
```

CLI:

```
babel-monitor -auto-update on|off
babel-monitor -update-track stable|nightly
```

## Push batch notes (api_version 20)

Node → vault ingest POST uses **dense** sample rows (`sample_encoding: "dense"`) and may set `Content-Encoding: gzip`. Full layout: [`babel-vault-push-ingest.md`](babel-vault-push-ingest.md).

Also may include:

- `vault_id` / `vault_name`
- `logs`: `null` or api 20 chunk objects (`source`, `lines`, cursors) for new `syslog`/`dmesg` lines when `include_logs`; flush may also attach `lqm`/`dumps` snapshots
- Register `log_sources` selects continuous sources (default syslog). Catch-up: `?api=logs&since=`
- Re-register resets that vault’s sample/event seq and in-RAM log cursors

## Compatibility

Older single-session UCI (`push_enabled` / `push_callback_base` / …) is migrated once into a `config vault` section on load. New saves use `config vault` list sections plus `option auto_update` and `option update_track` on `main`.
