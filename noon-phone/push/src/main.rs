//! `noon-push` (src/lib.rs; deploy/push/README.md).
//!
//! Settings come from the environment, as the systemd unit gives them:
//! NOON_PUSH_LISTEN, NOON_PUSH_CERTIFICATE (a PEM file: key and chain),
//! NOON_PUSH_KEY (Apple's .p8 file), NOON_PUSH_KEY_ID, NOON_PUSH_TEAM_ID and
//! NOON_PUSH_TOPIC (the app's bundle ID).

use std::{path::PathBuf, sync::Arc, time::Duration};

use anyhow::{Context, Result};
use noon_push::{
    apns::{Apns, Signer},
    serve, Server,
};

fn setting(name: &str) -> Result<String> {
    std::env::var(name)
        .ok()
        .filter(|v| !v.trim().is_empty())
        .with_context(|| format!("{name} isn't set"))
}

fn main() {
    if let Err(e) = run() {
        eprintln!("noon-push: {e:#}");
        std::process::exit(1);
    }
}

#[tokio::main]
async fn run() -> Result<()> {
    let _ = noon_push::provider().install_default();
    let key = setting("NOON_PUSH_KEY")?;
    let key = std::fs::read_to_string(&key).with_context(|| format!("couldn't read {key}"))?;
    let signer = Signer::new(
        &key,
        &setting("NOON_PUSH_KEY_ID")?,
        &setting("NOON_PUSH_TEAM_ID")?,
    )?;
    let client = reqwest::Client::builder()
        .https_only(true)
        .timeout(Duration::from_secs(15))
        .http2_keep_alive_interval(Duration::from_secs(60))
        .build()
        .context("couldn't set up the connection to Apple")?;
    let apns = Apns {
        signer,
        topic: setting("NOON_PUSH_TOPIC")?,
        production: "https://api.push.apple.com".into(),
        sandbox: "https://api.sandbox.push.apple.com".into(),
        client,
    };
    let listen = setting("NOON_PUSH_LISTEN")?;
    let listener = tokio::net::TcpListener::bind(&listen)
        .await
        .with_context(|| format!("couldn't listen on {listen}"))?;
    eprintln!("noon-push: listening on {listen}");
    let certificate = PathBuf::from(setting("NOON_PUSH_CERTIFICATE")?);
    tokio::select! {
        ended = serve(Arc::new(Server::new(apns)), listener, certificate) => ended,
        _ = tokio::signal::ctrl_c() => Ok(()),
    }
}
