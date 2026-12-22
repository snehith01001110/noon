//! How much one sender, and one iPhone, may be sent. The server needs no
//! account or password (Noon is open source, so one in the app would be
//! public), so these bound what a stranger can do with it.

use std::{
    collections::HashMap,
    hash::Hash,
    net::{IpAddr, Ipv6Addr},
    sync::Mutex,
    time::Instant,
};

/// A bucket that holds `capacity` and refills `per_second`.
#[derive(Clone, Copy)]
pub struct Rate {
    pub capacity: f64,
    pub per_second: f64,
}

/// One address: a burst of 120, then two a second. Several Macs can share one.
pub const PER_SENDER: Rate = Rate {
    capacity: 120.0,
    per_second: 2.0,
};
/// One token: a burst of 30, then one every five seconds.
pub const PER_PHONE: Rate = Rate {
    capacity: 30.0,
    per_second: 0.2,
};
/// A push to a token Apple doesn't know costs its sender this much more:
/// Apple throttles a server that sends many.
pub const COST_OF_GONE: f64 = 10.0;
/// The most senders or phones remembered at once.
const REMEMBERED: usize = 50_000;

pub struct Limiter<K> {
    rate: Rate,
    held: Mutex<HashMap<K, (f64, Instant)>>,
}

impl<K: Hash + Eq> Limiter<K> {
    pub fn new(rate: Rate) -> Self {
        Self {
            rate,
            held: Mutex::new(HashMap::new()),
        }
    }

    /// Whether one more is allowed now, and takes it if so.
    pub fn allow(&self, key: K) -> bool {
        self.take(key, 1.0, Instant::now())
    }

    /// Takes `cost` more, whether or not it's there.
    pub fn charge(&self, key: K, cost: f64) {
        let mut held = self.held.lock().unwrap();
        if let Some((left, _)) = held.get_mut(&key) {
            *left -= cost;
        }
    }

    fn take(&self, key: K, cost: f64, now: Instant) -> bool {
        let rate = self.rate;
        let filled = |(left, at): (f64, Instant)| {
            (left + now.saturating_duration_since(at).as_secs_f64() * rate.per_second)
                .min(rate.capacity)
        };
        let mut held = self.held.lock().unwrap();
        if held.len() >= REMEMBERED && !held.contains_key(&key) {
            // Full buckets say nothing. If every one is in use, start over
            // rather than turn everyone away.
            held.retain(|_, bucket| filled(*bucket) < rate.capacity);
            if held.len() >= REMEMBERED {
                held.clear();
            }
        }
        let left = held.get(&key).map_or(rate.capacity, |b| filled(*b));
        let allowed = left >= cost;
        held.insert(key, (if allowed { left - cost } else { left }, now));
        allowed
    }
}

/// An IPv6 sender owns a whole /64, so it counts as one.
pub fn sender(ip: IpAddr) -> IpAddr {
    match ip.to_canonical() {
        IpAddr::V6(v6) => {
            let s = v6.segments();
            IpAddr::V6(Ipv6Addr::new(s[0], s[1], s[2], s[3], 0, 0, 0, 0))
        }
        v4 => v4,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn a_burst_then_the_rate() {
        let limiter = Limiter::new(Rate {
            capacity: 3.0,
            per_second: 1.0,
        });
        let start = Instant::now();
        for _ in 0..3 {
            assert!(limiter.take("a", 1.0, start));
        }
        assert!(!limiter.take("a", 1.0, start));
        assert!(limiter.take("b", 1.0, start), "each on its own");
        assert!(limiter.take("a", 1.0, start + Duration::from_secs(1)));
        assert!(!limiter.take("a", 1.0, start + Duration::from_secs(1)));
        limiter.charge("a", 10.0);
        assert!(!limiter.take("a", 1.0, start + Duration::from_secs(9)));
        assert!(limiter.take("a", 1.0, start + Duration::from_secs(13)));
    }

    #[test]
    fn memory_is_bounded() {
        let limiter = Limiter::new(PER_PHONE);
        let now = Instant::now();
        for i in 0..REMEMBERED + 10 {
            assert!(limiter.take(i, 1.0, now));
        }
        assert!(limiter.held.lock().unwrap().len() <= REMEMBERED);
    }

    #[test]
    fn an_ipv6_network_is_one_sender() {
        let ip = |s: &str| sender(s.parse().unwrap());
        assert_eq!(ip("2001:db8:1:2::1"), ip("2001:db8:1:2:ffff::9"));
        assert_ne!(ip("2001:db8:1:2::1"), ip("2001:db8:1:3::1"));
        assert_eq!(ip("::ffff:192.0.2.1"), ip("192.0.2.1"));
    }
}
