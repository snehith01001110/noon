//! NoonLink: how Noon for iPhone reaches the Mac (docs/PHONE_ANYWHERE_SPRINT.md).
//!
//! One QUIC connection over iroh, dialled by the Mac's public key. It goes
//! direct when the two networks allow it, and through a relay otherwise. Both
//! ends authenticate by key (TLS 1.3 with raw public keys), so a relay only
//! carries ciphertext it can't read. The phone protocol's JSON lines travel on
//! one bidirectional stream.
//!
//! The Rust API here serves the Mac's gateway and the tests. [`ffi`] is the
//! small blocking C API that the iPhone app calls.

pub mod ffi;
pub mod gateway;

use std::{
    fmt,
    net::{Ipv4Addr, Ipv6Addr, SocketAddr},
    str::FromStr,
    time::Duration,
};

use anyhow::{anyhow, Context, Result};
use iroh::{
    endpoint::{presets, BindOpts, Builder, Connection, ConnectionError, RecvStream, SendStream},
    Endpoint, EndpointAddr, EndpointId, RelayConfig, RelayMap, RelayMode, RelayUrl, SecretKey,
    TransportAddr,
};
use iroh_relay::tls::CaTlsConfig;

/// A relay as Noon names it (PH11): `https://name[:port]/`, optionally with
/// `?token=<token>` when the relay lets in only clients that present it
/// (iroh-relay's `access.shared_token`; deploy/relay/). The token is sent as
/// `Authorization: Bearer`, never as part of the address iroh dials, and the
/// string with it travels unchanged through the QR code, the `relay` message
/// and Settings.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Relay {
    pub url: RelayUrl,
    pub token: Option<String>,
}

impl Relay {
    pub fn new(url: RelayUrl) -> Self {
        Self { url, token: None }
    }

    /// This relay with this token (the same rule as in an address).
    pub fn with_token(self, token: &str) -> Result<Self> {
        if !valid_token(token) {
            return Err(anyhow!("a relay's token is 1–256 letters, digits and -._~"));
        }
        Ok(Self {
            token: Some(token.to_string()),
            ..self
        })
    }

    fn config(&self) -> RelayConfig {
        let config = RelayConfig::from(self.url.clone());
        match &self.token {
            Some(token) => config.with_auth_token(token.clone()),
            None => config,
        }
    }
}

/// 1–256 characters a URL query and an HTTP header both carry unchanged.
fn valid_token(token: &str) -> bool {
    (1..=256).contains(&token.len())
        && token
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-._~".contains(&b))
}

impl FromStr for Relay {
    type Err = anyhow::Error;

    fn from_str(text: &str) -> Result<Self> {
        let (base, query) = match text.split_once('?') {
            Some((base, query)) => (base, Some(query)),
            None => (text, None),
        };
        let url: RelayUrl = base
            .parse()
            .map_err(|e| anyhow!("not a relay address: {e}"))?;
        let token = match query {
            None => None,
            Some(query) => match query.strip_prefix("token=") {
                Some(token) if valid_token(token) => Some(token.to_string()),
                _ => {
                    return Err(anyhow!(
                        "a relay address takes only ?token=<letters, digits, -._~>"
                    ))
                }
            },
        };
        Ok(Self { url, token })
    }
}

impl From<RelayUrl> for Relay {
    fn from(url: RelayUrl) -> Self {
        Self::new(url)
    }
}

impl fmt::Display for Relay {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match &self.token {
            Some(token) => write!(f, "{}?token={token}", self.url),
            None => write!(f, "{}", self.url),
        }
    }
}

/// The application protocol both ends agree on. A new incompatible framing
/// gets a new name, so an old phone and a new Mac refuse each other at the
/// handshake rather than misreading bytes.
pub const ALPN: &[u8] = b"dev.thenoonlight.noon/phone/1";

/// How an endpoint reaches the network.
#[derive(Clone, Debug, Default)]
pub struct LinkConfig {
    /// The one relay this endpoint keeps a connection to and can be reached
    /// through. None means direct paths only. A Mac with a spare relay has an
    /// endpoint on each (PH23).
    ///
    /// One, never a list: given several, iroh picks its home relay itself and
    /// picks again on its own (after a restart, or when another relay answers
    /// faster). A phone that slept through the change would dial the old one
    /// and find nobody. The Mac's relay is the one in the QR code, and changing
    /// it is the user's explicit act (PH8).
    pub relay: Option<Relay>,
    /// No IP sockets: everything goes through the relay. For measurement
    /// and tests.
    pub relay_only: bool,
    /// Trust only these root certificates (DER) for the relay's TLS, instead
    /// of the web's roots. For tests against a local relay.
    pub relay_roots_der: Vec<Vec<u8>>,
}

impl LinkConfig {
    pub fn with_relay(relay: impl Into<Relay>) -> Self {
        Self {
            relay: Some(relay.into()),
            ..Self::default()
        }
    }
}

