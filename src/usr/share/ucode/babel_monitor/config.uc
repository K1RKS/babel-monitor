/**
 * UCI config load/save for babel-monitor (flash OK for config only).
 * Main settings + zero-or-more vault push sessions.
 */
import * as fs from "fs";
import * as uci from "uci";
import * as common from "babel_monitor.common";

const UCI_PATH = "/etc/config/babel-monitor";

function uciEsc(s)
{
    /* Single-quoted UCI values: escape embedded single quotes. */
    return replace(`${s || ""}`, /'/g, "'\"'\"'");
}

/** Stable vault_id from vault_name or callback_base. */
export function makeVaultId(vault_name, callback_base)
{
    let name = trim(vault_name || "");
    if (length(name)) {
        name = replace(lc(name), /[^a-z0-9._-]+/g, "-");
        name = replace(name, /^-+|-+$/g, "");
        if (length(name)) {
            return substr(name, 0, 64);
        }
    }
    const base = trim(callback_base || "");
    let h = 5381;
    for (let i = 0; i < length(base); i++) {
        h = ((h * 33) + ord(substr(base, i, 1))) & 0x7fffffff;
    }
    return sprintf("vault-%x", h);
};

export function defaults()
{
    return {
        enabled: true,
        sample_interval: 10,
        compress: true,
        sync_limit: 500,
        compress_min_bytes: 1024,
        ring_size: "4h",
        auto_update: false,
        update_track: "stable",
        vaults: []
    };
};

const LOG_SOURCE_OK = { syslog: true, dmesg: true, lqm: true, dumps: true };

/**
 * Normalize log_sources from a JSON array, comma list, or space-separated UCI
 * value. Unknown names are dropped. Empty / omitted → ["syslog"].
 */
export function normalizeLogSources(raw)
{
    const out = [];
    const seen = {};
    let parts = [];
    if (raw == null || raw === "") {
        return [ "syslog" ];
    }
    if (type(raw) === "array") {
        parts = raw;
    }
    else {
        const s = replace(`${raw}`, /,/g, " ");
        parts = split(s, " ");
    }
    for (let i = 0; i < length(parts); i++) {
        const n = lc(trim(`${parts[i]}`));
        if (!n || !LOG_SOURCE_OK[n] || seen[n]) {
            continue;
        }
        seen[n] = true;
        push(out, n);
    }
    if (!length(out)) {
        return [ "syslog" ];
    }
    return out;
};

export function logSourcesUci(sources)
{
    return join(" ", normalizeLogSources(sources));
};

function emptyVault()
{
    return {
        vault_id: "",
        vault_name: "",
        callback_base: "",
        ingest_path: "/api/ingest/v1",
        token: "",
        interval_s: 10,
        include_events: true,
        include_logs: false,
        log_sources: [ "syslog" ]
    };
};

function readLegacyVault(c)
{
    const pe = c.get("babel-monitor", "main", "push_enabled");
    const pcb = c.get("babel-monitor", "main", "push_callback_base");
    const pt = c.get("babel-monitor", "main", "push_token");
    if (!common.parseBool(pe, false) && (pcb == null || pcb === "") && (pt == null || pt === "")) {
        return null;
    }
    if (pcb == null || pcb === "" || pt == null || pt === "") {
        return null;
    }
    const v = emptyVault();
    const pip = c.get("babel-monitor", "main", "push_ingest_path");
    const pi = c.get("babel-monitor", "main", "push_interval_s");
    const pie = c.get("babel-monitor", "main", "push_include_events");
    const pil = c.get("babel-monitor", "main", "push_include_logs");
    const pvn = c.get("babel-monitor", "main", "push_vault_name");
    v.callback_base = `${pcb}`;
    v.token = `${pt}`;
    if (pip != null && pip !== "") {
        v.ingest_path = `${pip}`;
    }
    if (pi != null) {
        v.interval_s = common.clampInt(pi, 5, 300, 10);
    }
    if (pie != null) {
        v.include_events = common.parseBool(pie, true);
    }
    if (pil != null) {
        v.include_logs = common.parseBool(pil, false);
    }
    if (pvn != null) {
        v.vault_name = `${pvn}`;
    }
    v.vault_id = makeVaultId(v.vault_name, v.callback_base);
    if (!common.parseBool(pe, false)) {
        /* Legacy disarmed session — still migrate so clear history is preserved */
        return null;
    }
    return v;
};

