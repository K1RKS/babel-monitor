/**
 * babel-monitor common helpers
 */
import * as fs from "fs";
import * as math from "math";

export function packageVersion()
{
    return "0.1.104-r0";
};

/** Hard-timeout wrapper path (closes inherited fds, kills hung children). */
export const RUN_TIMEOUT_SH = "/usr/share/babel_monitor/run-timeout.sh";
/** Default popen watchdog (seconds). */
export const POPEN_TIMEOUT_DEFAULT_S = 8;
/** logread / dmesg / top / wg / ip — keep short so the control socket stays live. */
export const POPEN_TIMEOUT_LOG_S = 5;
/** push-post.sh (uclient-fetch -T 8) with slack. */
export const POPEN_TIMEOUT_PUSH_S = 20;
/** Flush POST during stop/pre-update: shorter than the interval push timeout. */
export const POPEN_TIMEOUT_FLUSH_S = 7;
/** uclient-fetch -T for flush POSTs. */
export const FETCH_TIMEOUT_FLUSH_S = 4;
/** Wall-clock budget for flush-vaults (stop_service / pre-update). */
export const FLUSH_TOTAL_S = 8;
/** Continuous log push caps (interval path). */
export const LOG_PUSH_MAX_LINES = 200;
export const LOG_PUSH_MAX_BYTES = 32768;
/** Flush log caps (syslog+dmesg combined, then snapshots). */
export const LOG_FLUSH_MAX_LINES = 1000;
export const LOG_FLUSH_MAX_BYTES = 98304;
export const LOG_DUMPS_FLUSH_MAX_BYTES = 81920;
/** fetch-apk.sh (uclient-fetch -T 60) with slack. */
export const POPEN_TIMEOUT_FETCH_S = 75;

/**
 * Public CGI/JSON wire contract for central pollers.
 * Bump when endpoints, query params, or response fields change in a way
 * that clients must adapt (independent of SCHEMA_VERSION / packageVersion).
 */
export const API_VERSION = 20;
/** Update channel: stable (default) or nightly. */
export const UPDATE_TRACK_IDS = [ "stable", "nightly" ];
/** Node push: continuous failure window before disarm (seconds). */
export const PUSH_RETRY_MAX_S = 1800;
/** Max download/install attempts per offered APK version. */
export const UPDATE_MAX_ATTEMPTS = 5;
/** Active vault window floor (seconds). */
export const VAULT_ACTIVE_MIN_S = 60;
/** Cap live WG detail rows per table (RAM bound; not in sample ring). */
export const WG_PEER_CAP = 64;
export const SCHEMA_VERSION = 13;
export const SOCK_PATH = "/var/run/babel-monitor.sock";
export const RUN_DIR = "/var/run/babel-monitor";
/** Max sample slots (24h @ 10s). Actual capacity comes from UCI ring_size. */
export const SAMPLE_CAP_MAX = 8640;
/** Legacy alias: 4h @ 10s (default preset). */
export const SAMPLE_CAP = 1440;
export const EVENT_CAP = 512;
export const RF_NEIGHBOR_CAP = 12; /* per-sample RF pairs (RAM bound) */
export const LINK_IO_CAP = 12; /* per-sample link triples (RAM bound) */
export const COST_NEIGHBOR_CAP = 12; /* per-sample neighbor cost pairs (RAM bound) */
export const LABEL_CAP = 64; /* shared name dictionary for rf/links/costs */
export const SERIES_SLICE_S = 300; /* max expand window per series request (5m) */
export const SERIES_END_AGE_MAX = 86400; /* allow series end_age through 24h ring */
export const RETENTION_S_AT_DEFAULT = SAMPLE_CAP * 10;
/** Estimate: ucode boxed int ≈ 12 bytes (matches store.estimateBytes). */
export const INT_ESTIMATE_BYTES = 12;
/** Canonical ring presets (slot counts assume default 10s sample interval). */
export const RING_SIZE_IDS = [ "none", "5m", "30m", "1h", "4h", "24h" ];

/** Match firmware mgr/babel_monitor.uc hard-reset candidate thresholds (observe only). */
export const STUCK_COST = 65535;
export const STUCK_MIN_LQ = 50;

/**
 * Per-RF-neighbor detail record (schema 13), aligned with RF pair i:
 *  0 rev_snr (dB), 1 signal (dBm), 2 noise (dBm),
 *  3 tx_mbps x10, 4 rx_mbps x10, 5 tx_mcs, 6 rx_mcs,
 *  7 lq (%), 8 rev_lq (%), 9 ping_ms x10, 10 ping_q (%).
 * RF_NA marks an unknown value.
 */
export const RF_DETAIL_FIELDS = [
    "rev_snr", "signal", "noise", "tx_mbps", "rx_mbps",
    "tx_mcs", "rx_mcs", "lq", "rev_lq", "ping_ms", "ping_q"
];
export const RF_DETAIL_W = 11;
/** Fields stored x10 in the dense row (decimal Mb/s / ms on the wire). */
export const RF_DETAIL_X10 = { tx_mbps: true, rx_mbps: true, ping_ms: true };
export const RF_NA = -32768;