/// Binds an endpoint with the given 32-byte secret key. With `accept`, it
/// takes incoming connections for [`ALPN`] (the Mac); without, it only dials
/// (the phone).
pub async fn bind(secret: [u8; 32], config: &LinkConfig, accept: bool) -> Result<Endpoint> {
    if accept && !config.relay_only {
        // PH21: the same port each time, so the addresses a phone has from its
        // pairing code stay right when the Mac's end starts again.
        let port = own_port(&SecretKey::from_bytes(&secret).public());
        let kept = builder(secret, config, accept)?
            .bind_addr((Ipv4Addr::UNSPECIFIED, port))?
            .bind_addr_with_opts(
                (Ipv6Addr::UNSPECIFIED, port),
                BindOpts::default().set_is_required(false),
            )?;
        if let Ok(endpoint) = kept.bind().await {
            return Ok(endpoint);
        }
        // Someone has it: any other.
    }
    builder(secret, config, accept)?
        .bind()
        .await
        .context("couldn't start the network endpoint")
}

/// The port this key's endpoint listens on, unless it's taken: one of macOS's
/// dynamic ones.
pub fn own_port(id: &EndpointId) -> u16 {
    49152 + u16::from_be_bytes([id.as_bytes()[0], id.as_bytes()[1]]) % 16384
}

fn builder(secret: [u8; 32], config: &LinkConfig, accept: bool) -> Result<Builder> {
    let mut builder =
        Endpoint::builder(presets::Minimal).secret_key(SecretKey::from_bytes(&secret));
    builder = match &config.relay {
        None => builder.relay_mode(RelayMode::Disabled),
        Some(relay) => builder.relay_mode(RelayMode::Custom(RelayMap::from(relay.config()))),
    };
    if config.relay_only {
        if config.relay.is_none() {
            return Err(anyhow!("relay_only needs a relay"));
        }
        builder = builder.clear_ip_transports();
    }
    if !config.relay_roots_der.is_empty() {
        let roots = config
            .relay_roots_der
            .iter()
            .map(|der| rustls_pki_types::CertificateDer::from(der.clone()));
        builder = builder.ca_tls_config(CaTlsConfig::custom_roots(roots));
    }
    Ok(if accept {
        builder
            .alpns(vec![ALPN.to_vec()])
            .transport_config(mac_transport())
    } else {
        builder.transport_config(phone_transport())
    })
}

/// What a phone may hold on the Mac (PH7's review): one stream, the
/// protocol's, and small receive windows. A phone sends keys and small
/// messages. PH19: at most 512 KB of output waits here for a slow phone (Noon
/// keeps it far lower with a phone that confirms what it drew).
fn mac_transport() -> iroh::endpoint::QuicTransportConfig {
    use iroh::endpoint::{QuicTransportConfig, VarInt};
    QuicTransportConfig::builder()
        .max_concurrent_bidi_streams(VarInt::from_u32(1))
        .max_concurrent_uni_streams(VarInt::from_u32(0))
        .stream_receive_window(VarInt::from_u32(256 * 1024))
        .receive_window(VarInt::from_u32(512 * 1024))
        .send_window(512 * 1024)
        .build()
}

/// PH19: what may be on its way to the phone without having been read there.
/// An older Noon on the Mac sends without waiting for it to be drawn.
fn phone_transport() -> iroh::endpoint::QuicTransportConfig {
    use iroh::endpoint::{QuicTransportConfig, VarInt};
    QuicTransportConfig::builder()
        .stream_receive_window(VarInt::from_u32(256 * 1024))
        .receive_window(VarInt::from_u32(512 * 1024))
        .build()
}

/// The candidate relays that answer, nearest first, for the Mac to pin (PH8,
/// PH23: the second is the spare). No candidates: n0's public relays (for
/// development and testing). Each is called at once by an endpoint of its own
/// with a throwaway key, so the order is the order in which they were ready.
pub async fn nearest_relays(
    candidates: &[Relay],
    relay_roots_der: &[Vec<u8>],
    wait: Duration,
) -> Result<Vec<Relay>> {
    let candidates: Vec<Relay> = if candidates.is_empty() {
        let n0 = RelayMode::Default.relay_map().urls::<Vec<RelayUrl>>();
        n0.into_iter().map(Relay::new).collect()
    } else {
        candidates.to_vec()
    };
    let wanted = candidates.len().min(2);
    let mut calls = tokio::task::JoinSet::new();
    for relay in candidates {
        let config = LinkConfig {
            relay: Some(relay.clone()),
            relay_only: true,
            relay_roots_der: relay_roots_der.to_vec(),
        };
        calls.spawn(async move {
            let endpoint = bind(SecretKey::generate().to_bytes(), &config, false).await?;
            let online = tokio::time::timeout(wait, endpoint.online()).await;
            tokio::spawn(async move { endpoint.close().await });
            online.map(|()| relay).map_err(|_| anyhow!("no answer"))
        });
    }
    let mut answered = Vec::new();
    let mut until = tokio::time::Instant::now() + wait;
    while let Ok(Some(call)) = tokio::time::timeout_at(until, calls.join_next()).await {
        if let Ok(Ok(relay)) = call {
            answered.push(relay);
            if answered.len() == wanted {
                break;
            }
            // One is enough to pair with: the others get a moment more.
            until = until.min(tokio::time::Instant::now() + Duration::from_secs(3));
        }
    }
    match answered.is_empty() {
        true => Err(anyhow!("none of the relays answered")),
        false => Ok(answered),
    }
}

