//! `noon-push`: hands a Mac's notifications for Noon for iPhone to Apple.
//!
//! Apple takes pushes only from whoever holds the app's key, so the Macs send
//! theirs here. This server can't read them: what a notification says is
//! encrypted by the Mac for that iPhone, and the words Apple sees are fixed
//! (`apns::payload`). It stores nothing and logs no one: no accounts, no tokens.
//! Its limits hold a sender's address and an iPhone's token in memory for some
//! minutes (`limits`). docs/PHONE.md has the protocol; deploy/push/ runs it.

pub mod apns;
pub mod limits;
pub mod request;

use std::{
    convert::Infallible,
    net::{IpAddr, SocketAddr},
    path::{Path, PathBuf},
    sync::{Arc, RwLock},
    time::Duration,
};

use anyhow::{anyhow, Context, Result};
use bytes::Bytes;
use http_body_util::{BodyExt, Full, Limited};
use hyper::{body::Incoming, service::service_fn, Method, Request, Response, StatusCode};
use hyper_util::rt::{TokioIo, TokioTimer};
use rustls::{
    pki_types::{pem::PemObject, CertificateDer, PrivateKeyDer},
    ServerConfig,
};
use tokio::{net::TcpListener, sync::Semaphore, time::timeout};
use tokio_rustls::TlsAcceptor;

use crate::{
    apns::{Apns, Outcome},
    limits::{sender, Connections, Limiter, COST_OF_GONE, LOOK, PER_PHONE, PER_SENDER},
    request::{Push, MAX_BODY},
};

/// Connections served at once; more wait to be accepted.
const CONNECTIONS: usize = 512;
/// The TLS handshake, a request's head and its body each get this long.
const PATIENCE: Duration = Duration::from_secs(10);
/// A connection's whole life; a Mac opens another when it needs one.
const CONNECTION_LIFE: Duration = Duration::from_secs(120);
/// How often the certificate file is looked at again.
const CERTIFICATE_LOOK: Duration = Duration::from_secs(3600);

pub struct Server {
    pub apns: Apns,
    senders: Limiter<IpAddr>,
    phones: Limiter<String>,
}

impl Server {
    pub fn new(apns: Apns) -> Self {
        Self {
            apns,
            senders: Limiter::new(PER_SENDER),
            phones: Limiter::new(PER_PHONE),
        }
    }

    async fn push(&self, from: IpAddr, body: &[u8]) -> (StatusCode, serde_json::Value) {
        use serde_json::json;
        let from = sender(from);
        if !self.senders.allow(from) {
            return (
                StatusCode::TOO_MANY_REQUESTS,
                json!({"reason": "too many from here"}),
            );
        }
        let push = match Push::parse(body) {
            Ok(push) => push,
            Err(why) => return (StatusCode::BAD_REQUEST, json!({"reason": why})),
        };
        if !self.phones.allow(push.to.clone()) {
            return (
                StatusCode::TOO_MANY_REQUESTS,
                json!({"reason": "too many for this iPhone"}),
            );
        }
        match self.apns.send(&push).await {
            Outcome::Sent => (StatusCode::OK, json!({"sent": true})),
            Outcome::Gone => {
                self.senders.charge(from, COST_OF_GONE);
                (StatusCode::GONE, json!({"reason": "gone"}))
            }
            Outcome::Later => (
                StatusCode::SERVICE_UNAVAILABLE,
                json!({"reason": "Apple isn't taking it now"}),
            ),
            Outcome::Refused(why) => {
                // The operator's to fix (a wrong key, say); it names no one.
                eprintln!("noon-push: Apple refused a push: {why}");
                (StatusCode::BAD_GATEWAY, json!({"reason": why}))
            }
        }
    }
}

