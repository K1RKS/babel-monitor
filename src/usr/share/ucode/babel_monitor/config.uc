/**
 * UCI config load/save for babel-monitor (flash OK for config only).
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

export function defaults()
{
    return {
        enabled: true,
        sample_interval: 10,
        compress: true,
        sync_limit: 500,
        compress_min_bytes: 1024,
        ring_size: "4h",
        push_enabled: false,
        push_callback_base: "",
        push_ingest_path: "/api/ingest/v1",
        push_token: "",
        push_interval_s: 10,
        push_include_events: true,
        push_include_logs: false,
        push_vault_name: ""
    };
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
        const pe = c.get("babel-monitor", "main", "push_enabled");
        const pcb = c.get("babel-monitor", "main", "push_callback_base");
        const pip = c.get("babel-monitor", "main", "push_ingest_path");
        const pt = c.get("babel-monitor", "main", "push_token");
        const pi = c.get("babel-monitor", "main", "push_interval_s");
        const pie = c.get("babel-monitor", "main", "push_include_events");
        const pil = c.get("babel-monitor", "main", "push_include_logs");
        const pvn = c.get("babel-monitor", "main", "push_vault_name");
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
        if (pe !== null) {
            cfg.push_enabled = common.parseBool(pe, false);
        }
        if (pcb !== null) {
            cfg.push_callback_base = `${pcb}`;
        }
        if (pip !== null && pip !== "") {
            cfg.push_ingest_path = `${pip}`;
        }
        if (pt !== null) {
            cfg.push_token = `${pt}`;
        }
        if (pi !== null) {
            cfg.push_interval_s = common.clampInt(pi, 5, 300, cfg.sample_interval);
        }
        if (pie !== null) {
            cfg.push_include_events = common.parseBool(pie, true);
        }
        if (pil !== null) {
            cfg.push_include_logs = common.parseBool(pil, false);
        }
        if (pvn !== null) {
            cfg.push_vault_name = `${pvn}`;
        }
    }
    catch (err) {
        /* keep defaults */
    }
    return cfg;
};

export function saveConfig(cfg)
{
    const body =
        "config babel-monitor 'main'\n" +
        `\toption enabled '${cfg.enabled ? "on" : "off"}'\n` +
        `\toption sample_interval '${cfg.sample_interval}'\n` +
        `\toption compress '${cfg.compress ? "on" : "off"}'\n` +
        `\toption sync_limit '${cfg.sync_limit}'\n` +
        `\toption compress_min_bytes '${cfg.compress_min_bytes}'\n` +
        `\toption ring_size '${common.normalizeRingSize(cfg.ring_size)}'\n` +
        `\toption push_enabled '${cfg.push_enabled ? "on" : "off"}'\n` +
        `\toption push_callback_base '${uciEsc(cfg.push_callback_base)}'\n` +
        `\toption push_ingest_path '${uciEsc(cfg.push_ingest_path || "/api/ingest/v1")}'\n` +
        `\toption push_token '${uciEsc(cfg.push_token)}'\n` +
        `\toption push_interval_s '${cfg.push_interval_s || cfg.sample_interval}'\n` +
        `\toption push_include_events '${cfg.push_include_events ? "on" : "off"}'\n` +
        `\toption push_include_logs '${cfg.push_include_logs ? "on" : "off"}'\n` +
        `\toption push_vault_name '${uciEsc(cfg.push_vault_name)}'\n`;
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
    default:
        return false;
    }
};
