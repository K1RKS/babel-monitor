/**
 * Collect one sample from LQM / babel / arednlink (no flash writes).
 */
import * as fs from "fs";
import * as socket from "socket";
import * as uci from "uci";
import * as common from "babel_monitor.common";
import * as storelib from "babel_monitor.store";

const BABEL_SOCK = { path: "/var/run/babel.sock" };

function babelDump(cmd)
{
    const c = socket.connect(BABEL_SOCK);
    if (!c) {
        return null;
    }
    c.send(`${cmd}\nquit\n`);
    let d = "";
    /* Bound reads so a stuck babel.sock cannot grow forever in monitord */
    for (let n = 0; n < 256; n++) {
        const v = c.recv(8192);
        if (!v || v === "") {
            break;
        }
        d += v;
        if (length(d) > 1048576) {
            break;
        }
    }
    c.close();
    return split(d, "\n");
}

function readJsonFile(path)
{
    const raw = fs.readfile(path);
    if (!raw || raw === "") {
        return null;
    }
    try {
        return json(raw);
    }
    catch (e) {
        return null;
    }
}

function countArednlinkHosts()
{
    let n = 0;
    const dir = fs.opendir("/var/run/arednlink/hosts");
    if (!dir) {
        return 0;
    }
    for (;;) {
        const e = dir.read();
        if (!e) {
            break;
        }
        if (e !== "." && e !== "..") {
            n++;
        }
    }
    dir.close();
    return n;
}

/**
 * ESTABLISHED TCP sockets whose local port is a uhttpd listen port.
 * Reads /proc/net/tcp{,6} (no ss/fork). Ports from UCI listen_http/https,
 * with fallbacks 80/443/8080.
 */
function addListenPort(ports, spec)
{
    if (spec == null || spec === "") {
        return;
    }
    if (type(spec) == "array") {
        for (let i = 0; i < length(spec); i++) {
            addListenPort(ports, spec[i]);
        }
        return;
    }
    const s = trim(`${spec}`);
    const m = match(s, /:([0-9]+)$/);
    if (m) {
        const p = int(m[1]);
        if (p > 0 && p <= 65535) {
            ports[p] = true;
        }
        return;
    }
    const p2 = int(s);
    if (p2 > 0 && p2 <= 65535) {
        ports[p2] = true;
    }
}

function uhttpdListenPorts()
{
    const ports = {};
    try {
        const c = uci.cursor();
        addListenPort(ports, c.get("uhttpd", "main", "listen_http"));
        addListenPort(ports, c.get("uhttpd", "main", "listen_https"));
    }
    catch (e) {
        /* ignore */
    }
    let n = 0;
    for (let _p in ports) {
        n++;
        break;
    }
    if (!n) {
        ports[80] = true;
        ports[443] = true;
        ports[8080] = true;
    }
    return ports;
}

function countEstablishedOnPorts(ports, path)
{
    const raw = fs.readfile(path);
    if (!raw || raw === "") {
        return 0;
    }
    let n = 0;
    const lines = split(raw, "\n");
    for (let i = 1; i < length(lines); i++) {
        const line = trim(lines[i]);
        if (line === "") {
            continue;
        }
        /* Collapse runs of spaces so split is stable */
        const parts = split(replace(line, /[ \t]+/g, " "), " ");
        if (length(parts) < 4) {
            continue;
        }
        const la = split(parts[1], ":");
        if (length(la) < 2) {
            continue;
        }
        const port = hex(la[1]);
        if (port == null || !ports[port]) {
            continue;
        }
        /* 01 = ESTABLISHED */
        if (lc(parts[3]) === "01") {
            n++;
        }
    }
    return n;
}

function countUhttpdConn()
{
    const ports = uhttpdListenPorts();
    return countEstablishedOnPorts(ports, "/proc/net/tcp")
        + countEstablishedOnPorts(ports, "/proc/net/tcp6");
}

/**
 * WireGuard live stats (not stored in the sample ring).
 * SC: /etc/config.mesh/wireguard — type "client" = server tunnels (wgc*);
 *     type "server" = client tunnels (wgs*).
 * Mobile: /etc/config/wireguard_mobile type "client" (wgm*).
 * total = config entries; active = enabled; live = handshake within 300s
 *   (WireGuard has no separate “up” flag — only latest-handshake).
 * Rates use store.last.wg_xfer scratch (Δ since previous sample).
 */
function readIfaceMtu(ifn)
{
    if (!ifn || ifn === "") {
        return 0;
    }
    const p = `/sys/class/net/${ifn}/mtu`;
    if (!fs.access(p)) {
        return 0;
    }
    return int(trim(fs.readfile(p) || "0")) || 0;
}

function peerMatch(blob, pubkey)
{
    if (!blob || !pubkey || blob === "" || pubkey === "") {
        return false;
    }
    return index(blob, pubkey) >= 0;
}

function findPeerByKey(peers, keyblob)
{
    if (!keyblob || keyblob === "") {
        return null;
    }
    for (let i = 0; i < length(peers); i++) {
        if (peerMatch(keyblob, peers[i].pubkey)) {
            return peers[i];
        }
    }
    return null;
}

/** Prefer UCI port; else colon-suffix fields; else iface listen_port; else endpoint :port. */
function portFromColonField(v)
{
    if (v == null || `${v}` === "") {
        return "";
    }
    const m = match(`${v}`, /:([0-9]+)$/);
    return m ? m[1] : "";
}

/** WG-M announce metadata: blank / --- → empty (UI shows —). */
function wgmMetaField(v)
{
    const s = trim(`${v || ""}`);
    if (s === "" || s === "---") {
        return "";
    }
    return s;
}

function resolveWgPort(uci_port, peer, iface_ports, extras)
{
    if (uci_port != null && `${uci_port}` !== "") {
        return `${uci_port}`;
    }
    if (extras) {
        for (let i = 0; i < length(extras); i++) {
            const p = portFromColonField(extras[i]);
            if (p !== "") {
                return p;
            }
        }
    }
    if (peer) {
        if (peer.listen_port && `${peer.listen_port}` !== "" && `${peer.listen_port}` !== "0") {
            return `${peer.listen_port}`;
        }
        if (peer.iface && iface_ports && iface_ports[peer.iface]) {
            return `${iface_ports[peer.iface]}`;
        }
        if (peer.endpoint && peer.endpoint !== "") {
            const m = match(peer.endpoint, /:([0-9]+)$/);
            if (m) {
                return m[1];
            }
        }
    }
    return "";
}