/**
 * Dense sample vector layout (schema 13) — fixed width, mutated in place:
 *  0 t, 1 seq,
 *  2 neighbor_count, 3 routable_count,
 *  4 route_count_20, 5 route_count_21, 6 route_count_22,
 *  7 mean_lq, 8 min_lq, 9 mean_cost, 10 bad_cost_count,
 *  11 neighbor_add, 12 neighbor_remove,
 *  13 tx_packets_delta, 14 tx_retries_delta, 15 tx_fail_delta,
 *  16 mean_snr, 17 mean_tx_bitrate,
 *  18 host_count, 19 host_change_delta,
 *  20 dns_reload_delta, 21 babel_hard_delta, 22 babel_soft_delta,
 *  23 uptime_s, 24 reboot_delta,
 *  25 mem_used_pct, 26 mem_available_kb,
 *  27 cpu_pct, 28 cpu_peak_pct,
 *  29 lqm_ok, 30 babel_ok,
 *  31 rx_packets_delta, 32 daemon_rss_kb,
 *  33 rf_count, 34 link_count, 35 stuck_neighbor_count, 36 cost_count,
 *  37 uhttpd_conn (ESTABLISHED on uhttpd listen ports),
 *  38 mem_free_kb (raw MemFree; 26 is MemAvailable),
 *  39 net_tx_bps, 40 net_rx_bps (bits/s over the same mesh devs as 13/31),
 *  then RF_NEIGHBOR_CAP pairs (label_idx, snr),
 *  then LINK_IO_CAP triples (label_idx, tx, rx),
 *  then COST_NEIGHBOR_CAP pairs (label_idx, cost),
 *  then RF_NEIGHBOR_CAP detail records (RF_DETAIL_W each; record i ↔ RF pair i).
 */
export const SAMPLE_HDR = 41;
export const RF_DETAIL_BASE = SAMPLE_HDR
    + RF_NEIGHBOR_CAP * 2
    + LINK_IO_CAP * 3
    + COST_NEIGHBOR_CAP * 2;
export const SAMPLE_WIDTH = RF_DETAIL_BASE + RF_NEIGHBOR_CAP * RF_DETAIL_W;

export function normalizeRingSize(v)
{
    const s = lc(trim(`${v || ""}`));
    if (s === "none" || s === "0" || s === "off") {
        return "none";
    }
    if (s === "5m" || s === "5min" || s === "300") {
        return "5m";
    }
    if (s === "30m" || s === "30min" || s === "1800") {
        return "30m";
    }
    if (s === "1h" || s === "60m" || s === "3600") {
        return "1h";
    }
    if (s === "4h" || s === "240m" || s === "14400") {
        return "4h";
    }
    if (s === "24h" || s === "1d" || s === "86400") {
        return "24h";
    }
    return "4h";
};

/** Slots for a ring_size id (0 = no history buffer). */
export function ringSlots(id)
{
    const s = normalizeRingSize(id);
    if (s === "none") {
        return 0;
    }
    if (s === "5m") {
        return 30;
    }
    if (s === "30m") {
        return 180;
    }
    if (s === "1h") {
        return 360;
    }
    if (s === "24h") {
        return 8640;
    }
    return 1440; /* 4h */
};

/** Nominal wall-time depth @ 10s interval. */
export function ringSeconds(id)
{
    return ringSlots(id) * 10;
};

/** Dense sample-buffer bytes only (no event ring / overhead). */
export function ringBufferBytes(id)
{
    return ringSlots(id) * SAMPLE_WIDTH * INT_ESTIMATE_BYTES;
};

/**
 * Pick initial ring_size from MemAvailable (kB) at package install.
 * Thresholds: <2MB none; ≤4MB 5m; ≤6MB 1h; ≤60MB 4h; else 24h.
 * (30m is manual-only — not auto-selected.)
 */
export function pickRingSizeFromFreeKb(avail_kb)
{
    const a = int(avail_kb);
    if (a < 2048) {
        return "none";
    }
    if (a <= 4096) {
        return "5m";
    }
    if (a <= 6144) {
        return "1h";
    }
    if (a <= 61440) {
        return "4h";
    }
    return "24h";
};

/** Display label for babel/LQM ifaces (br0.N → XLink(N)). */
export function formatIfaceLabel(iface)
{
    if (!iface) {
        return "";
    }
    const m = match(`${iface}`, /^br0\.([0-9]+)$/);
    if (m) {
        return sprintf("XLink(%s)", m[1]);
    }
    return `${iface}`;
};

/**
 * Neighbor link type for live UI (not stored in the sample ring).
 * WG: wgc* = server (WG-S), wgs* = client (WG-C).
 */
