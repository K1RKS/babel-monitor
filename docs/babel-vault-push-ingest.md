# babel-monitor → babel-vault ingest (api_version 20)

Package ≥ **0.1.104-r0** (schema 13). api 18 / schema 12 (0.1.98) rows are 125 wide and lack the RF detail block. api 19 packages sent a repeating last-200 syslog `string[]` when `include_logs` was set. Cleartext HTTP only.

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
  "api_version": 20,
  "schema_version": 13,
  "package_version": "0.1.104-r0",
  "sample_encoding": "dense",
  "sample_width": 257,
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
    "sample_width": 257,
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
| `sample_width` | Must equal `SAMPLE_WIDTH` for `schema_version` (257 for schema 13, 125 for schema 12) |
| `labels` | Shared string dictionary; RF/link/cost **label_idx** fields index into this array (`-1` / invalid → unused) |
| `samples` | Array of int rows, each length `sample_width`, chronological |
| `events` | Unchanged named objects (optional; empty if none) |
| `logs` | `null`, or api 20 chunk objects (below) when the vault registered `include_logs` and there are new `syslog`/`dmesg` lines. Pre-stop / pre-update flush may also send remaining lines plus `lqm` / `dumps` snapshots even if `include_logs` is false |

### Log chunks (api_version 20)

Interval POSTs send **deltas only** (lines after the last acked cursor for this `boot_id`). Caps: 200 lines and ~32 KiB uncompressed text per interval; leftover lines wait for the next POST.

```json
"logs": [
  {
    "source": "syslog",
    "boot_id": "…",
    "cursor_before": "<opaque or empty>",
    "cursor_after": "<opaque>",
    "gap": false,
    "lines": ["Sat Dec 26 14:53:15 2026 kern.warn kernel: …"]
  }
]
```

- Omit a source when it has no new lines. Rely on outer `Content-Encoding: gzip`; do not nest gzip-base64 in continuous chunks.
- Cursor is the last full line text (opaque to the vault). `gap: true` when that line is no longer in the node ring.
- Continuous sources: `syslog`, `dmesg` (`log_sources` on register; default `["syslog"]`). `lqm` / `dumps` appear on flush snapshots only.

Ack: `ok`, `ack_sample_seq`, `ack_event_seq`, optional `logs_ok: false`, optional `ack_log_cursors` `{ "syslog": "…", "dmesg": "…" }`, optional `babel_monitor_update`. If the vault omits `ack_log_cursors`, the node advances log cursors on HTTP 200 + `ok` so this package can ship before vault ACK support. If `logs_ok` is false, log cursors stay put.

Vault catch-up when push is down: `GET /cgi-bin/babel-monitor?api=logs&source=syslog&since=<cursor>&limit=1000` (also `dmesg`). Response adds `since`, `cursor`, `gap`.

## Dense sample layout (schema 13)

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
- **12 RF detail records** (schema 13) at `125 + i*11`, record `i` belongs to RF pair `i` (same neighbor), valid for `i < rf_count`:

| Offset | Field | Unit |
|------:|-------|------|
| 0 | `rev_snr` | dB (neighbor's SNR of us) |
| 1 | `signal` | dBm |
| 2 | `noise` | dBm (radio noise floor) |
| 3 | `tx_mbps` ×10 | Mb/s |
| 4 | `rx_mbps` ×10 | Mb/s |
| 5 | `tx_mcs` | |
| 6 | `rx_mcs` | |
| 7 | `lq` | % (RX success) |
| 8 | `rev_lq` | % (TX success, neighbor's LQ) |
| 9 | `ping_ms` ×10 | ms |
| 10 | `ping_q` | % (ping success) |

`-32768` marks an unknown value. Signal, bitrates, LQ and ping come from LQM (`/tmp/lqm.info`); noise floor and MCS come from the newest line of AREDN's `/tmp/snrlog/<mac>` (updated once a minute).

`SAMPLE_HDR = 41`, `RF_DETAIL_BASE = 41 + 24 + 36 + 24 = 125`, `SAMPLE_WIDTH = 125 + 12*11 = 257`.

Unused RF/link/cost slots may be zero; only the first `*_count` entries are valid.

### Expanding on the vault

```text
name = (label_idx >= 0 && label_idx < labels.length) ? labels[label_idx] : null
```

Map RF → `{ [name]: snr }`, RF detail → `rfx: { [name]: { rev_snr, signal, … } }` (×10 fields divided by 10, unknowns omitted), links → `{ [name]: [tx, rx] }`, costs → `{ [name]: cost }` as needed for storage/UI. Scalars map 1:1 from the table above.

## Why dense + gzip

- Dense rows drop repeated JSON key names (~0.8–1.5 KB named → ~few hundred bytes of digits per sample before gzip).
- Gzip on the whole envelope helps catch-up batches and log pushes further.
- Pull API (`?api=sync` / `series`) is unchanged and still returns **named** sample objects.

## Compatibility

- api_version **20** push: `logs` is `null` or chunk objects (`source` + `lines` + cursors), not a repeating syslog `string[]`.
- api_version **19** push: rows grow to 257 ints; vaults should key the RF detail block off `len(row) >= 257` so 125-wide schema 12 rows still decode. `logs` was `string[]` of the last 200 syslog lines.
- api_version **18** push: vaults must accept `sample_encoding: "dense"` and optional gzip.
- Older monitors sent named `samples: [{…}]` without `sample_encoding`; vaults may keep a dual decoder during rollout.
