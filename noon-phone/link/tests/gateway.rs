//! `noon-phone-gateway` as Noon runs it (PH7): the real binary, a relay on
//! this machine, the app's per-phone sockets played by Unix listeners, and
//! phones played by NoonLink endpoints. Nothing here touches the internet.

mod common;

use std::{
    path::{Path, PathBuf},
    process::Stdio,
    time::Duration,
};

use base64::{engine::general_purpose::STANDARD as BASE64, Engine};
use iroh::{
    endpoint::{Connection, ConnectionError, RecvStream, SendStream},
    Endpoint, EndpointId, RelayUrl,
};
use noon_link::{bind, dial, gateway::close, mac_address, LinkConfig};
use serde_json::{json, Value};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines},
    net::UnixListener,
    process::{Child, ChildStdin, ChildStdout, Command},
    sync::mpsc,
    time::timeout,
};

const WAIT: Duration = Duration::from_secs(20);

struct Gateway {
    child: Child,
    stdin: Option<ChildStdin>,
    events: Lines<BufReader<ChildStdout>>,
    mac: EndpointId,
    relay: RelayUrl,
    phone_config: LinkConfig,
    data: PathBuf,
    _server: iroh_relay::server::Server,
}

impl Gateway {
    async fn start() -> Gateway {
        Self::start_with(None).await
    }