/// Where to find the Mac: its key, its relay, and any addresses it listed
/// (hints; iroh finds paths itself).
pub fn mac_address(id: EndpointId, relay: Option<RelayUrl>, addrs: &[SocketAddr]) -> EndpointAddr {
    let mut addr = EndpointAddr::new(id);
    if let Some(relay) = relay {
        addr = addr.with_relay_url(relay);
    }
    for ip in addrs {
        addr = addr.with_ip_addr(*ip);
    }
    addr
}

/// PH17: the Mac's gateway turned this phone away while it was still dialling,
/// with a code (`gateway::close`) and words.
#[derive(Clone, Debug)]
pub struct Refused {
    pub code: i32,
    pub words: String,
}

impl std::fmt::Display for Refused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.words)
    }
}

impl std::error::Error for Refused {}

impl Refused {
    /// The gateway's close, when that is why the connection ended.
    fn of(reason: Option<&ConnectionError>) -> Option<Self> {
        match reason {
            Some(ConnectionError::ApplicationClosed(close)) => {
                let code = i32::try_from(close.error_code.into_inner()).unwrap_or(i32::MAX);
                (code > 0).then(|| Refused {
                    code,
                    words: String::from_utf8_lossy(&close.reason).into_owned(),
                })
            }
            _ => None,
        }
    }
}

/// The stream the phone protocol runs on, on a new connection.
pub async fn open_stream(conn: Connection) -> Result<(Connection, SendStream, RecvStream)> {
    match conn.open_bi().await {
        Ok((send, recv)) => Ok((conn, send, recv)),
        Err(e) => Err(match Refused::of(Some(&e)) {
            Some(refused) => refused.into(),
            None => anyhow::Error::from(e).context("the Mac closed the link"),
        }),
    }
}

/// Dials the Mac and opens the stream the phone protocol runs on. A Mac that
/// turns the phone away meanwhile fails it with [`Refused`].
pub async fn dial(
    endpoint: &Endpoint,
    mac: EndpointAddr,
    timeout: Duration,
) -> Result<(Connection, SendStream, RecvStream)> {
    tokio::time::timeout(timeout, async {
        let conn = match endpoint.connect(mac, ALPN).await {
            Ok(conn) => conn,
            Err(e) => {
                let e = anyhow::Error::from(e);
                let closed = e.chain().find_map(|cause| cause.downcast_ref());
                return Err(match Refused::of(closed) {
                    Some(refused) => refused.into(),
                    None => e.context("couldn't reach the Mac"),
                });
            }
        };
        open_stream(conn).await
    })
    .await
    .map_err(|_| anyhow!("timed out reaching the Mac"))?
}

/// Which way a connection's traffic goes right now.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Route {
    Unknown = 0,
    Relay = 1,
    Direct = 2,
}

/// The selected path of a connection.
pub fn route(conn: &Connection) -> Route {
    for path in conn.paths().iter() {
        if path.is_selected() {
            return match path.remote_addr() {
                TransportAddr::Relay(_) => Route::Relay,
                _ => Route::Direct,
            };
        }
    }
    Route::Unknown
}

/// Parses an endpoint ID in `EndpointId`'s own text form.
pub fn parse_id(text: &str) -> Result<EndpointId> {
    text.trim()
        .parse()
        .map_err(|e| anyhow!("not a Noon key: {e}"))
}

#[cfg(test)]
mod relay_tests {
    use super::Relay;

    #[test]
    fn a_relay_address_may_carry_a_token() {
        let plain: Relay = "https://relay.example.com/".parse().unwrap();
        assert_eq!(plain.token, None);
        assert_eq!(plain.to_string(), "https://relay.example.com/");

        let with: Relay = "https://relay.example.com/?token=Ab-9._~z".parse().unwrap();
        assert_eq!(
            with.url, plain.url,
            "the token isn't part of what iroh dials"
        );
        assert_eq!(with.token.as_deref(), Some("Ab-9._~z"));
        assert_eq!(
            with.to_string(),
            "https://relay.example.com/?token=Ab-9._~z"
        );
        assert_eq!(with.to_string().parse::<Relay>().unwrap(), with);
    }

    #[test]
    fn anything_else_after_the_address_is_refused() {
        for bad in [
            "https://relay.example.com/?token=",
            "https://relay.example.com/?token=a b",
            "https://relay.example.com/?token=a&x=1",
            "https://relay.example.com/?other=1",
            "https://relay.example.com/?token=a\nb",
            "https://relay.example.com/?token=%41",
            "not a url?token=a",
        ] {
            assert!(bad.parse::<Relay>().is_err(), "{bad}");
        }
        let long = format!("https://r.example/?token={}", "a".repeat(257));
        assert!(long.parse::<Relay>().is_err());
    }
}
