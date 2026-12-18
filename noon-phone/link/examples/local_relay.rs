//! PH8: relays on this machine for the end-to-end checks
//! (scripts/test_phone_link.sh). `local_relay <root-der-path> [count]` starts
//! `count` relays (default 1) sharing one certificate, writes it (DER) to the
//! path, prints `{"relays":["<url>",…]}` and runs until its standard input
//! closes. Nothing here touches the internet.

#[path = "../tests/common/mod.rs"]
mod common;

use std::io::Read;

use anyhow::{Context, Result};

#[tokio::main]
async fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let root_path = args
        .next()
        .context("usage: local_relay <root-der-path> [count]")?;
    let count = args.next().map(|n| n.parse()).transpose()?.unwrap_or(1);
    let (relays, root) = common::local_relays(count).await?;
    std::fs::write(&root_path, &root)?;
    let urls: Vec<String> = relays.iter().map(|(url, _)| url.to_string()).collect();
    println!("{}", serde_json::json!({ "relays": urls }));
    tokio::task::spawn_blocking(|| {
        let mut sink = Vec::new();
        let _ = std::io::stdin().read_to_end(&mut sink);
    })
    .await?;
    drop(relays);
    Ok(())
}
