//! The real server against a stand-in for Apple (HTTP/2 over TLS, as Apple's).
//! Nothing here reaches the internet.

use std::{
    convert::Infallible,
    sync::{Arc, Mutex},
    time::Duration,
};

use bytes::Bytes;
use http_body_util::{BodyExt, Full};
use hyper::{body::Incoming, service::service_fn, Request, Response};
use hyper_util::rt::{TokioExecutor, TokioIo};
use noon_push::{
    apns::{Apns, Signer},
    serve, tls, Server,
};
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
    mac: reqwest::Client,
    got: Arc<Mutex<Vec<Got>>>,
    answer: Arc<Mutex<(u16, &'static str)>>,
}

async fn setup() -> Setup {
    let _ = noon_push::provider().install_default();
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
    let root = reqwest::Certificate::from_der(made.cert.der()).unwrap();

    let got = Arc::new(Mutex::new(Vec::new()));
    let answer = Arc::new(Mutex::new((200, "")));
    let apple = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let apple_url = format!("https://{}", apple.local_addr().unwrap());
    let mut config = (*tls(&pem).unwrap()).clone();
    config.alpn_protocols = vec![b"h2".to_vec()];
    let acceptor = TlsAcceptor::from(Arc::new(config));
    {
        let (got, answer) = (got.clone(), answer.clone());
        tokio::spawn(async move {
            loop {
                let (stream, _) = apple.accept().await.unwrap();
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

    let client = || {
        reqwest::Client::builder()
            .tls_certs_only([root.clone()])
            .timeout(Duration::from_secs(10))
            .build()
            .unwrap()
    };
    let key = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256).unwrap();
    let apns = Apns {
        signer: Signer::new(&key.serialize_pem(), "ABC1234567", "TEAM123456").unwrap(),
        topic: "dev.example.app".into(),
        production: apple_url.clone(),
        sandbox: format!("{apple_url}/sandbox"),
        client: client(),
    };
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("https://{}", listener.local_addr().unwrap());
    tokio::spawn(serve(Arc::new(Server::new(apns)), listener, pem));
    Setup {
        url,
        mac: client(),
        got,
        answer,
    }
}

impl Setup {
    async fn push(&self, push: Value) -> (u16, Value) {
        self.raw(push.to_string()).await
    }

    async fn raw(&self, body: String) -> (u16, Value) {
        let answer = self
            .mac
            .post(format!("{}/v1/push", self.url))
            .body(body)
            .send()
            .await
            .unwrap();
        let status = answer.status().as_u16();
        let body = answer.bytes().await.unwrap();
        (status, serde_json::from_slice(&body).unwrap())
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
}

#[tokio::test(flavor = "multi_thread")]
async fn what_isnt_a_push_never_reaches_apple() {
    let s = setup().await;
    assert_eq!(s.raw("{".into()).await.0, 400);
    assert_eq!(s.raw("x".repeat(6000)).await.0, 400);
    assert_eq!(s.push(alert("../../etc")).await.0, 400);
    let health = s.mac.get(format!("{}/health", s.url)).send().await.unwrap();
    assert_eq!(health.status().as_u16(), 200);
    let other = s
        .mac
        .get(format!("{}/v1/push", s.url))
        .send()
        .await
        .unwrap();
    assert_eq!(other.status().as_u16(), 404);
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
