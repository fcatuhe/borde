mod link;
mod ping;
mod speed;

use link::{LinkInfo, check_captive, detect_proxy, probe_link, probe_metered, probe_station_tx, read_counters};
use ping::Pinger;
use serde::{Deserialize, Serialize};
use speed::SpeedResult;
use std::collections::VecDeque;
use std::io::{self, BufRead, Write};
use std::net::Ipv4Addr;
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const DEFAULT_ANCHOR: Ipv4Addr = Ipv4Addr::new(1, 1, 1, 1);
const FALLBACK_ANCHOR: Ipv4Addr = Ipv4Addr::new(9, 9, 9, 9);
const WINDOW_SAMPLES: usize = 60;
const RING_BUCKETS: usize = 60; // 10 min @ 10 s per bar
const LIVE_BARS: usize = 60;    // last 60 s @ 1 s per bar (50/50 split with 10 min)
const BUCKET_SECS: usize = 10;
const DROPS_MAX: usize = 20;
const DROPS_TTL_S: u64 = 24 * 3600;
const NOTIFY_AFTER_S: u64 = 5;

#[derive(Clone, Debug, Deserialize)]
struct ConfigCmd {
    anchor: Option<String>,
    notify: Option<bool>,
}

#[derive(Clone, Debug)]
struct Config {
    anchor: Ipv4Addr,
    notify: bool,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            anchor: DEFAULT_ANCHOR,
            notify: true,
        }
    }
}

#[derive(Clone, Debug, Serialize)]
struct DropEvent {
    started_at: u64,
    duration_s: u64,
    ongoing: bool,
    kind: String, // "isp" | "router" | "loss"
    summary: String,
}

#[derive(Clone, Debug, Serialize)]
struct Stats {
    local_ms: Option<f64>,
    wan_ms: Option<f64>,
    total_ms: Option<f64>,
    p95_ms: Option<f64>,
    jitter_ms: Option<f64>,
    loss_pct: f64,
    local_loss_pct: f64,
    local_lost: usize,
    lost: usize,
    sent: usize,
    gw_quiet: bool,
}

#[derive(Clone, Debug, Serialize)]
struct Throughput {
    rx_bps: u64,
    tx_bps: u64,
    rx_peak_mbps: f64,
    tx_peak_mbps: f64,
}

#[derive(Clone, Debug, Serialize)]
struct Snapshot {
    t: u64,
    net_state: String, // "online" | "degraded-local" | "degraded-wan" | "captive" | "offline-local" | "offline-wan" | "no-link"
    severity: String,  // "good" | "warn" | "bad" | "down" — single source of truth for color & dial
    down_s: u64,
    anchor: String,
    failover_used: bool,
    link: LinkInfo,
    stats: Stats,
    throughput: Throughput,
    // Left zone: 10 min @ 10s per bar; Right zone: last 20s @ 1s per bar
    // Tuple: [local_ms, wan_ms, had_loss (0|1), rx_bps, tx_bps]
    history: Vec<(Option<f64>, Option<f64>, u8, u64, u64)>,
    live_bars: Vec<(Option<f64>, Option<f64>, u8, u64, u64)>,
    drops: Vec<DropEvent>,
    speed: SpeedResult,
}

#[derive(Default)]
struct SpeedShared {
    result: SpeedResult,
    idle_rtt: Option<f64>,
    loaded_rtts: Vec<f64>,
}

fn unix_now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn round1(v: f64) -> f64 {
    (v * 10.0).round() / 10.0
}

fn percentile(sorted: &[f64], p: f64) -> Option<f64> {
    if sorted.is_empty() {
        return None;
    }
    let idx = ((sorted.len() - 1) as f64 * p).round() as usize;
    Some(round1(sorted[idx.min(sorted.len() - 1)]))
}

