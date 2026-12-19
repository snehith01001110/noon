//! PH8: relays on this machine for the end-to-end checks
//! (scripts/test_phone_link.sh). `local_relay <root-der-path> [count]` starts
//! `count` relays (default 1) sharing one certificate, writes it (DER) to the
//! path, prints `{"relays":["<url>",…]}` and runs until its standard input
//! closes. Nothing here touches the internet.
//!
//! PH13: a line `stop <n>` on its standard input stops the nth relay (from 0)
//! and `start <n>` starts it again on the same port with the same
//! certificate; each prints `{"stopped":n}` or `{"started":n}` once done.

#[path = "../tests/common/mod.rs"]
mod common;

use std::io::BufRead;

use anyhow::{Context, Result};

#[tokio::main]
async fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let root_path = args
        .next()
        .context("usage: local_relay <root-der-path> [count]")?;
    let count = args.next().map(|n| n.parse()).transpose()?.unwrap_or(1);
    let set = common::LocalRelaySet::new(None);
    let mut relays = Vec::new();
    for _ in 0..count {
        let (url, server) = set.start(0).await?;
        relays.push((url, Some(server)));
    }
    std::fs::write(&root_path, set.root())?;
    let urls: Vec<String> = relays.iter().map(|(url, _)| url.to_string()).collect();
    println!("{}", serde_json::json!({ "relays": urls }));

    let (lines, mut commands) = tokio::sync::mpsc::unbounded_channel();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines() {
            let Ok(line) = line else { break };
            if lines.send(line).is_err() {
                break;
            }
        }
    });
    while let Some(line) = commands.recv().await {
        let mut words = line.split_whitespace();
        let (Some(verb), Some(n)) = (
            words.next(),
            words.next().and_then(|n| n.parse::<usize>().ok()),
        ) else {
            continue;
        };
        let Some((url, server)) = relays.get_mut(n) else {
            continue;
        };
        match verb {
            "stop" => {
                if let Some(server) = server.take() {
                    server.shutdown().await?;
                }
                println!("{}", serde_json::json!({ "stopped": n }));
            }
            "start" if server.is_none() => {
                let port = url.port().context("a relay's port")?;
                let (_, started) = set.start(port).await?;
                *server = Some(started);
                println!("{}", serde_json::json!({ "started": n }));
            }
            _ => {}
        }
    }
    Ok(())
}