export function loadConfig()
{
    const cfg = defaults();
    try {
        const c = uci.cursor();
        const e = c.get("babel-monitor", "main", "enabled");
        const si = c.get("babel-monitor", "main", "sample_interval");
        const co = c.get("babel-monitor", "main", "compress");
        const sl = c.get("babel-monitor", "main", "sync_limit");
        const cm = c.get("babel-monitor", "main", "compress_min_bytes");
        const rs = c.get("babel-monitor", "main", "ring_size");
        const au = c.get("babel-monitor", "main", "auto_update");
        const ut = c.get("babel-monitor", "main", "update_track");
        if (e !== null) {
            cfg.enabled = common.parseBool(e, cfg.enabled);
        }
        if (si !== null) {
            cfg.sample_interval = common.clampInt(si, 5, 300, cfg.sample_interval);
        }
        if (co !== null) {
            cfg.compress = common.parseBool(co, cfg.compress);
        }
        if (sl !== null) {
            cfg.sync_limit = common.clampInt(sl, 50, 2000, cfg.sync_limit);
        }
        if (cm !== null) {
            cfg.compress_min_bytes = common.clampInt(cm, 0, 1048576, cfg.compress_min_bytes);
        }
        if (rs !== null && rs !== "") {
            cfg.ring_size = common.normalizeRingSize(rs);
        }
        if (au !== null) {
            cfg.auto_update = common.parseBool(au, false);
        }
        if (ut !== null && ut !== "") {
            cfg.update_track = common.normalizeUpdateTrack(ut);
        }

        const vaults = [];
        c.foreach("babel-monitor", "vault", function (s) {
            const v = emptyVault();
            v.vault_id = trim(s.vault_id || s[".name"] || "");
            v.vault_name = trim(s.vault_name || "");
            v.callback_base = trim(s.callback_base || "");
            v.ingest_path = trim(s.ingest_path || "/api/ingest/v1") || "/api/ingest/v1";
            v.token = `${s.token || ""}`;
            v.interval_s = common.clampInt(s.interval_s, 5, 300, cfg.sample_interval);
            v.include_events = common.parseBool(s.include_events, true);
            v.include_logs = common.parseBool(s.include_logs, false);
            v.log_sources = normalizeLogSources(s.log_sources);
            if (!length(v.vault_id)) {
                v.vault_id = makeVaultId(v.vault_name, v.callback_base);
            }
            if (length(v.callback_base) && length(v.token)) {
                push(vaults, v);
            }
        });

        if (!length(vaults)) {
            const legacy = readLegacyVault(c);
            if (legacy) {
                push(vaults, legacy);
            }
        }
        cfg.vaults = vaults;
    }
    catch (err) {
        /* keep defaults */
    }
    return cfg;
};

