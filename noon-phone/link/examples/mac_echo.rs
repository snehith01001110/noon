//! PH6: a Mac stand-in for the iOS simulator check. It starts a local relay
//! (or uses n0's public relays with `--public`), echoes what a phone sends,
//! and prints `MAC_ID RELAY_URL ROOT_DER_PATH` once it's reachable. It exits
//! when its standard input closes.

#[path = "../tests/common/mod.rs"]
mod common;

use std::io::Read;

use anyhow::Result;
use iroh::{RelayMode, RelayUrl};
use noon_link::{bind, LinkConfig};

#[tokio::main]
async fn main() -> Result<()> {
    let public = std::env::args().any(|a| a == "--public");
    let (config, _server, root_path) = if public {
        let relays: Vec<RelayUrl> = RelayMode::Default.relay_map().urls();
        (
            LinkConfig {
                relays,
                ..LinkConfig::default()
            },
            None,
            String::new(),
        )
    } else {
        let (url, root, server) = common::local_relay().await?;
        let path = std::env::temp_dir().join(format!("noon-link-root-{}.der", std::process::id()));
        std::fs::write(&path, &root)?;
        let config = LinkConfig {
            relays: vec![url],
            relay_only: false,
            relay_roots_der: vec![root],
        };
        (config, Some(server), path.display().to_string())
    };
    let mac = bind(rand::random(), &config, true).await?;
    mac.online().await;
    let relay = mac
        .addr()
        .relay_urls()
        .next()
        .map(|u| u.to_string())
        .unwrap_or_default();
    println!("{} {} {}", mac.id(), relay, root_path);
    let accept = mac.clone();
    tokio::spawn(async move {
        while let Some(incoming) = accept.accept().await {
            tokio::spawn(async move {
                let Ok(conn) = incoming.await else { return };
                let Ok((mut send, mut recv)) = conn.accept_bi().await else {
                    return;
                };
                let mut buf = [0u8; 4096];
                while let Ok(Some(n)) = recv.read(&mut buf).await {
                    if send.write_all(&buf[..n]).await.is_err() {
                        break;
                    }
                }
                let _ = conn.closed().await;
            });
        }
    });
    tokio::task::spawn_blocking(|| {
        let mut sink = Vec::new();
        let _ = std::io::stdin().read_to_end(&mut sink);
    })
    .await?;
    mac.close().await;
    Ok(())
}
