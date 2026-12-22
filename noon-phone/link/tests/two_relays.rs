//! PH23's experiment, kept as what the design rests on: iroh keeps one home relay
//! an endpoint, so a Mac reachable through two is two endpoints with its one key,
//! and a phone names one of them when it dials. (Naming both relays in one dial
//! failed in 2 of 12 tries: the two ends each answered the same handshake.)

mod common;

use std::time::Duration;

use anyhow::{Context, Result};
use iroh::RelayUrl;
use noon_link::{bind, dial, mac_address, LinkConfig, Relay};

fn config(relay: &RelayUrl, root: &[u8], relay_only: bool) -> LinkConfig {
    LinkConfig {
        relay: Some(Relay::new(relay.clone())),
        relay_only,
        relay_roots_der: vec![root.to_vec()],
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn one_key_on_two_relays() -> Result<()> {
    for relay_only in [true, false] {
        let (relays, root) = common::local_relays(2).await?;
        let key: [u8; 32] = rand::random();
        let mut macs = Vec::new();
        for (name, (relay, _)) in relays.iter().enumerate() {
            let mac = bind(key, &config(relay, &root, relay_only), true).await?;
            tokio::time::timeout(Duration::from_secs(20), mac.online())
                .await
                .context("not online")?;
            let accept = mac.clone();
            // Says which end it is.
            tokio::spawn(async move {
                while let Some(incoming) = accept.accept().await {
                    let Ok(conn) = incoming.await else { continue };
                    let Ok((mut send, _recv)) = conn.accept_bi().await else {
                        continue;
                    };
                    let _ = send.write_all(&[name as u8]).await;
                    let _ = send.finish();
                    conn.closed().await;
                }
            });
            macs.push(mac);
        }
        assert_eq!(macs[0].id(), macs[1].id());
        // The same phone, a new endpoint for each dial, as the app makes them.
        let phone: [u8; 32] = rand::random();
        for round in 0..10 {
            for (name, (relay, _)) in relays.iter().enumerate() {
                let end = bind(phone, &config(relay, &root, relay_only), false).await?;
                let to = mac_address(macs[0].id(), Some(relay.clone()), &[]);
                let (_conn, mut send, mut recv) = dial(&end, to, Duration::from_secs(10))
                    .await
                    .with_context(|| format!("round {round}, relay {name}"))?;
                send.write_all(b"x").await?;
                let mut said = [9u8];
                recv.read_exact(&mut said).await?;
                assert_eq!(said[0] as usize, name, "the end on the relay it named");
                end.close().await;
            }
        }
        for mac in macs {
            mac.close().await;
        }
    }
    Ok(())
}