fn compute_stats(
    local_win: &VecDeque<Option<f64>>,
    wan_win: &VecDeque<Option<f64>>,
    gw_quiet: bool,
) -> Stats {
    let mut local_vals: Vec<f64> = local_win.iter().flatten().copied().collect();
    local_vals.sort_by(|a, b| a.total_cmp(b));
    let local_ms = if gw_quiet {
        None
    } else {
        percentile(&local_vals, 0.5)
    };
    let local_sent = local_win.len();
    let local_lost = local_win.iter().filter(|x| x.is_none()).count();
    let local_loss_pct = if gw_quiet || local_sent == 0 {
        0.0
    } else {
        round1(local_lost as f64 * 100.0 / local_sent as f64)
    };

    let mut total_vals: Vec<f64> = wan_win.iter().flatten().copied().collect();
    total_vals.sort_by(|a, b| a.total_cmp(b));
    let total_ms = percentile(&total_vals, 0.5);
    let p95_ms = percentile(&total_vals, 0.95);
    let sent = wan_win.len();
    let lost = wan_win.iter().filter(|x| x.is_none()).count();
    let loss_pct = if sent == 0 {
        0.0
    } else {
        round1(lost as f64 * 100.0 / sent as f64)
    };

    // Mean absolute difference between consecutive successful WAN replies.
    let mut diffs = Vec::new();
    let mut prev: Option<f64> = None;
    for s in wan_win {
        if let Some(v) = s {
            if let Some(p) = prev {
                diffs.push((v - p).abs());
            }
            prev = Some(*v);
        }
    }
    let jitter_ms = if diffs.is_empty() {
        None
    } else {
        Some(round1(diffs.iter().sum::<f64>() / diffs.len() as f64))
    };

    let wan_ms = match (total_ms, local_ms) {
        (Some(t), Some(l)) => Some(round1((t - l).max(0.0))),
        (Some(t), None) => Some(t),
        _ => None,
    };

    Stats {
        local_ms,
        wan_ms,
        total_ms,
        p95_ms,
        jitter_ms,
        loss_pct,
        local_loss_pct,
        local_lost: if gw_quiet { 0 } else { local_lost },
        lost,
        sent,
        gw_quiet,
    }
}

/// Single source of truth for (net_state, severity) so color, speed dial, and status always agree.
/// severity: "good" (green / high dial), "warn" (amber / mid dial), "bad" (red / low dial), "down" (red / fault icon).
fn classify_state(
    link: &LinkInfo,
    stats: &Stats,
    local_miss_streak: u32,
    wan_miss_streak: u32,
) -> (&'static str, &'static str) {
    if link.kind == "none" {
        return ("no-link", "down");
    }
    if wan_miss_streak >= 3 {
        if !stats.gw_quiet && local_miss_streak >= 3 && link.gateway.is_some() {
            return ("offline-local", "down");
        }
        return ("offline-wan", "down");
    }
    if link.captive {
        return ("captive", "warn");
    }

    let local_severe = !stats.gw_quiet
        && ((stats.local_lost >= 5 && stats.local_loss_pct >= 8.0)
            || stats.local_ms.is_some_and(|m| m >= 60.0));
    if local_severe {
        return ("degraded-local", "bad");
    }

    let wan_severe = (stats.lost >= 5 && stats.loss_pct >= 8.0)
        || stats.total_ms.is_some_and(|m| m >= 180.0);
    if wan_severe {
        return ("degraded-wan", "bad");
    }

    let weak_wifi = link.signal_dbm.is_some_and(|d| d <= -75);
    let local_warn = !stats.gw_quiet
        && ((stats.local_lost >= 2 && stats.local_loss_pct >= 3.0)
            || stats.local_ms.is_some_and(|m| m >= 25.0)
            || (weak_wifi && stats.local_ms.is_some_and(|m| m >= 15.0)));
    if local_warn {
        return ("degraded-local", "warn");
    }

    let wan_warn = (stats.lost >= 2 && stats.loss_pct >= 3.0)
        || stats.total_ms.is_some_and(|m| m >= 80.0);
    if wan_warn {
        return ("degraded-wan", "warn");
    }

    ("online", "good")
}

fn send_notify(title: &str, body: &str) {
    let ok = Command::new("omarchy-notification-send")
        .args([title, body])
        .status()
        .map(|s| s.success())
        .unwrap_or(false);
    if !ok {
        let _ = Command::new("notify-send").args([title, body]).status();
    }
}