/**
 * Display name for mesh wireguard sections.
 * New schema: option name. Legacy client-tunnels: host / node (no name).
 */
function scDisplayName(s)
{
    if (s.name != null && trim(`${s.name}`) !== "") {
        return trim(`${s.name}`);
    }
    if (s.host != null && trim(`${s.host}`) !== "") {
        return trim(`${s.host}`);
    }
    if (s.node != null && trim(`${s.node}`) !== "") {
        const n = trim(`${s.node}`);
        const m = match(n, /^(.+):[0-9]+$/);
        return m ? m[1] : n;
    }
    return s[".name"] || "";
}

/** Key material: modern option key, or legacy passwd on client tunnels. */
function scKeyBlob(s)
{
    if (s.key != null && `${s.key}` !== "") {
        return s.key;
    }
    if (s.passwd != null && `${s.passwd}` !== "") {
        return s.passwd;
    }
    return "";
}

function hexByte(s)
{
    const dig = {
        "0": 0, "1": 1, "2": 2, "3": 3, "4": 4, "5": 5, "6": 6, "7": 7, "8": 8, "9": 9,
        a: 10, b: 11, c: 12, d: 13, e: 14, f: 15
    };
    if (length(s) !== 2) {
        return null;
    }
    const hi = dig[substr(s, 0, 1)];
    const lo = dig[substr(s, 1, 1)];
    if (hi == null || lo == null) {
        return null;
    }
    return hi * 16 + lo;
}

/**
 * AREDN sometimes keys WG neighbors as 00:00:a.b.c.d (IPv4 bytes as MAC).
 * That encodes the tunnel assignment (often 172.31.x.x).
 */
function ipv4FromSyntheticMac(mac)
{
    if (!mac) {
        return "";
    }
    const a = split(lc(`${mac}`), ":");
    if (length(a) !== 6 || a[0] !== "00" || a[1] !== "00") {
        return "";
    }
    const b0 = hexByte(a[2]);
    const b1 = hexByte(a[3]);
    const b2 = hexByte(a[4]);
    const b3 = hexByte(a[5]);
    if (b0 == null || b1 == null || b2 == null || b3 == null) {
        return "";
    }
    return sprintf("%d.%d.%d.%d", b0, b1, b2, b3);
}

