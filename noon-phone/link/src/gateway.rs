//! The Mac's side of Noon for iPhone (PH7): `noon-phone-gateway`.
//!
//! It replaces macOS's SSH server and the forced command. The app starts it
//! while a phone is paired or the pairing sheet is open. It holds the Mac's
//! key and takes connections only from endpoints the app allows, or from one
//! that presents an open pairing's secret. It joins each to that phone's
//! socket in Noon's data folder (`phone-<id>.sock`), which the app serves, so
//! the phone protocol and PhoneRelay don't change.
//!
//! The app drives it with JSON lines on standard input, and it answers on
//! standard output (docs/PHONE.md). It exits when its standard input closes,
//! so it never outlives Noon.

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::Duration,
};

use anyhow::{anyhow, bail, Context, Result};
use base64::{engine::general_purpose::STANDARD as BASE64, Engine};
use iroh::{
    endpoint::{Connection, SendStream},
    Endpoint, EndpointId, Watcher as _,
};
use serde::{Deserialize, Serialize};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    sync::{mpsc, Semaphore},
    task::AbortHandle,
};

use crate::{bind, LinkConfig, Relay};

/// Why the Mac closed a phone's connection. The phone shows these words.
pub mod close {
    pub const NOT_PAIRED: u32 = 1;
    pub const PAIRING_REFUSED: u32 = 2;
    pub const NOON_NOT_READY: u32 = 3;
    pub const REMOVED: u32 = 4;
    pub const NOT_PAIRED_TEXT: &str =
        "This iPhone isn't paired with this Mac. Pair it again in Noon's Settings on the Mac.";
    pub const PAIRING_REFUSED_TEXT: &str =
        "This pairing code was already used or has expired. Show a new one in Noon's Settings on the Mac.";
    pub const NOON_NOT_READY_TEXT: &str = "Noon on the Mac isn't ready. Try again in a moment.";
    pub const REMOVED_TEXT: &str = "This iPhone was removed in Noon's Settings on the Mac.";
}

/// The longest first line a phone may send before it's let in.
const FIRST_LINE_LIMIT: usize = 4096;
/// How long a paired phone has to open its stream and send its first line.
const FIRST_LINE_WAIT: Duration = Duration::from_secs(10);
/// How long an unknown endpoint (a phone pairing, or a stranger while a
/// pairing is open) has for the same.
const STRANGER_WAIT: Duration = Duration::from_secs(5);
/// Unknown endpoints being heard at once; more are turned away at once. Each
/// holds at most about half a megabyte (`mac_transport`), so this many can't
/// starve the Mac, and a handful of silent strangers can't block a pairing.
pub const STRANGERS_AT_ONCE: usize = 64;
/// After the last bytes for a phone, how long it has to read them and close
/// before the gateway closes the connection (closing sooner can lose them).
const CLOSE_GRACE: Duration = Duration::from_secs(5);

/// PH12: once the app has closed the gateway's standard input (Noon quit),
/// how long the phones still have to read its last words (its `bye`) before
/// the endpoint closes. The app's sockets close with the pipe, in no
/// particular order, so the gateway first waits `QUIT_SETTLE` for theirs.
const QUIT_GRACE: Duration = Duration::from_secs(1);
const QUIT_SETTLE: Duration = Duration::from_millis(150);

/// Bridges whose app side has closed while the phone still reads the rest.
static DRAINING: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

/// Counts one bridge in `DRAINING` while it lives.
struct Draining;

impl Draining {
    fn start() -> Self {
        DRAINING.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        Draining
    }
}

impl Drop for Draining {
    fn drop(&mut self) {
        DRAINING.fetch_sub(1, std::sync::atomic::Ordering::SeqCst);
    }
}
/// How long the gateway waits for its relay before saying it's ready anyway.
const ONLINE_WAIT: Duration = Duration::from_secs(15);
/// A pairing's longest life, whatever the app asks.
const PAIRING_LIMIT: Duration = Duration::from_secs(15 * 60);

