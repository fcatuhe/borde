use serde::Serialize;
use std::fs;
use std::net::Ipv4Addr;
use std::path::Path;
use std::process::Command;

#[derive(Clone, Debug, Default, Serialize)]
pub struct LinkInfo {
    pub kind: String, // "wifi" | "wired" | "none"
    pub iface: String,
    pub gateway: Option<String>,
    pub vpn_iface: Option<String>,
    pub ssid: Option<String>,
    pub signal_dbm: Option<i32>,
    pub band: Option<String>,
    pub channel: Option<u32>,
    pub width_mhz: Option<u32>,
    pub rate_mbps: Option<u32>,
    pub metered: bool,
    pub hotspot: bool,
    pub captive: bool,
    pub proxy: Option<String>,
    pub tx_retries_pct: Option<f64>,
}

fn is_tunnel_iface(iface: &str) -> bool {
    if iface.starts_with("wg")
        || iface.starts_with("tun")
        || iface.starts_with("tap")
        || iface.starts_with("tailscale")
        || iface.starts_with("ppp")
        || iface.starts_with("utun")
    {
        return true;
    }
    Path::new(&format!("/sys/class/net/{iface}/tun_flags")).exists()
}

/// Parse `/proc/net/route` for default IPv4 routes (sorted by lowest metric).
pub fn parse_proc_route(text: &str) -> Vec<(String, Ipv4Addr, u32)> {
    let mut out = Vec::new();
    for line in text.lines().skip(1) {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() < 8 {
            continue;
        }
        let iface = cols[0];
        let dest = u32::from_str_radix(cols[1], 16).ok();
        let gw = u32::from_str_radix(cols[2], 16).ok();
        let flags = u32::from_str_radix(cols[3], 16).ok().unwrap_or(0);
        let metric = cols[6].parse::<u32>().unwrap_or(u32::MAX);
        // RTF_UP (0x1) and Destination == 0.0.0.0
        if dest == Some(0) && (flags & 0x1) != 0 {
            if let Some(gw_raw) = gw {
                let ip = Ipv4Addr::from(gw_raw.to_ne_bytes());
                out.push((iface.to_string(), ip, metric));
            }
        }
    }
    out.sort_by_key(|r| r.2);
    out
}

/// Ask kernel how packets to `anchor` actually leave (catches policy-routed VPNs like Tailscale exit nodes).
fn route_dev_for(anchor: Ipv4Addr) -> Option<String> {
    let out = Command::new("ip")
        .args(["-4", "route", "get", &anchor.to_string()])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let s = String::from_utf8_lossy(&out.stdout);
    let mut parts = s.split_whitespace();
    while let Some(tok) = parts.next() {
        if tok == "dev" {
            return parts.next().map(str::to_string);
        }
    }
    None
}

fn freq_to_band_channel(freq_mhz: u32) -> (Option<String>, Option<u32>) {
    match freq_mhz {
        2412..=2472 => (Some("2.4 GHz".into()), Some((freq_mhz - 2407) / 5)),
        2484 => (Some("2.4 GHz".into()), Some(14)),
        5180..=5885 => (Some("5 GHz".into()), Some((freq_mhz - 5000) / 5)),
        5955..=7115 => (Some("6 GHz".into()), Some((freq_mhz - 5950) / 5)),
        _ => (None, None),
    }
}

pub fn parse_iw_link(text: &str, info: &mut LinkInfo) {
    let mut rx_rate: Option<f64> = None;
    let mut tx_rate: Option<f64> = None;
    for line in text.lines() {
        let t = line.trim();
        if let Some(ssid) = t.strip_prefix("SSID:") {
            let ssid = ssid.trim();
            if !ssid.is_empty() {
                info.ssid = Some(ssid.to_string());
            }
        } else if let Some(freq) = t.strip_prefix("freq:") {
            if let Ok(mhz) = freq.trim().parse::<f64>() {
                let (band, ch) = freq_to_band_channel(mhz.round() as u32);
                info.band = band;
                info.channel = ch;
            }
        } else if let Some(sig) = t.strip_prefix("signal:") {
            if let Some(val) = sig.split_whitespace().next() {
                if let Ok(dbm) = val.parse::<i32>() {
                    info.signal_dbm = Some(dbm);
                }
            }
        } else if let Some(rest) = t.strip_prefix("tx bitrate:") {
            tx_rate = rest.split_whitespace().next().and_then(|v| v.parse().ok());
            if info.width_mhz.is_none() {
                info.width_mhz = extract_width_mhz(rest);
            }
        } else if let Some(rest) = t.strip_prefix("rx bitrate:") {
            rx_rate = rest.split_whitespace().next().and_then(|v| v.parse().ok());
            if info.width_mhz.is_none() {
                info.width_mhz = extract_width_mhz(rest);
            }
        }
    }
    let best = match (tx_rate, rx_rate) {
        (Some(a), Some(b)) => Some(a.max(b)),
        (a, b) => a.or(b),
    };
    info.rate_mbps = best.map(|v| v.round() as u32);
}

fn extract_width_mhz(s: &str) -> Option<u32> {
    for tok in s.split_whitespace() {
        if let Some(num) = tok.strip_suffix("MHz") {
            if let Ok(w) = num.parse::<u32>() {
                return Some(w);
            }
        }
    }
    None
}