function readWgLive(store, lqm)
{
    /* Per WG iface: neighbor MAC, mesh IP (canonical/br-mesh), tunnel IPv4 from 00:00:… MAC */
    const mac_by_dev = {};
    const ip_by_dev = {};
    const tunnel_ip_by_dev = {};
    if (lqm && lqm.trackers) {
        for (let mac in lqm.trackers) {
            const tr = lqm.trackers[mac];
            const dev = tr.device;
            if (!dev || dev === "") {
                continue;
            }
            mac_by_dev[dev] = mac;
            if (tr.canonical_ip && tr.canonical_ip !== "") {
                ip_by_dev[dev] = `${tr.canonical_ip}`;
            }
            const tip = ipv4FromSyntheticMac(mac);
            if (tip !== "") {
                tunnel_ip_by_dev[dev] = tip;
            }
        }
    }
    const out = {
        server_tunnels: { live: 0, active: 0, total: 0 },
        clients: { live: 0, active: 0, total: 0 },
        mobile: { live: 0, active: 0, total: 0 },
        server_peers: [],
        client_peers: [],
        mobile_peers: []
    };
    const now = time();
    const peers = [];
    const iface_ports = {};
    const new_xfer = {};
    const prev_xfer = (store && store.last && store.last.wg_xfer) ? store.last.wg_xfer : {};
    const cap = common.WG_PEER_CAP;

    if (fs.access("/usr/bin/wg")) {
        const w = fs.popen("/usr/bin/wg show all dump 2>/dev/null");
        if (w) {
            for (let line = w.read("line"); length(line); line = w.read("line")) {
                const v = split(trim(line), /\t/);
                if (!v || length(v) < 5) {
                    continue;
                }
                const ifn = v[0];
                /* Interface line: ifname priv pub listen_port fwmark (5 fields) */
                if (length(v) < 9) {
                    const lp = v[3] || "";
                    if (lp !== "" && lp !== "off" && lp !== "(none)") {
                        iface_ports[ifn] = lp;
                    }
                    continue;
                }
                /* Peer lines: ifname pubkey psk endpoint allowed hs rx tx keepalive (9 fields) */
                const pubkey = v[1];
                if (!pubkey || pubkey === "(none)") {
                    continue;
                }
                const hs = int(v[5] || 0);
                const rx = int(v[6] || 0);
                const tx = int(v[7] || 0);
                let endpoint = v[3] || "";
                if (endpoint === "(none)") {
                    endpoint = "";
                }
                let rx_rate = 0;
                let tx_rate = 0;
                const prev = prev_xfer[pubkey];
                if (prev && prev.t && now > prev.t) {
                    const dt = now - prev.t;
                    rx_rate = int(max(0, rx - prev.rx) / dt);
                    tx_rate = int(max(0, tx - prev.tx) / dt);
                }
                new_xfer[pubkey] = { rx: rx, tx: tx, t: now };
                const listen_port = iface_ports[ifn] || "";
                push(peers, {
                    iface: ifn,
                    pubkey: pubkey,
                    endpoint: endpoint,
                    listen_port: listen_port,
                    last_handshake: hs,
                    /* WG exposes no up flag — handshake age is the only signal (AREDN ≤300s). */
                    live: (hs > 0 && hs + 300 > now) ? true : false,
                    rx_bytes: rx,
                    tx_bytes: tx,
                    rx_rate_bps: rx_rate,
                    tx_rate_bps: tx_rate,
                    mtu: readIfaceMtu(ifn)
                });
            }
            w.close();
        }
    }
    if (store && store.last) {
        store.last.wg_xfer = new_xfer;
    }

    let sc_mtu_default = 0;
    let cm = null;
    try {
        cm = uci.cursor("/etc/config.mesh");
    }
    catch (e) {
        cm = null;
    }
    if (cm) {
        sc_mtu_default = int(cm.get("wireguard", "@network[0]", "mtu") || 0);
        cm.foreach("wireguard", "client", function (s) {
            out.server_tunnels.total++;
            const en = s.enabled === "1";
            if (en) {
                out.server_tunnels.active++;
            }
            const keyblob = scKeyBlob(s);
            const peer = findPeerByKey(peers, keyblob);
            if (peer && peer.live) {
                out.server_tunnels.live++;
            }
            if (length(out.server_peers) >= cap) {
                return;
            }
            const uci_port = (s.port != null && `${s.port}` !== "")
                ? `${s.port}`
                : portFromColonField(s.clientip);
            /* Guess iface wgc* from listen port when peer not yet heard */
            let ifn = peer ? peer.iface : "";
            if ((!ifn || ifn === "") && uci_port !== "") {
                for (let k in iface_ports) {
                    if (iface_ports[k] === uci_port && match(k, /^wgc/)) {
                        ifn = k;
                        break;
                    }
                }
            }
            push(out.server_peers, {
                name: scDisplayName(s),
                enabled: en,
                iface: ifn,
                mac: (ifn && mac_by_dev[ifn]) ? mac_by_dev[ifn] : "",
                ip: (ifn && ip_by_dev[ifn]) ? ip_by_dev[ifn] : "",
                tunnel_ip: (ifn && tunnel_ip_by_dev[ifn]) ? tunnel_ip_by_dev[ifn] : "",
                port: resolveWgPort(uci_port, peer, iface_ports, [ s.clientip ]),
                mtu: (peer && peer.mtu) ? peer.mtu : (ifn ? readIfaceMtu(ifn) : sc_mtu_default),
                last_handshake: peer ? peer.last_handshake : 0,
                live: peer ? peer.live : false,
                rx_bytes: peer ? peer.rx_bytes : 0,
                tx_bytes: peer ? peer.tx_bytes : 0,
                rx_rate_bps: peer ? peer.rx_rate_bps : 0,
                tx_rate_bps: peer ? peer.tx_rate_bps : 0,
                endpoint: peer ? peer.endpoint : ""
            });
        });
        cm.foreach("wireguard", "server", function (s) {
            out.clients.total++;
            const en = s.enabled === "1";
            if (en) {
                out.clients.active++;
            }
            const keyblob = scKeyBlob(s);
            const peer = findPeerByKey(peers, keyblob);
            if (peer && peer.live) {
                out.clients.live++;
            }
            if (length(out.client_peers) >= cap) {
                return;
            }
            let ifn = peer ? peer.iface : "";
            const uci_port = (s.port != null && `${s.port}` !== "")
                ? `${s.port}`
                : portFromColonField(s.netip || s.node);
            if ((!ifn || ifn === "") && peer && peer.iface) {
                ifn = peer.iface;
            }
            push(out.client_peers, {
                name: scDisplayName(s),
                enabled: en,
                iface: ifn,
                mac: (ifn && mac_by_dev[ifn]) ? mac_by_dev[ifn] : "",
                ip: (ifn && ip_by_dev[ifn]) ? ip_by_dev[ifn] : "",
                tunnel_ip: (ifn && tunnel_ip_by_dev[ifn]) ? tunnel_ip_by_dev[ifn] : "",
                port: resolveWgPort(uci_port, peer, iface_ports, [ s.netip, s.node ]),
                mtu: (peer && peer.mtu) ? peer.mtu : (ifn ? readIfaceMtu(ifn) : sc_mtu_default),
                last_handshake: peer ? peer.last_handshake : 0,
                live: peer ? peer.live : false,
                rx_bytes: peer ? peer.rx_bytes : 0,
                tx_bytes: peer ? peer.tx_bytes : 0,
                rx_rate_bps: peer ? peer.rx_rate_bps : 0,
                tx_rate_bps: peer ? peer.tx_rate_bps : 0,
                endpoint: peer ? peer.endpoint : ""
            });
        });
    }

    let wm = null;
    try {
        wm = uci.cursor();
    }
    catch (e) {
        wm = null;
    }
    if (wm && fs.access("/etc/config/wireguard_mobile")) {
        const main_mtu_mode = wm.get("wireguard_mobile", "main", "mtu_mode") || "auto";
        const main_mtu_fixed = int(wm.get("wireguard_mobile", "main", "mtu_fixed") || 1280);
        wm.foreach("wireguard_mobile", "client", function (s) {
            out.mobile.total++;
            const en = s.enabled !== "0";
            if (en) {
                out.mobile.active++;
            }
            const peer = findPeerByKey(peers, s.public_key);
            if (peer && peer.live) {
                out.mobile.live++;
            }
            if (length(out.mobile_peers) >= cap) {
                return;
            }
            const cs_raw = uc(s.callsign || "");
            const dn_raw = trim(`${s.device_name || ""}`);
            const port_str = resolveWgPort(s.port, peer, iface_ports);
            const cs = (cs_raw !== "") ? cs_raw : "NOCALL";
            const dn = (dn_raw !== "") ? dn_raw : ((port_str !== "") ? `udp ${port_str}` : "udp");
            const name = `${cs}-${dn}`;
            const cid = s.client_id || "";
            let ifn = peer ? peer.iface : "";
            if ((!ifn || ifn === "") && cid !== "") {
                ifn = `wgm${cid}`;
            }
            let mtu = 0;
            const mode = s.mtu_mode || "default";
            if (mode === "fixed") {
                mtu = int(s.mtu_fixed || 0);
            }
            else if (int(s.last_mtu || 0) > 0) {
                mtu = int(s.last_mtu);
            }
            else if (mode === "default" && main_mtu_mode === "fixed") {
                mtu = main_mtu_fixed;
            }
            if (!mtu && peer && peer.mtu) {
                mtu = peer.mtu;
            }
            if (!mtu && ifn) {
                mtu = readIfaceMtu(ifn);
            }
            const established = (s.wg_established || s.wg_connected) === "1";
            push(out.mobile_peers, {
                name: name,
                enabled: en,
                iface: ifn,
                address: s.address || "",
                port: port_str,
                mtu: mtu,
                established: established,
                client_type: wgmMetaField(s.client_type),
                platform: wgmMetaField(s.platform),
                last_handshake: peer ? peer.last_handshake : 0,
                live: peer ? peer.live : false,
                rx_bytes: peer ? peer.rx_bytes : 0,
                tx_bytes: peer ? peer.tx_bytes : 0,
                rx_rate_bps: peer ? peer.rx_rate_bps : 0,
                tx_rate_bps: peer ? peer.tx_rate_bps : 0,
                endpoint: peer ? peer.endpoint : ""
            });
        });
    }
    return out;
}

