//! Identities in the code graph (LM1): a file's id from its path, and a
//! session overlay's digest from what it holds. Both are framed SHA-256 like
//! the map's derived ids (`architecture::canonical::derived`), so they depend
//! on bytes only, never on the order rows were written.

use crate::architecture::canonical::derived;

/// `file:<hex>` for a repository-relative path (raw bytes).
pub fn file_id(path: &[u8]) -> String {
    format!("file:{}", derived("noon.codegraph.file.v1", &[Some(path)]))
}

/// `sha256:<hex>` over an overlay's (path, digest) pairs in path order; a
/// deleted file's digest is absent. The empty overlay has a digest too.
pub fn overlay_digest<'a>(rows: impl IntoIterator<Item = (&'a [u8], Option<&'a str>)>) -> String {
    let mut rows: Vec<_> = rows.into_iter().collect();
    rows.sort_unstable();
    let mut fields: Vec<Option<&[u8]>> = Vec::with_capacity(rows.len() * 3);
    for (path, digest) in &rows {
        fields.push(Some(path));
        // Framed absent and empty fields are alike, so presence is a field.
        fields.push(Some(if digest.is_some() {
            b"present"
        } else {
            b"deleted"
        }));
        fields.push(digest.map(str::as_bytes));
    }
    format!("sha256:{}", derived("noon.codegraph.overlay.v1", &fields))
}

/// `sha256:<hex>` over a listing's paths in its order (LM2: a build resumes
/// only on the same listing).
pub fn listing_digest(paths: &[Vec<u8>]) -> String {
    let fields: Vec<Option<&[u8]>> = paths.iter().map(|p| Some(p.as_slice())).collect();
    format!("sha256:{}", derived("noon.codegraph.listing.v1", &fields))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ids_depend_on_bytes_only() {
        assert_eq!(file_id(b"src/a.ts"), file_id(b"src/a.ts"));
        assert_ne!(file_id(b"src/a.ts"), file_id(b"src/b.ts"));
        assert!(file_id(b"").starts_with("file:"));
        let a = overlay_digest([(&b"a"[..], Some("sha256:1")), (&b"b"[..], None)]);
        let b = overlay_digest([(&b"b"[..], None), (&b"a"[..], Some("sha256:1"))]);
        assert_eq!(a, b, "order doesn't matter");
        assert_ne!(
            a,
            overlay_digest([(&b"a"[..], Some("sha256:1")), (&b"b"[..], Some(""))])
        );
        assert_ne!(overlay_digest([]), a);
        // Framing: moving a byte between path and digest changes the digest.
        assert_ne!(
            overlay_digest([(&b"ab"[..], Some("c"))]),
            overlay_digest([(&b"a"[..], Some("bc"))])
        );
    }
}
