//! PH6's measurement (docs/PHONE_ANYWHERE_SPRINT.md): a cold connect and
//! 1-byte echoes between a "Mac" and a "phone" endpoint on this machine,
//! through a local relay only, then with direct paths allowed.
//!
//! `cargo run --release --example bench [-- --public]`. `--public` also dials
//! through n0's public relays (for development and testing) to see an
//! internet relay's numbers. Nothing else leaves this machine.

use std::time::{Duration, Instant};

use anyhow::{Context, Result};
use iroh::{Endpoint, RelayMode, RelayUrl};
#[path = "../tests/common/mod.rs"]
mod common;

use common::local_relay;
use noon_link::{bind, dial, mac_address, route, LinkConfig, Route};

const ECHOES: usize = 1000;

fn percentile(sorted: &[Duration], p: f64) -> f64 {
    let i = ((sorted.len() as f64 - 1.0) * p).round() as usize;
    sorted[i].as_secs_f64() * 1000.0
}

/// The Mac: accepts the phone and echoes what it sends.
fn serve_echo(mac: Endpoint) {
    tokio::spawn(async move {
        while let Some(incoming) = mac.accept().await {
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
}

async fn run(
    label: &str,
    mac_config: LinkConfig,
    phone_config: LinkConfig,
    relay: Option<RelayUrl>,
) -> Result<()> {
    let mac = bind(rand::random(), &mac_config, true).await?;
    tokio::time::timeout(Duration::from_secs(20), mac.online())
        .await
        .context("the Mac endpoint never reached its relay")?;
    let mac_id = mac.id();
    // The phone must dial the Mac's home relay (the one it chose), so the QR
    // code carries that one.
    let relay = mac.addr().relay_urls().next().cloned().or(relay);
    let mac_addrs: Vec<_> = if mac_config.relay_only {
        vec![]
    } else {
        mac.bound_sockets()
    };
    serve_echo(mac.clone());

    let started = Instant::now();
    let phone = bind(rand::random(), &phone_config, false).await?;
    let bound = started.elapsed();
    let (conn, mut send, mut recv) = dial(
        &phone,
        mac_address(mac_id, relay, &mac_addrs),
        Duration::from_secs(20),
    )
    .await?;
    send.write_all(b"x").await?;
    let mut one = [0u8; 1];
    recv.read_exact(&mut one).await?;
    let cold = started.elapsed();
    let first_route = route(&conn);

    // With direct paths allowed, give hole punching a moment to win.
    let mut to_direct = None;
    if !phone_config.relay_only {
        let waited = Instant::now();
        while waited.elapsed() < Duration::from_secs(5) {
            if route(&conn) == Route::Direct {
                to_direct = Some(started.elapsed());
                break;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }

    let mut times = Vec::with_capacity(ECHOES);
    for i in 0..ECHOES {
        let byte = [(i % 251) as u8];
        let t = Instant::now();
        send.write_all(&byte).await?;
        recv.read_exact(&mut one).await?;
        times.push(t.elapsed());
        assert_eq!(one, byte);
    }
    times.sort();
    println!(
        "{label}: bind {:.0} ms, cold connect+echo {:.0} ms (route {:?}), direct after {}, \
         echo p50 {:.2} ms p95 {:.2} ms max {:.2} ms over {ECHOES} (route {:?})",
        bound.as_secs_f64() * 1000.0,
        cold.as_secs_f64() * 1000.0,
        first_route,
        to_direct.map_or("-".into(), |d| format!(
            "{:.0} ms",
            d.as_secs_f64() * 1000.0
        )),
        percentile(&times, 0.5),
        percentile(&times, 0.95),
        times.last().unwrap().as_secs_f64() * 1000.0,
        route(&conn),
    );
    conn.close(0u8.into(), b"done");
    phone.close().await;
    mac.close().await;
    Ok(())
}

#[tokio::main]
async fn main() -> Result<()> {
    let (url, root, _server) = local_relay().await?;
    let local = LinkConfig {
        relays: vec![url.clone()],
        relay_only: false,
        relay_roots_der: vec![root],
    };
    let relay_only = LinkConfig {
        relay_only: true,
        ..local.clone()
    };
    run(
        "local relay only",
        relay_only.clone(),
        relay_only,
        Some(url.clone()),
    )
    .await?;
    run(
        "local relay, direct allowed",
        local.clone(),
        local,
        Some(url),
    )
    .await?;

    if std::env::args().any(|a| a == "--public") {
        // n0's public relays: for development and testing only.
        let public: Vec<RelayUrl> = RelayMode::Default.relay_map().urls();
        let first = public.first().cloned();
        let cfg = LinkConfig {
            relays: public,
            relay_only: true,
            relay_roots_der: vec![],
        };
        run("n0 public relay only", cfg.clone(), cfg, first).await?;
    }
    Ok(())
}
