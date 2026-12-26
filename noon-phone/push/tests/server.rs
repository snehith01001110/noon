//! The real server against a stand-in for Apple (HTTP/2 over TLS, as Apple's).
//! Nothing here reaches the internet.

use std::{
    convert::Infallible,
    sync::{
        atomic::{AtomicUsize, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};

use bytes::Bytes;
use http_body_util::{BodyExt, Full};
use hyper::{body::Incoming, service::service_fn, Method, Request, Response};
use hyper_rustls::HttpsConnectorBuilder;
use hyper_util::{
    client::legacy::Client,
    rt::{TokioExecutor, TokioIo},
};
use noon_push::{
    apns::{http2_client, Apns, ApnsClient, Signer},
    serve, tls, Server,
};
use rustls::pki_types::PrivatePkcs8KeyDer;
use serde_json::{json, Value};
use tokio::net::TcpListener;
use tokio_rustls::TlsAcceptor;

#[derive(Clone, Debug)]
struct Got {
    path: String,
    headers: Vec<(String, String)>,
    body: Value,
}

impl Got {
    fn header(&self, name: &str) -> &str {
        self.headers
            .iter()
            .find(|(n, _)| n == name)
            .map_or("", |(_, v)| v)
    }
}

struct Setup {
    url: String,
    mac: ApnsClient,
    got: Arc<Mutex<Vec<Got>>>,
    answer: Arc<Mutex<(u16, &'static str)>>,
    connections: Arc<AtomicUsize>,
}

async fn setup() -> Setup {
    let dir = std::env::temp_dir().join(format!(
        "noon-push-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    std::fs::create_dir_all(&dir).unwrap();
    let pem = dir.join("certificate.pem");
    let made = rcgen::generate_simple_self_signed(vec!["127.0.0.1".into()]).unwrap();
    std::fs::write(
        &pem,
        format!("{}{}", made.signing_key.serialize_pem(), made.cert.pem()),
    )
    .unwrap();
    let mut roots = rustls::RootCertStore::empty();
    roots.add(made.cert.der().clone()).unwrap();
    let client_config =
        rustls::ClientConfig::builder_with_provider(Arc::new(noon_push::provider()))
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_root_certificates(roots)
            .with_no_client_auth();

    let got = Arc::new(Mutex::new(Vec::new()));
    let answer = Arc::new(Mutex::new((200, "")));
    let connections = Arc::new(AtomicUsize::new(0));
    let apple = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let apple_url = format!("https://{}", apple.local_addr().unwrap());
    let mut config = (*tls(&pem).unwrap()).clone();
    config.alpn_protocols = vec![b"h2".to_vec()];
    let acceptor = TlsAcceptor::from(Arc::new(config));
    {
        let (got, answer, connections) = (got.clone(), answer.clone(), connections.clone());
        tokio::spawn(async move {
            loop {
                let (stream, _) = apple.accept().await.unwrap();
                connections.fetch_add(1, Ordering::Relaxed);
                let (acceptor, got, answer) = (acceptor.clone(), got.clone(), answer.clone());
                tokio::spawn(async move {
                    let Ok(stream) = acceptor.accept(stream).await else {
                        return;
                    };
                    let service = service_fn(move |request: Request<Incoming>| {
                        let (got, answer) = (got.clone(), answer.clone());
                        async move {
                            let (head, body) = request.into_parts();
                            let body = body.collect().await.unwrap().to_bytes();
                            got.lock().unwrap().push(Got {
                                path: head.uri.path().into(),
                                headers: head
                                    .headers
                                    .iter()
                                    .map(|(n, v)| (n.to_string(), v.to_str().unwrap().into()))
                                    .collect(),
                                body: serde_json::from_slice(&body).unwrap(),
                            });
                            let (status, reason) = *answer.lock().unwrap();
                            let body = if reason.is_empty() {
                                String::new()
                            } else {
                                json!({"reason": reason}).to_string()
                            };
                            let mut response = Response::new(Full::new(Bytes::from(body)));
                            *response.status_mut() = status.try_into().unwrap();
                            Ok::<_, Infallible>(response)
                        }
                    });
                    let _ = hyper::server::conn::http2::Builder::new(TokioExecutor::new())
                        .serve_connection(TokioIo::new(stream), service)
                        .await;
                });
            }
        });
    }

    let apple_client = HttpsConnectorBuilder::new()
        .with_tls_config(client_config.clone())
        .https_only()
        .enable_http2()
        .build();
    let mac_client = HttpsConnectorBuilder::new()
        .with_tls_config(client_config)
        .https_only()
        .enable_http1()
        .build();
    let key = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256).unwrap();
    let apns = Apns {
        signer: Signer::new(&key.serialize_pem(), "ABC1234567", "TEAM123456").unwrap(),
        topic: "dev.example.app".into(),
        production: apple_url.clone(),
        sandbox: format!("{apple_url}/sandbox"),
        client: http2_client(apple_client),
    };
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("https://{}", listener.local_addr().unwrap());
    tokio::spawn(serve(Arc::new(Server::new(apns)), listener, pem));
    Setup {
        url,
        mac: Client::builder(TokioExecutor::new()).build(mac_client),
        got,
        answer,
        connections,
    }
}

impl Setup {
    async fn push(&self, push: Value) -> (u16, Value) {
        self.raw(push.to_string()).await
    }

    async fn raw(&self, body: String) -> (u16, Value) {
        let (status, body) = self
            .request(Method::POST, "/v1/push", Bytes::from(body))
            .await;
        (status, serde_json::from_slice(&body).unwrap())
    }

    async fn request(&self, method: Method, path: &str, body: Bytes) -> (u16, Bytes) {
        let request = Request::builder()
            .method(method)
            .uri(format!("{}{path}", self.url))
            .body(Full::new(body))
            .unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            let answer = self.mac.request(request).await.unwrap();
            let status = answer.status().as_u16();
            let body = answer.into_body().collect().await.unwrap().to_bytes();
            (status, body)
        })
        .await
        .unwrap()
    }

    fn last(&self) -> Got {
        self.got.lock().unwrap().last().unwrap().clone()
    }
}

fn alert(token: &str) -> Value {
    json!({"to": token, "kind": "alert", "what": "needs_you", "sealed": "c2VhbGVk",
           "collapse": "0a0b", "urgent": true})
}

#[tokio::test(flavor = "multi_thread")]
async fn a_push_reaches_apple_as_apple_wants_it() {
    let s = setup().await;
    let phone = "ab".repeat(32);
    assert_eq!(s.push(alert(&phone)).await, (200, json!({"sent": true})));
    let got = s.last();
    assert_eq!(got.path, format!("/3/device/{phone}"));
    assert_eq!(got.header("apns-topic"), "dev.example.app");
    assert_eq!(got.header("apns-push-type"), "alert");
    assert_eq!(got.header("apns-priority"), "10");
    assert_eq!(got.header("apns-collapse-id"), "0a0b");
    assert!(got.header("authorization").starts_with("bearer ey"));
    assert_eq!(got.body["sealed"], "c2VhbGVk");

    let update = json!({"to": "cd".repeat(80), "kind": "update", "sealed": "c2VhbGVk",
                        "sandbox": true, "stale": 1200});
    assert_eq!(s.push(update).await.0, 200);
    let got = s.last();
    assert!(got.path.starts_with("/sandbox/3/device/cd"));
    assert_eq!(
        got.header("apns-topic"),
        "dev.example.app.push-type.liveactivity"
    );
    assert_eq!(got.header("apns-push-type"), "liveactivity");
    assert_eq!(got.header("apns-priority"), "5");
    assert_eq!(got.body["aps"]["event"], "update");
    assert_eq!(s.connections.load(Ordering::Relaxed), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_mac_hears_what_apple_said() {
    let s = setup().await;
    let phone = "ab".repeat(32);
    *s.answer.lock().unwrap() = (410, "Unregistered");
    assert_eq!(s.push(alert(&phone)).await.0, 410);
    *s.answer.lock().unwrap() = (503, "Shutdown");
    assert_eq!(s.push(alert(&phone)).await.0, 503);
    *s.answer.lock().unwrap() = (403, "InvalidProviderToken");
    assert_eq!(
        s.push(alert(&phone)).await,
        (502, json!({"reason": "InvalidProviderToken"}))
    );
    let sent = s.got.lock().unwrap().len();
    *s.answer.lock().unwrap() = (403, "ExpiredProviderToken");
    assert_eq!(
        s.push(alert(&phone)).await,
        (502, json!({"reason": "ExpiredProviderToken"}))
    );
    assert_eq!(s.got.lock().unwrap().len(), sent + 2);
}

#[tokio::test]
async fn only_unprocessed_http2_requests_are_retried() {
    use noon_push::apns::Outcome;

    for (reason, resets, expected) in [
        (h2::Reason::REFUSED_STREAM, 1, Outcome::Sent),
        (h2::Reason::REFUSED_STREAM, 3, Outcome::Later),
        (h2::Reason::CANCEL, 1, Outcome::Later),
    ] {
        let cert = rcgen::generate_simple_self_signed(vec!["127.0.0.1".into()]).unwrap();
        let provider = Arc::new(noon_push::provider());
        let mut roots = rustls::RootCertStore::empty();
        roots.add(cert.cert.der().clone()).unwrap();
        let client_config = rustls::ClientConfig::builder_with_provider(provider.clone())
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_root_certificates(roots)
            .with_no_client_auth();
        let mut server_config = rustls::ServerConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_no_client_auth()
            .with_single_cert(
                vec![cert.cert.der().clone()],
                PrivatePkcs8KeyDer::from(cert.signing_key.serialize_der()).into(),
            )
            .unwrap();
        server_config.alpn_protocols = vec![b"h2".to_vec()];
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin = format!("https://{}", listener.local_addr().unwrap());
        let count = Arc::new(AtomicUsize::new(0));
        let observed = count.clone();
        let server = tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            let stream = TlsAcceptor::from(Arc::new(server_config))
                .accept(stream)
                .await
                .unwrap();
            let mut connection = h2::server::handshake(stream).await.unwrap();
            while let Some(Ok((_, mut reply))) = connection.accept().await {
                if observed.fetch_add(1, Ordering::Relaxed) < resets {
                    reply.send_reset(reason);
                } else {
                    reply.send_response(Response::new(()), true).unwrap();
                }
            }
        });
        let connector = HttpsConnectorBuilder::new()
            .with_tls_config(client_config)
            .https_only()
            .enable_http2()
            .build();
        let key = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256).unwrap();
        let apns = Apns {
            signer: Signer::new(&key.serialize_pem(), "ABC1234567", "TEAM123456").unwrap(),
            topic: "dev.example.app".into(),
            production: origin.clone(),
            sandbox: origin,
            client: http2_client(connector),
        };
        let push = serde_json::from_value(alert(&"ab".repeat(32))).unwrap();
        let outcome = tokio::time::timeout(Duration::from_secs(3), apns.send(&push))
            .await
            .unwrap();
        assert_eq!(outcome, expected);
        assert_eq!(
            count.load(Ordering::Relaxed),
            if expected == Outcome::Sent { 2 } else { resets }
        );
        server.abort();
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn what_isnt_a_push_never_reaches_apple() {
    let s = setup().await;
    assert_eq!(s.raw("{".into()).await.0, 400);
    assert_eq!(s.raw("x".repeat(6000)).await.0, 400);
    assert_eq!(s.push(alert("../../etc")).await.0, 400);
    assert_eq!(s.request(Method::GET, "/health", Bytes::new()).await.0, 200);
    assert_eq!(
        s.request(Method::GET, "/v1/push", Bytes::new()).await.0,
        404
    );
    assert!(s.got.lock().unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn one_iphone_and_one_sender_are_limited() {
    let s = setup().await;
    let phone = "ab".repeat(32);
    let mut sent = 0;
    while s.push(alert(&phone)).await.0 == 200 {
        sent += 1;
        assert!(sent < 60, "one iPhone's limit never came");
    }
    assert!(sent >= 30);
    // Another iPhone still gets its own, until the sender's limit.
    assert_eq!(s.push(alert(&"cd".repeat(32))).await.0, 200);
    let mut others = 0;
    while s.push(alert(&format!("{others:064x}"))).await.0 == 200 {
        others += 1;
        assert!(others < 400, "the sender's limit never came");
    }
}