fn spawn_speedtest(shared: Arc<Mutex<SpeedShared>>, idle_rtt: Option<f64>) {
    {
        let mut guard = shared.lock().unwrap();
        if guard.result.running {
            return;
        }
        guard.result.running = true;
        guard.result.error = None;
        guard.idle_rtt = idle_rtt;
        guard.loaded_rtts.clear();
    }

    thread::spawn(move || {
        let mut res = speed::run_burst();
        let mut guard = shared.lock().unwrap();
        if let Some(idle) = guard.idle_rtt {
            if !guard.loaded_rtts.is_empty() {
                let mut sorted = guard.loaded_rtts.clone();
                sorted.sort_by(|a, b| a.total_cmp(b));
                if let Some(loaded) = percentile(&sorted, 0.75) {
                    res.loaded_delta_ms = Some(round1((loaded - idle).max(0.0)));
                }
            }
        }
        guard.result = res;
    });
}

struct DropTracker {
    events: VecDeque<DropEvent>,
    active_kind: Option<String>,
    active_started: u64,
    notified: bool,
}

impl DropTracker {
    fn new() -> Self {
        Self {
            events: VecDeque::new(),
            active_kind: None,
            active_started: 0,
            notified: false,
        }
    }

    fn update(&mut self, now: u64, net_state: &str, loss_pct: f64, notify: bool) {
        // Prune events older than 24 h.
        while let Some(back) = self.events.back() {
            if !back.ongoing && now.saturating_sub(back.started_at) > DROPS_TTL_S {
                self.events.pop_back();
            } else {
                break;
            }
        }

        let wanted = match net_state {
            "offline-local" => Some(("router", "Router unreachable".to_string())),
            "offline-wan" => Some(("isp", "ISP unreachable (router OK)".to_string())),
            "degraded-wan" if loss_pct >= 5.0 => {
                Some(("loss", format!("ISP packet loss ({loss_pct:.0}%)")))
            }
            _ => None,
        };

        match (self.active_kind.clone(), wanted) {
            (None, Some((kind, summary))) => {
                self.active_kind = Some(kind.to_string());
                self.active_started = now;
                self.notified = false;
                self.events.push_front(DropEvent {
                    started_at: now,
                    duration_s: 0,
                    ongoing: true,
                    kind: kind.to_string(),
                    summary,
                });
                self.events.truncate(DROPS_MAX);
            }
            (Some(cur), Some((kind, summary))) if cur == kind => {
                let dur = now.saturating_sub(self.active_started);
                if let Some(front) = self.events.front_mut() {
                    front.duration_s = dur;
                    front.summary = summary.clone();
                }
                if notify && !self.notified && (kind == "isp" || kind == "router") && dur >= NOTIFY_AFTER_S {
                    self.notified = true;
                    let title = if kind == "router" { "Router unreachable" } else { "No internet" };
                    send_notify(title, &summary);
                }
            }
            (Some(prev_kind), next) => {
                // Close previous event
                let dur = now.saturating_sub(self.active_started);
                if let Some(front) = self.events.front_mut() {
                    front.ongoing = false;
                    front.duration_s = dur.max(1);
                }
                if notify && self.notified && next.is_none() {
                    let title = if prev_kind == "router" {
                        "Local network recovered"
                    } else {
                        "Internet recovered"
                    };
                    send_notify(title, &format!("Back online after {dur}s"));
                }
                self.active_kind = None;
                self.notified = false;
                if let Some((kind, summary)) = next {
                    self.active_kind = Some(kind.to_string());
                    self.active_started = now;
                    self.events.push_front(DropEvent {
                        started_at: now,
                        duration_s: 0,
                        ongoing: true,
                        kind: kind.to_string(),
                        summary,
                    });
                    self.events.truncate(DROPS_MAX);
                }
            }
            (None, None) => {}
        }
    }

    fn down_seconds(&self, now: u64, net_state: &str) -> u64 {
        if (net_state == "offline-local" || net_state == "offline-wan") && self.active_kind.is_some() {
            now.saturating_sub(self.active_started)
        } else {
            0
        }
    }