export function linkTypeLabel(iface)
{
    if (!iface) {
        return "—";
    }
    const d = `${iface}`;
    if (d === "br-dtdlink") {
        return "DtD";
    }
    if (match(d, /^wgc/)) {
        return "WG-S";
    }
    if (match(d, /^wgs/)) {
        return "WG-C";
    }
    if (match(d, /^wg/)) {
        return "WG";
    }
    const xm = match(d, /^br0\.([0-9]+)$/);
    if (xm) {
        return sprintf("XLink(%s)", xm[1]);
    }
    if (match(d, /^wlan/)) {
        return "RF";
    }
    if (d === "br-wifi" || d === "br-fast") {
        return "RRF";
    }
    return d;
};

export function parseBool(v, dflt)
{
    if (v == null || v === "") {
        return dflt;
    }
    const s = lc(`${v}`);
    if (s === "1" || s === "on" || s === "true" || s === "yes") {
        return true;
    }
    if (s === "0" || s === "off" || s === "false" || s === "no") {
        return false;
    }
    return dflt;
};

export function clampInt(v, lo, hi, dflt)
{
    const n = int(v);
    if (n === null || n != n) {
        return dflt;
    }
    if (n < lo) {
        return lo;
    }
    if (n > hi) {
        return hi;
    }
    return n;
};

/** Wall-clock Unix seconds (for sample/event t and series windows). */
export function nowUnix()
{
    return int(clock()[0]);
};

export function bootIdNew()
{
    return sprintf("%d-%d", nowUnix(), math.rand() % 1000000);
};

/**
 * Parse "X.Y.Z-rN" (or "X.Y.Z") into [X,Y,Z,rN] ints for comparison.
 * Returns null if unparsable.
 */
export function parsePackageVersion(v)
{
    const s = trim(`${v || ""}`);
    /* ucode regex has no (?:...) non-capturing groups — use a real capture. */
    const m = match(s, /^([0-9]+)\.([0-9]+)\.([0-9]+)(-r([0-9]+))?$/);
    if (!m) {
        return null;
    }
    return [ int(m[1]), int(m[2]), int(m[3]), int(m[5] != null ? m[5] : 0) ];
};

/** Negative / 0 / positive like strcmp for package versions. */
export function comparePackageVersion(a, b)
{
    const pa = parsePackageVersion(a);
    const pb = parsePackageVersion(b);
    if (!pa && !pb) {
        return 0;
    }
    if (!pa) {
        return -1;
    }
    if (!pb) {
        return 1;
    }
    for (let i = 0; i < 4; i++) {
        if (pa[i] < pb[i]) {
            return -1;
        }
        if (pa[i] > pb[i]) {
            return 1;
        }
    }
    return 0;
};

/** True if candidate is strictly newer than current. */
export function isNewerPackageVersion(candidate, current)
{
    return comparePackageVersion(candidate, current) > 0;
};

/** Normalize update track to stable|nightly (default stable). */
export function normalizeUpdateTrack(v)
{
    const s = lc(trim(`${v || ""}`));
    if (s === "nightly" || s === "night" || s === "dev" || s === "test") {
        return "nightly";
    }
    return "stable";
};

/** Shell-safe single-quoted string (no eval). */
export function shellSingleQuote(s)
{
    return "'" + replace(`${s}`, /'/g, "'\\''") + "'";
};

/**
 * Build: run-timeout.sh SEC arg0 arg1 ...
 * argv must be a non-empty string array (executable first).
 */
export function runTimeoutCmd(timeout_s, argv)
{
    const t = clampInt(timeout_s, 1, 300, POPEN_TIMEOUT_DEFAULT_S);
    if (!argv || !length(argv)) {
        return sprintf("%s %d /bin/false", RUN_TIMEOUT_SH, t);
    }
    let cmd = sprintf("%s %d", RUN_TIMEOUT_SH, t);
    for (let i = 0; i < length(argv); i++) {
        cmd += " " + shellSingleQuote(`${argv[i]}`);
    }
    return cmd;
};

/**
 * Timed popen of argv; returns full stdout string ("" on failure / empty).
 * Use for any external command that could hang and otherwise freeze uloop.
 */
export function popenReadAll(argv, timeout_s)
{
    const p = fs.popen(runTimeoutCmd(timeout_s, argv), "r");
    if (!p) {
        return "";
    }
    const raw = p.read("all");
    p.close();
    if (raw == null || raw === "") {
        return "";
    }
    return `${raw}`;
};

/** Timed popen; returns lines with trailing CR stripped (keeps blanks). */
export function popenReadLines(argv, timeout_s)
{
    const raw = popenReadAll(argv, timeout_s);
    if (raw === "") {
        return [];
    }
    const parts = split(replace(raw, /\r/g, ""), "\n");
    /* Drop the empty slot from a trailing newline only. */
    if (length(parts) && parts[length(parts) - 1] === "") {
        const out = [];
        for (let i = 0; i < length(parts) - 1; i++) {
            push(out, parts[i]);
        }
        return out;
    }
    return parts;
};
