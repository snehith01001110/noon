//! The gateway as Noon runs it, with stand-ins for Noon's sockets and its phones: what the
//! gateway's tests share.

use std::{
    path::{Path, PathBuf},
    process::Stdio,
    time::Duration,
};

use iroh::{
    endpoint::{Connection, ConnectionError, RecvStream, SendStream},
    Endpoint, EndpointId, RelayUrl,
};
use noon_link::{bind, dial, mac_address, LinkConfig};
use serde_json::Value;
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines},
    net::UnixListener,
    process::{Child, ChildStdin, ChildStdout, Command},
    sync::mpsc,
    time::timeout,
};

use crate::common;

pub const WAIT: Duration = Duration::from_secs(20);

pub struct Gateway {
    pub child: Child,
    pub stdin: Option<ChildStdin>,
    pub events: Lines<BufReader<ChildStdout>>,
    pub mac: EndpointId,
    pub relay: RelayUrl,
    pub phone_config: LinkConfig,
    pub data: PathBuf,
    _server: iroh_relay::server::Server,
}

impl Gateway {
    pub async fn start() -> Gateway {
        Self::start_with(None).await
    }

    /// With `token`, the relay lets in only clients that present it, and the
    /// gateway and its phones name it `<url>?token=<token>`.
    pub async fn start_with(token: Option<&str>) -> Gateway {
        let (mut relays, root) = common::local_relays_with(&[0], token).await.unwrap();
        let (relay, server) = relays.remove(0);
        let relay_text = match token {
            Some(token) => format!("{relay}?token={token}"),
            None => relay.to_string(),
        };
        let data = std::env::temp_dir().join(format!(
            "noon-gw-{}-{}",
            std::process::id(),
            rand::random::<u32>()
        ));
        std::fs::create_dir_all(&data).unwrap();
        let root_file = data.join("relay-root.der");
        std::fs::write(&root_file, &root).unwrap();
        let mut child = Command::new(env!("CARGO_BIN_EXE_noon-phone-gateway"))
            .args(["--data", data.to_str().unwrap(), "--relay", &relay_text])
            .args(["--relay-root", root_file.to_str().unwrap()])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        let mut events = BufReader::new(child.stdout.take().unwrap()).lines();
        let ready = next_any_event(&mut events).await;
        assert_eq!(ready["type"], "ready", "{ready}");
        assert_eq!(ready["online"], true, "{ready}");
        assert_eq!(ready["relay"], relay_text, "the one relay it was given");
        Gateway {
            mac: ready["id"].as_str().unwrap().parse().unwrap(),
            stdin: child.stdin.take(),
            child,
            events,
            phone_config: LinkConfig {
                relay: Some(relay_text.parse().unwrap()),
                relay_only: false,
                relay_roots_der: vec![root],
            },
            relay,
            data,
            _server: server,
        }
    }

    pub async fn send(&mut self, command: Value) {
        let mut line = command.to_string();
        line.push('\n');
        let stdin = self.stdin.as_mut().unwrap();
        stdin.write_all(line.as_bytes()).await.unwrap();
        stdin.flush().await.unwrap();
        // Let the gateway read it before a phone dials.
        tokio::time::sleep(Duration::from_millis(100)).await;
    }

    pub async fn phone(&self) -> Endpoint {
        bind(rand::random(), &self.phone_config, false)
            .await
            .unwrap()
    }

    /// A connection only, for a phone the gateway may refuse at the handshake
    /// (its close can come before a stream could be opened).
    pub async fn connect(&self, phone: &Endpoint) -> Connection {
        timeout(
            WAIT,
            phone.connect(
                mac_address(self.mac, Some(self.relay.clone()), &[]),
                noon_link::ALPN,
            ),
        )
        .await
        .expect("connected in time")
        .unwrap()
    }

    pub async fn dial(&self, phone: &Endpoint) -> (Connection, SendStream, RecvStream) {
        dial(
            phone,
            mac_address(self.mac, Some(self.relay.clone()), &[]),
            WAIT,
        )
        .await
        .unwrap()
    }
}

impl Drop for Gateway {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.data);
    }
}

/// The next event that isn't a repeated `ready` (the gateway sends one again
/// whenever its relay connection or addresses change).
pub async fn next_event(events: &mut Lines<BufReader<ChildStdout>>) -> Value {
    loop {
        let event = next_any_event(events).await;
        if event["type"] != "ready" {
            return event;
        }
    }
}