/// What the gateway is started with.
#[derive(Clone, Debug)]
pub struct Options {
    /// Noon's data folder: the Mac's key and the phones' sockets.
    pub data: PathBuf,
    /// The relays it can be reached through, the main one first (PH23). iroh keeps one
    /// home relay an endpoint, so each has an endpoint of its own, all with the Mac's key;
    /// a phone names one of them when it dials.
    pub relays: Vec<Relay>,
    /// Tests: the only root trusted for the relay's TLS.
    pub relay_root: Option<PathBuf>,
    /// Tests and measurement: everything through the relay.
    pub relay_only: bool,
    /// `--pick-relay`: measure the `--relay` candidates (none: n0's public
    /// relays), print the nearest and exit. Nothing is bound to the Mac's key.
    pub pick_relay: Option<Vec<Relay>>,
}

impl Options {
    pub fn parse(mut args: impl Iterator<Item = String>) -> Result<Self> {
        let mut data = None;
        let mut relays = Vec::new();
        let mut pick = false;
        let mut options = Options {
            data: PathBuf::new(),
            relays: Vec::new(),
            relay_root: None,
            relay_only: false,
            pick_relay: None,
        };
        while let Some(arg) = args.next() {
            let mut value = |name: &str| args.next().ok_or_else(|| anyhow!("{name} needs a value"));
            match arg.as_str() {
                "--data" => data = Some(PathBuf::from(value("--data")?)),
                "--relay" => relays.push(value("--relay")?.parse::<Relay>()?),
                "--pick-relay" => pick = true,
                "--relay-root" => options.relay_root = Some(PathBuf::from(value("--relay-root")?)),
                "--relay-only" => options.relay_only = true,
                other => bail!("unknown option {other}"),
            }
        }
        if pick {
            options.pick_relay = Some(relays);
            return Ok(options);
        }
        for (n, relay) in relays.iter().enumerate() {
            if relays[..n].iter().any(|other| other.url == relay.url) {
                bail!("{} is given twice", relay.url);
            }
        }
        if relays.len() > MOST_RELAYS {
            bail!("the gateway keeps at most {MOST_RELAYS} relays");
        }
        options.relays = relays;
        options.data = data.ok_or_else(|| anyhow!("--data is required"))?;
        Ok(options)
    }

    /// The relays' tokens from the environment (`token_env`), which the app
    /// uses rather than `--relay …?token=`: any account on the Mac can read a
    /// process's arguments, while its environment is shown only to its own user.
    pub fn with_relay_tokens(mut self, token: impl Fn(&str) -> Option<String>) -> Result<Self> {
        for (n, relay) in self.relays.iter_mut().enumerate() {
            if let Some(token) = token(&token_env(n)) {
                *relay = relay.clone().with_token(&token)?;
            }
        }
        Ok(self)
    }
}

/// Where `noon-phone-gateway` reads the nth relay's token: `NOON_RELAY_TOKEN` for the
/// first, then `NOON_RELAY_TOKEN_2` and on.
pub fn token_env(n: usize) -> String {
    match n {
        0 => "NOON_RELAY_TOKEN".into(),
        n => format!("NOON_RELAY_TOKEN_{}", n + 1),
    }
}

/// The main relay, a spare, and two a phone that was away may still dial.
const MOST_RELAYS: usize = 4;

/// From the app.
#[derive(Debug, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum Command {
    /// The phones let in: endpoint ID → phone ID. Replaces the list; a phone
    /// left out has its connections closed.
    Allow {
        phones: HashMap<String, String>,
    },
    /// A pairing the QR code shows: the phone that presents `secret` first
    /// becomes `phone`.
    Pairing {
        phone: String,
        secret: String,
        expires_ms: u64,
    },
    CancelPairing {
        phone: String,
    },
    /// PH21: answered at once with `alive`, so the app knows this one still works.
    Status,
}

/// To the app.
#[derive(Debug, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum Event {
    Ready {
        id: String,
        /// The main relay.
        relay: Option<String>,
        /// The main relay's endpoint's.
        addrs: Vec<String>,
        /// Whether any relay is reached.
        online: bool,
        relays: Vec<RelayState>,
    },
    Paired {
        phone: String,
        endpoint: String,
    },
    Error {
        message: String,
    },
    Alive,
}

/// One of the gateway's relays, connected or not.
#[derive(Clone, Debug, PartialEq, Serialize)]
struct RelayState {
    url: String,
    online: bool,
}

/// A phone's first line, when it's pairing.
#[derive(Deserialize)]
struct PairLine {
    #[serde(rename = "type")]
    kind: String,
    secret: Option<String>,
}

struct Pairing {
    secret: [u8; 32],
    /// On `now()`'s clock.
    expires: Duration,
}

