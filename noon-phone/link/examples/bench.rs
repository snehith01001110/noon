//! PH6's measurement (docs/PHONE_ANYWHERE_SPRINT.md): a cold connect and
//! 1-byte echoes between a "Mac" and a "phone" endpoint on this machine,
//! through a local relay only, then with direct paths allowed.
//!
//! `cargo run --release --example bench [-- --public]`. `--public` also dials
//! through one of n0's public relays (for development and testing) to see an
//! internet relay's numbers. Nothing else leaves this machine.

use std::time::{Duration, Instant};

use anyhow::{Context, Result};
use iroh::{Endpoint, RelayUrl};
#[path = "../tests/common/mod.rs"]
mod common;

use common::local_relay;
use noon_link::{bind, dial, mac_address, route, LinkConfig, Route};

/// `NOON_BENCH_ECHOES` overrides it (an internet relay takes about 60 ms an echo).
fn echoes() -> usize {
    std::env::var("NOON_BENCH_ECHOES")
        .ok()
        .and_then(|n| n.parse().ok())
        .unwrap_or(1000)
}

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
    // One relay, so the Mac's home relay is the one it was given (PH6's
    // review): the phone dials exactly what the QR code would carry.
    assert_eq!(mac.addr().relay_urls().next(), relay.as_ref());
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
    let mut one = [0u8; 1];
    tokio::time::timeout(Duration::from_secs(10), async {
        send.write_all(b"x").await?;
        recv.read_exact(&mut one).await?;
        anyhow::Ok(())
    })
    .await
    .with_context(|| format!("{label}: the first echo took over 10 s"))??;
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

    let count = echoes();
    let mut times = Vec::with_capacity(count);
    for i in 0..count {
        let byte = [(i % 251) as u8];
        let t = Instant::now();
        tokio::time::timeout(Duration::from_secs(10), async {
            send.write_all(&byte).await?;
            recv.read_exact(&mut one).await?;
            anyhow::Ok(())
        })
        .await
        .with_context(|| format!("{label}: echo {i} took over 10 s"))??;
        times.push(t.elapsed());
        assert_eq!(one, byte);
    }
    times.sort();
    println!(
        "{label}: bind {:.0} ms, cold connect+echo {:.0} ms (route {:?}), direct after {}, \
         echo p50 {:.2} ms p95 {:.2} ms max {:.2} ms over {count} (route {:?})",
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
        relay: Some(url.clone().into()),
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
        // One of n0's public relays: for development and testing only.
        let public = common::public_relay()?;
        let cfg = LinkConfig {
            relay: Some(public.clone().into()),
            relay_only: true,
            relay_roots_der: vec![],
        };
        run("n0 public relay only", cfg.clone(), cfg, Some(public)).await?;
    }
    Ok(())
}
