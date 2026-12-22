//! PH19: a bad network on this machine, for the checks: a TCP proxy that
//! stands between a phone and its relay. `bad_link <host:port> [command…]`
//! listens on 127.0.0.1, prints `{"port":N}` and runs until its standard
//! input closes, taking one command a line there (or as arguments first), each
//! answered with `{"done":"<command>"}`:
//!
//! - `rate <bytes a second>`: each way, for all connections together (0: no
//!   limit);
//! - `delay <ms>`: each way;
//! - `stall` and `go`: nothing passes, then it does again;
//! - `strand`: nothing passes on today's connections any more, as after a phone
//!   changed networks; new ones work;
//! - `cut`: today's connections close.
//!
//! Nothing here touches the internet.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use anyhow::{Context, Result};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpSocket, TcpStream};
use tokio::sync::{mpsc, watch};
use tokio::time::{sleep_until, Instant};

#[derive(Clone, Copy, Default)]
struct Link {
    rate: u64,
    delay: Duration,
    stalled: bool,
    /// Connections made up to this number are stranded, or closed.
    stranded: u64,
    cut: u64,
}

/// When the next byte may pass one way, for all connections together.
type Turn = Arc<Mutex<Instant>>;

#[tokio::main]
async fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let relay = args
        .next()
        .context("usage: bad_link <host:port> [command]")?;
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let (link, seen) = watch::channel(Link::default());
    let count = Arc::new(Mutex::new(0u64));
    let first: Vec<String> = args.collect();
    if !first.is_empty() {
        obey(&first.join(" "), &link, &count);
    }
    println!(
        "{}",
        serde_json::json!({ "port": listener.local_addr()?.port() })
    );

    let made = count.clone();
    tokio::spawn(async move {
        let (up, down): (Turn, Turn) = (turn(), turn());
        while let Ok((phone, _)) = listener.accept().await {
            let number = {
                let mut made = made.lock().unwrap();
                *made += 1;
                *made
            };
            tokio::spawn(join(
                phone,
                relay.clone(),
                number,
                seen.clone(),
                up.clone(),
                down.clone(),
            ));
        }
    });

    let (lines, mut commands) = mpsc::unbounded_channel();
    std::thread::spawn(move || {
        for line in std::io::stdin().lines() {
            let Ok(line) = line else { break };
            if lines.send(line).is_err() {
                break;
            }
        }
    });
    while let Some(line) = commands.recv().await {
        obey(&line, &link, &count);
        println!("{}", serde_json::json!({ "done": line }));
    }
    Ok(())
}

fn turn() -> Turn {
    Arc::new(Mutex::new(Instant::now()))
}

fn obey(line: &str, link: &watch::Sender<Link>, count: &Mutex<u64>) {
    let words: Vec<&str> = line.split_whitespace().collect();
    let number = |n: usize| words.get(n).and_then(|w| w.parse::<u64>().ok());
    let made = *count.lock().unwrap();
    link.send_modify(|link| match words.first().copied() {
        Some("rate") => link.rate = number(1).unwrap_or(0),
        Some("delay") => link.delay = Duration::from_millis(number(1).unwrap_or(0)),
        Some("stall") => link.stalled = true,
        Some("go") => link.stalled = false,
        Some("strand") => link.stranded = made,
        Some("cut") => link.cut = made,
        _ => {}
    });
}

async fn join(
    phone: TcpStream,
    relay: String,
    number: u64,
    link: watch::Receiver<Link>,
    up: Turn,
    down: Turn,
) {
    let Ok(address) = relay.parse() else { return };
    let Ok(socket) = TcpSocket::new_v4() else {
        return;
    };
    // Little waits in the proxy: a router's queue, not a machine's.
    let _ = socket.set_recv_buffer_size(64 * 1024);
    let Ok(relay) = socket.connect(address).await else {
        return;
    };
    let _ = (phone.set_nodelay(true), relay.set_nodelay(true));
    let (phone_read, phone_write) = phone.into_split();
    let (relay_read, relay_write) = relay.into_split();
    let mut cut = link.clone();
    tokio::select! {
        _ = pass(phone_read, relay_write, number, link.clone(), up) => {}
        _ = pass(relay_read, phone_write, number, link, down) => {}
        _ = cut.wait_for(|link| link.cut >= number) => {}
    }
}

/// One way of one connection, until it ends.
async fn pass(
    mut from: tokio::net::tcp::OwnedReadHalf,
    mut to: tokio::net::tcp::OwnedWriteHalf,
    number: u64,
    mut link: watch::Receiver<Link>,
    turn: Turn,
) {
    let (sender, mut on_the_way) = mpsc::channel::<(Instant, Vec<u8>)>(256);
    let mut flowing = link.clone();
    let write = async move {
        while let Some((at, bytes)) = on_the_way.recv().await {
            sleep_until(at).await;
            let open = flowing
                .wait_for(|l| !l.stalled && l.stranded < number)
                .await
                .is_ok();
            if !open || to.write_all(&bytes).await.is_err() {
                return;
            }
        }
    };
    let read = async move {
        let mut buffer = vec![0u8; 2048];
        loop {
            if link
                .wait_for(|l| !l.stalled && l.stranded < number)
                .await
                .is_err()
            {
                return;
            }
            let Ok(count) = from.read(&mut buffer).await else {
                return;
            };
            if count == 0 {
                return;
            }
            let now = *link.borrow();
            let at = {
                let mut turn = turn.lock().unwrap();
                *turn = (*turn).max(Instant::now());
                if now.rate > 0 {
                    *turn += Duration::from_secs_f64(count as f64 / now.rate as f64);
                }
                *turn
            };
            sleep_until(at).await;
            if sender
                .send((at + now.delay, buffer[..count].to_vec()))
                .await
                .is_err()
            {
                return;
            }
        }
    };
    tokio::join!(read, write);
}
