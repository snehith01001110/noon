//! EN1: how a path names the area it belongs to, shared by the parsers and the
//! runtime's code map (`code_map`).

/// The area a path belongs to: its folder, or two folders deep under `src`,
/// `packages` and the like.
pub fn area_key(path: &[u8]) -> Vec<u8> {
    let parts: Vec<_> = path.split(|b| *b == b'/').collect();
    if parts.len() < 2 {
        return b".".to_vec();
    }
    if parts.len() >= 3
        && matches!(
            parts[0],
            b"src" | b"sources" | b"Sources" | b"packages" | b"apps" | b"services" | b"crates"
        )
    {
        return [parts[0], parts[1]].join(&b'/');
    }
    parts[0].to_vec()
}
