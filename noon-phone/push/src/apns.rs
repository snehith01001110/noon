//! Apple's side: the provider token (a JWT signed with the APNs key), the
//! notification's JSON, and what Apple's answer means for the Mac.

use std::{
    error::Error,
    sync::Mutex,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use anyhow::{anyhow, bail, Context, Result};
use base64::{
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
    Engine,
};
use bytes::Bytes;
use http_body_util::{BodyExt, Full};
use hyper::{body::Incoming, header::AUTHORIZATION, Request, Response};
use hyper_rustls::{HttpsConnector, HttpsConnectorBuilder};
use hyper_util::{
    client::legacy::{connect::HttpConnector, Client},
    rt::{TokioExecutor, TokioTimer},
};
use ring::{
    rand::SystemRandom,
    signature::{EcdsaKeyPair, ECDSA_P256_SHA256_FIXED_SIGNING},
};
use serde_json::{json, Value};
use tokio::time::{timeout_at, Instant as TokioInstant};

use crate::request::{Kind, Push, What};

/// Apple refuses a token over an hour old, and one renewed within 20 minutes.
const TOKEN_LIFE: Duration = Duration::from_secs(45 * 60);
const TOKEN_MIN_LIFE: Duration = Duration::from_secs(21 * 60);
const REQUEST_TIMEOUT: Duration = Duration::from_secs(15);
const PROTOCOL_RETRIES: usize = 2;

pub type ApnsClient = Client<HttpsConnector<HttpConnector>, Full<Bytes>>;

/// APNs requires HTTP/2 over TLS. Use the platform's certificate verifier.
pub fn apple_client() -> Result<ApnsClient> {
    let connector = HttpsConnectorBuilder::new()
        .with_provider_and_platform_verifier(crate::provider())
        .context("couldn't set up the connection to Apple")?
        .https_only()
        .enable_http2()
        .build();
    Ok(http2_client(connector))
}

pub fn http2_client(connector: HttpsConnector<HttpConnector>) -> ApnsClient {
    Client::builder(TokioExecutor::new())
        .timer(TokioTimer::new())
        .pool_timer(TokioTimer::new())
        .http2_only(true)
        .http2_keep_alive_interval(Duration::from_secs(60))
        .build(connector)
}

/// A remote reset or graceful shutdown can identify a request Apple never processed.
fn unprocessed(error: &hyper_util::client::legacy::Error) -> bool {
    let cause = std::iter::successors(error.source(), |&source| source.source())
        .find_map(|source| source.downcast_ref::<h2::Error>());
    cause.is_some_and(|cause| {
        cause.is_remote()
            && ((cause.is_go_away() && cause.reason() == Some(h2::Reason::NO_ERROR))
                || (cause.is_reset() && cause.reason() == Some(h2::Reason::REFUSED_STREAM)))
    })
}

/// The APNs key (`AuthKey_….p8`) and what signs with it.
pub struct Signer {
    pair: EcdsaKeyPair,
    key_id: String,
    team_id: String,
    current: Mutex<Option<(String, Instant)>>,
}

impl Signer {
    pub fn new(p8: &str, key_id: &str, team_id: &str) -> Result<Self> {
        for (name, id) in [("key ID", key_id), ("team ID", team_id)] {
            if id.len() != 10 || !id.bytes().all(|b| b.is_ascii_alphanumeric()) {
                bail!("the {name} is 10 letters and digits");
            }
        }
        let body: String = p8.lines().filter(|l| !l.starts_with("-----")).collect();
        let der = STANDARD
            .decode(body.trim())
            .context("the APNs key isn't a .p8 file")?;
        let pair =
            EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &der, &SystemRandom::new())
                .map_err(|e| anyhow!("the APNs key can't be used: {e}"))?;
        Ok(Self {
            pair,
            key_id: key_id.into(),
            team_id: team_id.into(),
            current: Mutex::new(None),
        })
    }

    /// The token to send now. `refused`: Apple called the last one expired.
    pub fn token(&self, refused: bool) -> Result<String> {
        let mut current = self.current.lock().unwrap();
        if let Some((token, made)) = current.as_ref() {
            let life = if refused { TOKEN_MIN_LIFE } else { TOKEN_LIFE };
            if made.elapsed() < life {
                return Ok(token.clone());
            }
        }
        let token = self.sign(unix_now())?;
        *current = Some((token.clone(), Instant::now()));
        Ok(token)
    }

    fn sign(&self, now: u64) -> Result<String> {
        let part = |value: Value| URL_SAFE_NO_PAD.encode(value.to_string());
        let text = format!(
            "{}.{}",
            part(json!({"alg": "ES256", "kid": self.key_id})),
            part(json!({"iss": self.team_id, "iat": now}))
        );
        let signature = self
            .pair
            .sign(&SystemRandom::new(), text.as_bytes())
            .map_err(|_| anyhow!("couldn't sign Apple's token"))?;
        Ok(format!("{text}.{}", URL_SAFE_NO_PAD.encode(signature)))
    }
}

