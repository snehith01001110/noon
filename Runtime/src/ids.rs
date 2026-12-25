//! UUIDs used in persisted records, protocol requests and temporary names.

use std::{
    fmt,
    fs::File,
    io::{self, Read},
};

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub struct Uuid([u8; 16]);

#[derive(Debug)]
pub struct InvalidUuid;

impl fmt::Display for InvalidUuid {
    fn fmt(&self, output: &mut fmt::Formatter<'_>) -> fmt::Result {
        output.write_str("invalid UUID")
    }
}

impl std::error::Error for InvalidUuid {}

impl Uuid {
    pub fn new_v4() -> Self {
        let mut bytes = [0; 16];
        random_bytes(&mut bytes).expect("could not get randomness for a UUID");
        bytes[6] = bytes[6] & 0x0f | 0x40;
        bytes[8] = bytes[8] & 0x3f | 0x80;
        Self(bytes)
    }

    pub fn parse_str(text: &str) -> Result<Self, InvalidUuid> {
        let text = text.as_bytes();
        let plain = match text {
            [b'{', inner @ .., b'}'] if text.len() == 38 => inner,
            [..] if text.len() == 45 && text[..9].eq_ignore_ascii_case(b"urn:uuid:") => &text[9..],
            [..] if matches!(text.len(), 32 | 36) => text,
            _ => return Err(InvalidUuid),
        };
        let mut hex = plain.iter().copied();
        let mut bytes = [0; 16];
        for (index, byte) in bytes.iter_mut().enumerate() {
            if plain.len() == 36 && matches!(index, 4 | 6 | 8 | 10) && hex.next() != Some(b'-') {
                return Err(InvalidUuid);
            }
            *byte = digit(hex.next())? << 4 | digit(hex.next())?;
        }
        Ok(Self(bytes))
    }

    pub fn simple(&self) -> impl fmt::Display + '_ {
        Simple(self)
    }

    fn write(&self, output: &mut fmt::Formatter<'_>, hyphens: bool) -> fmt::Result {
        for (index, byte) in self.0.iter().enumerate() {
            if hyphens && matches!(index, 4 | 6 | 8 | 10) {
                output.write_str("-")?;
            }
            write!(output, "{byte:02x}")?;
        }
        Ok(())
    }
}

impl fmt::Display for Uuid {
    fn fmt(&self, output: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.write(output, true)
    }
}

struct Simple<'a>(&'a Uuid);

impl fmt::Display for Simple<'_> {
    fn fmt(&self, output: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0.write(output, false)
    }
}

fn digit(byte: Option<u8>) -> Result<u8, InvalidUuid> {
    byte.and_then(|byte| (byte as char).to_digit(16))
        .map(|value| value as u8)
        .ok_or(InvalidUuid)
}

pub(crate) fn random_bytes(bytes: &mut [u8]) -> io::Result<()> {
    File::open("/dev/urandom")?.read_exact(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_all_existing_uuid_forms() {
        let expected = "550e8400-e29b-41d4-a716-446655440000";
        for existing in [
            "550E8400-E29B-41D4-A716-446655440000",
            "550e8400e29b41d4a716446655440000",
            "{550e8400-e29b-41d4-a716-446655440000}",
            "URN:UUID:550e8400-e29b-41d4-a716-446655440000",
        ] {
            assert_eq!(Uuid::parse_str(existing).unwrap().to_string(), expected);
        }
        for invalid in [
            "{550e8400e29b41d4a716446655440000}",
            "550e8400-e29-b41d4-a716-446655440000",
            "550e8400:e29b-41d4-a716-446655440000",
        ] {
            assert!(Uuid::parse_str(invalid).is_err(), "{invalid}");
        }
    }

    #[test]
    fn generated_ids_round_trip_with_the_v4_version_and_variant() {
        let id = Uuid::new_v4();
        assert_eq!(id.0[6] >> 4, 4);
        assert_eq!(id.0[8] >> 6, 2);
        assert_eq!(Uuid::parse_str(&id.to_string()).unwrap(), id);
        assert_eq!(Uuid::parse_str(&id.simple().to_string()).unwrap(), id);
    }
}