function resolveIdentity()
{
    let node_id = "";
    let mac = "";
    let hostname = "";

    try {
        const c = uci.cursor();
        node_id = c.get("network", "mesh", "ipaddr") || "";
        hostname = c.get("system", "@system[0]", "hostname") || fs.readfile("/proc/sys/kernel/hostname") || "";
        hostname = trim(hostname);
    }
    catch (e) {
        hostname = trim(fs.readfile("/proc/sys/kernel/hostname") || "");
    }

    for (let ifn in ["br-mesh", "br-dtdlink", "wlan0"]) {
        const p = `/sys/class/net/${ifn}/address`;
        if (fs.access(p)) {
            mac = trim(fs.readfile(p) || "");
            if (mac) {
                break;
            }
        }
    }

    if (!node_id) {
        const p = fs.popen("ip -4 -o addr show scope global 2>/dev/null");
        if (p) {
            for (let line = p.read("line"); length(line); line = p.read("line")) {
                const m = match(line, /inet (10\.[0-9.]+)/);
                if (m) {
                    node_id = m[1];
                    break;
                }
            }
            p.close();
        }
    }

    return { node_id, mac, hostname: trim(hostname) };
}

function babelPid()
{
    const f = fs.readfile("/var/run/babeld.pid");
    if (!f) {
        return null;
    }
    return int(trim(f));
}

/** Read interface TX/RX packet + byte counters from sysfs (null if device missing). */
function readDevCounters(dev)
{
    if (!dev || dev === "") {
        return null;
    }
    const sd = `/sys/class/net/${dev}/statistics`;
    const tp = `${sd}/tx_packets`;
    if (!fs.access(tp)) {
        return null;
    }
    const tx = int(trim(fs.readfile(tp) || "0"));
    const rx = int(trim(fs.readfile(`${sd}/rx_packets`) || "0"));
    const txb = int(trim(fs.readfile(`${sd}/tx_bytes`) || "0"));
    const rxb = int(trim(fs.readfile(`${sd}/rx_bytes`) || "0"));
    return { tx: tx || 0, rx: rx || 0, tx_bytes: txb || 0, rx_bytes: rxb || 0 };
}

function linkLabelForTracker(tr, mac, device)
{
    if (tr.type === "RF") {
        if (tr.hostname && tr.hostname !== "") {
            return `${tr.hostname}`;
        }
        if (tr.canonical_ip && tr.canonical_ip !== "") {
            return `${tr.canonical_ip}`;
        }
        return `${mac}`;
    }
    const lab = common.formatIfaceLabel(device);
    if (lab && lab !== "") {
        return lab;
    }
    if (tr.hostname && tr.hostname !== "") {
        return `${tr.hostname}`;
    }
    return device ? `${device}` : `${mac}`;
}

function readUptimeS()
{
    const raw = fs.readfile("/proc/uptime");
    if (!raw) {
        return 0;
    }
    const parts = split(trim(raw), " ");
    return int(parts[0]);
}

function readMemInfo()
{
    const raw = fs.readfile("/proc/meminfo");
    let total = 0;
    let available = 0;
    let free = 0;
    let buffers = 0;
    let cached = 0;
    if (!raw) {
        return { total_kb: 0, available_kb: 0, free_kb: 0, used_pct: 0 };
    }
    const lines = split(raw, "\n");
    for (let i = 0; i < length(lines); i++) {
        const m = match(lines[i], /^([^:]+):\s+(\d+)/);
        if (!m) {
            continue;
        }
        const k = m[1];
        const v = int(m[2]);
        if (k === "MemTotal") {
            total = v;
        }
        else if (k === "MemAvailable") {
            available = v;
        }
        else if (k === "MemFree") {
            free = v;
        }
        else if (k === "Buffers") {
            buffers = v;
        }
        else if (k === "Cached") {
            cached = v;
        }
    }
    if (!available) {
        available = free + buffers + cached;
    }
    let used_pct = 0;
    if (total > 0) {
        used_pct = int(0.5 + 100 * (total - available) / total);
        if (used_pct < 0) {
            used_pct = 0;
        }
        if (used_pct > 100) {
            used_pct = 100;
        }
    }
    return { total_kb: total, available_kb: available, free_kb: free, used_pct: used_pct };
}

/** Aggregate CPU jiffies from /proc/stat first line */
function readCpuStat()
{
    const raw = fs.readfile("/proc/stat");
    if (!raw) {
        return null;
    }
    const line = split(raw, "\n")[0];
    const m = match(line, /^cpu\s+(.+)$/);
    if (!m) {
        return null;
    }
    const parts = split(trim(m[1]), /\s+/);
    let total = 0;
    for (let i = 0; i < length(parts); i++) {
        total += int(parts[i]);
    }
    /* idle = idle + iowait when present */
    const idle = int(parts[3] || 0) + int(parts[4] || 0);
    return { total: total, idle: idle };
}

function cpuPctFromDelta(prev, cur)
{
    if (!prev || !cur) {
        return 0;
    }
    const dt = cur.total - prev.total;
    if (dt <= 0) {
        return 0;
    }
    const didle = cur.idle - prev.idle;
    let pct = int(0.5 + 100 * (dt - didle) / dt);
    if (pct < 0) {
        pct = 0;
    }
    if (pct > 100) {
        pct = 100;
    }
    return pct;
}

/** babel-monitord VmRSS (kB) — /proc/self while sampling in-daemon. */
function readDaemonRssKb()
{
    const raw = fs.readfile("/proc/self/status");
    if (!raw) {
        return null;
    }
    const m = match(raw, /VmRSS:\s+([0-9]+)/);
    if (!m) {
        return null;
    }
    return int(m[1]);
}