pub fn probe_link(anchor: Ipv4Addr) -> (LinkInfo, Option<Ipv4Addr>) {
    let route_txt = fs::read_to_string("/proc/net/route").unwrap_or_default();
    let routes = parse_proc_route(&route_txt);

    let mut vpn_iface = route_dev_for(anchor).filter(|d| is_tunnel_iface(d));

    // Prefer a physical (non-tunnel) default route with a non-zero gateway for the local leg.
    let phys = routes
        .iter()
        .find(|(iface, gw, _)| !is_tunnel_iface(iface) && !gw.is_unspecified())
        .or_else(|| routes.first());

    let Some((iface, gw, _)) = phys else {
        return (
            LinkInfo {
                kind: "none".into(),
                vpn_iface,
                ..LinkInfo::default()
            },
            None,
        );
    };

    if vpn_iface.is_none() && is_tunnel_iface(iface) {
        vpn_iface = Some(iface.clone());
    }

    let gw_ip = (!gw.is_unspecified()).then_some(*gw);
    let is_wifi = Path::new(&format!("/sys/class/net/{iface}/wireless")).exists();

    let mut info = LinkInfo {
        kind: if is_wifi { "wifi" } else { "wired" }.into(),
        iface: iface.clone(),
        gateway: gw_ip.map(|ip| ip.to_string()),
        vpn_iface,
        ..LinkInfo::default()
    };

    if is_wifi {
        if let Ok(out) = Command::new("iw").args(["dev", iface, "link"]).output() {
            if out.status.success() {
                parse_iw_link(&String::from_utf8_lossy(&out.stdout), &mut info);
            }
        }
    } else if let Ok(spd) = fs::read_to_string(format!("/sys/class/net/{iface}/speed")) {
        if let Ok(mbps) = spd.trim().parse::<i32>() {
            if mbps > 0 {
                info.rate_mbps = Some(mbps as u32);
            }
        }
    }

    (info, gw_ip)
}

pub fn parse_nm_metered(text: &str) -> (bool, bool) {
    // nmcli -t -f GENERAL.METERED dev show <iface> -> "GENERAL.METERED:yes (guessed)" | "yes" | "no"
    for line in text.lines() {
        let val = line.split_once(':').map(|(_, v)| v.trim()).unwrap_or(line.trim());
        if val.starts_with("yes") {
            let guessed = val.contains("guessed");
            return (true, guessed);
        }
    }
    (false, false)
}

pub fn probe_metered(iface: &str, gw: Option<Ipv4Addr>) -> (bool, bool) {
    let mut metered = false;
    let mut hotspot = false;
    if iface.starts_with("usb") {
        metered = true;
        hotspot = true;
    }
    if gw == Some(Ipv4Addr::new(172, 20, 10, 1)) {
        // Classic iOS Personal Hotspot gateway
        metered = true;
        hotspot = true;
    }
    if !iface.is_empty() {
        if let Ok(out) = Command::new("nmcli")
            .args(["-t", "-f", "GENERAL.METERED", "dev", "show", iface])
            .output()
        {
            if out.status.success() {
                let (m, guessed) = parse_nm_metered(&String::from_utf8_lossy(&out.stdout));
                if m {
                    metered = true;
                    if guessed {
                        hotspot = true;
                    }
                }
            }
        }
    }
    (metered, hotspot)
}

pub fn parse_proxy_url(raw: &str) -> Option<String> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    let no_scheme = s.split_once("://").map(|(_, rest)| rest).unwrap_or(s);
    // Strip credentials (user:pass@) and trailing path
    let host_port = no_scheme
        .rsplit_once('@')
        .map(|(_, h)| h)
        .unwrap_or(no_scheme)
        .split('/')
        .next()
        .unwrap_or("")
        .trim();
    if host_port.is_empty() {
        None
    } else {
        Some(host_port.to_string())
    }
}

pub fn detect_proxy() -> Option<String> {
    for key in ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"] {
        if let Ok(val) = std::env::var(key) {
            if let Some(p) = parse_proxy_url(&val) {
                return Some(p);
            }
        }
    }
    None
}

/// Lightweight 200-byte captive portal check (only called on network join, or every 30 s while gated).
pub fn check_captive() -> bool {
    let Ok(out) = Command::new("curl")
        .args([
            "-sS",
            "--max-time",
            "3",
            "--connect-timeout",
            "2",
            "-o",
            "/dev/null",
            "-w",
            "%{http_code}",
            "http://connectivitycheck.gstatic.com/generate_204",
        ])
        .output()
    else {
        return false;
    };
    if !out.status.success() {
        return false;
    }
    let code = String::from_utf8_lossy(&out.stdout).trim().to_string();
    // 204 = open internet; 200/3xx/511 = redirected or walled sign-in page
    matches!(code.as_str(), "200" | "301" | "302" | "303" | "307" | "308" | "511")
}

pub fn parse_station_tx(text: &str) -> Option<(u64, u64)> {
    let mut pkts: Option<u64> = None;
    let mut retries: Option<u64> = None;
    for line in text.lines() {
        let t = line.trim();
        if let Some(rest) = t.strip_prefix("tx packets:") {
            pkts = rest.trim().parse().ok();
        } else if let Some(rest) = t.strip_prefix("tx retries:") {
            retries = rest.trim().parse().ok();
        }
        if pkts.is_some() && retries.is_some() {
            break;
        }
    }
    Some((pkts?, retries?))
}

pub fn probe_station_tx(iface: &str) -> Option<(u64, u64)> {
    let out = Command::new("iw")
        .args(["dev", iface, "station", "dump"])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    parse_station_tx(&String::from_utf8_lossy(&out.stdout))
}

pub fn read_counters(iface: &str) -> Option<(u64, u64)> {
    if iface.is_empty() {
        return None;
    }
    let rx: u64 = fs::read_to_string(format!("/sys/class/net/{iface}/statistics/rx_bytes"))
        .ok()?
        .trim()
        .parse()
        .ok()?;
    let tx: u64 = fs::read_to_string(format!("/sys/class/net/{iface}/statistics/tx_bytes"))
        .ok()?
        .trim()
        .parse()
        .ok()?;
    Some((rx, tx))
}
