//! PH8: a phone stand-in for the end-to-end checks (scripts/test_phone_gateway.sh).
//!
//!     phone_pair <noon://pair#… link> --key <path> [--relay-root <der>] [--pair]
//!                [--say <line>]… [--lines <n>]
//!
//! It reads a version-3 pairing link, makes its key (or reads it from `--key`),
//! dials the Mac by its endpoint ID, presents the secret with `--pair`, sends each
//! `--say` line, and prints `LINE <text>` for each line it gets until it has
//! `--lines` of them. A connection the Mac closes prints `CLOSED <code> <reason>`
//! and exits 3.

use std::{net::SocketAddr, time::Duration};

use anyhow::{anyhow, bail, Context, Result};
use base64::{engine::general_purpose, Engine};
use noon_link::{bind, dial, mac_address, LinkConfig};
use serde::Deserialize;

#[derive(Deserialize)]
struct Link {
    v: u32,
    endpoint: String,
    relay: Option<String>,
    addrs: Vec<String>,
    secret: String,
}

#[tokio::main]
async fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let link = args.next().context("a pairing link")?;
    let (mut key_path, mut root, mut pair, mut say, mut lines) =
        (None, None, false, Vec::new(), 1usize);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--key" => key_path = args.next(),
            "--relay-root" => root = args.next(),
            "--pair" => pair = true,
            "--say" => say.push(args.next().context("--say needs a line")?),
            "--lines" => lines = args.next().context("--lines needs a number")?.parse()?,
            other => bail!("unknown option {other}"),
        }
    }
    let fragment = link
        .strip_prefix("noon://pair#")
        .context("not a noon://pair# link")?;
    let json = general_purpose::URL_SAFE_NO_PAD.decode(fragment)?;
    let link: Link = serde_json::from_slice(&json)?;
    if link.v != 3 {
        bail!("not a version 3 link");
    }
    let key_path = key_path.context("--key")?;
    let key: [u8; 32] = match std::fs::read(&key_path) {
        Ok(bytes) => bytes.try_into().map_err(|_| anyhow!("a key is 32 bytes"))?,
        Err(_) => {
            let key: [u8; 32] = rand::random();
            std::fs::write(&key_path, key)?;
            key
        }
    };
    let relay: Option<noon_link::Relay> = link.relay.as_deref().map(str::parse).transpose()?;
    let config = LinkConfig {
        relay: relay.clone(),
        relay_only: false,
        relay_roots_der: root.map(std::fs::read).transpose()?.into_iter().collect(),
    };
    let phone = bind(key, &config, false).await?;
    let addrs: Vec<SocketAddr> = link.addrs.iter().filter_map(|a| a.parse().ok()).collect();
    let (conn, mut send, mut recv) = dial(
        &phone,
        mac_address(link.endpoint.parse()?, relay.map(|r| r.url), &addrs),
        Duration::from_secs(20),
    )
    .await?;
    if pair {
        let line = serde_json::json!({"type": "pair", "secret": link.secret});
        send.write_all(format!("{line}\n").as_bytes()).await?;
    }
    for line in &say {
        send.write_all(format!("{line}\n").as_bytes()).await?;
    }
    let mut got = 0;
    let mut line = Vec::new();
    let mut byte = [0u8; 1];
    while got < lines {
        match tokio::time::timeout(Duration::from_secs(20), recv.read_exact(&mut byte)).await {
            Err(_) => bail!("no line in 20 s"),
            Ok(Err(_)) => {
                let why = conn.close_reason();
                match why {
                    Some(iroh::endpoint::ConnectionError::ApplicationClosed(close)) => println!(
                        "CLOSED {} {}",
                        close.error_code.into_inner(),
                        String::from_utf8_lossy(&close.reason)
                    ),
                    other => println!("CLOSED 0 {other:?}"),
                }
                std::process::exit(3);
            }
            Ok(Ok(())) if byte[0] == b'\n' => {
                println!("LINE {}", String::from_utf8_lossy(&line));
                line.clear();
                got += 1;
            }
            Ok(Ok(())) => line.push(byte[0]),
        }
    }
    conn.close(0u8.into(), b"");
    phone.close().await;
    Ok(())
}
