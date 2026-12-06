# babel-vault ↔ babel-monitor update & multi-vault API

Wire contract: **api_version 16** (babel-monitor package ≥ 0.1.95).

Cleartext HTTP only (`http://…`). Same Bearer token as push ingest.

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
  "babel_monitor_update": {
    "version": "0.1.95-r0",
    "download_path": "/api/packages/babel-monitor/0.1.95-r0.apk",
    "sha256": "<64-hex>",
    "size": 123456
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
| `babel_monitor_update` | optional | Offer an APK the vault can serve (see below) |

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
    "vaults": [ { "vault_id": "...", "armed": true, "active": true, "update_offer": null, "...": "..." } ],
    "active_count": 1,
    "update": { "available": false, "auto_update": false, "...": "..." }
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

Vaults may advertise a babel-monitor APK the node can download.

### Where to send it

1. **`push-register`** body (field `babel_monitor_update`)
2. **Ingest ACK** JSON response to node push POSTs — same object shape

```json
{
  "ok": true,
  "ack_sample_seq": 120,
  "ack_event_seq": 40,
  "babel_monitor_update": {
    "version": "0.1.95-r0",
    "download_path": "/api/packages/babel-monitor/0.1.95-r0.apk",
    "sha256": "abc…",
    "size": 123456
  }
}
```

| Field | Required | Notes |
|-------|----------|--------|
| `version` | yes | `X.Y.Z-rN` (e.g. `0.1.95-r0`) |
| `download_path` | yes | Path relative to `callback_base`, or absolute `http://…` URL |
| `sha256` | yes | Lower/upper hex; node verifies before install |
| `size` | optional | If set, node also checks Content length / file size |

### Highest version wins

If several vaults offer different versions, the monitor keeps only the **highest** (`X.Y.Z` then `-rN` numeric compare) that is **newer** than the installed `package_version`. Download/install uses the vault that offered that winning version.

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
  "current_version": "0.1.94-r0",
  "available_version": "0.1.95-r0",
  "available": true,
  "source_vault": "site-vault-a",
  "sha256": "…",
  "status": "idle",
  "attempts": 0,
  "last_error": ""
}
```

`status`: `idle` | `pending` | `downloading` | `installing` | `failed` | `done`.

### Auto-update (UCI `auto_update`, default **off**)

When on and a newer offer exists, the daemon:

1. Logs the start (`logger -t babel-monitord`)
2. Forces one push to the source vault **with a recent syslog tail** in `logs` (even if that vault’s normal `include_logs` is off)
3. Downloads the APK (up to **5** attempts, with backoff)
4. Verifies **sha256** (and optional size)
5. Runs `apk add --allow-untrusted` detached
6. After 5 failures for that version, stops until a **newer** offer appears (or an admin triggers manual install)

### Manual install (auto-update off)

Status page shows a banner with the available version and an **Install update** link.  
Requires AREDN admin `authV1` cookie (same as Setup / ring resize).

```
GET /cgi-bin/babel-monitor?api=update-install   # admin only → 401 otherwise
GET /cgi-bin/babel-monitor?api=update-status
```

Manual install uses the same push-logs → download ≤5 → checksum → apk path.

### Setup

```
GET  /cgi-bin/babel-monitor?api=setup
GET  /cgi-bin/babel-monitor?api=setup&auto_update=on|off   # admin only
```

CLI: `babel-monitor -auto-update on|off`

## Push batch notes (api_version 16)

Node → vault ingest POST may include:

- `vault_id` / `vault_name`
- `logs`: `null` or string array (syslog lines) when `include_logs` or a forced pre-update push

## Compatibility

Older single-session UCI (`push_enabled` / `push_callback_base` / …) is migrated once into a `config vault` section on load. New saves use `config vault` list sections only plus `option auto_update` on `main`.
