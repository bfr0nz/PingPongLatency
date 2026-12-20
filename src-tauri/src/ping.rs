use crate::models::PingSample;
use std::{
    cell::RefCell,
    net::{SocketAddr, ToSocketAddrs},
    ptr::{null, null_mut},
    time::{Duration, Instant},
};
use windows_sys::Win32::{
    Foundation::{GetLastError, HANDLE, INVALID_HANDLE_VALUE},
    NetworkManagement::IpHelper::*,
    Networking::WinSock::{AF_INET6, SOCKADDR_IN6},
};

const TIMEOUT_MS: u32 = 1500;

// Each blocking pool thread owns its handles. Calls on a handle never overlap.
struct Handle(HANDLE);
impl Drop for Handle {
    fn drop(&mut self) {
        unsafe {
            IcmpCloseHandle(self.0);
        }
    }
}
thread_local! {
    static HANDLES: RefCell<[Option<Handle>; 2]> = const { RefCell::new([None, None]) };
}

#[derive(Default)]
pub struct Probe {
    cached: Option<(SocketAddr, Instant)>,
}

impl Probe {
    pub fn run(&mut self, target: &str) -> PingSample {
        let result = self.resolve(target).and_then(echo);
        match result {
            Ok(ms) => PingSample {
                latency_ms: Some(ms as f64),
                success: true,
                error: None,
            },
            Err(error) => PingSample {
                latency_ms: None,
                success: false,
                error: Some(error),
            },
        }
    }

    fn resolve(&mut self, target: &str) -> Result<SocketAddr, String> {
        if let Some((address, time)) = self.cached {
            if time.elapsed() < Duration::from_secs(60) {
                return Ok(address);
            }
        }
        let address = (target, 0)
            .to_socket_addrs()
            .map_err(|err| format!("DNS lookup failed: {err}"))?
            .next()
            .ok_or_else(|| "No address found".to_string())?;
        self.cached = Some((address, Instant::now()));
        Ok(address)
    }
}

fn echo(address: SocketAddr) -> Result<u32, String> {
    HANDLES.with_borrow_mut(|handles| {
        let slot = &mut handles[address.is_ipv6() as usize];
        if slot.is_none() {
            let raw = unsafe {
                if address.is_ipv6() {
                    Icmp6CreateFile()
                } else {
                    IcmpCreateFile()
                }
            };
            if raw == INVALID_HANDLE_VALUE || raw.is_null() {
                return Err(std::io::Error::last_os_error().to_string());
            }
            *slot = Some(Handle(raw));
        }
        let handle = slot.as_ref().unwrap().0;
        let payload = [0x50u8; 32];
        // Aligned space for either reply header, the echoed payload and ICMP errors.
        let mut buffer = [0u64; 64];
        let reply = buffer.as_mut_ptr().cast();
        let size = std::mem::size_of_val(&buffer) as u32;
        let data = payload.as_ptr().cast();
        let len = payload.len() as u16;
        // Both calls are synchronous. All pointers stay valid through the return.
        let count = unsafe {
            match address {
                SocketAddr::V4(addr) => IcmpSendEcho(
                    handle,
                    u32::from_ne_bytes(addr.ip().octets()),
                    data,
                    len,
                    null(),
                    reply,
                    size,
                    TIMEOUT_MS,
                ),
                SocketAddr::V6(addr) => {
                    let source = SOCKADDR_IN6 {
                        sin6_family: AF_INET6,
                        ..Default::default()
                    };
                    let mut dest = source;
                    dest.sin6_addr.u.Byte = addr.ip().octets();
                    dest.Anonymous.sin6_scope_id = addr.scope_id();
                    Icmp6SendEcho2(
                        handle,
                        null_mut(),
                        None,
                        null(),
                        &source,
                        &dest,
                        data,
                        len,
                        null(),
                        reply,
                        size,
                        TIMEOUT_MS,
                    )
                }
            }
        };
        if count == 0 {
            let code = unsafe { GetLastError() };
            if code == 6 {
                *slot = None;
            }
            return Err(message(code));
        }
        // A reply can itself be an ICMP error, e.g. destination unreachable.
        let (status, ms) = unsafe {
            if address.is_ipv6() {
                let r = &*reply.cast::<ICMPV6_ECHO_REPLY_LH>();
                (r.Status, r.RoundTripTime)
            } else {
                let r = &*reply.cast::<ICMP_ECHO_REPLY>();
                (r.Status, r.RoundTripTime)
            }
        };
        if status == IP_SUCCESS {
            Ok(ms)
        } else {
            Err(message(status))
        }
    })
}

fn message(code: u32) -> String {
    match code {
        IP_REQ_TIMED_OUT => "No reply within 1.5 seconds".into(),
        IP_DEST_HOST_UNREACHABLE => "Destination host unreachable".into(),
        IP_DEST_NET_UNREACHABLE => "Network unreachable".into(),
        _ => format!("ICMP error {code}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn loopback() {
        for target in ["127.0.0.1", "::1", "localhost"] {
            let mut probe = Probe::default();
            for _ in 0..3 {
                let sample = probe.run(target);
                assert!(sample.success, "{target}: {sample:?}");
                assert!(sample.latency_ms.is_some());
            }
        }
    }
}
