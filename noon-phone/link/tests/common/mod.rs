//! What the tests and examples share: a relay on this machine, with its own
//! self-signed certificate, which the endpoints trust as their only root.

use std::net::Ipv4Addr;

use anyhow::{Context, Result};
use iroh::RelayUrl;
use iroh_relay::server::{
    testing::self_signed_tls_certs_and_config, Access, AccessControl, AllowAll, CertConfig,
    ClientRequest, RelayConfig, RelayUrls, Server, ServerConfig, TlsConfig,
};

/// Lets in only clients that present this bearer token, as iroh-relay's
/// `access.shared_token` does (deploy/relay/).
#[derive(Debug)]
pub struct TokenOnly(pub String);

impl AccessControl for TokenOnly {
    async fn on_connect(&self, request: &ClientRequest) -> Access {
        if request.auth_token().as_deref() == Some(self.0.as_str()) {
            Access::Allow
        } else {
            Access::Deny { reason: None }
        }
    }
}

/// Starts a relay on 127.0.0.1. Returns its URL, its certificate (DER) and
/// the server, which stops when dropped.
#[allow(dead_code)]
pub async fn local_relay() -> Result<(RelayUrl, Vec<u8>, Server)> {
    let (mut relays, root) = local_relays(1).await?;
    let (url, server) = relays.remove(0);
    Ok((url, root, server))
}

/// Starts `count` relays on 127.0.0.1 sharing one certificate (DER, returned
/// beside them), so one root trusts them all.
pub async fn local_relays(count: usize) -> Result<(Vec<(RelayUrl, Server)>, Vec<u8>)> {
    local_relays_at(&vec![0; count]).await
}

/// Starts a relay on each of these ports of 127.0.0.1 (0: any), sharing one
/// certificate.
pub async fn local_relays_at(ports: &[u16]) -> Result<(Vec<(RelayUrl, Server)>, Vec<u8>)> {
    local_relays_with(ports, None).await
}

/// As [`local_relays_at`]; with `token`, each relay lets in only clients that
/// present it.
pub async fn local_relays_with(
    ports: &[u16],
    token: Option<&str>,
) -> Result<(Vec<(RelayUrl, Server)>, Vec<u8>)> {
    let set = LocalRelaySet::new(token);
    let mut relays = Vec::new();
    for &port in ports {
        relays.push(set.start(port).await?);
    }
    Ok((relays, set.root()))
}

/// Relays on 127.0.0.1 sharing one certificate, so one root trusts them all,
/// and a relay stopped can start again on its port with the same certificate
/// (PH13: a relay restart).
pub struct LocalRelaySet {
    root: Vec<u8>,
    cert: Box<dyn Fn() -> CertConfig + Send + Sync>,
    token: Option<String>,
}

impl LocalRelaySet {
    pub fn new(token: Option<&str>) -> Self {
        let (certs, server_config) = self_signed_tls_certs_and_config();
        Self {
            root: certs[0].to_vec(),
            cert: Box::new(move || CertConfig::Manual {
                server_config: server_config.clone(),
            }),
            token: token.map(str::to_string),
        }
    }

    /// The certificate (DER) the endpoints trust.
    pub fn root(&self) -> Vec<u8> {
        self.root.clone()
    }

    /// Starts a relay on this port of 127.0.0.1 (0: any).
    pub async fn start(&self, port: u16) -> Result<(RelayUrl, Server)> {
        let listener = std::net::TcpListener::bind((Ipv4Addr::LOCALHOST, port))?;
        let tls = TlsConfig::from_https_listener(listener, (self.cert)())?;
        let url = format!("https://{}", tls.https_bind_addr);
        let mut relay = RelayConfig::new((Ipv4Addr::LOCALHOST, 0));
        relay.tls = Some(tls);
        relay.access = match &self.token {
            Some(token) => std::sync::Arc::new(TokenOnly(token.clone())),
            None => std::sync::Arc::new(AllowAll),
        };
        relay.relay_urls = Some(RelayUrls::new([url.parse()?])?);
        let mut config = ServerConfig::default();
        config.relay = Some(relay);
        let server = Server::spawn(config).await?;
        let url: RelayUrl = format!("https://{}", server.https_addr().context("https")?).parse()?;
        Ok((url, server))
    }
}

/// One of n0's public relays (for development and testing only), for the
/// examples' `--public` runs: `NOON_PUBLIC_RELAY`, else the first of n0's.
#[allow(dead_code)]
pub fn public_relay() -> Result<RelayUrl> {
    match std::env::var("NOON_PUBLIC_RELAY") {
        Ok(url) => Ok(url.parse()?),
        Err(_) => iroh::RelayMode::Default
            .relay_map()
            .urls::<Vec<RelayUrl>>()
            .into_iter()
            .next()
            .context("n0 lists no relays"),
    }
}

/// The Mac's side for tests: an endpoint that echoes what a phone sends.
/// Returns it once it's reachable through `relay`.
#[allow(dead_code)]
pub async fn echo_mac(config: &noon_link::LinkConfig) -> Result<iroh::Endpoint> {
    let mac = noon_link::bind(rand::random(), config, true).await?;
    tokio::time::timeout(std::time::Duration::from_secs(20), mac.online())
        .await
        .context("the Mac endpoint never reached its relay")?;
    let accept = mac.clone();
    tokio::spawn(async move {
        while let Some(incoming) = accept.accept().await {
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
    Ok(mac)
}
