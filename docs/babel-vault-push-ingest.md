# babel-monitor → babel-vault ingest (api_version 18)

Package ≥ **0.1.98-r0**. Cleartext HTTP only.

The node POSTs batches to `{callback_base}{ingest_path}` with:

```
Authorization: Bearer <token>
Content-Type: application/json
Content-Encoding: gzip   # optional — present when body was gzip-compressed
```

Vaults **must** inflate the body when `Content-Encoding: gzip` is set (zlib/gzip wrapper). Uncompressed posts omit that header.

Compression uses gzip level 1 when UCI `compress` is on and JSON size ≥ `compress_min_bytes` (default 1024).

## JSON envelope

```json
{
  "api_version": 18,
  "schema_version": 12,
  "package_version": "0.1.98-r0",
  "sample_encoding": "dense",
  "sample_width": 125,
  "mac": "…",
  "node_id": "10.x.x.x",
  "hostname": "…",
  "boot_id": "…",
  "token": "…",
  "vault_id": "…",
  "vault_name": "…",
  "labels": ["Neighbor-A", "wlan0", "DtD"],
  "samples": [
    [ /* SAMPLE_WIDTH ints — see layout */ ]
  ],
  "events": [
    { "t": 1796548675, "seq": 12, "type": "neighbor_churn", "detail": "…" }
  ],
  "logs": null,
  "meta": {
    "ring_size": "24h",
    "retention_s": 86400,
    "sample_interval": 10,
    "sample_encoding": "dense",
    "sample_width": 125,
    "truncated": false,
    "gap_before": null,
    "oldest_seq": 1,
    "newest_seq": 100
  }
}
```

| Field | Notes |
|-------|--------|
| `sample_encoding` | Always `"dense"` on push as of api 18 (named object samples are **not** used on push) |
| `sample_width` | Must equal `SAMPLE_WIDTH` for `schema_version` (125 for schema 12) |
| `labels` | Shared string dictionary; RF/link/cost **label_idx** fields index into this array (`-1` / invalid → unused) |
| `samples` | Array of int rows, each length `sample_width`, chronological |
| `events` | Unchanged named objects (optional; empty if none) |
| `logs` | `null` or string[] (syslog lines) when vault registered `include_logs` or pre-update flush |

Ack response unchanged: `ok`, `ack_sample_seq`, `ack_event_seq`, optional `babel_monitor_update`, etc.

## Dense sample layout (schema 12)

Fixed-width int vector (same as the node’s in-RAM ring). Offsets:

| Index | Field |
|------:|-------|
| 0 | `t` (unix seconds) |
| 1 | `seq` |
| 2 | `neighbor_count` |
| 3 | `routable_count` |
| 4–6 | `route_count_20`, `route_count_21`, `route_count_22` |
| 7–8 | `mean_lq`, `min_lq` |
| 9–10 | `mean_cost`, `bad_cost_count` |
| 11–12 | `neighbor_add`, `neighbor_remove` |
| 13–15 | `tx_packets_delta`, `tx_retries_delta`, `tx_fail_delta` |
| 16–17 | `mean_snr`, `mean_tx_bitrate` |
| 18–19 | `host_count`, `host_change_delta` |
| 20–22 | `dns_reload_delta`, `babel_hard_delta`, `babel_soft_delta` |
| 23–24 | `uptime_s`, `reboot_delta` |
| 25–26 | `mem_used_pct`, `mem_available_kb` |
| 27–28 | `cpu_pct`, `cpu_peak_pct` |
| 29–30 | `lqm_ok`, `babel_ok` |
| 31–32 | `rx_packets_delta`, `daemon_rss_kb` |
| 33 | `rf_count` (0–12) |
| 34 | `link_count` (0–12) |
| 35 | `stuck_neighbor_count` |
| 36 | `cost_count` (0–12) |
| 37 | `uhttpd_conn` |
| 38 | `mem_free_kb` |
| 39–40 | `net_tx_bps`, `net_rx_bps` |

Then:

- **12 RF pairs** at index `41 + i*2`: `(label_idx, snr)` for `i < rf_count`
- **12 link triples** at `41 + 24 + i*3`: `(label_idx, tx_delta, rx_delta)` for `i < link_count`
- **12 cost pairs** at `41 + 24 + 36 + i*2`: `(label_idx, cost)` for `i < cost_count`

`SAMPLE_HDR = 41`, `SAMPLE_WIDTH = 41 + 24 + 36 + 24 = 125`.

Unused RF/link/cost slots may be zero; only the first `*_count` entries are valid.

### Expanding on the vault

```text
name = (label_idx >= 0 && label_idx < labels.length) ? labels[label_idx] : null
```

Map RF → `{ [name]: snr }`, links → `{ [name]: [tx, rx] }`, costs → `{ [name]: cost }` as needed for storage/UI. Scalars map 1:1 from the table above.

## Why dense + gzip

- Dense rows drop repeated JSON key names (~0.8–1.5 KB named → ~few hundred bytes of digits per sample before gzip).
- Gzip on the whole envelope helps catch-up batches and log pushes further.
- Pull API (`?api=sync` / `series`) is unchanged and still returns **named** sample objects.

## Compatibility

- api_version **18** push: vaults must accept `sample_encoding: "dense"` and optional gzip.
- Older monitors sent named `samples: [{…}]` without `sample_encoding`; vaults may keep a dual decoder during rollout.
