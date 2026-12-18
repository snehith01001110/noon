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

use std::{net::SocketAddr, time::Duration};

use anyhow::{anyhow, Context, Result};
use iroh::{
    endpoint::{presets, Connection, RecvStream, SendStream},
    Endpoint, EndpointAddr, EndpointId, RelayMode, RelayUrl, SecretKey, TransportAddr,
};
use iroh_relay::tls::CaTlsConfig;

/// The application protocol both ends agree on. A new incompatible framing
/// gets a new name, so an old phone and a new Mac refuse each other at the
/// handshake rather than misreading bytes.
pub const ALPN: &[u8] = b"dev.thenoonlight.noon/phone/1";

/// How an endpoint reaches the network.
#[derive(Clone, Debug, Default)]
pub struct LinkConfig {
    /// The one relay this endpoint keeps a connection to and can be reached
    /// through. None means direct paths only.
    ///
    /// One, never a list: given several, iroh picks its home relay itself and
    /// picks again on its own (after a restart, or when another relay answers
    /// faster). A phone that slept through the change would dial the old one
    /// and find nobody. The Mac's relay is the one in the QR code, and changing
    /// it is the user's explicit act (PH8).
    pub relay: Option<RelayUrl>,
    /// No IP sockets: everything goes through the relay. For measurement
    /// and tests.
    pub relay_only: bool,
    /// Trust only these root certificates (DER) for the relay's TLS, instead
    /// of the web's roots. For tests against a local relay.
    pub relay_roots_der: Vec<Vec<u8>>,
}

impl LinkConfig {
    pub fn with_relay(relay: RelayUrl) -> Self {
        Self {
            relay: Some(relay),
            ..Self::default()
        }
    }
}

/// Binds an endpoint with the given 32-byte secret key. With `accept`, it
/// takes incoming connections for [`ALPN`] (the Mac); without, it only dials
/// (the phone).
pub async fn bind(secret: [u8; 32], config: &LinkConfig, accept: bool) -> Result<Endpoint> {
    let mut builder =
        Endpoint::builder(presets::Minimal).secret_key(SecretKey::from_bytes(&secret));
    builder = match &config.relay {
        None => builder.relay_mode(RelayMode::Disabled),
        Some(relay) => builder.relay_mode(RelayMode::Custom(relay.clone().into())),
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
    if accept {
        builder = builder
            .alpns(vec![ALPN.to_vec()])
            .transport_config(mac_transport());
    }
    builder
        .bind()
        .await
        .context("couldn't start the network endpoint")
}

/// What a phone may hold on the Mac (PH7's review): one stream, the
/// protocol's, and small receive windows. A phone sends keys and small
/// messages; what it receives is bounded by its own endpoint's windows.
fn mac_transport() -> iroh::endpoint::QuicTransportConfig {
    use iroh::endpoint::{QuicTransportConfig, VarInt};
    QuicTransportConfig::builder()
        .max_concurrent_bidi_streams(VarInt::from_u32(1))
        .max_concurrent_uni_streams(VarInt::from_u32(0))
        .stream_receive_window(VarInt::from_u32(256 * 1024))
        .receive_window(VarInt::from_u32(512 * 1024))
        .build()
}

/// Measures the candidate relays and returns the one that answers fastest,
/// for the Mac to pin (PH8). No candidates: n0's public relays (for
/// development and testing). It binds a throwaway endpoint with its own key
/// and accepts nothing.
pub async fn nearest_relay(
    candidates: &[RelayUrl],
    relay_roots_der: &[Vec<u8>],
    wait: Duration,
) -> Result<RelayUrl> {
    let mut builder = Endpoint::builder(presets::Minimal).secret_key(SecretKey::generate());
    builder = if candidates.is_empty() {
        builder.relay_mode(RelayMode::Default)
    } else {
        builder.relay_mode(RelayMode::Custom(candidates.iter().cloned().collect()))
    };
    if !relay_roots_der.is_empty() {
        let roots = relay_roots_der
            .iter()
            .map(|der| rustls_pki_types::CertificateDer::from(der.clone()));
        builder = builder.ca_tls_config(CaTlsConfig::custom_roots(roots));
    }
    let endpoint = builder
        .bind()
        .await
        .context("couldn't start the network endpoint")?;
    let online = tokio::time::timeout(wait, endpoint.online()).await;
    let nearest = endpoint.addr().relay_urls().next().cloned();
    endpoint.close().await;
    match (online, nearest) {
        (Ok(()), Some(url)) => Ok(url),
        _ => Err(anyhow!("none of the relays answered")),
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

/// Dials the Mac and opens the stream the phone protocol runs on.
pub async fn dial(
    endpoint: &Endpoint,
    mac: EndpointAddr,
    timeout: Duration,
) -> Result<(Connection, SendStream, RecvStream)> {
    tokio::time::timeout(timeout, async {
        let conn = endpoint
            .connect(mac, ALPN)
            .await
            .context("couldn't reach the Mac")?;
        let (send, recv) = conn.open_bi().await.context("the Mac closed the link")?;
        Ok((conn, send, recv))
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
