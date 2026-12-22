//! What a Mac may ask for: one push to one token, checked field by field.

use base64::{engine::general_purpose::STANDARD, Engine};
use serde::Deserialize;

/// The longest request body. Apple takes 4 KB; the sealed part is at most 3.
pub const MAX_BODY: usize = 5 * 1024;
const MAX_SEALED: usize = 3 * 1024;

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    /// An ordinary notification.
    Alert,
    /// The live card: start it, change it, end it.
    Start,
    Update,
    End,
}

/// Which of three fixed sentences an alert has until the iPhone opens it. With a card's
/// start or update: the card calls the user.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum What {
    Finished,
    NeedsYou,
    Error,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Push {
    /// The iPhone's token for this kind of push, in hex.
    pub to: String,
    /// The token is from a development build of the app.
    #[serde(default)]
    pub sandbox: bool,
    pub kind: Kind,
    pub what: Option<What>,
    /// What the iPhone shows, encrypted by the Mac for that iPhone (base64).
    pub sealed: String,
    /// A newer alert with the same value replaces the older one on the iPhone.
    pub collapse: Option<String>,
    #[serde(default)]
    pub urgent: bool,
    /// Seconds until a card not updated again says so.
    pub stale: Option<u64>,
}

impl Push {
    pub fn parse(body: &[u8]) -> Result<Self, &'static str> {
        let push: Push = serde_json::from_slice(body).map_err(|_| "not a push")?;
        let hex = |s: &str| {
            s.bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        };
        if !(64..=512).contains(&push.to.len()) || !hex(&push.to) {
            return Err("not a push token");
        }
        if push.sealed.is_empty()
            || push.sealed.len() > MAX_SEALED
            || STANDARD.decode(&push.sealed).is_err()
        {
            return Err("nothing sealed, or too long");
        }
        if let Some(collapse) = &push.collapse {
            if !(1..=64).contains(&collapse.len()) || !hex(collapse) {
                return Err("not a collapse value");
            }
        }
        if push.kind == Kind::Alert && push.what.is_none() {
            return Err("an alert says what it's about");
        }
        Ok(push)
    }

    /// 5 minutes to 4 hours; 20 minutes when not said.
    pub fn stale_seconds(&self) -> u64 {
        self.stale.unwrap_or(1200).clamp(300, 4 * 3600)
    }

    /// How long Apple keeps it for an iPhone that's off. Apple keeps one push for an
    /// app, mostly the latest: so what calls the user stays 4 hours, and a card's
    /// silent change isn't kept at all, or it would take the call's place. The Mac
    /// sends the card's state again, and its end.
    pub fn keep_seconds(&self) -> u64 {
        match self.kind {
            _ if self.what.is_some() => 4 * 3600,
            Kind::Alert => 4 * 3600,
            Kind::Start => self.stale_seconds(),
            Kind::Update | Kind::End => 0,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn body(change: impl Fn(&mut serde_json::Value)) -> Vec<u8> {
        let mut value = serde_json::json!({"to": "ab".repeat(32), "kind": "alert",
            "what": "finished", "sealed": "c2VhbGVk", "collapse": "0f0f"});
        change(&mut value);
        value.to_string().into_bytes()
    }

    /// Core's `PhonePushFormatTests` writes this file: what Noon on the Mac sends.
    #[test]
    fn what_noon_sends_is_taken() {
        let lines = include_str!("../tests/requests.jsonl");
        assert_eq!(lines.lines().count(), 8);
        for line in lines.lines() {
            Push::parse(line.as_bytes()).unwrap_or_else(|e| panic!("{e}: {line}"));
        }
    }

    #[test]
    fn what_calls_the_user_is_kept_and_never_replaced_by_a_silent_change() {
        let keep = |kind: &str, what: serde_json::Value| {
            Push::parse(&body(|v| {
                v["kind"] = kind.into();
                v["what"] = what.clone();
            }))
            .unwrap()
            .keep_seconds()
        };
        for kind in ["alert", "start", "update"] {
            assert_eq!(keep(kind, "needs_you".into()), 4 * 3600);
        }
        for kind in ["update", "end"] {
            assert_eq!(keep(kind, serde_json::Value::Null), 0);
        }
        assert_eq!(keep("start", serde_json::Value::Null), 1200);
    }

    #[test]
    fn only_a_push_is_taken() {
        let push = Push::parse(&body(|_| {})).unwrap();
        assert_eq!(push.kind, Kind::Alert);
        assert!(!push.sandbox && !push.urgent);
        type Change = Box<dyn Fn(&mut serde_json::Value)>;
        let bad: Vec<Change> = vec![
            Box::new(|v| v["to"] = "../3/device".into()),
            Box::new(|v| v["to"] = "ab".into()),
            Box::new(|v| v["to"] = "AB".repeat(32).into()),
            Box::new(|v| v["sealed"] = "".into()),
            Box::new(|v| v["sealed"] = "not base64!".into()),
            Box::new(|v| v["sealed"] = "A".repeat(4000).into()),
            Box::new(|v| v["collapse"] = "a\r\nb".into()),
            Box::new(|v| v["what"] = serde_json::Value::Null),
            Box::new(|v| v["kind"] = "text".into()),
            // Words of the sender's own aren't taken.
            Box::new(|v| v["title"] = "Your account is locked".into()),
        ];
        for (i, change) in bad.iter().enumerate() {
            assert!(Push::parse(&body(change)).is_err(), "case {i}");
        }
        assert!(Push::parse(b"{").is_err());
    }
}
