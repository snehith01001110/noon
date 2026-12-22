//! What `noon-phone-gateway` is started with: its arguments, and the relays' tokens from
//! its environment.

use std::path::PathBuf;

use anyhow::{anyhow, bail, Result};

use crate::Relay;

/// What the gateway is started with.
#[derive(Clone, Debug)]
pub struct Options {
    /// Noon's data folder: the Mac's key and the phones' sockets.
    pub data: PathBuf,
    /// The relays it can be reached through, the main one first (PH23). iroh keeps one
    /// home relay an endpoint, so each has an endpoint of its own, all with the Mac's key;
    /// a phone names one of them when it dials.
    pub relays: Vec<Relay>,
    /// What the app calls each of them, token and all, as `ready` says it back: it may
    /// spell an address otherwise than iroh does.
    pub names: Vec<String>,
    /// Tests: the only root trusted for the relay's TLS.
    pub relay_root: Option<PathBuf>,
    /// Tests and measurement: everything through the relay.
    pub relay_only: bool,
    /// `--pick-relay`: measure the `--relay` candidates (none: n0's public
    /// relays), print the nearest and exit. Nothing is bound to the Mac's key.
    pub pick_relay: Option<Vec<Relay>>,
}

impl Options {
    pub fn parse(mut args: impl Iterator<Item = String>) -> Result<Self> {
        let mut data = None;
        let (mut relays, mut names) = (Vec::new(), Vec::new());
        let mut pick = false;
        let mut options = Options {
            data: PathBuf::new(),
            relays: Vec::new(),
            names: Vec::new(),
            relay_root: None,
            relay_only: false,
            pick_relay: None,
        };
        while let Some(arg) = args.next() {
            let mut value = |name: &str| args.next().ok_or_else(|| anyhow!("{name} needs a value"));
            match arg.as_str() {
                "--data" => data = Some(PathBuf::from(value("--data")?)),
                "--relay" => {
                    let name = value("--relay")?;
                    relays.push(name.parse::<Relay>()?);
                    names.push(name);
                }
                "--pick-relay" => pick = true,
                "--relay-root" => options.relay_root = Some(PathBuf::from(value("--relay-root")?)),
                "--relay-only" => options.relay_only = true,
                other => bail!("unknown option {other}"),
            }
        }
        if pick {
            options.pick_relay = Some(relays);
            return Ok(options);
        }
        if relays.len() > MOST_RELAYS {
            bail!("the gateway keeps at most {MOST_RELAYS} relays");
        }
        options.relays = relays;
        options.names = names;
        options.data = data.ok_or_else(|| anyhow!("--data is required"))?;
        Ok(options)
    }

    /// The relays' tokens from the environment (`token_env`), which the app
    /// uses rather than `--relay …?token=`: any account on the Mac can read a
    /// process's arguments, while its environment is shown only to its own user.
    pub fn with_relay_tokens(mut self, token: impl Fn(&str) -> Option<String>) -> Result<Self> {
        for (n, relay) in self.relays.iter_mut().enumerate() {
            if let Some(token) = token(&token_env(n)) {
                *relay = relay.clone().with_token(&token)?;
                let name = &mut self.names[n];
                name.truncate(name.find('?').unwrap_or(name.len()));
                name.push_str(&format!("?token={token}"));
            }
        }
        Ok(self)
    }
}

/// Where `noon-phone-gateway` reads the nth relay's token: `NOON_RELAY_TOKEN` for the
/// first, then `NOON_RELAY_TOKEN_2` and on.
pub fn token_env(n: usize) -> String {
    match n {
        0 => "NOON_RELAY_TOKEN".into(),
        n => format!("NOON_RELAY_TOKEN_{}", n + 1),
    }
}

/// The main relay, a spare, and two a phone that was away may still dial.
const MOST_RELAYS: usize = 4;