/// A clock that keeps counting while the Mac sleeps (Rust's `Instant` stops
/// on macOS), so a pairing's 15 minutes are real time.
fn now() -> Duration {
    let mut ts = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    // SAFETY: clock_gettime writes the timespec it's given.
    unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut ts) };
    Duration::new(ts.tv_sec as u64, ts.tv_nsec as u32)
}

#[derive(Default)]
struct State {
    allow: HashMap<EndpointId, String>,
    /// The app has said whom to let in. Until it has, nobody is told they
    /// aren't paired: a phone stops dialling when it hears that (PH18).
    told: bool,
    pairings: HashMap<String, Pairing>,
    live: HashMap<EndpointId, Vec<(Connection, AbortHandle)>>,
}

impl State {
    fn pairing_open(&mut self) -> bool {
        let now = now();
        self.pairings.retain(|_, p| p.expires > now);
        !self.pairings.is_empty()
    }

    /// Spends the pairing whose secret this is. Every open secret is compared
    /// in full, so the time taken says nothing about which bytes matched.
    fn spend(&mut self, secret: &[u8]) -> Option<String> {
        let now = now();
        let mut found = None;
        for (phone, pairing) in &self.pairings {
            let same = secret.len() == 32
                && pairing
                    .secret
                    .iter()
                    .zip(secret)
                    .fold(0u8, |acc, (a, b)| acc | (a ^ b))
                    == 0;
            if same && pairing.expires > now {
                found = Some(phone.clone());
            }
        }
        if let Some(phone) = &found {
            self.pairings.remove(phone);
        }
        found
    }
}

/// A phone ID names a socket file, so it's short lowercase letters and digits
/// only: nothing that could leave the data folder.
pub fn valid_phone_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 32
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
}

pub fn socket_path(data: &Path, phone: &str) -> PathBuf {
    data.join(socket_name(phone))
}

/// The socket's name in the data folder, which is the gateway's working folder
/// once it runs (PH17): macOS takes at most 103 bytes of socket path, and the
/// folder's whole path can be longer (a long home folder's name).
fn socket_name(phone: &str) -> String {
    format!("phone-{phone}.sock")
}

/// The Mac's 32-byte key, made on first use: 0600, created only if absent,
/// never replaced. A key file of the wrong size or open to others is refused.
pub fn load_or_create_key(path: &Path) -> Result<[u8; 32]> {
    use std::{
        fs::OpenOptions, io::Write, os::unix::fs::OpenOptionsExt, os::unix::fs::PermissionsExt,
    };
    match std::fs::read(path) {
        Ok(bytes) => {
            let mode = std::fs::metadata(path)?.permissions().mode() & 0o777;
            if mode & 0o077 != 0 {
                bail!("{} is readable by others (mode {mode:o})", path.display());
            }
            bytes
                .try_into()
                .map_err(|_| anyhow!("{} isn't a 32-byte key", path.display()))
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            // Written whole under another name, then linked into place: a crash
            // never leaves a short key, and of two gateways starting at once
            // the first link wins and the other reads it.
            let key: [u8; 32] = rand_key();
            let temp = path.with_extension(format!("key-{}", std::process::id()));
            let _ = std::fs::remove_file(&temp);
            let written = (|| -> Result<()> {
                let mut file = OpenOptions::new()
                    .write(true)
                    .create_new(true)
                    .mode(0o600)
                    .open(&temp)
                    .with_context(|| format!("couldn't create {}", temp.display()))?;
                file.write_all(&key)?;
                file.sync_all()?;
                Ok(())
            })();
            let linked = written.and_then(|()| {
                std::fs::hard_link(&temp, path)
                    .with_context(|| format!("couldn't create {}", path.display()))
            });
            let _ = std::fs::remove_file(&temp);
            match linked {
                Ok(()) => Ok(key),
                Err(_) if path.exists() => load_or_create_key(path),
                Err(e) => Err(e),
            }
        }
        Err(e) => Err(e).with_context(|| format!("couldn't read {}", path.display())),
    }
}

fn rand_key() -> [u8; 32] {
    iroh::SecretKey::generate().to_bytes()
}

/// How long `--pick-relay` waits for a relay to answer.
const PICK_WAIT: Duration = Duration::from_secs(15);

