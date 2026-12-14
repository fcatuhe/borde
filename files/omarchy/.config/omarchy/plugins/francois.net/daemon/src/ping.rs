use std::io;
use std::mem::{size_of, zeroed};
use std::net::Ipv4Addr;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::time::{Duration, Instant};

const ICMP_ECHO: u8 = 8;
const ICMP_ECHOREPLY: u8 = 0;

/// Unprivileged IPv4 ICMP Echo pinger (uses Linux SOCK_DGRAM + IPPROTO_ICMP).
pub struct Pinger {
    fd: OwnedFd,
    seq: u16,
}

impl Pinger {
    pub fn new() -> io::Result<Self> {
        // SAFETY: standard POSIX socket call.
        let raw = unsafe {
            libc::socket(
                libc::AF_INET,
                libc::SOCK_DGRAM | libc::SOCK_CLOEXEC,
                libc::IPPROTO_ICMP,
            )
        };
        if raw < 0 {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: raw is a valid freshly-created file descriptor.
        let fd = unsafe { OwnedFd::from_raw_fd(raw) };
        Ok(Self { fd, seq: 0 })
    }

    /// Send one ICMP echo request and wait up to `timeout` for its matching reply.
    /// Returns `Some(rtt_ms)` on reply, `None` on timeout or send/recv error.
    pub fn ping(&mut self, target: Ipv4Addr, timeout: Duration) -> Option<f64> {
        self.seq = self.seq.wrapping_add(1);
        let seq = self.seq;

        let mut pkt = [0u8; 32];
        pkt[0] = ICMP_ECHO;
        pkt[6..8].copy_from_slice(&seq.to_be_bytes());
        for (i, b) in pkt[8..].iter_mut().enumerate() {
            *b = (i as u8).wrapping_mul(17);
        }

        let mut addr: libc::sockaddr_in = unsafe { zeroed() };
        addr.sin_family = libc::AF_INET as libc::sa_family_t;
        addr.sin_addr.s_addr = u32::from_ne_bytes(target.octets());

        let sent_at = Instant::now();
        // SAFETY: addr and pkt are valid buffers matching their lengths.
        let n = unsafe {
            libc::sendto(
                self.fd.as_raw_fd(),
                pkt.as_ptr().cast(),
                pkt.len(),
                0,
                (&addr as *const libc::sockaddr_in).cast(),
                size_of::<libc::sockaddr_in>() as libc::socklen_t,
            )
        };
        if n < 0 {
            return None;
        }

        let deadline = sent_at + timeout;
        let mut buf = [0u8; 128];

        loop {
            let Some(rem) = deadline.checked_duration_since(Instant::now()) else {
                return None;
            };
            let tv = libc::timeval {
                tv_sec: rem.as_secs() as libc::time_t,
                tv_usec: rem.subsec_micros().max(1000) as libc::suseconds_t,
            };
            // SAFETY: setting SO_RCVTIMEO with a valid timeval.
            unsafe {
                libc::setsockopt(
                    self.fd.as_raw_fd(),
                    libc::SOL_SOCKET,
                    libc::SO_RCVTIMEO,
                    (&tv as *const libc::timeval).cast(),
                    size_of::<libc::timeval>() as libc::socklen_t,
                );
            }

            let mut from: libc::sockaddr_in = unsafe { zeroed() };
            let mut from_len = size_of::<libc::sockaddr_in>() as libc::socklen_t;
            // SAFETY: buf and from are valid writable buffers.
            let r = unsafe {
                libc::recvfrom(
                    self.fd.as_raw_fd(),
                    buf.as_mut_ptr().cast(),
                    buf.len(),
                    0,
                    (&mut from as *mut libc::sockaddr_in).cast(),
                    &mut from_len,
                )
            };
            if r < 8 {
                return None;
            }
            let reply_ip = Ipv4Addr::from(from.sin_addr.s_addr.to_ne_bytes());
            if reply_ip == target
                && buf[0] == ICMP_ECHOREPLY
                && u16::from_be_bytes([buf[6], buf[7]]) == seq
            {
                let ms = sent_at.elapsed().as_secs_f64() * 1000.0;
                return Some((ms * 10.0).round() / 10.0);
            }
        }
    }
}