pub fn unix_now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// The notification Apple gets. Every word in it is fixed here: what the Mac
/// wants to say is only in `sealed`, which the iPhone opens. So this server
/// can't be used to show anyone text of a stranger's choosing.
pub fn payload(push: &Push, now: u64) -> Value {
    let words = |what| match what {
        What::Finished => "An agent finished.",
        What::NeedsYou => "An agent needs you.",
        What::Error => "An agent hit an error.",
    };
    // A card that calls the user: the iPhone lights up, sounds and shows it large. The
    // words are for Apple Watch only.
    let call = push
        .what
        .map(|what| json!({"title": "Noon", "body": words(what), "sound": "default"}));
    match push.kind {
        Kind::Alert => json!({
            "aps": {
                "alert": {"title": "Noon", "body": words(push.what.unwrap_or(What::Finished))},
                "sound": "default",
                // The app's notification extension opens `sealed` and shows it.
                "mutable-content": 1,
            },
            "sealed": push.sealed,
        }),
        Kind::Start => json!({"aps": {
            "timestamp": now,
            "event": "start",
            "content-state": {"sealed": push.sealed},
            "attributes-type": "NoonActivityAttributes",
            "attributes": {},
            // Apple requires words with a card it starts; no sound unless it calls.
            "alert": call.unwrap_or_else(|| json!({"title": "Noon", "body": "Your agents are working."})),
            // iOS 18: the new card reports its own token to the app.
            "input-push-token": 1,
            "stale-date": now + push.stale_seconds(),
        }}),
        Kind::Update => {
            let mut update = json!({"aps": {
                "timestamp": now,
                "event": "update",
                "content-state": {"sealed": push.sealed},
                "stale-date": now + push.stale_seconds(),
            }});
            if let Some(call) = call {
                update["aps"]["alert"] = call;
            }
            update
        }
        Kind::End => json!({"aps": {
            "timestamp": now,
            "event": "end",
            "content-state": {"sealed": push.sealed},
            "dismissal-date": now,
        }}),
    }
}

/// What to tell the Mac.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Outcome {
    Sent,
    /// Apple says this token reaches nothing any more: forget it.
    Gone,
    /// Try again in a while.
    Later,
    /// Apple refused it for another reason.
    Refused(String),
}

pub fn outcome(status: u16, reason: &str) -> Outcome {
    match (status, reason) {
        (200, _) => Outcome::Sent,
        (410, _) | (400, "BadDeviceToken" | "DeviceTokenNotForTopic") => Outcome::Gone,
        (429, _) | (500..=599, _) => Outcome::Later,
        _ => Outcome::Refused(if reason.is_empty() {
            format!("status {status}")
        } else {
            reason.to_string()
        }),
    }
}

/// Where Apple listens, and as which app.
pub struct Apns {
    pub signer: Signer,
    pub topic: String,
    pub production: String,
    pub sandbox: String,
    pub client: ApnsClient,
}

impl Apns {
    async fn request(
        &self,
        request: Request<Full<Bytes>>,
        deadline: TokioInstant,
    ) -> Option<Response<Incoming>> {
        for attempt in 0..=PROTOCOL_RETRIES {
            match timeout_at(deadline, self.client.request(request.clone())).await {
                Ok(Ok(answer)) => return Some(answer),
                Ok(Err(error)) if attempt < PROTOCOL_RETRIES && unprocessed(&error) => continue,
                _ => break,
            }
        }
        None
    }