/**
 * Newest AREDN snrlog line for a station (written once a minute by mgr/snrlog):
 *   "MM/DD/YYYY HH:MM,signal,noise,txMCS,txMbps,rxMCS,rxMbps"
 * Only the file tail is read, and parsed values are reused until mtime changes.
 */
function readSnrlogTail(cache, next, mac)
{
    if (!mac) {
        return null;
    }
    const path = `/tmp/snrlog/${mac}`;
    const st = fs.stat(path);
    if (!st) {
        return null;
    }
    const prev = cache[mac];
    if (prev && prev.mtime === st.mtime) {
        next[mac] = prev;
        return prev.v;
    }
    const f = fs.open(path, "r");
    if (!f) {
        return null;
    }
    if (st.size > 256) {
        f.seek(st.size - 256);
    }
    const tail = f.read(256);
    f.close();
    let v = null;
    const lines = split(tail || "", "\n");
    for (let i = length(lines) - 1; i >= 0; i--) {
        const p = split(trim(lines[i]), ",");
        if (length(p) >= 7) {
            v = {
                signal: +p[1],
                noise: +p[2],
                tx_mcs: +p[3],
                tx_mbps: +p[4],
                rx_mcs: +p[5],
                rx_mbps: +p[6]
            };
            break;
        }
    }
    next[mac] = { mtime: st.mtime, v: v };
    return v;
}

function numOrNull(v)
{
    if (v == null || v === "") {
        return null;
    }
    const n = +v;
    return n == n ? n : null;
}

/** Per-RF-neighbor link detail from an LQM tracker plus its snrlog tail. */
function rfDetail(tr, snr)
{
    const ping_s = numOrNull(tr.ping_success_time);
    let tx_mbps = numOrNull(tr.tx_bitrate);
    let rx_mbps = numOrNull(tr.rx_bitrate);
    let signal = numOrNull(tr.signal);
    let noise = null;
    let tx_mcs = null;
    let rx_mcs = null;
    if (snr) {
        /* Keep signal and noise as one snrlog pair (what AREDN's chart plots). */
        if (snr.signal == snr.signal && snr.noise == snr.noise) {
            signal = snr.signal;
            noise = snr.noise;
        }
        tx_mcs = numOrNull(snr.tx_mcs);
        rx_mcs = numOrNull(snr.rx_mcs);
        if (tx_mbps == null && snr.tx_mbps > 0) {
            tx_mbps = snr.tx_mbps;
        }
        if (rx_mbps == null && snr.rx_mbps > 0) {
            rx_mbps = snr.rx_mbps;
        }
    }
    return {
        rev_snr: numOrNull(tr.rev_snr),
        signal: signal,
        noise: noise,
        tx_mbps: tx_mbps,
        rx_mbps: rx_mbps,
        tx_mcs: tx_mcs,
        rx_mcs: rx_mcs,
        lq: numOrNull(tr.lq),
        rev_lq: numOrNull(tr.rev_lq),
        ping_ms: ping_s != null ? ping_s * 1000 : null,
        ping_q: numOrNull(tr.ping_quality)
    };
}

/**
 * 1s peak sampler — call from daemon timer between samples.
 * Updates store.last.cpu_peak_pct with max busy% over short windows.
 */
export function updateCpuPeak(store)
{
    const cur = readCpuStat();
    if (!cur) {
        return;
    }
    if (store.last.cpu_peak_total !== null) {
        const pct = cpuPctFromDelta(
            { total: store.last.cpu_peak_total, idle: store.last.cpu_peak_idle },
            cur
        );
        if (pct > store.last.cpu_peak_pct) {
            store.last.cpu_peak_pct = pct;
        }
    }
    store.last.cpu_peak_total = cur.total;
    store.last.cpu_peak_idle = cur.idle;
};

export function refreshIdentity(store)
{
    store.identity = resolveIdentity();
};

