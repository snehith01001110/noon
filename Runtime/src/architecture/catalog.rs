//! SM10.1: the technology catalog. A pinned, versioned map keyed by the **exact**
//! image repository (after Docker Hub normalization: `docker.io/library/postgres`
//! is `postgres`). An unlisted image shows only its reference; a name, tag or
//! base image never decides a kind. The catalog owns no records: it fills
//! `technology` on deployment entities, with its basis.

use super::model::{Basis, BasisKind, EntityKind, Technology};

/// Bumped whenever an entry changes; listed as the `catalog` adapter's version.
pub const VERSION: u64 = 1;

pub struct Entry {
    pub repository: &'static str,
    pub id: &'static str,
    pub label: &'static str,
    pub kind: EntityKind,
}

const fn entry(
    repository: &'static str,
    id: &'static str,
    label: &'static str,
    kind: EntityKind,
) -> Entry {
    Entry {
        repository,
        id,
        label,
        kind,
    }
}

/// Sorted by repository.
pub const ENTRIES: &[Entry] = &[
    entry("adminer", "adminer", "Adminer", EntityKind::Application),
    entry(
        "apache/kafka",
        "kafka",
        "Apache Kafka",
        EntityKind::Application,
    ),
    entry(
        "axllent/mailpit",
        "mailpit",
        "Mailpit",
        EntityKind::Application,
    ),
    entry("kafka", "kafka", "Apache Kafka", EntityKind::Application),
    entry("mailpit", "mailpit", "Mailpit", EntityKind::Application),
    entry("mongo", "mongodb", "MongoDB", EntityKind::Datastore),
    entry("mysql", "mysql", "MySQL", EntityKind::Datastore),
    entry("nats", "nats", "NATS", EntityKind::Application),
    entry(
        "postgres",
        "postgresql",
        "PostgreSQL",
        EntityKind::Datastore,
    ),
    entry("rabbitmq", "rabbitmq", "RabbitMQ", EntityKind::Application),
    entry("redis", "redis", "Redis", EntityKind::Datastore),
    entry("traefik", "traefik", "Traefik", EntityKind::Application),
];

/// The repository of an image reference, without registry defaults, tag or
/// digest. None when the reference is symbolic (`${REGISTRY}/api`) or malformed.
pub fn repository(reference: &str) -> Option<String> {
    if reference.is_empty() || reference.contains('$') || reference.chars().any(char::is_whitespace)
    {
        return None;
    }
    let without_digest = reference.split('@').next()?;
    // A tag follows the last `:` after the last `/` (a registry port comes before).
    let last_slash = without_digest.rfind('/').map_or(0, |i| i + 1);
    let name = match without_digest[last_slash..].rfind(':') {
        Some(i) => &without_digest[..last_slash + i],
        None => without_digest,
    };
    let mut parts: Vec<&str> = name.split('/').collect();
    if parts.iter().any(|p| p.is_empty()) {
        return None;
    }
    if parts.len() > 1
        && matches!(
            parts[0],
            "docker.io" | "index.docker.io" | "registry-1.docker.io"
        )
    {
        parts.remove(0);
    }
    if parts.len() == 2 && parts[0] == "library" {
        parts.remove(0);
    }
    Some(parts.join("/"))
}

pub fn lookup(repository: &str) -> Option<&'static Entry> {
    ENTRIES
        .binary_search_by(|e| e.repository.cmp(repository))
        .ok()
        .map(|i| &ENTRIES[i])
}

/// The technology of an image reference, with its basis, and the kind the
/// catalog gives it.
pub fn technology(reference: &str) -> Option<(Technology, EntityKind)> {
    let repository = repository(reference)?;
    let entry = lookup(&repository)?;
    Some((
        Technology {
            id: entry.id.into(),
            label: entry.label.into(),
            basis: Basis {
                kind: BasisKind::ImageRepository,
                key: repository,
            },
        },
        entry.kind,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entries_are_sorted_and_valid() {
        assert!(ENTRIES
            .windows(2)
            .all(|w| w[0].repository < w[1].repository));
        for e in ENTRIES {
            assert!(e
                .id
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"_.-".contains(&b)));
            assert!(!e.label.is_empty() && e.label.len() <= 64);
        }
    }

    #[test]
    fn exact_repositories_only() {
        let key = |r: &str| technology(r).map(|(t, k)| (t.id, t.basis.key, k));
        assert_eq!(
            key("postgres:18"),
            Some((
                "postgresql".into(),
                "postgres".into(),
                EntityKind::Datastore
            ))
        );
        assert_eq!(
            key("docker.io/library/postgres:16@sha256:abc"),
            Some((
                "postgresql".into(),
                "postgres".into(),
                EntityKind::Datastore
            ))
        );
        assert_eq!(
            key("library/redis:7-alpine").map(|k| k.0),
            Some("redis".into())
        );
        assert_eq!(key("axllent/mailpit").map(|k| k.0), Some("mailpit".into()));
        assert_eq!(
            key("traefik:v3.7").map(|k| k.2),
            Some(EntityKind::Application)
        );
        // Not the exact repository: another namespace, a registry, a symbol, a lookalike.
        for other in [
            "bitnami/postgresql:16",
            "ghcr.io/example/postgres:1",
            "${DB_IMAGE}",
            "postgres-exporter",
            "backend:latest",
            "localhost:5000/redis",
            "",
        ] {
            assert_eq!(key(other), None, "{other}");
        }
        assert_eq!(
            repository("localhost:5000/team/api:1"),
            Some("localhost:5000/team/api".into())
        );
    }
}