    pub async fn send(&self, push: &Push) -> Outcome {
        let body = Bytes::from(payload(push, unix_now()).to_string());
        let mut last = Outcome::Later;
        // Once more with a new token when Apple calls this one expired.
        for refused in [false, true] {
            let token = match self.signer.token(refused) {
                Ok(token) => token,
                Err(e) => return Outcome::Refused(e.to_string()),
            };
            let host = if push.sandbox {
                &self.sandbox
            } else {
                &self.production
            };
            let live = push.kind != Kind::Alert;
            let mut request = Request::post(format!("{host}/3/device/{}", push.to))
                .header(AUTHORIZATION, format!("bearer {token}"))
                .header(
                    "apns-push-type",
                    if live { "liveactivity" } else { "alert" },
                )
                .header("apns-priority", if push.urgent { "10" } else { "5" })
                .header(
                    "apns-expiration",
                    // 0: tried once, never stored.
                    match push.keep_seconds() {
                        0 => 0,
                        keep => unix_now() + keep,
                    }
                    .to_string(),
                );
            request = if live {
                request.header(
                    "apns-topic",
                    format!("{}.push-type.liveactivity", self.topic),
                )
            } else {
                request.header("apns-topic", &self.topic)
            };
            if let (false, Some(collapse)) = (live, &push.collapse) {
                request = request.header("apns-collapse-id", collapse);
            }
            let Ok(request) = request.body(Full::new(body.clone())) else {
                return Outcome::Later;
            };
            let deadline = TokioInstant::now() + REQUEST_TIMEOUT;
            let Some(answer) = self.request(request, deadline).await else {
                return Outcome::Later;
            };
            let status = answer.status().as_u16();
            let reason = match timeout_at(deadline, answer.into_body().collect()).await {
                Ok(Ok(body)) => serde_json::from_slice::<Value>(&body.to_bytes()).ok(),
                _ => None,
            };
            let reason = reason
                .as_ref()
                .and_then(|v| v["reason"].as_str())
                .unwrap_or_default();
            last = outcome(status, reason);
            if status != 403 || reason != "ExpiredProviderToken" {
                break;
            }
        }
        last
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ring::signature::{KeyPair, UnparsedPublicKey, ECDSA_P256_SHA256_FIXED};

    fn push(kind: Kind) -> Push {
        Push {
            to: "ab".repeat(32),
            sandbox: false,
            kind,
            what: Some(What::NeedsYou),
            sealed: "c2VhbGVk".into(),
            collapse: None,
            urgent: true,
            stale: Some(1200),
        }
    }

    #[test]
    fn the_provider_token_is_signed_with_the_key() {
        let key = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256).unwrap();
        let signer = Signer::new(&key.serialize_pem(), "ABC1234567", "TEAM123456").unwrap();
        let token = signer.sign(1_700_000_000).unwrap();
        let parts: Vec<&str> = token.split('.').collect();
        let json = |p: &str| -> Value {
            serde_json::from_slice(&URL_SAFE_NO_PAD.decode(p).unwrap()).unwrap()
        };
        assert_eq!(json(parts[0]), json!({"alg": "ES256", "kid": "ABC1234567"}));
        assert_eq!(
            json(parts[1]),
            json!({"iss": "TEAM123456", "iat": 1_700_000_000})
        );
        UnparsedPublicKey::new(&ECDSA_P256_SHA256_FIXED, signer.pair.public_key())
            .verify(
                format!("{}.{}", parts[0], parts[1]).as_bytes(),
                &URL_SAFE_NO_PAD.decode(parts[2]).unwrap(),
            )
            .unwrap();
        // Kept: Apple refuses one renewed too often, even after "expired".
        let first = signer.token(false).unwrap();
        assert_eq!(signer.token(false).unwrap(), first);
        assert_eq!(signer.token(true).unwrap(), first);
        assert!(Signer::new("not a key", "ABC1234567", "TEAM123456").is_err());
        assert!(Signer::new(&key.serialize_pem(), "short", "TEAM123456").is_err());
    }

    #[test]
    fn apple_gets_fixed_words_and_the_sealed_ones() {
        let alert = payload(&push(Kind::Alert), 100);
        assert_eq!(alert["aps"]["alert"]["body"], "An agent needs you.");
        assert_eq!(alert["aps"]["mutable-content"], 1);
        assert_eq!(alert["sealed"], "c2VhbGVk");
        let start = payload(&push(Kind::Start), 100);
        assert_eq!(start["aps"]["event"], "start");
        assert_eq!(start["aps"]["attributes-type"], "NoonActivityAttributes");
        assert_eq!(start["aps"]["stale-date"], 1300);
        let update = payload(&push(Kind::Update), 100);
        assert_eq!(update["aps"]["content-state"]["sealed"], "c2VhbGVk");
        // Both call the user; without anything to say they come silently.
        for called in [&start, &update] {
            assert_eq!(called["aps"]["alert"]["body"], "An agent needs you.");
            assert_eq!(called["aps"]["alert"]["sound"], "default");
        }
        let quiet = |kind| {
            let mut push = push(kind);
            push.what = None;
            payload(&push, 100)
        };
        let start = quiet(Kind::Start);
        assert_eq!(start["aps"]["alert"]["body"], "Your agents are working.");
        assert!(start["aps"]["alert"]["sound"].is_null());
        assert!(quiet(Kind::Update)["aps"]["alert"].is_null());
        let end = payload(&push(Kind::End), 100);
        assert_eq!(end["aps"]["dismissal-date"], 100);
    }

    #[test]
    fn what_apples_answers_mean() {
        assert_eq!(outcome(200, ""), Outcome::Sent);
        assert_eq!(outcome(410, "Unregistered"), Outcome::Gone);
        assert_eq!(outcome(410, "ExpiredToken"), Outcome::Gone);
        assert_eq!(outcome(400, "BadDeviceToken"), Outcome::Gone);
        assert_eq!(outcome(429, "TooManyRequests"), Outcome::Later);
        assert_eq!(outcome(503, "Shutdown"), Outcome::Later);
        assert_eq!(
            outcome(403, "InvalidProviderToken"),
            Outcome::Refused("InvalidProviderToken".into())
        );
    }
}