    fn reset_after_sleep(&mut self) {
        if let Some(front) = self.events.front_mut() {
            front.ongoing = false;
        }
        self.active_kind = None;
        self.notified = false;
    }
}

fn main() {
    let config = Arc::new(Mutex::new(Config::default()));
    let speed_shared = Arc::new(Mutex::new(SpeedShared::default()));
    let speed_trigger = Arc::new(AtomicBool::new(false));
    let stop = Arc::new(AtomicBool::new(false));

    // Stdin reader thread: receives "speedtest" or "config {...}" from Service.qml; stops daemon on EOF.
    {
        let cfg = Arc::clone(&config);
        let trig = Arc::clone(&speed_trigger);
        let stop_flag = Arc::clone(&stop);
        thread::spawn(move || {
            let stdin = io::stdin();
            for line in stdin.lock().lines() {
                let Ok(line) = line else {
                    break;
                };
                let trimmed = line.trim();
                if trimmed == "speedtest" {
                    trig.store(true, Ordering::SeqCst);
                } else if let Some(rest) = trimmed.strip_prefix("config ") {
                    if let Ok(cmd) = serde_json::from_str::<ConfigCmd>(rest) {
                        let mut g = cfg.lock().unwrap();
                        if let Some(a) = cmd.anchor {
                            if let Ok(ip) = a.trim().parse::<Ipv4Addr>() {
                                g.anchor = ip;
                            }
                        }
                        if let Some(n) = cmd.notify {
                            g.notify = n;
                        }
                    }
                }
            }
            stop_flag.store(true, Ordering::SeqCst);
        });
    }

    let mut pinger = match Pinger::new() {
        Ok(p) => p,
        Err(e) => {
            eprintln!("netd: failed to open ICMP socket: {e}");
            std::process::exit(1);
        }
    };

    let mut local_win: VecDeque<Option<f64>> = VecDeque::with_capacity(WINDOW_SAMPLES);
    let mut wan_win: VecDeque<Option<f64>> = VecDeque::with_capacity(WINDOW_SAMPLES);
    let mut history: VecDeque<(Option<f64>, Option<f64>, u8, u64, u64)> = VecDeque::with_capacity(RING_BUCKETS);
    let mut live_bars: VecDeque<(Option<f64>, Option<f64>, u8, u64, u64)> = VecDeque::with_capacity(LIVE_BARS);

    let mut bucket_local: Vec<f64> = Vec::new();
    let mut bucket_wan: Vec<f64> = Vec::new();
    let mut bucket_lost: u8 = 0;
    let mut bucket_rx_bytes: u64 = 0;
    let mut bucket_tx_bytes: u64 = 0;
    let mut bucket_dt_s: f64 = 0.0;
    let mut bucket_ticks: usize = 0;

    let mut local_miss_streak: u32 = 0;
    let mut wan_miss_streak: u32 = 0;
    let mut gw_quiet = false;

    let mut link_info = LinkInfo::default();
    let mut gw_ip: Option<Ipv4Addr> = None;
    let mut last_link_probe = Instant::now() - Duration::from_secs(10);
    let mut net_identity = String::new();
    let mut cached_metered = (false, false);
    let mut retry_win: VecDeque<(u64, u64)> = VecDeque::with_capacity(20); // ~60 s @ 3 s cadence
    let captive_flag = Arc::new(AtomicBool::new(false));
    let captive_busy = Arc::new(AtomicBool::new(false));
    let mut last_captive_check = Instant::now() - Duration::from_secs(60);

    let mut last_iface = String::new();
    let mut last_counters: Option<(Instant, u64, u64)> = None;
    let mut rate_win: VecDeque<(u64, u64)> = VecDeque::with_capacity(3);
    let mut rx_peak_mbps = 0.0_f64;
    let mut tx_peak_mbps = 0.0_f64;

    let mut drops = DropTracker::new();
    let mut last_wall = unix_now();
    let stdout = io::stdout();

    while !stop.load(Ordering::Relaxed) {
        let tick_start = Instant::now();
        let now = unix_now();
        let cfg = config.lock().unwrap().clone();

        // Detect suspend/resume jump (> 10 s wall gap): avoid false outage or counter spikes.
        if now.saturating_sub(last_wall) > 10 {
            local_miss_streak = 0;
            wan_miss_streak = 0;
            last_counters = None;
            rate_win.clear();
            bucket_rx_bytes = 0;
            bucket_tx_bytes = 0;
            bucket_dt_s = 0.0;
            drops.reset_after_sleep();
            last_link_probe = Instant::now() - Duration::from_secs(10);
        }
        last_wall = now;

        // Refresh route & Wi-Fi info every 3 s (or immediately on start/wake).
        if last_link_probe.elapsed() >= Duration::from_secs(3) {
            let (mut info, gw) = probe_link(cfg.anchor);
            if info.iface != last_iface {
                last_iface = info.iface.clone();
                last_counters = None;
                rate_win.clear();
                local_win.clear();
                wan_win.clear();
                local_miss_streak = 0;
                wan_miss_streak = 0;
                gw_quiet = false;
            }
            let id = format!(
                "{}|{}|{}",
                info.iface,
                info.ssid.as_deref().unwrap_or(""),
                info.gateway.as_deref().unwrap_or("")
            );
            let network_changed = id != net_identity;
            if network_changed {
                net_identity = id;
                retry_win.clear();
                cached_metered = if info.kind == "none" {
                    (false, false)
                } else {
                    probe_metered(&info.iface, gw)
                };
                captive_flag.store(false, Ordering::Relaxed);
            }
            info.metered = cached_metered.0;
            info.hotspot = cached_metered.1;
            info.proxy = detect_proxy();
            info.captive = captive_flag.load(Ordering::Relaxed);

            if info.kind == "wifi" {
                if let Some((pkts, ret)) = probe_station_tx(&info.iface) {
                    if retry_win.back().is_some_and(|&(p, r)| pkts < p || ret < r) {
                        retry_win.clear();
                    }
                    if retry_win.len() == 20 {
                        retry_win.pop_front();
                    }
                    retry_win.push_back((pkts, ret));
                    let (base_p, base_r) = retry_win.front().copied().unwrap_or((0, 0));
                    let dp = pkts.saturating_sub(base_p);
                    let dr = ret.saturating_sub(base_r);
                    info.tx_retries_pct = if dp >= 20 {
                        Some(round1((dr as f64 * 100.0 / dp as f64).min(100.0)))
                    } else if pkts > 0 {
                        Some(round1((ret as f64 * 100.0 / pkts as f64).min(100.0)))
                    } else {
                        None
                    };
                }
            }

            // Check captive portal once on network join, and every 30 s only while currently gated.
            let should_check_captive = info.kind != "none"
                && (network_changed
                    || (info.captive && last_captive_check.elapsed() >= Duration::from_secs(30)));
            if should_check_captive && !captive_busy.swap(true, Ordering::SeqCst) {
                last_captive_check = Instant::now();
                let flag = Arc::clone(&captive_flag);
                let busy = Arc::clone(&captive_busy);
                thread::spawn(move || {
                    flag.store(check_captive(), Ordering::Relaxed);
                    busy.store(false, Ordering::SeqCst);
                });
            }

            link_info = info;
            gw_ip = gw;
            last_link_probe = Instant::now();
        } else {
            link_info.captive = captive_flag.load(Ordering::Relaxed);
        }

        // 1. Local gateway ping
        let local_rtt = gw_ip.and_then(|gw| pinger.ping(gw, Duration::from_millis(300)));
        if gw_ip.is_some() {
            if local_rtt.is_some() {
                local_miss_streak = 0;
                gw_quiet = false;
            } else {
                local_miss_streak = local_miss_streak.saturating_add(1);
            }
            if local_win.len() == WINDOW_SAMPLES {
                local_win.pop_front();
            }
            local_win.push_back(local_rtt);
        }

        // 2. WAN ping (with failover check to 9.9.9.9 only when primary misses >= 3)
        let mut failover_used = false;
        let wan_rtt = if link_info.kind == "none" {
            None
        } else {
            let primary = pinger.ping(cfg.anchor, Duration::from_millis(450));
            if primary.is_some() {
                wan_miss_streak = 0;
                primary
            } else if wan_miss_streak >= 2 && cfg.anchor != FALLBACK_ANCHOR {
                let fb = pinger.ping(FALLBACK_ANCHOR, Duration::from_millis(450));
                if fb.is_some() {
                    failover_used = true;
                    wan_miss_streak = 0;
                    fb
                } else {
                    wan_miss_streak = wan_miss_streak.saturating_add(1);
                    None
                }
            } else {
                wan_miss_streak = wan_miss_streak.saturating_add(1);
                None
            }
        };

        if link_info.kind != "none" {
            if wan_win.len() == WINDOW_SAMPLES {
                wan_win.pop_front();
            }
            wan_win.push_back(wan_rtt);
            if local_miss_streak >= 3 && wan_rtt.is_some() {
                gw_quiet = true;
            }
        }

        // Record loaded latency if manual speedtest is currently running.
        if let Some(rtt) = wan_rtt {
            let mut g = speed_shared.lock().unwrap();
            if g.result.running {
                g.loaded_rtts.push(rtt);
            }
        }

        // 3. Throughput from /sys/class/net/<iface>/statistics
        let mut tick_rx_bps: u64 = 0;
        let mut tick_tx_bps: u64 = 0;
        if let Some((rx, tx)) = read_counters(&link_info.iface) {
            let sample_at = Instant::now();
            if let Some((prev_at, prev_rx, prev_tx)) = last_counters {
                let dt = sample_at.duration_since(prev_at).as_secs_f64();
                if dt >= 0.2 && rx >= prev_rx && tx >= prev_tx {
                    let drx = rx - prev_rx;
                    let dtx = tx - prev_tx;
                    bucket_rx_bytes = bucket_rx_bytes.saturating_add(drx);
                    bucket_tx_bytes = bucket_tx_bytes.saturating_add(dtx);
                    bucket_dt_s += dt;
                    tick_rx_bps = (drx as f64 / dt) as u64;
                    tick_tx_bps = (dtx as f64 / dt) as u64;
                    if rate_win.len() == 3 {
                        rate_win.pop_front();
                    }
                    rate_win.push_back((tick_rx_bps, tick_tx_bps));
                    rx_peak_mbps = rx_peak_mbps.max(round1(tick_rx_bps as f64 * 8.0 / 1_000_000.0));
                    tx_peak_mbps = tx_peak_mbps.max(round1(tick_tx_bps as f64 * 8.0 / 1_000_000.0));
                }
            }
            last_counters = Some((sample_at, rx, tx));
        }

        let (rx_bps, tx_bps) = if rate_win.is_empty() {
            (0, 0)
        } else {
            let n = rate_win.len() as u64;
            (
                rate_win.iter().map(|r| r.0).sum::<u64>() / n,
                rate_win.iter().map(|r| r.1).sum::<u64>() / n,
            )
        };

        // 4. Stats, live 1s bar + 10s history bucket, state & drop log
        let stats = compute_stats(&local_win, &wan_win, gw_quiet);
        let tick_wan_only = wan_rtt.map(|w| local_rtt.map(|l| round1((w - l).max(0.0))).unwrap_or(w));
        let tick_lost: u8 = if wan_rtt.is_none() && link_info.kind != "none" { 1 } else { 0 };
        if live_bars.len() == LIVE_BARS {
            live_bars.pop_front();
        }
        live_bars.push_back((
            if gw_quiet { None } else { local_rtt },
            tick_wan_only,
            tick_lost,
            tick_rx_bps,
            tick_tx_bps,
        ));

        if let Some(l) = local_rtt {
            bucket_local.push(l);
        }
        if let Some(w) = tick_wan_only {
            bucket_wan.push(w);
        } else if tick_lost == 1 {
            bucket_lost = 1;
        }
        bucket_ticks += 1;
        if bucket_ticks >= BUCKET_SECS {
            bucket_local.sort_by(|a, b| a.total_cmp(b));
            bucket_wan.sort_by(|a, b| a.total_cmp(b));
            let bl = if gw_quiet { None } else { percentile(&bucket_local, 0.5) };
            let bw = percentile(&bucket_wan, 0.5);
            let avg_rx_bps = if bucket_dt_s > 0.0 {
                (bucket_rx_bytes as f64 / bucket_dt_s).round() as u64
            } else {
                0
            };
            let avg_tx_bps = if bucket_dt_s > 0.0 {
                (bucket_tx_bytes as f64 / bucket_dt_s).round() as u64
            } else {
                0
            };
            if history.len() == RING_BUCKETS {
                history.pop_front();
            }
            history.push_back((bl, bw, bucket_lost, avg_rx_bps, avg_tx_bps));
            bucket_local.clear();
            bucket_wan.clear();
            bucket_lost = 0;
            bucket_rx_bytes = 0;
            bucket_tx_bytes = 0;
            bucket_dt_s = 0.0;
            bucket_ticks = 0;
        }

        let (net_state, severity) = classify_state(&link_info, &stats, local_miss_streak, wan_miss_streak);
        drops.update(now, net_state, stats.loss_pct, cfg.notify);

        // Trigger on-demand speed test if requested via stdin and we're online.
        if speed_trigger.swap(false, Ordering::SeqCst)
            && !net_state.starts_with("offline")
            && net_state != "no-link"
        {
            spawn_speedtest(Arc::clone(&speed_shared), stats.total_ms);
        }

        let speed_snapshot = speed_shared.lock().unwrap().result.clone();
        let snap = Snapshot {
            t: now,
            net_state: net_state.to_string(),
            severity: severity.to_string(),
            down_s: drops.down_seconds(now, net_state),
            anchor: cfg.anchor.to_string(),
            failover_used,
            link: link_info.clone(),
            stats,
            throughput: Throughput {
                rx_bps,
                tx_bps,
                rx_peak_mbps,
                tx_peak_mbps,
            },
            history: history.iter().copied().collect(),
            live_bars: live_bars.iter().copied().collect(),
            drops: drops.events.iter().cloned().collect(),
            speed: speed_snapshot,
        };

        if let Ok(json) = serde_json::to_string(&snap) {
            let mut out = stdout.lock();
            if writeln!(out, "{json}").is_err() || out.flush().is_err() {
                break;
            }
        }

        let elapsed = tick_start.elapsed();
        if let Some(wait) = Duration::from_secs(1).checked_sub(elapsed) {
            thread::sleep(wait);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_proc_route_and_picks_lowest_metric() {
        let sample = "\
Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT
wlp0s20f3\t00000000\t0100650A\t0003\t0\t0\t600\t00000000\t0\t0\t0
eth0\t00000000\t0101A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0
wlp0s20f3\t0000650A\t00000000\t0001\t0\t0\t600\t00FCFFFF\t0\t0\t0
";
        let routes = link::parse_proc_route(sample);
        assert_eq!(routes.len(), 2);
        assert_eq!(routes[0].0, "eth0");
        assert_eq!(routes[0].1, Ipv4Addr::new(192, 168, 1, 1));
        assert_eq!(routes[1].0, "wlp0s20f3");
        assert_eq!(routes[1].1, Ipv4Addr::new(10, 101, 0, 1));
    }

    #[test]
    fn parses_iw_link_fields() {
        let sample = "\
Connected to 04:f0:21:1b:79:5b (on wlp0s20f3)
\tSSID: EurostarTrainsWiFi
\tfreq: 5220.0
\tsignal: -48 dBm
\trx bitrate: 324.0 MBit/s VHT-MCS 8 40MHz VHT-NSS 2
\ttx bitrate: 400.0 MBit/s VHT-MCS 9 40MHz short GI VHT-NSS 2
";
        let mut info = LinkInfo::default();
        link::parse_iw_link(sample, &mut info);
        assert_eq!(info.ssid.as_deref(), Some("EurostarTrainsWiFi"));
        assert_eq!(info.band.as_deref(), Some("5 GHz"));
        assert_eq!(info.channel, Some(44));
        assert_eq!(info.signal_dbm, Some(-48));
        assert_eq!(info.rate_mbps, Some(400));
        assert_eq!(info.width_mhz, Some(40));
    }

    #[test]
    fn computes_two_leg_stats_and_jitter() {
        let local = VecDeque::from([Some(2.0), Some(3.0), Some(2.5), Some(2.5)]);
        let wan = VecDeque::from([Some(12.0), Some(14.0), None, Some(12.0)]);
        let st = compute_stats(&local, &wan, false);
        assert_eq!(st.local_ms, Some(2.5));
        assert_eq!(st.total_ms, Some(12.0));
        assert_eq!(st.wan_ms, Some(9.5));
        assert_eq!(st.loss_pct, 25.0);
        assert_eq!(st.jitter_ms, Some(2.0));
    }

    #[test]
    fn classifies_router_vs_isp_faults() {
        let wifi = LinkInfo {
            kind: "wifi".into(),
            gateway: Some("192.168.1.1".into()),
            signal_dbm: Some(-52),
            ..LinkInfo::default()
        };
        let ok = Stats {
            local_ms: Some(2.5),
            wan_ms: Some(9.5),
            total_ms: Some(12.0),
            p95_ms: Some(18.0),
            jitter_ms: Some(1.5),
            loss_pct: 0.0,
            local_loss_pct: 0.0,
            local_lost: 0,
            lost: 0,
            sent: 60,
            gw_quiet: false,
        };
        assert_eq!(classify_state(&wifi, &ok, 0, 0), ("online", "good"));
        assert_eq!(classify_state(&wifi, &ok, 0, 3), ("offline-wan", "down"));
        assert_eq!(classify_state(&wifi, &ok, 3, 3), ("offline-local", "down"));

        let warn_local = Stats { local_ms: Some(42.0), ..ok.clone() };
        assert_eq!(classify_state(&wifi, &warn_local, 0, 0), ("degraded-local", "warn"));

        let bad_local = Stats { local_ms: Some(75.0), ..ok.clone() };
        assert_eq!(classify_state(&wifi, &bad_local, 0, 0), ("degraded-local", "bad"));

        let single_drop = Stats { lost: 1, sent: 2, loss_pct: 50.0, ..ok.clone() };
        assert_eq!(classify_state(&wifi, &single_drop, 0, 0), ("online", "good"));

        let warn_wan = Stats { lost: 3, loss_pct: 5.0, ..ok.clone() };
        assert_eq!(classify_state(&wifi, &warn_wan, 0, 0), ("degraded-wan", "warn"));

        let bad_wan_drops = Stats { lost: 6, loss_pct: 10.0, ..ok.clone() };
        assert_eq!(classify_state(&wifi, &bad_wan_drops, 0, 0), ("degraded-wan", "bad"));

        let bad_wan_lag = Stats { total_ms: Some(210.0), ..ok.clone() };
        assert_eq!(classify_state(&wifi, &bad_wan_lag, 0, 0), ("degraded-wan", "bad"));

        let gated = LinkInfo { captive: true, ..wifi };
        assert_eq!(classify_state(&gated, &ok, 0, 0), ("captive", "warn"));
    }

    #[test]
    fn parses_metered_and_proxy() {
        assert_eq!(link::parse_nm_metered("GENERAL.METERED:yes (guessed)\n"), (true, true));
        assert_eq!(link::parse_nm_metered("GENERAL.METERED:yes\n"), (true, false));
        assert_eq!(link::parse_nm_metered("GENERAL.METERED:no (guessed)\n"), (false, false));

        assert_eq!(
            link::parse_proxy_url("http://user:secret@proxy.corp.local:8080/"),
            Some("proxy.corp.local:8080".to_string())
        );
        assert_eq!(link::parse_proxy_url("  "), None);

        let station = "\ttx packets:\t73630\n\ttx retries:\t5111\n\ttx failed:\t0\n";
        assert_eq!(link::parse_station_tx(station), Some((73630, 5111)));
    }
}