async fn answer(
    server: Arc<Server>,
    from: IpAddr,
    request: Request<Incoming>,
) -> Result<Response<Full<Bytes>>, Infallible> {
    let (status, body) = match (request.method(), request.uri().path()) {
        (&Method::GET, "/health") => (StatusCode::OK, serde_json::json!({"status": "ok"})),
        (&Method::POST, "/v1/push") => {
            let body = Limited::new(request.into_body(), MAX_BODY).collect();
            match timeout(PATIENCE, body).await {
                Ok(Ok(body)) => server.push(from, &body.to_bytes()).await,
                _ => (
                    StatusCode::BAD_REQUEST,
                    serde_json::json!({"reason": "too long, or too slow"}),
                ),
            }
        }
        _ => (
            StatusCode::NOT_FOUND,
            serde_json::json!({"reason": "nothing here"}),
        ),
    };
    let mut response = Response::new(Full::new(Bytes::from(body.to_string())));
    *response.status_mut() = status;
    response.headers_mut().insert(
        "content-type",
        hyper::header::HeaderValue::from_static("application/json"),
    );
    Ok(response)
}

/// The cryptography behind both TLS sides. rustls calls `ring`'s deprecated for
/// having no post-quantum key exchange; what's secret here is sealed before it
/// gets this far, and `ring` cross-builds without a C toolchain of its own.
#[allow(deprecated)]
pub fn provider() -> rustls::crypto::CryptoProvider {
    rustls::crypto::ring::default_provider()
}

/// The TLS side from one PEM file: the private key and the certificate chain,
/// as iroh-relay keeps Let's Encrypt's.
pub fn tls(path: &Path) -> Result<Arc<ServerConfig>> {
    let pem = std::fs::read(path).with_context(|| format!("couldn't read {}", path.display()))?;
    let key = PrivateKeyDer::from_pem_slice(&pem)
        .map_err(|e| anyhow!("no private key in {}: {e}", path.display()))?;
    let chain = CertificateDer::pem_slice_iter(&pem)
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| anyhow!("no certificate in {}: {e}", path.display()))?;
    let provider = Arc::new(provider());
    let mut config = ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()?
        .with_no_client_auth()
        .with_single_cert(chain, key)
        .with_context(|| format!("{} can't be used", path.display()))?;
    config.alpn_protocols = vec![b"http/1.1".to_vec()];
    Ok(Arc::new(config))
}

/// Serves until the process ends.
pub async fn serve(server: Arc<Server>, listener: TcpListener, certificate: PathBuf) -> Result<()> {
    let current = Arc::new(RwLock::new(tls(&certificate)?));
    // Let's Encrypt's certificates last 90 days, and are renewed in place.
    let renew = current.clone();
    tokio::spawn(async move {
        loop {
            tokio::time::sleep(CERTIFICATE_LOOK).await;
            match tls(&certificate) {
                Ok(config) => *renew.write().unwrap() = config,
                Err(e) => eprintln!("noon-push: keeping the certificate it has: {e:#}"),
            }
        }
    });
    let forgetful = server.clone();
    tokio::spawn(async move {
        loop {
            tokio::time::sleep(LOOK).await;
            forgetful.senders.forget();
            forgetful.phones.forget();
        }
    });
    let connections = Connections::default();
    let slots = Arc::new(Semaphore::new(CONNECTIONS));
    loop {
        let slot = slots.clone().acquire_owned().await?;
        let (stream, from): (_, SocketAddr) = match listener.accept().await {
            Ok(accepted) => accepted,
            Err(_) => {
                // Out of file descriptors, or a client gone already.
                tokio::time::sleep(Duration::from_millis(50)).await;
                continue;
            }
        };
        let Some(place) = connections.enter(sender(from.ip())) else {
            continue;
        };
        let (server, config) = (server.clone(), current.read().unwrap().clone());
        tokio::spawn(async move {
            let _held = (slot, place);
            let Ok(Ok(stream)) = timeout(PATIENCE, TlsAcceptor::from(config).accept(stream)).await
            else {
                return;
            };
            let service = service_fn(move |request| answer(server.clone(), from.ip(), request));
            let mut http = hyper::server::conn::http1::Builder::new();
            http.timer(TokioTimer::new()).header_read_timeout(PATIENCE);
            let _ = timeout(
                CONNECTION_LIFE,
                http.serve_connection(TokioIo::new(stream), service),
            )
            .await;
        });
    }
}