pub async fn next_any_event(events: &mut Lines<BufReader<ChildStdout>>) -> Value {
    let line = timeout(WAIT, events.next_line())
        .await
        .expect("an event in time")
        .unwrap()
        .expect("a line");
    serde_json::from_str(&line).unwrap()
}

/// How a stand-in app socket behaves.
#[derive(Clone, Copy)]
pub enum App {
    /// Answers each line with `<phone>:<line>`.
    Echo,
    /// Answers the first line with one line and closes at once, as
    /// PhoneRelay's `refuse` does.
    RefuseFirst(&'static str),
    /// Echoes, and when the phone's side ends, says `bye` and closes.
    ByeAtEnd,
    /// Echoes the first line, then 100 ms later says these words and closes
    /// (as Noon does when it quits, its pipe to the gateway closed meanwhile).
    QuitAfterFirst(&'static str),
}

/// The app's socket for one phone: it answers each line with
/// `<phone>:<line>`, and reports the lines it got.
pub fn app_socket(data: &Path, phone: &str) -> mpsc::UnboundedReceiver<String> {
    app_socket_as(data, phone, App::Echo)
}

pub fn app_socket_as(data: &Path, phone: &str, app: App) -> mpsc::UnboundedReceiver<String> {
    let path = noon_link::gateway::socket_path(data, phone);
    let listener = UnixListener::bind(&path).unwrap();
    let (tx, rx) = mpsc::unbounded_channel();
    let phone = phone.to_string();
    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            let (tx, phone) = (tx.clone(), phone.clone());
            tokio::spawn(async move {
                let (read, mut write) = stream.into_split();
                let mut lines = BufReader::new(read).lines();
                while let Ok(Some(line)) = lines.next_line().await {
                    let _ = tx.send(line.clone());
                    if let App::RefuseFirst(words) = app {
                        let _ = write.write_all(format!("{words}\n").as_bytes()).await;
                        return;
                    }
                    if let App::QuitAfterFirst(words) = app {
                        let _ = write
                            .write_all(format!("{phone}:{line}\n").as_bytes())
                            .await;
                        tokio::time::sleep(Duration::from_millis(100)).await;
                        let _ = write.write_all(format!("{words}\n").as_bytes()).await;
                        return;
                    }
                    if write
                        .write_all(format!("{phone}:{line}\n").as_bytes())
                        .await
                        .is_err()
                    {
                        return;
                    }
                }
                if let App::ByeAtEnd = app {
                    let _ = write.write_all(b"bye\n").await;
                }
            });
        }
    });
    rx
}

pub async fn read_line(recv: &mut RecvStream) -> String {
    let mut line = Vec::new();
    let mut byte = [0u8; 1];
    loop {
        timeout(WAIT, recv.read_exact(&mut byte))
            .await
            .expect("a line in time")
            .expect("the stream stays open");
        if byte[0] == b'\n' {
            return String::from_utf8(line).unwrap();
        }
        line.push(byte[0]);
    }
}

pub async fn read_line_or_why(recv: &mut RecvStream) -> Result<String, String> {
    let mut line = Vec::new();
    let mut byte = [0u8; 1];
    loop {
        match timeout(WAIT, recv.read_exact(&mut byte)).await {
            Err(_) => return Err("timed out".into()),
            Ok(Err(e)) => return Err(format!("{e:?}")),
            Ok(Ok(())) if byte[0] == b'\n' => return Ok(String::from_utf8_lossy(&line).into()),
            Ok(Ok(())) => line.push(byte[0]),
        }
    }
}

/// A refusal's words, sent on the stream before the stream ends.
pub async fn refused_in_band(recv: &mut RecvStream) -> String {
    let line: Value = serde_json::from_str(&read_line(recv).await).unwrap();
    assert_eq!(line["type"], "error", "{line}");
    let rest = timeout(WAIT, recv.read_to_end(1024))
        .await
        .expect("ends in time");
    assert_eq!(rest.expect("finished, not cut off"), b"");
    line["message"].as_str().unwrap().to_string()
}

pub async fn closed_with(conn: &Connection) -> (u64, String) {
    match timeout(WAIT, conn.closed()).await.expect("closed in time") {
        ConnectionError::ApplicationClosed(close) => (
            close.error_code.into_inner(),
            String::from_utf8_lossy(&close.reason).into_owned(),
        ),
        other => panic!("closed otherwise: {other:?}"),
    }
}