export function saveConfig(cfg)
{
    let body =
        "config babel-monitor 'main'\n" +
        `\toption enabled '${cfg.enabled ? "on" : "off"}'\n` +
        `\toption sample_interval '${cfg.sample_interval}'\n` +
        `\toption compress '${cfg.compress ? "on" : "off"}'\n` +
        `\toption sync_limit '${cfg.sync_limit}'\n` +
        `\toption compress_min_bytes '${cfg.compress_min_bytes}'\n` +
        `\toption ring_size '${common.normalizeRingSize(cfg.ring_size)}'\n` +
        `\toption auto_update '${cfg.auto_update ? "on" : "off"}'\n` +
        `\toption update_track '${common.normalizeUpdateTrack(cfg.update_track)}'\n`;

    const vaults = cfg.vaults || [];
    for (let i = 0; i < length(vaults); i++) {
        const v = vaults[i];
        if (!v || !length(v.callback_base || "") || !length(v.token || "")) {
            continue;
        }
        const vid = v.vault_id || makeVaultId(v.vault_name, v.callback_base);
        body +=
            "\nconfig vault\n" +
            `\toption vault_id '${uciEsc(vid)}'\n` +
            `\toption vault_name '${uciEsc(v.vault_name || "")}'\n` +
            `\toption callback_base '${uciEsc(v.callback_base)}'\n` +
            `\toption ingest_path '${uciEsc(v.ingest_path || "/api/ingest/v1")}'\n` +
            `\toption token '${uciEsc(v.token)}'\n` +
            `\toption interval_s '${v.interval_s || cfg.sample_interval}'\n` +
            `\toption include_events '${v.include_events ? "on" : "off"}'\n` +
            `\toption include_logs '${v.include_logs ? "on" : "off"}'\n` +
            `\toption log_sources '${uciEsc(logSourcesUci(v.log_sources))}'\n`;
    }

    fs.writefile(UCI_PATH, body);
    try {
        fs.chmod(UCI_PATH, 0600);
    }
    catch (e) {
    }
    try {
        uci.cursor().load("babel-monitor");
    }
    catch (e) {
    }
    return true;
};

export function findVault(cfg, vault_id)
{
    const id = trim(vault_id || "");
    if (!length(id)) {
        return null;
    }
    const vaults = cfg.vaults || [];
    for (let i = 0; i < length(vaults); i++) {
        if (vaults[i].vault_id === id) {
            return vaults[i];
        }
    }
    return null;
};

export function upsertVault(cfg, vault)
{
    const v = emptyVault();
    v.callback_base = trim(vault.callback_base || "");
    v.ingest_path = trim(vault.ingest_path || "/api/ingest/v1") || "/api/ingest/v1";
    v.token = `${vault.token || ""}`;
    v.interval_s = common.clampInt(vault.interval_s, 5, 300, cfg.sample_interval);
    v.include_events = vault.include_events == null ? true : !!vault.include_events;
    v.include_logs = vault.include_logs == null ? false : !!vault.include_logs;
    v.log_sources = normalizeLogSources(vault.log_sources);
    v.vault_name = trim(vault.vault_name || "");
    v.vault_id = trim(vault.vault_id || "") || makeVaultId(v.vault_name, v.callback_base);

    if (!cfg.vaults) {
        cfg.vaults = [];
    }
    for (let i = 0; i < length(cfg.vaults); i++) {
        if (cfg.vaults[i].vault_id === v.vault_id) {
            cfg.vaults[i] = v;
            return v;
        }
    }
    push(cfg.vaults, v);
    return v;
};

export function removeVault(cfg, vault_id)
{
    const id = trim(vault_id || "");
    if (!length(id) || !cfg.vaults) {
        return false;
    }
    const next = [];
    let removed = false;
    for (let i = 0; i < length(cfg.vaults); i++) {
        if (cfg.vaults[i].vault_id === id) {
            removed = true;
        }
        else {
            push(next, cfg.vaults[i]);
        }
    }
    cfg.vaults = next;
    return removed;
};

export function applySetting(cfg, key, val)
{
    switch (key) {
    case "sample_interval":
    case "interval":
        cfg.sample_interval = common.clampInt(val, 5, 300, cfg.sample_interval);
        return true;
    case "compress":
        cfg.compress = common.parseBool(val, cfg.compress);
        return true;
    case "enabled":
        cfg.enabled = common.parseBool(val, cfg.enabled);
        return true;
    case "sync_limit":
        cfg.sync_limit = common.clampInt(val, 50, 2000, cfg.sync_limit);
        return true;
    case "compress_min_bytes":
    case "compress_min":
        cfg.compress_min_bytes = common.clampInt(val, 0, 1048576, cfg.compress_min_bytes);
        return true;
    case "ring_size":
    case "ring":
        cfg.ring_size = common.normalizeRingSize(val);
        return true;
    case "auto_update":
        cfg.auto_update = common.parseBool(val, cfg.auto_update);
        return true;
    case "update_track":
    case "track":
        cfg.update_track = common.normalizeUpdateTrack(val);
        return true;
    default:
        return false;
    }
};
