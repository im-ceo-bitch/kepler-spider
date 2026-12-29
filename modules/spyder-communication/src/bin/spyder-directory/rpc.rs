//! Minimal client for the bundled validator's length-delimited loopback RPC.
//! No DNS, redirects, proxy environment, decompression or remote addresses.
use super::{Result, Unavailable};
use std::{
    io::{Read, Write},
    net::{Ipv4Addr, SocketAddr, TcpStream},
    time::{Duration, Instant},
};

pub(super) fn get(port: u16, path: &str, limit: usize, deadline: Instant) -> Result<Vec<u8>> {
    let timeout = || {
        deadline
            .saturating_duration_since(Instant::now())
            .min(Duration::from_secs(2))
    };
    let address = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    let mut socket = TcpStream::connect_timeout(&address, timeout())?;
    socket.set_write_timeout(Some(timeout()))?;
    let request =
        format!("GET {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n");
    socket.write_all(request.as_bytes())?;
    let mut response = Vec::new();
    let mut buf = [0u8; 8192];
    let mut header = None;
    loop {
        socket.set_read_timeout(Some(timeout()))?;
        let n = socket.read(&mut buf)?;
        if n == 0 {
            break;
        }
        response.extend_from_slice(&buf[..n]);
        if header.is_none() {
            header = response
                .windows(4)
                .position(|w| w == b"\r\n\r\n")
                .map(|i| i + 4);
            if header.unwrap_or(response.len()) > 8192 {
                return Err(Unavailable);
            }
        }
        if response.len() > limit + 8192 {
            return Err(Unavailable);
        }
    }
    let offset = header.ok_or(Unavailable)?;
    let mut lines = std::str::from_utf8(&response[..offset - 4])
        .map_err(|_| Unavailable)?
        .split("\r\n");
    if lines.next() != Some("HTTP/1.1 200 OK") {
        return Err(Unavailable);
    }
    let mut length = None;
    let mut json = false;
    for line in lines {
        let (name, value) = line.split_once(':').ok_or(Unavailable)?;
        match name.to_ascii_lowercase().as_str() {
            "transfer-encoding" | "content-encoding" => return Err(Unavailable),
            "content-type" if !json && value.trim() == "application/json" => json = true,
            "content-length" if length.is_none() => {
                length = Some(value.trim().parse::<usize>().map_err(|_| Unavailable)?)
            }
            "content-type" | "content-length" => return Err(Unavailable),
            _ => (),
        }
    }
    let count = response.len() - offset;
    if !json || count == 0 || count > limit || length != Some(count) {
        return Err(Unavailable);
    }
    response.drain(..offset);
    Ok(response)
}