    /// With `token`, the relay lets in only clients that present it, and the
    /// gateway and its phones name it `<url>?token=<token>`.
    async fn start_with(token: Option<&str>) -> Gateway {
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

    async fn send(&mut self, command: Value) {
        let mut line = command.to_string();
        line.push('\n');
        let stdin = self.stdin.as_mut().unwrap();
        stdin.write_all(line.as_bytes()).await.unwrap();
        stdin.flush().await.unwrap();
        // Let the gateway read it before a phone dials.
        tokio::time::sleep(Duration::from_millis(100)).await;
    }

    async fn phone(&self) -> Endpoint {
        bind(rand::random(), &self.phone_config, false)
            .await
            .unwrap()
    }

    /// A connection only, for a phone the gateway may refuse at the handshake
    /// (its close can come before a stream could be opened).
    async fn connect(&self, phone: &Endpoint) -> Connection {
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

    async fn dial(&self, phone: &Endpoint) -> (Connection, SendStream, RecvStream) {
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
async fn next_event(events: &mut Lines<BufReader<ChildStdout>>) -> Value {
    loop {
        let event = next_any_event(events).await;
        if event["type"] != "ready" {
            return event;
        }
    }
}

async fn next_any_event(events: &mut Lines<BufReader<ChildStdout>>) -> Value {
    let line = timeout(WAIT, events.next_line())
        .await
        .expect("an event in time")
        .unwrap()
        .expect("a line");
    serde_json::from_str(&line).unwrap()
}

/// How a stand-in app socket behaves.
#[derive(Clone, Copy)]
enum App {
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
fn app_socket(data: &Path, phone: &str) -> mpsc::UnboundedReceiver<String> {
    app_socket_as(data, phone, App::Echo)
}

fn app_socket_as(data: &Path, phone: &str, app: App) -> mpsc::UnboundedReceiver<String> {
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

async fn read_line(recv: &mut RecvStream) -> String {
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

async fn read_line_or_why(recv: &mut RecvStream) -> Result<String, String> {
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
async fn refused_in_band(recv: &mut RecvStream) -> String {
    let line: Value = serde_json::from_str(&read_line(recv).await).unwrap();
    assert_eq!(line["type"], "error", "{line}");
    let rest = timeout(WAIT, recv.read_to_end(1024))
        .await
        .expect("ends in time");
    assert_eq!(rest.expect("finished, not cut off"), b"");
    line["message"].as_str().unwrap().to_string()
}

async fn closed_with(conn: &Connection) -> (u64, String) {
    match timeout(WAIT, conn.closed()).await.expect("closed in time") {
        ConnectionError::ApplicationClosed(close) => (
            close.error_code.into_inner(),
            String::from_utf8_lossy(&close.reason).into_owned(),
        ),
        other => panic!("closed otherwise: {other:?}"),
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_allowed_phone_reaches_its_own_socket_and_no_other() {
    let mut gw = Gateway::start().await;
    let mut p1_socket = app_socket(&gw.data, "p1");
    let mut p3_socket = app_socket(&gw.data, "p3");
    let (phone1, phone3) = (gw.phone().await, gw.phone().await);
    gw.send(json!({"type": "allow", "phones": {
        phone1.id().to_string(): "p1", phone3.id().to_string(): "p3"}}))
        .await;

    let (_c1, mut s1, mut r1) = gw.dial(&phone1).await;
    let (_c3, mut s3, mut r3) = gw.dial(&phone3).await;
    s1.write_all(b"{\"type\":\"hello\"}\nsecond\n")
        .await
        .unwrap();
    s3.write_all(b"three\n").await.unwrap();
    assert_eq!(read_line(&mut r1).await, "p1:{\"type\":\"hello\"}");
    assert_eq!(read_line(&mut r1).await, "p1:second");
    assert_eq!(read_line(&mut r3).await, "p3:three");
    assert_eq!(p1_socket.recv().await.unwrap(), "{\"type\":\"hello\"}");
    assert_eq!(p1_socket.recv().await.unwrap(), "second");
    assert_eq!(p3_socket.recv().await.unwrap(), "three");
    assert!(
        p1_socket.try_recv().is_err() && p3_socket.try_recv().is_err(),
        "nothing crossed over"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_stranger_is_turned_away_when_no_pairing_is_open() {
    let mut gw = Gateway::start().await;
    let stranger = gw.phone().await;
    // Before the app said whom to let in, the gateway can't tell (PH18).
    let conn = gw.connect(&stranger).await;
    assert_eq!(closed_with(&conn).await.0, close::NOON_NOT_READY as u64);
    gw.send(json!({"type": "allow", "phones": {}})).await;
    let conn = gw.connect(&stranger).await;
    let (code, reason) = closed_with(&conn).await;
    assert_eq!(code, close::NOT_PAIRED as u64);
    assert_eq!(reason, close::NOT_PAIRED_TEXT);
}

/// PH17: turned away while still dialling (the close can come before the
/// phone's stream is open), a phone hears why, not "the relay can't be reached".
#[tokio::test(flavor = "multi_thread")]
async fn a_phone_turned_away_while_dialling_hears_why() {
    let mut gw = Gateway::start().await;
    gw.send(json!({"type": "allow", "phones": {}})).await;
    let stranger = gw.phone().await;
    let conn = gw.connect(&stranger).await;
    closed_with(&conn).await;
    let error = noon_link::open_stream(conn).await.unwrap_err();
    let refused = error.downcast_ref::<noon_link::Refused>().expect("why");
    assert_eq!(refused.code as u32, close::NOT_PAIRED);
    assert_eq!(refused.words, close::NOT_PAIRED_TEXT);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_pairing_secret_lets_in_one_phone_once() {
    let mut gw = Gateway::start().await;
    let mut p2_socket = app_socket(&gw.data, "p2");
    let secret: [u8; 32] = rand::random();
    gw.send(json!({"type": "pairing", "phone": "p2", "secret": BASE64.encode(secret), "expires_ms": 60000})).await;

    // The secret and the first protocol line in one write: the gateway keeps
    // what followed the pairing line.
    let phone = gw.phone().await;
    let (_conn, mut send, mut recv) = gw.dial(&phone).await;
    let lines = format!(
        "{}\nhello\n",
        json!({"type": "pair", "secret": BASE64.encode(secret)})
    );
    send.write_all(lines.as_bytes()).await.unwrap();
    assert_eq!(read_line(&mut recv).await, "{\"type\":\"paired\"}");
    let paired = next_event(&mut gw.events).await;
    assert_eq!(
        paired,
        json!({"type": "paired", "phone": "p2", "endpoint": phone.id().to_string()})
    );
    assert_eq!(read_line(&mut recv).await, "p2:hello");
    assert_eq!(p2_socket.recv().await.unwrap(), "hello");

    // Now paired, it comes back without the secret.
    let (_again, mut send, mut recv) = gw.dial(&phone).await;
    send.write_all(b"back\n").await.unwrap();
    assert_eq!(read_line(&mut recv).await, "p2:back");

    // Cut off before it kept "paired", it presents the spent secret again: its key
    // is enough, and nothing new is paired.
    let (_third, mut send, mut recv) = gw.dial(&phone).await;
    send.write_all(lines.as_bytes()).await.unwrap();
    assert_eq!(read_line(&mut recv).await, "{\"type\":\"paired\"}");
    assert_eq!(read_line(&mut recv).await, "p2:hello");
    // Another phone with the same secret, while another pairing is open (so it
    // gets past the handshake): spent.
    let other: [u8; 32] = rand::random();
    gw.send(json!({"type": "pairing", "phone": "p7", "secret": BASE64.encode(other), "expires_ms": 60000})).await;
    let copycat = gw.phone().await;
    let (conn, mut send, mut recv) = gw.dial(&copycat).await;
    send.write_all(lines.as_bytes()).await.unwrap();
    assert_eq!(
        refused_in_band(&mut recv).await,
        close::PAIRING_REFUSED_TEXT
    );
    assert_eq!(closed_with(&conn).await.0, close::PAIRING_REFUSED as u64);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_wrong_or_expired_secret_is_refused() {
    let mut gw = Gateway::start().await;
    gw.send(json!({"type": "allow", "phones": {}})).await;
    let secret: [u8; 32] = rand::random();
    gw.send(json!({"type": "pairing", "phone": "p4", "secret": BASE64.encode(secret), "expires_ms": 60000})).await;
    let guesser = gw.phone().await;
    let (conn, mut send, mut recv) = gw.dial(&guesser).await;
    let wrong: [u8; 32] = rand::random();
    send.write_all(
        format!(
            "{}\n",
            json!({"type": "pair", "secret": BASE64.encode(wrong)})
        )
        .as_bytes(),
    )
    .await
    .unwrap();
    assert_eq!(
        refused_in_band(&mut recv).await,
        close::PAIRING_REFUSED_TEXT
    );
    assert_eq!(
        closed_with(&conn).await,
        (
            close::PAIRING_REFUSED as u64,
            close::PAIRING_REFUSED_TEXT.into()
        )
    );

    gw.send(
        json!({"type": "pairing", "phone": "p5", "secret": BASE64.encode(secret), "expires_ms": 1}),
    )
    .await;
    gw.send(json!({"type": "cancel_pairing", "phone": "p4"}))
        .await;
    let late = gw.phone().await;
    let conn = gw.connect(&late).await;
    assert_eq!(
        closed_with(&conn).await.0,
        close::NOT_PAIRED as u64,
        "no pairing is open any more"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn removing_a_phone_closes_its_connection() {
    let mut gw = Gateway::start().await;
    let _socket = app_socket(&gw.data, "p1");
    let phone = gw.phone().await;
    gw.send(json!({"type": "allow", "phones": {phone.id().to_string(): "p1"}}))
        .await;
    let (conn, mut send, mut recv) = gw.dial(&phone).await;
    send.write_all(b"hi\n").await.unwrap();
    assert_eq!(read_line(&mut recv).await, "p1:hi");
    gw.send(json!({"type": "allow", "phones": {}})).await;
    assert_eq!(
        closed_with(&conn).await,
        (close::REMOVED as u64, close::REMOVED_TEXT.into())
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_phone_whose_socket_isnt_served_hears_noon_isnt_ready() {
    let mut gw = Gateway::start().await;
    let phone = gw.phone().await;
    gw.send(json!({"type": "allow", "phones": {phone.id().to_string(): "p9"}}))
        .await;
    let (conn, mut send, mut recv) = gw.dial(&phone).await;
    send.write_all(b"hello\n").await.unwrap();
    assert_eq!(refused_in_band(&mut recv).await, close::NOON_NOT_READY_TEXT);
    assert_eq!(
        closed_with(&conn).await,
        (
            close::NOON_NOT_READY as u64,
            close::NOON_NOT_READY_TEXT.into()
        )
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn bad_commands_are_reported_and_change_nothing() {
    let mut gw = Gateway::start().await;
    gw.send(json!({"type": "allow", "phones": {"not-a-key": "p1"}}))
        .await;
    assert_eq!(next_event(&mut gw.events).await["type"], "error");
    let phone = gw.phone().await;
    gw.send(json!({"type": "allow", "phones": {phone.id().to_string(): "../escape"}}))
        .await;
    let error = next_event(&mut gw.events).await;
    assert!(
        error["message"]
            .as_str()
            .unwrap()
            .contains("isn't a phone ID"),
        "{error}"
    );
    gw.send(json!({"type": "pairing", "phone": "p1", "secret": "short", "expires_ms": 1000}))
        .await;
    assert_eq!(next_event(&mut gw.events).await["type"], "error");
    gw.send(json!({"type": "nonsense"})).await;
    assert_eq!(next_event(&mut gw.events).await["type"], "error");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_gateway_exits_when_noon_closes_its_input_and_keeps_its_key() {
    let mut gw = Gateway::start().await;
    let first = gw.mac;
    drop(gw.stdin.take());
    let status = timeout(Duration::from_secs(5), gw.child.wait())
        .await
        .expect("exits in time")
        .unwrap();
    assert!(status.success(), "{status:?}");
    // Started again on the same data folder, it's the same Mac.
    let key = std::fs::read(gw.data.join("phone-link.key")).unwrap();
    assert_eq!(key.len(), 32);
    use std::os::unix::fs::PermissionsExt;
    let mode = std::fs::metadata(gw.data.join("phone-link.key"))
        .unwrap()
        .permissions()
        .mode()
        & 0o777;
    assert_eq!(mode, 0o600);
    let again = iroh::SecretKey::from_bytes(&key.try_into().unwrap()).public();
    assert_eq!(again, first);
}

#[tokio::test(flavor = "multi_thread")]
async fn it_answers_while_it_works() {
    let mut gw = Gateway::start().await;
    gw.send(json!({"type": "status"})).await;
    assert_eq!(
        next_event(&mut gw.events).await,
        json!({"type": "alive"}),
        "PH21"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_phone_finds_it_at_the_same_address_after_it_starts_again() {
    // PH21's review: with its relay down, a phone on the same network has only the
    // addresses from its pairing code, so the port must not change.
    let data = std::env::temp_dir().join(format!("noon-gw-port-{}", rand::random::<u32>()));
    std::fs::create_dir_all(&data).unwrap();
    let start = || async {
        let mut child = Command::new(env!("CARGO_BIN_EXE_noon-phone-gateway"))
            .args(["--data", data.to_str().unwrap()])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        let mut events = BufReader::new(child.stdout.take().unwrap()).lines();
        let ready = next_any_event(&mut events).await;
        let addrs: Vec<std::net::SocketAddr> = ready["addrs"]
            .as_array()
            .unwrap()
            .iter()
            .map(|a| a.as_str().unwrap().parse().unwrap())
            .collect();
        (child, ready["id"].as_str().unwrap().to_string(), addrs)
    };
    let stop = |mut child: Child| async move {
        drop(child.stdin.take());
        let _ = timeout(WAIT, child.wait()).await;
    };
    let (child, id, first) = start().await;
    let mac: EndpointId = id.parse().unwrap();
    let port = noon_link::own_port(&mac);
    assert!(!first.is_empty() && first.iter().all(|a| a.port() == port));
    stop(child).await;

    let (mut child, _, _) = start().await;
    let key: [u8; 32] = rand::random();
    let me = iroh::SecretKey::from_bytes(&key).public().to_string();
    let _socket = app_socket(&data, "p1");
    let allow = format!("{}\n", json!({"type": "allow", "phones": {me: "p1"}}));
    let mut stdin = child.stdin.take().unwrap();
    stdin.write_all(allow.as_bytes()).await.unwrap();
    stdin.flush().await.unwrap();
    tokio::time::sleep(Duration::from_millis(100)).await;
    let phone = bind(key, &LinkConfig::default(), false).await.unwrap();
    let (_conn, mut send, mut recv) = dial(&phone, mac_address(mac, None, &first), WAIT)
        .await
        .expect("at the address it had before");
    send.write_all(b"hello\n").await.unwrap();
    assert!(!read_line(&mut recv).await.is_empty());
    phone.close().await;
    child.stdin = Some(stdin);
    stop(child).await;

    // Someone else has the port: any other, rather than none.
    let taken = std::net::UdpSocket::bind(("0.0.0.0", port)).unwrap();
    let (child, _, other) = start().await;
    assert!(!other.is_empty() && other.iter().all(|a| a.port() != port));
    drop(taken);
    stop(child).await;
    let _ = std::fs::remove_dir_all(&data);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_apps_last_words_before_it_closes_reach_the_phone() {
    // PH7's review: closing the connection as soon as the app closed lost
    // them about one time in three. Each round is a new phone, so its
    // connection starts on the relay and moves to a direct path, where the
    // close can overtake the words.
    let mut gw = Gateway::start().await;
    let words = r#"{"type":"error","message":"Update Noon on this Mac."}"#;
    let _socket = app_socket_as(&gw.data, "p1", App::RefuseFirst(words));
    let mut lost = Vec::new();
    for round in 0..20 {
        let phone = gw.phone().await;
        gw.send(json!({"type": "allow", "phones": {phone.id().to_string(): "p1"}}))
            .await;
        let (conn, mut send, mut recv) = gw.dial(&phone).await;
        send.write_all(b"{\"type\":\"hello\"}\n").await.unwrap();
        // A byte at a time, as a slow reader would: a close that overtakes the
        // words cuts the line off.
        match read_line_or_why(&mut recv).await {
            Ok(line) if line == words => {}
            other => lost.push(format!(
                "round {round}: {other:?} {:?}",
                conn.close_reason()
            )),
        }
        conn.close(0u8.into(), b"");
    }
    assert!(lost.is_empty(), "{lost:#?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_phone_that_stops_sending_still_hears_the_app_out() {
    let mut gw = Gateway::start().await;
    let _socket = app_socket_as(&gw.data, "p1", App::ByeAtEnd);
    let phone = gw.phone().await;
    gw.send(json!({"type": "allow", "phones": {phone.id().to_string(): "p1"}}))
        .await;
    let (_conn, mut send, mut recv) = gw.dial(&phone).await;
    send.write_all(b"last\n").await.unwrap();
    send.finish().unwrap();
    assert_eq!(read_line(&mut recv).await, "p1:last");
    assert_eq!(read_line(&mut recv).await, "bye");
    let rest = timeout(WAIT, recv.read_to_end(1024)).await.unwrap();
    assert_eq!(rest.unwrap(), b"");
}

#[tokio::test(flavor = "multi_thread")]
async fn only_a_few_strangers_are_heard_at_once_and_briefly() {
    let mut gw = Gateway::start().await;
    let _socket = app_socket(&gw.data, "p2");
    let secret: [u8; 32] = rand::random();
    gw.send(json!({"type": "pairing", "phone": "p2", "secret": BASE64.encode(secret), "expires_ms": 60000})).await;
    // Strangers that connect and say nothing hold every place. Their streams
    // are kept: a dropped stream ends, which frees its place.
    let full = noon_link::gateway::STRANGERS_AT_ONCE;
    let mut dialing = tokio::task::JoinSet::new();
    for _ in 0..full {
        let (config, mac, relay) = (gw.phone_config.clone(), gw.mac, gw.relay.clone());
        dialing.spawn(async move {
            let stranger = bind(rand::random(), &config, false).await.unwrap();
            let (conn, send, recv) = dial(&stranger, mac_address(mac, Some(relay), &[]), WAIT)
                .await
                .unwrap();
            (stranger, conn, send, recv)
        });
    }
    let silent = dialing.join_all().await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    let one_more = gw.phone().await;
    let conn = gw.connect(&one_more).await;
    let (code, _) = timeout(Duration::from_secs(3), closed_with(&conn))
        .await
        .expect("turned away at once");
    assert_eq!(code, close::NOON_NOT_READY as u64);
    // Each silent one is let go after its few seconds.
    for (_, conn, _, _) in &silent {
        let (code, _) = timeout(Duration::from_secs(8), closed_with(conn))
            .await
            .expect("let go in time");
        assert_eq!(code, 0);
    }
    // Then the phone with the code pairs.
    let phone = gw.phone().await;
    let (_conn, mut send, mut recv) = gw.dial(&phone).await;
    send.write_all(
        format!(
            "{}\n",
            json!({"type": "pair", "secret": BASE64.encode(secret)})
        )
        .as_bytes(),
    )
    .await
    .unwrap();
    assert_eq!(read_line(&mut recv).await, "{\"type\":\"paired\"}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_phone_gets_one_stream() {
    let mut gw = Gateway::start().await;
    let _socket = app_socket(&gw.data, "p1");
    let phone = gw.phone().await;
    gw.send(json!({"type": "allow", "phones": {phone.id().to_string(): "p1"}}))
        .await;
    let (conn, mut send, mut recv) = gw.dial(&phone).await;
    send.write_all(b"one\n").await.unwrap();
    assert_eq!(read_line(&mut recv).await, "p1:one");
    assert!(
        timeout(Duration::from_secs(1), conn.open_bi())
            .await
            .is_err(),
        "a second stream waits for credit the Mac never gives"
    );
    assert!(
        timeout(Duration::from_secs(1), conn.open_uni())
            .await
            .is_err(),
        "no one-way streams"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn the_gateway_exits_when_noon_is_killed_outright() {
    // A shell plays Noon: it holds the only write end of the gateway's input
    // (a FIFO it opened), then becomes `sleep` and is killed with SIGKILL.
    let (relay, root, _server) = common::local_relay().await.unwrap();
    let data = std::env::temp_dir().join(format!(
        "noon-gw-kill-{}-{}",
        std::process::id(),
        rand::random::<u32>()
    ));
    std::fs::create_dir_all(&data).unwrap();
    let root_file = data.join("relay-root.der");
    std::fs::write(&root_file, &root).unwrap();
    let script = r#"fifo="$1/input"; mkfifo "$fifo"
"$2" --data "$1" --relay "$3" --relay-root "$4" < "$fifo" &
echo "gateway $!"
exec 4> "$fifo"
exec sleep 1000"#;
    let mut noon = Command::new("/bin/sh")
        .args(["-c", script, "sh", data.to_str().unwrap()])
        .arg(env!("CARGO_BIN_EXE_noon-phone-gateway"))
        .args([&relay.to_string(), root_file.to_str().unwrap()])
        .stdout(Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let mut lines = BufReader::new(noon.stdout.take().unwrap()).lines();
    let mut gateway = None;
    let mut ready = false;
    while gateway.is_none() || !ready {
        let line = timeout(WAIT, lines.next_line())
            .await
            .expect("output in time")
            .unwrap()
            .expect("a line");
        if let Some(pid) = line.strip_prefix("gateway ") {
            gateway = Some(pid.parse::<i32>().unwrap());
        } else if serde_json::from_str::<Value>(&line).unwrap()["type"] == "ready" {
            ready = true;
        }
    }
    let gateway = gateway.unwrap();
    // SAFETY: signals to processes this test started.
    assert_eq!(unsafe { libc::kill(gateway, 0) }, 0, "the gateway runs");
    noon.start_kill().unwrap();
    noon.wait().await.unwrap();
    let gone = timeout(Duration::from_secs(5), async {
        while unsafe { libc::kill(gateway, 0) } == 0 {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    })
    .await;
    if gone.is_err() {
        unsafe { libc::kill(gateway, libc::SIGKILL) };
    }
    let _ = std::fs::remove_dir_all(&data);
    assert!(gone.is_ok(), "the gateway outlived Noon");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_apps_last_words_arrive_while_the_phone_keeps_sending() {
    let mut gw = Gateway::start().await;
    let words = r#"{"type":"error","message":"This phone connected again."}"#;
    let _socket = app_socket_as(&gw.data, "p1", App::RefuseFirst(words));
    for round in 0..5 {
        let phone = gw.phone().await;
        gw.send(json!({"type": "allow", "phones": {phone.id().to_string(): "p1"}}))
            .await;
        let (conn, mut send, mut recv) = gw.dial(&phone).await;
        send.write_all(b"{\"type\":\"hello\"}\n").await.unwrap();
        let typing = tokio::spawn(async move {
            let mut line = vec![b'x'; 4095];
            line.push(b'\n');
            while send.write_all(&line).await.is_ok() {
                tokio::task::yield_now().await;
            }
        });
        assert_eq!(
            read_line_or_why(&mut recv).await,
            Ok(words.to_string()),
            "round {round}"
        );
        conn.close(0u8.into(), b"");
        typing.abort();
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn pick_relay_names_two_relays_that_answer() {
    // PH8, PH23: the Mac pins the nearest relay and the next one, its spare. A
    // dead candidate is passed over; nothing here touches the internet.
    let (relays, root) = common::local_relays(2).await.unwrap();
    let live: Vec<String> = relays.iter().map(|(url, _)| url.to_string()).collect();
    let dir = std::env::temp_dir().join(format!("noon-gw-pick-{}", rand::random::<u32>()));
    std::fs::create_dir_all(&dir).unwrap();
    let root_file = dir.join("relay-root.der");
    std::fs::write(&root_file, &root).unwrap();
    let pick = |candidates: Vec<String>| {
        let root_file = root_file.clone();
        async move {
            let mut command = Command::new(env!("CARGO_BIN_EXE_noon-phone-gateway"));
            command.arg("--pick-relay");
            for candidate in &candidates {
                command.args(["--relay", candidate]);
            }
            command.args(["--relay-root", root_file.to_str().unwrap()]);
            let output = timeout(Duration::from_secs(30), command.output())
                .await
                .expect("done in time")
                .unwrap();
            assert!(output.status.success(), "{output:?}");
            let line: Value = serde_json::from_slice(&output.stdout).unwrap();
            assert_eq!(line["type"], "relays");
            let mut urls: Vec<String> = serde_json::from_value(line["urls"].clone()).unwrap();
            urls.sort();
            urls
        }
    };
    let dead = "https://127.0.0.1:9/".to_string();
    let mut both = live.clone();
    both.sort();
    assert_eq!(
        pick(vec![dead.clone(), live[0].clone(), live[1].clone()]).await,
        both
    );
    let begun = std::time::Instant::now();
    assert_eq!(pick(vec![dead, live[0].clone()]).await, [live[0].clone()]);
    assert!(
        begun.elapsed() < Duration::from_secs(8),
        "one is enough: {:?}",
        begun.elapsed()
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_phone_reaches_the_mac_through_either_relay() {
    // PH23: a main relay and a spare; a phone names one of them. Either may die.
    let (mut relays, root) = common::local_relays(2).await.unwrap();
    let urls: Vec<RelayUrl> = relays.iter().map(|(url, _)| url.clone()).collect();
    let data = std::env::temp_dir().join(format!("noon-gw-two-{}", rand::random::<u32>()));
    std::fs::create_dir_all(&data).unwrap();
    let root_file = data.join("relay-root.der");
    std::fs::write(&root_file, &root).unwrap();
    let mut child = Command::new(env!("CARGO_BIN_EXE_noon-phone-gateway"))
        .args(["--data", data.to_str().unwrap()])
        .args(["--relay", &urls[0].to_string()])
        .args(["--relay", &urls[1].to_string()])
        .args(["--relay-root", root_file.to_str().unwrap()])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let mut events = BufReader::new(child.stdout.take().unwrap()).lines();
    let state = |online: [bool; 2]| {
        json!([{"url": urls[0].to_string(), "online": online[0]},
               {"url": urls[1].to_string(), "online": online[1]}])
    };
    async fn until(events: &mut Lines<BufReader<ChildStdout>>, relays: &Value) -> Value {
        timeout(Duration::from_secs(60), async {
            loop {
                let event = next_any_event(events).await;
                if event["type"] == "ready" && &event["relays"] == relays {
                    return event;
                }
            }
        })
        .await
        .expect("the relays' states")
    }
    let ready = until(&mut events, &state([true, true])).await;
    assert_eq!(ready["relay"], urls[0].to_string(), "the main one");
    let mac: EndpointId = ready["id"].as_str().unwrap().parse().unwrap();

    let key: [u8; 32] = rand::random();
    let me = iroh::SecretKey::from_bytes(&key).public().to_string();
    let _socket = app_socket(&data, "p1");
    let mut stdin = child.stdin.take().unwrap();
    let allow = format!("{}\n", json!({"type": "allow", "phones": {me: "p1"}}));
    stdin.write_all(allow.as_bytes()).await.unwrap();
    stdin.flush().await.unwrap();
    tokio::time::sleep(Duration::from_millis(100)).await;

    let call = |n: usize| {
        let config = LinkConfig {
            relay: Some(urls[n].clone().into()),
            relay_only: true,
            relay_roots_der: vec![root.clone()],
        };
        let to = mac_address(mac, Some(urls[n].clone()), &[]);
        async move {
            let phone = bind(key, &config, false).await.unwrap();
            let link = dial(&phone, to, Duration::from_secs(5)).await?;
            let (_conn, mut send, mut recv) = link;
            send.write_all(b"hello\n").await.unwrap();
            let line = read_line(&mut recv).await;
            phone.close().await;
            anyhow::Ok(line)
        }
    };
    for n in [0, 1, 0, 1] {
        assert!(!call(n).await.unwrap().is_empty(), "through relay {n}");
    }
    let (_, main) = relays.remove(0);
    main.shutdown().await.unwrap();
    assert!(call(0).await.is_err(), "the main relay is dead");
    assert!(!call(1).await.unwrap().is_empty(), "the spare isn't");
    let ready = until(&mut events, &state([false, true])).await;
    assert_eq!(ready["online"], true, "reached through the spare");

    drop(stdin);
    let _ = timeout(WAIT, child.wait()).await;
    let _ = std::fs::remove_dir_all(&data);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_gateway_names_its_relay_offline_and_says_when_it_reaches_it() {
    // PH8's review: started while its relay is unreachable, the gateway still
    // names the relay (the QR code carries it), and says so once it's reached.
    let (relay, root, _server) = common::local_relay().await.unwrap();
    let late = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = late.local_addr().unwrap().port();
    drop(late);
    let address: RelayUrl = format!("https://127.0.0.1:{port}").parse().unwrap();
    let data = std::env::temp_dir().join(format!("noon-gw-late-{}", rand::random::<u32>()));
    std::fs::create_dir_all(&data).unwrap();
    let root_file = data.join("relay-root.der");
    std::fs::write(&root_file, &root).unwrap();
    let mut child = Command::new(env!("CARGO_BIN_EXE_noon-phone-gateway"))
        .args([
            "--data",
            data.to_str().unwrap(),
            "--relay",
            &address.to_string(),
        ])
        .args(["--relay-root", root_file.to_str().unwrap()])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let mut events = BufReader::new(child.stdout.take().unwrap()).lines();
    let first = next_any_event(&mut events).await;
    assert_eq!(first["type"], "ready", "{first}");
    assert_eq!(first["online"], false, "{first}");
    assert_eq!(first["relay"], address.to_string(), "named while offline");

    // The relay comes up at that address: a proxy to the real one.
    let target = relay.host_str().unwrap().to_string() + ":" + &relay.port().unwrap().to_string();
    let proxy = tokio::spawn(async move {
        let listener = tokio::net::TcpListener::bind(("127.0.0.1", port))
            .await
            .unwrap();
        loop {
            let (mut inbound, _) = listener.accept().await.unwrap();
            let target = target.clone();
            tokio::spawn(async move {
                if let Ok(mut outbound) = tokio::net::TcpStream::connect(target).await {
                    let _ = tokio::io::copy_bidirectional(&mut inbound, &mut outbound).await;
                }
            });
        }
    });
    let online = timeout(Duration::from_secs(60), async {
        loop {
            let event = next_any_event(&mut events).await;
            if event["type"] == "ready" && event["online"] == true {
                return event;
            }
        }
    })
    .await
    .expect("online once the relay answers");
    assert_eq!(online["relay"], address.to_string());
    assert_eq!(online["id"], first["id"]);
    proxy.abort();
    drop(child.stdin.take());
    let _ = timeout(WAIT, child.wait()).await;
    let _ = std::fs::remove_dir_all(&data);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_relay_that_wants_a_token_carries_only_endpoints_that_bring_it() {
    let mut gw = Gateway::start_with(Some("noon-test-token")).await;
    let secret: [u8; 32] = rand::random();
    gw.send(json!({"type": "pairing", "phone": "p9", "secret": BASE64.encode(secret), "expires_ms": 60000})).await;
    let _socket = app_socket(&gw.data, "p9");

    // A phone with the token, through the relay alone, pairs.
    let mut with = gw.phone_config.clone();
    with.relay_only = true;
    let phone = bind(rand::random(), &with, false).await.unwrap();
    let (_conn, mut send, mut recv) = gw.dial(&phone).await;
    let line = format!(
        "{}\n",
        json!({"type": "pair", "secret": BASE64.encode(secret)})
    );
    send.write_all(line.as_bytes()).await.unwrap();
    assert_eq!(read_line(&mut recv).await, "{\"type\":\"paired\"}");

    // One without it can't reach the Mac through that relay.
    let without = LinkConfig {
        relay: Some(gw.relay.clone().into()),
        relay_only: true,
        relay_roots_der: gw.phone_config.relay_roots_der.clone(),
    };
    let stranger = bind(rand::random(), &without, false).await.unwrap();
    let attempt = dial(
        &stranger,
        mac_address(gw.mac, Some(gw.relay.clone()), &[]),
        Duration::from_secs(5),
    )
    .await;
    assert!(attempt.is_err(), "the relay refused it");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_apps_last_words_reach_the_phone_as_noon_quits() {
    let mut gw = Gateway::start().await;
    let _socket = app_socket_as(&gw.data, "p1", App::QuitAfterFirst("{\"type\":\"bye\"}"));
    let phone = gw.phone().await;
    gw.send(json!({"type": "allow", "phones": {phone.id().to_string(): "p1"}}))
        .await;
    let (_conn, mut send, mut recv) = gw.dial(&phone).await;
    send.write_all(b"hello\n").await.unwrap();
    assert_eq!(read_line(&mut recv).await, "p1:hello");
    // Noon quits: the gateway's standard input closes first and its socket
    // about 100 ms later (the worst order: Noon closes its phones' sockets
    // before it exits). The gateway waits 150 ms, then while the phone reads.
    drop(gw.stdin.take());
    assert_eq!(read_line(&mut recv).await, "{\"type\":\"bye\"}");
    let status = timeout(WAIT, gw.child.wait()).await.unwrap().unwrap();
    assert!(status.success());
}