export function collectSample(store, cfg)
{
    const t = common.nowUnix();
    let neighbor_count = 0;
    let routable_count = 0;
    let route20 = 0;
    let route21 = 0;
    let route22 = 0;
    let lq_sum = 0;
    let lq_min = 100;
    let cost_sum = 0;
    let cost_n = 0;
    let bad_cost = 0;
    let babel_ok = false;
    let lqm_ok = false;

    let tx_retries = 0;
    let tx_fail = 0;
    let snr_sum = 0;
    let snr_n = 0;
    let br_sum = 0;
    let br_n = 0;

    const neigh_lines = babelDump("dump-neighbors");
    const live = [];
    const new_keys = {};
    let neighbor_add = 0;
    let neighbor_remove = 0;

    /* LQM first so we can attach hostnames to babel neighbors by ipv6ll */
    const host_by_ll = {};
    const lqm = readJsonFile("/tmp/lqm.info");
    if (lqm && lqm.trackers) {
        lqm_ok = true;
        for (let mac in lqm.trackers) {
            const tr = lqm.trackers[mac];
            if (tr.ipv6ll && tr.hostname) {
                host_by_ll[tr.ipv6ll] = tr.hostname;
            }
        }
    }

    /* Unique mesh devices for aggregate iface TX/RX (avoids double-counting) */
    const devices = {};
    if (lqm && lqm.trackers) {
        for (let mac in lqm.trackers) {
            const tr = lqm.trackers[mac];
            if (tr.device) {
                devices[tr.device] = true;
            }
        }
    }

    if (neigh_lines) {
        babel_ok = true;
        const re = /address ([^ ]+) if ([^ ]+) reach ([^ ]+) .+ rxcost ([^ ]+) txcost ([^ ]+).* cost (.+)/;
        for (let i = 0; i < length(neigh_lines); i++) {
            const m = match(neigh_lines[i], re);
            if (!m) {
                continue;
            }
            neighbor_count++;
            const cost = int(m[6]);
            const reach = hex(m[3]);
            let bits = 0;
            for (let b = 1; b < 0x10000; b = b << 1) {
                if (reach & b) {
                    bits++;
                }
            }
            const lq = int(0.5 + 100 * bits / 16);
            lq_sum += lq;
            if (lq < lq_min) {
                lq_min = lq;
            }
            cost_sum += cost;
            cost_n++;
            if (cost === 65535) {
                bad_cost++;
            }
            const key = `${m[1]}|${m[2]}`;
            new_keys[key] = true;
            if (!store.last.neighbor_keys[key]) {
                neighbor_add++;
            }
            if (m[2]) {
                devices[m[2]] = true;
            }
            const hn = host_by_ll[m[1]];
            const stuck = (cost === common.STUCK_COST && lq >= common.STUCK_MIN_LQ);
            push(live, {
                hostname: hn ? hn : "",
                ipv6: m[1],
                iface: m[2],
                type: common.linkTypeLabel(m[2]),
                lq: lq,
                rxcost: int(m[4]),
                txcost: int(m[5]),
                cost: cost,
                stuck: stuck,
                tx_packets_delta: 0,
                rx_packets_delta: 0
            });
        }
        for (let k in store.last.neighbor_keys) {
            if (!new_keys[k]) {
                neighbor_remove++;
            }
        }
        store.last.neighbor_keys = new_keys;
    }

    const rn = babelDump("dump-routable-neighbors");
    if (rn) {
        for (let i = 0; i < length(rn); i++) {
            if (match(rn[i], /address /)) {
                routable_count++;
            }
        }
    }

    const routes = babelDump("dump-installed-routes");
    if (routes) {
        for (let i = 0; i < length(routes); i++) {
            const m = match(routes[i], /table ([0-9]+)/);
            if (!m) {
                continue;
            }
            const tbl = int(m[1]);
            if (tbl === 20 || tbl === 0) {
                route20++;
            }
            else if (tbl === 21) {
                route21++;
            }
            else if (tbl === 22) {
                route22++;
            }
        }
    }

    /* Device counters → aggregate TX/RX Δ (A) + per-device deltas for live/history */
    const prev_dev = store.last.link_dev || {};
    const new_dev = {};
    const prev_sta = store.last.link_sta || {};
    const new_sta = {};
    let iface_tx = 0;
    let iface_rx = 0;
    let have_prev_dev = false;
    for (let _d in prev_dev) {
        have_prev_dev = true;
        break;
    }
    for (let dev in devices) {
        const c = readDevCounters(dev);
        if (!c) {
            continue;
        }
        new_dev[dev] = c;
        iface_tx += c.tx;
        iface_rx += c.rx;
    }

    let tx_packets_delta = 0;
    let rx_packets_delta = 0;
    let tx_bytes_delta = 0;
    let rx_bytes_delta = 0;
    if (have_prev_dev) {
        for (let dev in new_dev) {
            const cur = new_dev[dev];
            const prev = prev_dev[dev];
            if (prev) {
                tx_packets_delta += max(0, cur.tx - prev.tx);
                rx_packets_delta += max(0, cur.rx - prev.rx);
                tx_bytes_delta += max(0, cur.tx_bytes - (prev.tx_bytes || 0));
                rx_bytes_delta += max(0, cur.rx_bytes - (prev.rx_bytes || 0));
            }
        }
    }
    let net_tx_bps = 0;
    let net_rx_bps = 0;
    const dev_dt = store.last.dev_t != null ? t - store.last.dev_t : 0;
    if (have_prev_dev && dev_dt > 0) {
        net_tx_bps = int(tx_bytes_delta * 8 / dev_dt);
        net_rx_bps = int(rx_bytes_delta * 8 / dev_dt);
    }
    store.last.dev_t = t;
    store.last.link_dev = new_dev;
    store.last.rx_packets = iface_rx;
    store.last.tx_packets = iface_tx;

    /* Collect RF SNR + LQM retry/fail + per-link I/O candidates */
    const rf_cands = [];
    const link_cands = [];
    const link_delta_by_dev = {};
    const link_delta_by_ll = {};

    for (let dev in new_dev) {
        const cur = new_dev[dev];
        const prev = prev_dev[dev];
        let dtx = 0;
        let drx = 0;
        if (have_prev_dev && prev) {
            dtx = max(0, cur.tx - prev.tx);
            drx = max(0, cur.rx - prev.rx);
        }
        link_delta_by_dev[dev] = { tx: dtx, rx: drx };
    }

    const snrlog_prev = store.last.snrlog || {};
    const snrlog_next = {};
    if (lqm && lqm.trackers) {
        for (let mac in lqm.trackers) {
            const tr = lqm.trackers[mac];
            if (tr.tx_retries) {
                tx_retries += int(tr.tx_retries);
            }
            if (tr.tx_fail || tr.tx_failed) {
                tx_fail += int(tr.tx_fail || tr.tx_failed);
            }
            if (tr.type === "RF" && tr.snr != null) {
                const snr = int(tr.snr);
                snr_sum += snr;
                snr_n++;
                let label = tr.hostname;
                if (!label || label === "") {
                    label = tr.canonical_ip || mac;
                }
                const sl = readSnrlogTail(snrlog_prev, snrlog_next, lc(`${tr.mac || mac}`));
                push(rf_cands, { id: `${label}`, snr: snr, detail: rfDetail(tr, sl) });
            }
            if (tr.type === "RF" && tr.tx_bitrate) {
                br_sum += int(tr.tx_bitrate);
                br_n++;
            }

            let dtx = 0;
            let drx = 0;
            if (tr.type === "RF" && tr.tx_packets != null) {
                const sta_tx = int(tr.tx_packets);
                new_sta[mac] = sta_tx;
                if (prev_sta[mac] != null) {
                    dtx = max(0, sta_tx - prev_sta[mac]);
                }
                /* LQM has no per-station RX; leave rx at 0 for RF stations */
            }
            else if (tr.device && link_delta_by_dev[tr.device]) {
                dtx = link_delta_by_dev[tr.device].tx;
                drx = link_delta_by_dev[tr.device].rx;
            }
            if (tr.ipv6ll) {
                link_delta_by_ll[tr.ipv6ll] = { tx: dtx, rx: drx };
            }
            const id = linkLabelForTracker(tr, mac, tr.device);
            push(link_cands, { id: id, tx: dtx, rx: drx, score: dtx + drx, device: tr.device || "" });
        }
    }

    /* Neighbors without LQM tracker still get iface-level deltas */
    for (let i = 0; i < length(live); i++) {
        const n = live[i];
        const byll = link_delta_by_ll[n.ipv6];
        if (byll) {
            n.tx_packets_delta = byll.tx;
            n.rx_packets_delta = byll.rx;
        }
        else if (n.iface && link_delta_by_dev[n.iface]) {
            n.tx_packets_delta = link_delta_by_dev[n.iface].tx;
            n.rx_packets_delta = link_delta_by_dev[n.iface].rx;
            push(link_cands, {
                id: common.formatIfaceLabel(n.iface),
                tx: n.tx_packets_delta,
                rx: n.rx_packets_delta,
                score: n.tx_packets_delta + n.rx_packets_delta,
                device: n.iface
            });
        }
    }
    store.last.link_sta = new_sta;

    /* Sort descending SNR; cap map size for RAM */
    for (let i = 0; i < length(rf_cands); i++) {
        for (let j = i + 1; j < length(rf_cands); j++) {
            if (rf_cands[j].snr > rf_cands[i].snr) {
                const tmp = rf_cands[i];
                rf_cands[i] = rf_cands[j];
                rf_cands[j] = tmp;
            }
        }
    }
    store.last.snrlog = snrlog_next;
    const rf = {};
    const rfx = {};
    const rf_cap = common.RF_NEIGHBOR_CAP;
    const rf_take = length(rf_cands) < rf_cap ? length(rf_cands) : rf_cap;
    for (let i = 0; i < rf_take; i++) {
        rf[rf_cands[i].id] = rf_cands[i].snr;
        rfx[rf_cands[i].id] = rf_cands[i].detail;
    }

    /* Deduplicate link candidates by id (prefer highest score), sort, cap */
    const link_best = {};
    for (let i = 0; i < length(link_cands); i++) {
        const c = link_cands[i];
        if (!c.id || c.id === "") {
            continue;
        }
        const prev = link_best[c.id];
        if (!prev || c.score > prev.score) {
            link_best[c.id] = c;
        }
    }
    const link_sorted = [];
    for (let id in link_best) {
        push(link_sorted, link_best[id]);
    }
    for (let i = 0; i < length(link_sorted); i++) {
        for (let j = i + 1; j < length(link_sorted); j++) {
            if (link_sorted[j].score > link_sorted[i].score) {
                const tmp = link_sorted[i];
                link_sorted[i] = link_sorted[j];
                link_sorted[j] = tmp;
            }
        }
    }
    const links = {};
    const link_cap = common.LINK_IO_CAP;
    const link_take = length(link_sorted) < link_cap ? length(link_sorted) : link_cap;
    for (let i = 0; i < link_take; i++) {
        const c = link_sorted[i];
        links[c.id] = [ int(c.tx), int(c.rx) ];
    }

    let tx_retries_delta = 0;
    let tx_fail_delta = 0;
    if (store.last.tx_retries !== null) {
        tx_retries_delta = max(0, tx_retries - store.last.tx_retries);
        tx_fail_delta = max(0, tx_fail - store.last.tx_fail);
    }
    store.last.tx_retries = tx_retries;
    store.last.tx_fail = tx_fail;

    const host_count = countArednlinkHosts();
    let host_change_delta = 0;
    if (store.last.host_count !== null && host_count !== store.last.host_count) {
        host_change_delta = host_count > store.last.host_count
            ? host_count - store.last.host_count
            : store.last.host_count - host_count;
    }
    store.last.host_count = host_count;

    let dns_reload_delta = 0;
    const sn = fs.stat("/tmp/dnsmasq.d/supernode.conf");
    const sd = fs.stat("/tmp/dnsmasq.d/subdomains.conf");
    let dns_mtime = 0;
    if (sn && sn.mtime) {
        dns_mtime = sn.mtime;
    }
    if (sd && sd.mtime && sd.mtime > dns_mtime) {
        dns_mtime = sd.mtime;
    }
    if (store.last.dns_mtime && dns_mtime > store.last.dns_mtime) {
        dns_reload_delta = 1;
    }
    store.last.dns_mtime = dns_mtime;

    let babel_hard_delta = 0;
    let babel_soft_delta = 0;
    const state_exists = fs.access("/etc/state/babel-state");
    const pid = babelPid();

    /* Stuck = firmware hard-reset candidate: cost 65535 + LQ >= 50 (observe only). */
    const stuck_now = {};
    let stuck_count = 0;
    let stuck_snapshot = "";
    for (let i = 0; i < length(live); i++) {
        const n = live[i];
        if (!n.stuck) {
            continue;
        }
        stuck_count++;
        const key = sprintf("%s|%s", n.ipv6, n.iface || "");
        const detail = sprintf("host=%s type=%s ipv6=%s lq=%d cost=%d",
            n.hostname !== "" ? n.hostname : "?",
            n.type || "?",
            n.ipv6,
            n.lq,
            n.cost);
        stuck_now[key] = detail;
        if (stuck_snapshot !== "") {
            stuck_snapshot += "; ";
        }
        stuck_snapshot += detail;
    }
    if (!store.last.stuck_keys) {
        store.last.stuck_keys = {};
    }
    for (let k in stuck_now) {
        if (!store.last.stuck_keys[k]) {
            storelib.pushEvent(store, "babel_stuck", stuck_now[k]);
        }
    }
    for (let k in store.last.stuck_keys) {
        if (!stuck_now[k]) {
            storelib.pushEvent(store, "babel_unstuck", store.last.stuck_keys[k]);
        }
    }

    if (store.last.babel_state_seen === true && !state_exists) {
        babel_hard_delta = 1;
        let hard_detail = "babel-state removed";
        const prior = store.last.stuck_snapshot || "";
        if (prior !== "") {
            hard_detail = sprintf("babel-state removed; prior_stuck=[%s]", prior);
        }
        else if (stuck_snapshot !== "") {
            hard_detail = sprintf("babel-state removed; stuck=[%s]", stuck_snapshot);
        }
        storelib.pushEvent(store, "babel_hard", hard_detail);
    }
    if (store.last.babel_pid && pid && store.last.babel_pid !== pid && state_exists) {
        babel_soft_delta = 1;
        storelib.pushEvent(store, "babel_soft", sprintf("babeld pid %d -> %d", store.last.babel_pid, pid));
    }
    if (neighbor_add || neighbor_remove) {
        storelib.pushEvent(store, "neighbor_churn",
            sprintf("add=%d remove=%d", neighbor_add, neighbor_remove));
    }
    store.last.babel_state_seen = state_exists ? true : false;
    store.last.babel_pid = pid;
    store.last.stuck_keys = stuck_now;
    store.last.stuck_snapshot = stuck_snapshot;

    /* Live API: publish type + stuck, drop iface (not kept in the sample ring either) */
    const live_pub = [];
    for (let i = 0; i < length(live); i++) {
        const n = live[i];
        push(live_pub, {
            hostname: n.hostname,
            ipv6: n.ipv6,
            type: n.type || common.linkTypeLabel(n.iface),
            lq: n.lq,
            rxcost: n.rxcost,
            txcost: n.txcost,
            cost: n.cost,
            stuck: n.stuck ? true : false,
            tx_packets_delta: n.tx_packets_delta,
            rx_packets_delta: n.rx_packets_delta
        });
    }
    store.live_neighbors = live_pub;

    store.wg = readWgLive(store, lqm);

    const mean_lq = neighbor_count ? int(lq_sum / neighbor_count) : 0;
    const mean_cost = cost_n ? int(cost_sum / cost_n) : 0;

    /* Host health: uptime (reboot detect), RAM, CPU interval + peak */
    const uptime_s = readUptimeS();
    let reboot_delta = 0;
    if (store.last.uptime_s !== null && uptime_s < store.last.uptime_s) {
        reboot_delta = 1;
        storelib.pushEvent(store, "reboot",
            sprintf("uptime %d -> %d", store.last.uptime_s, uptime_s));
    }
    store.last.uptime_s = uptime_s;

    const mem = readMemInfo();
    store.last.mem_total_kb = mem.total_kb;
    const cpu_cur = readCpuStat();
    let cpu_pct = 0;
    if (cpu_cur) {
        if (store.last.cpu_total !== null) {
            cpu_pct = cpuPctFromDelta(
                { total: store.last.cpu_total, idle: store.last.cpu_idle },
                cpu_cur
            );
        }
        store.last.cpu_total = cpu_cur.total;
        store.last.cpu_idle = cpu_cur.idle;
    }
    let cpu_peak_pct = store.last.cpu_peak_pct || 0;
    if (cpu_pct > cpu_peak_pct) {
        cpu_peak_pct = cpu_pct;
    }
    /* reset peak window for next interval */
    store.last.cpu_peak_pct = 0;
    store.last.cpu_peak_total = cpu_cur ? cpu_cur.total : null;
    store.last.cpu_peak_idle = cpu_cur ? cpu_cur.idle : null;

    const sample = {
        t: t,
        seq: 0,
        neighbor_count: neighbor_count,
        routable_count: routable_count,
        route_count_20: route20,
        route_count_21: route21,
        route_count_22: route22,
        mean_lq: mean_lq,
        min_lq: neighbor_count ? lq_min : 0,
        mean_cost: mean_cost,
        bad_cost_count: bad_cost,
        stuck_neighbor_count: stuck_count,
        neighbor_add: neighbor_add,
        neighbor_remove: neighbor_remove,
        tx_packets_delta: tx_packets_delta,
        tx_retries_delta: tx_retries_delta,
        tx_fail_delta: tx_fail_delta,
        mean_snr: snr_n ? int(snr_sum / snr_n) : 0,
        mean_tx_bitrate: br_n ? int(br_sum / br_n) : 0,
        host_count: host_count,
        host_change_delta: host_change_delta,
        dns_reload_delta: dns_reload_delta,
        babel_hard_delta: babel_hard_delta,
        babel_soft_delta: babel_soft_delta,
        uptime_s: uptime_s,
        reboot_delta: reboot_delta,
        mem_available_kb: mem.available_kb,
        mem_free_kb: mem.free_kb,
        mem_used_pct: mem.used_pct,
        cpu_pct: cpu_pct,
        cpu_peak_pct: cpu_peak_pct,
        lqm_ok: lqm_ok ? 1 : 0,
        babel_ok: babel_ok ? 1 : 0,
        rx_packets_delta: rx_packets_delta,
        net_tx_bps: net_tx_bps,
        net_rx_bps: net_rx_bps,
        daemon_rss_kb: readDaemonRssKb(),
        uhttpd_conn: countUhttpdConn()
    };
    /* Only attach rf/links maps when non-empty (avoids 1440 empty objects) */
    let rf_n = 0;
    for (let _k in rf) {
        rf_n++;
        break;
    }
    if (rf_n) {
        sample.rf = rf;
        sample.rfx = rfx;
    }
    let links_n = 0;
    for (let _k in links) {
        links_n++;
        break;
    }
    if (links_n) {
        sample.links = links;
    }

    /* Per-neighbor Babel cost history (hostname when known; capped). */
    const cost_cands = [];
    for (let i = 0; i < length(live); i++) {
        const n = live[i];
        const id = (n.hostname && n.hostname !== "") ? n.hostname : n.ipv6;
        if (!id || id === "") {
            continue;
        }
        push(cost_cands, { id: id, cost: int(n.cost), score: int(n.cost) });
    }
    for (let i = 0; i < length(cost_cands); i++) {
        for (let j = i + 1; j < length(cost_cands); j++) {
            if (cost_cands[j].score > cost_cands[i].score) {
                const tmp = cost_cands[i];
                cost_cands[i] = cost_cands[j];
                cost_cands[j] = tmp;
            }
        }
    }
    const costs = {};
    const cost_cap = common.COST_NEIGHBOR_CAP;
    const cost_take = length(cost_cands) < cost_cap ? length(cost_cands) : cost_cap;
    for (let i = 0; i < cost_take; i++) {
        costs[cost_cands[i].id] = cost_cands[i].cost;
    }
    let costs_n = 0;
    for (let _k in costs) {
        costs_n++;
        break;
    }
    if (costs_n) {
        sample.costs = costs;
    }

    if (cfg.enabled) {
        storelib.pushSample(store, sample);
    }

    return sample;
};

/** Public babel.sock dump helper for Logs → Dumps UI. */
export function babelDumpCmd(cmd)
{
    return babelDump(cmd);
};
