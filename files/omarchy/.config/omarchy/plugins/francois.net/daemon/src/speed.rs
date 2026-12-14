use serde::Serialize;
use std::io::Write;
use std::process::{Command, Stdio};
use std::time::{SystemTime, UNIX_EPOCH};

const DOWN_URL: &str = "https://speed.cloudflare.com/__down?bytes=25000000";
const UP_URL: &str = "https://speed.cloudflare.com/__up";
const UP_BYTES: usize = 5 * 1024 * 1024; // 5 MB cap, <= 4s

#[derive(Clone, Debug, Default, Serialize)]
pub struct SpeedResult {
    pub running: bool,
    pub down_mbps: Option<f64>,
    pub up_mbps: Option<f64>,
    pub loaded_delta_ms: Option<f64>,
    pub bytes_used: u64,
    pub finished_at: Option<u64>,
    pub error: Option<String>,
}

fn unix_now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn parse_curl_pair(out: &[u8]) -> Option<(f64, u64)> {
    let s = String::from_utf8_lossy(out);
    let mut parts = s.split_whitespace();
    let bytes_per_s: f64 = parts.next()?.parse().ok()?;
    let size_bytes: u64 = parts.next()?.parse::<f64>().ok()? as u64;
    if size_bytes == 0 || bytes_per_s <= 0.0 {
        return None;
    }
    let mbps = (bytes_per_s * 8.0 / 1_000_000.0 * 10.0).round() / 10.0;
    Some((mbps, size_bytes))
}

fn run_download() -> Result<(f64, u64), String> {
    let out = Command::new("curl")
        .args([
            "-sS",
            "--max-time",
            "4",
            "--connect-timeout",
            "3",
            "-o",
            "/dev/null",
            "-w",
            "%{speed_download} %{size_download}",
            DOWN_URL,
        ])
        .output()
        .map_err(|e| format!("curl failed: {e}"))?;
    // Exit code 28 is expected when --max-time stops a slow transfer early; still use measured rate.
    let code = out.status.code().unwrap_or(-1);
    if code != 0 && code != 28 {
        return Err("download failed".into());
    }
    parse_curl_pair(&out.stdout).ok_or_else(|| "no download data".into())
}

fn run_upload() -> Result<(f64, u64), String> {
    let mut child = Command::new("curl")
        .args([
            "-sS",
            "--max-time",
            "4",
            "--connect-timeout",
            "3",
            "-X",
            "POST",
            "--data-binary",
            "@-",
            "-o",
            "/dev/null",
            "-w",
            "%{speed_upload} %{size_upload}",
            UP_URL,
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| format!("curl failed: {e}"))?;

    if let Some(mut stdin) = child.stdin.take() {
        let chunk = [0u8; 64 * 1024];
        let mut left = UP_BYTES;
        while left > 0 {
            let n = left.min(chunk.len());
            if stdin.write_all(&chunk[..n]).is_err() {
                break;
            }
            left -= n;
        }
    }

    let out = child.wait_with_output().map_err(|e| format!("curl wait: {e}"))?;
    let code = out.status.code().unwrap_or(-1);
    if code != 0 && code != 28 {
        return Err("upload failed".into());
    }
    parse_curl_pair(&out.stdout).ok_or_else(|| "no upload data".into())
}

/// Runs a lightweight Cloudflare download+upload burst (<= 30 MB, ~2–8 s).
pub fn run_burst() -> SpeedResult {
    let mut res = SpeedResult {
        running: false,
        finished_at: Some(unix_now()),
        ..SpeedResult::default()
    };

    match run_download() {
        Ok((mbps, bytes)) => {
            res.down_mbps = Some(mbps);
            res.bytes_used += bytes;
        }
        Err(e) => {
            res.error = Some(e);
            return res;
        }
    }

    if let Ok((mbps, bytes)) = run_upload() {
        res.up_mbps = Some(mbps);
        res.bytes_used += bytes;
    }

    res
}