/// Runs the gateway until its standard input closes (or, with
/// `--pick-relay`, until it has printed the nearest two that answer).
pub async fn run(options: Options) -> Result<()> {
    if let Some(candidates) = &options.pick_relay {
        let mut roots = Vec::new();
        if let Some(root) = &options.relay_root {
            roots.push(std::fs::read(root).context("couldn't read the relay root")?);
        }
        let relays = crate::nearest_relays(candidates, &roots, PICK_WAIT).await?;
        let urls: Vec<String> = relays.iter().map(|relay| relay.to_string()).collect();
        let line = serde_json::json!({"type": "relays", "urls": urls});
        let mut stdout = tokio::io::stdout();
        stdout.write_all(format!("{line}\n").as_bytes()).await?;
        stdout.flush().await?;
        return Ok(());
    }
    let key = load_or_create_key(&options.data.join("phone-link.key"))?;
    let mut roots = Vec::new();
    if let Some(root) = &options.relay_root {
        roots.push(std::fs::read(root).context("couldn't read the relay root")?);
    }
    let config = |relay: Option<Relay>| LinkConfig {
        relay,
        relay_only: options.relay_only,
        relay_roots_der: roots.clone(),
    };
    // The phones' sockets are named from here on, without the folder's path.
    std::env::set_current_dir(&options.data)
        .with_context(|| format!("couldn't open {}", options.data.display()))?;
    let mut endpoints = vec![bind(key, &config(options.relays.first().cloned()), true).await?];
    for relay in options.relays.iter().skip(1) {
        endpoints.push(bind(key, &config(Some(relay.clone())), true).await?);
    }

    let (events, mut outbox) = mpsc::unbounded_channel::<Event>();
    let writer = tokio::spawn(async move {
        let mut stdout = tokio::io::stdout();
        while let Some(event) = outbox.recv().await {
            let mut line = serde_json::to_vec(&event).unwrap_or_default();
            line.push(b'\n');
            if stdout.write_all(&line).await.is_err() || stdout.flush().await.is_err() {
                break;
            }
        }
    });

    let state = Arc::new(Mutex::new(State::default()));
    let strangers = Arc::new(Semaphore::new(STRANGERS_AT_ONCE));
    let mut accepts = Vec::new();
    for endpoint in &endpoints {
        let (endpoint, state, events) = (endpoint.clone(), state.clone(), events.clone());
        let strangers = strangers.clone();
        accepts.push(tokio::spawn(async move {
            while let Some(incoming) = endpoint.accept().await {
                let (state, events, strangers) = (state.clone(), events.clone(), strangers.clone());
                tokio::spawn(async move {
                    if let Ok(conn) = incoming.await {
                        serve(conn, state, events, strangers).await;
                    }
                });
            }
        }));
    }
    // The relays' own names, connected or not: what a phone must dial (PH8's
    // review: an endpoint names its relay only while connected).
    let names = options
        .relays
        .iter()
        .map(|relay| relay.to_string())
        .collect();
    let watch = tokio::spawn(tell_ready(endpoints.clone(), names, events.clone()));

    // The app's commands, until it closes our standard input (it quit, or
    // was killed: the pipe closes either way).
    let mut lines = BufReader::new(tokio::io::stdin()).lines();
    while let Ok(Some(line)) = lines.next_line().await {
        if line.trim().is_empty() {
            continue;
        }
        match serde_json::from_str::<Command>(&line) {
            Ok(command) => {
                if let Err(e) = apply(command, &state, &events) {
                    let _ = events.send(Event::Error {
                        message: format!("{e:#}"),
                    });
                }
            }
            Err(e) => {
                let _ = events.send(Event::Error {
                    message: format!("not a gateway command: {e}"),
                });
            }
        }
    }

    for accept in accepts {
        accept.abort();
    }
    // The app's last words still reach the phones (PH12).
    tokio::time::sleep(QUIT_SETTLE).await;
    let deadline = tokio::time::Instant::now() + QUIT_GRACE;
    while DRAINING.load(std::sync::atomic::Ordering::SeqCst) > 0
        && tokio::time::Instant::now() < deadline
    {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    watch.abort();
    let _ = tokio::time::timeout(Duration::from_secs(2), async {
        let mut closing = tokio::task::JoinSet::new();
        for endpoint in endpoints {
            closing.spawn(async move { endpoint.close().await });
        }
        closing.join_all().await;
    })
    .await;
    drop(events);
    let _ = tokio::time::timeout(Duration::from_secs(1), writer).await;
    Ok(())
}

/// `ready`, once a relay answered or `ONLINE_WAIT` passed, then again whenever a
/// relay connection or the main endpoint's direct addresses change, so the
/// app's status and the next QR code follow the network. Phones are let in and
/// the app's commands followed meanwhile (PH18).
async fn tell_ready(
    endpoints: Vec<Endpoint>,
    relays: Vec<String>,
    events: mpsc::UnboundedSender<Event>,
) {
    let look = || {
        let mut addrs: Vec<String> = endpoints[0]
            .addr()
            .ip_addrs()
            .map(|a| a.to_string())
            .collect();
        addrs.sort();
        let online = relays
            .iter()
            .zip(&endpoints)
            .map(|(url, endpoint)| RelayState {
                url: url.clone(),
                online: endpoint
                    .home_relay_status()
                    .get()
                    .iter()
                    .any(|status| status.is_connected()),
            })
            .collect::<Vec<_>>();
        (online, addrs)
    };
    let changed = Arc::new(tokio::sync::Notify::new());
    let mut watching = tokio::task::JoinSet::new();
    for endpoint in &endpoints {
        let (endpoint, changed) = (endpoint.clone(), changed.clone());
        watching.spawn(async move {
            let mut watcher = endpoint.watch_addr().or(endpoint.home_relay_status());
            while watcher.updated().await.is_ok() {
                changed.notify_one();
            }
        });
    }
    let deadline = tokio::time::Instant::now() + ONLINE_WAIT;
    let mut last = look();
    while !relays.is_empty() && !last.0.iter().any(|relay| relay.online) {
        if tokio::time::timeout_at(deadline, changed.notified())
            .await
            .is_err()
        {
            break;
        }
        last = look();
    }
    loop {
        let ready = Event::Ready {
            id: endpoints[0].id().to_string(),
            relay: relays.first().cloned(),
            addrs: last.1.clone(),
            online: last.0.iter().any(|relay| relay.online),
            relays: last.0.clone(),
        };
        if events.send(ready).is_err() {
            return;
        }
        loop {
            changed.notified().await;
            let now = look();
            if now != last {
                last = now;
                break;
            }
        }
    }
}

fn apply(
    command: Command,
    state: &Mutex<State>,
    events: &mpsc::UnboundedSender<Event>,
) -> Result<()> {
    let mut state = state.lock().unwrap();
    match command {
        Command::Status => {
            let _ = events.send(Event::Alive);
        }
        Command::Allow { phones } => {
            let mut allow = HashMap::new();
            for (endpoint, phone) in phones {
                if !valid_phone_id(&phone) {
                    bail!("{phone:?} isn't a phone ID");
                }
                let id = crate::parse_id(&endpoint)?;
                allow.insert(id, phone);
            }
            // A phone left out, or now someone else's, loses its connections.
            let gone: Vec<EndpointId> = state
                .live
                .keys()
                .filter(|id| allow.get(*id) != state.allow.get(*id))
                .copied()
                .collect();
            for id in gone {
                for (conn, task) in state.live.remove(&id).unwrap_or_default() {
                    task.abort();
                    conn.close(close::REMOVED.into(), close::REMOVED_TEXT.as_bytes());
                }
            }
            state.allow = allow;
            state.told = true;
        }
        Command::Pairing {
            phone,
            secret,
            expires_ms,
        } => {
            if !valid_phone_id(&phone) {
                bail!("{phone:?} isn't a phone ID");
            }
            let secret: [u8; 32] = BASE64
                .decode(secret.trim())
                .ok()
                .and_then(|b| b.try_into().ok())
                .ok_or_else(|| anyhow!("a pairing secret is 32 bytes in base64"))?;
            let life = Duration::from_millis(expires_ms).min(PAIRING_LIMIT);
            state.pairings.insert(
                phone,
                Pairing {
                    secret,
                    expires: now() + life,
                },
            );
        }
        Command::CancelPairing { phone } => {
            state.pairings.remove(&phone);
        }
    }
    Ok(())
}

/// One phone's connection, from its handshake to its end.
async fn serve(
    conn: Connection,
    state: Arc<Mutex<State>>,
    events: mpsc::UnboundedSender<Event>,
    strangers: Arc<Semaphore>,
) {
    let peer = conn.remote_id();
    // A stranger is turned away at once unless a pairing is open, and only a
    // few unknown endpoints are heard at a time.
    let known = state.lock().unwrap().allow.get(&peer).cloned();
    let mut stranger = None;
    if known.is_none() {
        let (open, told) = {
            let mut state = state.lock().unwrap();
            (state.pairing_open(), state.told)
        };
        if !open {
            let (code, words) = if told {
                (close::NOT_PAIRED, close::NOT_PAIRED_TEXT)
            } else {
                (close::NOON_NOT_READY, close::NOON_NOT_READY_TEXT)
            };
            conn.close(code.into(), words.as_bytes());
            return;
        }
        match strangers.clone().try_acquire_owned() {
            Ok(permit) => stranger = Some(permit),
            Err(_) => {
                conn.close(
                    close::NOON_NOT_READY.into(),
                    close::NOON_NOT_READY_TEXT.as_bytes(),
                );
                return;
            }
        }
    }
    let wait = if known.is_some() {
        FIRST_LINE_WAIT
    } else {
        STRANGER_WAIT
    };
    let opened = tokio::time::timeout(wait, async {
        let (send, mut recv) = conn.accept_bi().await?;
        let (first, rest) = first_line(&mut recv).await?;
        anyhow::Ok((send, recv, first, rest))
    })
    .await;
    let Ok(Ok((mut send, recv, first, rest))) = opened else {
        conn.close(0u8.into(), b"");
        return;
    };

    // A pairing phone presents its secret first; a paired one starts talking.
    let pair = serde_json::from_slice::<PairLine>(&first)
        .ok()
        .filter(|l| l.kind == "pair");
    let (phone, forward) = if let Some(pair) = pair {
        let secret = pair
            .secret
            .and_then(|s| BASE64.decode(s.trim()).ok())
            .unwrap_or_default();
        let spent = state.lock().unwrap().spend(&secret);
        // A phone already allowed may present its spent code again (it was cut off
        // before it kept "paired"): its key is enough, and nothing new is paired.
        let again = spent.is_none() && known.is_some();
        let Some(phone) = spent.or(known.clone()) else {
            drop(stranger.take());
            refuse(
                &conn,
                send,
                close::PAIRING_REFUSED,
                close::PAIRING_REFUSED_TEXT,
            )
            .await;
            return;
        };
        if !again {
            let replaced = state.lock().unwrap().allow.insert(peer, phone.clone());
            if replaced.is_some_and(|p| p != phone) {
                close_live(&state, peer);
            }
            let _ = events.send(Event::Paired {
                phone: phone.clone(),
                endpoint: peer.to_string(),
            });
        }
        if send.write_all(PAIRED_LINE).await.is_err() {
            return;
        }
        (phone, rest)
    } else if let Some(phone) = known {
        // The app gets the first line as the phone sent it, newline and all.
        let mut forward = first;
        forward.push(b'\n');
        forward.extend_from_slice(&rest);
        (phone, forward)
    } else {
        drop(stranger.take());
        refuse(&conn, send, close::NOT_PAIRED, close::NOT_PAIRED_TEXT).await;
        return;
    };
    // Heard: no longer a stranger.
    drop(stranger);

    let socket = match tokio::time::timeout(
        Duration::from_secs(3),
        UnixStream::connect(socket_name(&phone)),
    )
    .await
    {
        Ok(Ok(socket)) => socket,
        _ => {
            refuse(
                &conn,
                send,
                close::NOON_NOT_READY,
                close::NOON_NOT_READY_TEXT,
            )
            .await;
            return;
        }
    };

    // Registered under the lock it's checked under, so a removal either comes
    // first (and it doesn't start) or finds it (and ends it).
    let bridge = {
        let mut state = state.lock().unwrap();
        if state.allow.get(&peer) != Some(&phone) {
            drop(state);
            conn.close(close::REMOVED.into(), close::REMOVED_TEXT.as_bytes());
            return;
        }
        let bridge = tokio::spawn(bridge(conn.clone(), socket, send, recv, forward));
        state
            .live
            .entry(peer)
            .or_default()
            .push((conn.clone(), bridge.abort_handle()));
        bridge
    };
    let _ = bridge.await;
    {
        let mut state = state.lock().unwrap();
        if let Some(list) = state.live.get_mut(&peer) {
            list.retain(|(c, _)| c.stable_id() != conn.stable_id());
            if list.is_empty() {
                state.live.remove(&peer);
            }
        }
    }
    conn.close(0u8.into(), b"");
}

const PAIRED_LINE: &[u8] = b"{\"type\":\"paired\"}\n";

/// Joins a phone's stream to its socket, as `nc -U` did over SSH: each side's
/// end is passed on as a half-close, so the other's last words still arrive.
/// The bridge ends when the app has closed and the phone has read it all (or
/// had `CLOSE_GRACE` to), when either side fails, or when the connection ends.
async fn bridge(
    conn: Connection,
    socket: UnixStream,
    mut send: SendStream,
    mut recv: iroh::endpoint::RecvStream,
    forward: Vec<u8>,
) {
    let (mut from_app, mut to_app) = socket.into_split();
    if to_app.write_all(&forward).await.is_err() {
        return;
    }
    // The phone's bytes to the app. Ends Ok(true) when the phone finished, Ok(false)
    // when the app stopped taking them (it's closing: its last words still come
    // down), Err when the phone's side broke.
    let up = async {
        let mut chunk = vec![0u8; 16 * 1024];
        loop {
            match recv.read(&mut chunk).await {
                Err(_) => return Err(()),
                Ok(None) => {
                    let _ = to_app.shutdown().await;
                    return Ok(true);
                }
                Ok(Some(n)) => {
                    if to_app.write_all(&chunk[..n]).await.is_err() {
                        return Ok(false);
                    }
                }
            }
        }
    };
    // The app's bytes to the phone. However the app's side ends (closed, or
    // reset because it closed with the phone's bytes unread), the app is gone:
    // finish the stream and let the phone read the rest. Err only when the
    // phone's side broke.
    let down = async {
        // Small (PH19): what's in here stands before the next key's echo.
        let mut chunk = vec![0u8; 16 * 1024];
        loop {
            match from_app.read(&mut chunk).await {
                Ok(0) | Err(_) => {
                    let _ = send.finish();
                    return Ok(());
                }
                Ok(n) => {
                    if send.write_all(&chunk[..n]).await.is_err() {
                        return Err(());
                    }
                }
            }
        }
    };
    let closed = conn.closed();
    tokio::pin!(up, down, closed);
    let mut phone_sending = true;
    loop {
        tokio::select! {
            _ = &mut closed => return,
            ended = &mut up, if phone_sending => {
                if ended.is_err() {
                    return;
                }
                phone_sending = false;
            }
            ended = &mut down => {
                if ended.is_ok() {
                    let _draining = Draining::start();
                    let _ = tokio::time::timeout(CLOSE_GRACE, &mut closed).await;
                }
                return;
            }
        }
    }
}

/// Turns a phone away with words it's sure to get: they go as a protocol
/// `error` line on its stream, then the gateway waits for the phone to close
/// (or `CLOSE_GRACE`) before closing with the code. Closing at once can lose
/// the line.
async fn refuse(conn: &Connection, mut send: SendStream, code: u32, text: &str) {
    let line = format!(
        "{}\n",
        serde_json::json!({"type": "error", "message": text, "code": code})
    );
    if send.write_all(line.as_bytes()).await.is_ok() && send.finish().is_ok() {
        let _ = tokio::time::timeout(CLOSE_GRACE, conn.closed()).await;
    }
    conn.close(code.into(), text.as_bytes());
}

fn close_live(state: &Mutex<State>, peer: EndpointId) {
    let list = state.lock().unwrap().live.remove(&peer).unwrap_or_default();
    for (conn, task) in list {
        task.abort();
        conn.close(close::REMOVED.into(), close::REMOVED_TEXT.as_bytes());
    }
}

/// Reads up to the first newline. Returns the line (without it) and whatever
/// came after it in the same reads.
async fn first_line(recv: &mut iroh::endpoint::RecvStream) -> Result<(Vec<u8>, Vec<u8>)> {
    let mut buf = Vec::new();
    let mut chunk = [0u8; 1024];
    loop {
        if let Some(i) = buf.iter().position(|&b| b == b'\n') {
            let rest = buf.split_off(i + 1);
            buf.pop();
            return Ok((buf, rest));
        }
        if buf.len() > FIRST_LINE_LIMIT {
            bail!("the first line is too long");
        }
        let n = recv
            .read(&mut chunk)
            .await?
            .ok_or_else(|| anyhow!("the phone left"))?;
        buf.extend_from_slice(&chunk[..n]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn phone_ids_cant_leave_the_data_folder() {
        assert!(valid_phone_id("abc23xyz"));
        for bad in ["", "../x", "a/b", "A", "a.b", "a b", &"a".repeat(33)] {
            assert!(!valid_phone_id(bad), "{bad:?}");
        }
    }

    #[test]
    fn a_secret_is_spent_once_and_only_while_open() {
        let mut state = State::default();
        let secret = [9u8; 32];
        state.pairings.insert(
            "p1".into(),
            Pairing {
                secret,
                expires: now() + Duration::from_secs(60),
            },
        );
        state.pairings.insert(
            "p2".into(),
            Pairing {
                secret: [3u8; 32],
                expires: now() - Duration::from_secs(1),
            },
        );
        assert_eq!(state.spend(&[8u8; 32]), None);
        assert_eq!(state.spend(&secret[..31]), None);
        assert_eq!(state.spend(&[3u8; 32]), None, "expired");
        assert_eq!(state.spend(&secret).as_deref(), Some("p1"));
        assert_eq!(state.spend(&secret), None, "spent");
        assert!(!state.pairing_open());
    }

    #[test]
    fn the_key_is_made_once_and_kept_private() {
        let dir = std::env::temp_dir().join(format!("noon-gw-key-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("phone-link.key");
        let _ = std::fs::remove_file(&path);
        let first = load_or_create_key(&path).unwrap();
        assert_eq!(load_or_create_key(&path).unwrap(), first);
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
            0o600
        );
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(load_or_create_key(&path).is_err(), "readable by others");
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        std::fs::write(&path, b"short").unwrap();
        assert!(load_or_create_key(&path).is_err(), "wrong size");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn options_need_a_data_folder() {
        let parse = |a: &[&str]| Options::parse(a.iter().map(|s| s.to_string()));
        assert!(parse(&[]).is_err());
        assert!(parse(&["--data"]).is_err());
        assert!(parse(&["--data", "/x", "--bogus"]).is_err());
        let o = parse(&[
            "--data",
            "/x",
            "--relay",
            "https://relay.example/",
            "--relay-only",
        ])
        .unwrap();
        assert_eq!(o.data, PathBuf::from("/x"));
        assert!(o.relay_only && o.relays.len() == 1);
        let two = |b: &str| {
            parse(&[
                "--data",
                "/x",
                "--relay",
                "https://a.example/",
                "--relay",
                b,
            ])
        };
        let relays = two("https://b.example/").unwrap().relays;
        assert_eq!(
            relays[0].to_string(),
            "https://a.example/",
            "the main one first"
        );
        assert_eq!(relays.len(), 2);
        assert!(
            two("https://a.example/?token=x").is_err(),
            "one relay twice"
        );
        let o = parse(&[
            "--pick-relay",
            "--relay",
            "https://a.example/",
            "--relay",
            "https://b.example/",
        ])
        .unwrap();
        assert_eq!(o.pick_relay.map(|r| r.len()), Some(2));
        assert_eq!(parse(&["--pick-relay"]).unwrap().pick_relay, Some(vec![]));
    }

    #[test]
    fn the_relays_tokens_can_come_from_the_environment() {
        let parse = |a: &[&str]| Options::parse(a.iter().map(|s| s.to_string())).unwrap();
        let one = ["--data", "/x", "--relay", "https://a.example/"];
        let two = [&one[..], &["--relay", "https://b.example/"]].concat();
        let names =
            |o: Options| -> Vec<String> { o.relays.iter().map(|r| r.to_string()).collect() };
        let env = |name: &str| match name {
            "NOON_RELAY_TOKEN" => Some("t0k".to_string()),
            _ => None,
        };
        let spare = |name: &str| (name == "NOON_RELAY_TOKEN_2").then(|| "sp".to_string());
        assert_eq!(
            names(parse(&one).with_relay_tokens(env).unwrap()),
            ["https://a.example/?token=t0k"]
        );
        assert_eq!(
            names(parse(&two).with_relay_tokens(spare).unwrap()),
            ["https://a.example/", "https://b.example/?token=sp"]
        );
        assert!(parse(&one)
            .with_relay_tokens(|_| Some("a b".into()))
            .is_err());
        assert!(names(parse(&["--data", "/x"]).with_relay_tokens(env).unwrap()).is_empty());
    }
}
