// Ed25519 helpers for scripts/make-appcast.sh (U1), with CryptoKit, so the
// appcast's signature is checked independently of Sparkle's own tools.
//   public-key <key-file>             prints the public key of a private key file
//                                     (base64 of the 32-byte seed, as Sparkle's
//                                     `generate_keys -x` writes it)
//   verify <public-key> <signature> <file>
//                                     exits 0 only if the signature matches
//   new-test-key <key-file>           writes a throwaway key file (never the
//                                     keychain) for testing; refuses to overwrite
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func readPrivateKey(_ path: String) -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          seed.count == 32,
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
        fail("\(path) isn't a Sparkle private key file (base64 of a 32-byte seed)")
    }
    return key
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch (arguments.first, arguments.count) {
case ("public-key", 2):
    print(readPrivateKey(arguments[1]).publicKey.rawRepresentation.base64EncodedString())
case ("verify", 4):
    guard let publicKeyData = Data(base64Encoded: arguments[1]), publicKeyData.count == 32,
          let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData) else {
        fail("the public key must be 32 bytes in base64")
    }
    guard let signature = Data(base64Encoded: arguments[2]), signature.count == 64 else {
        fail("the signature must be 64 bytes in base64")
    }
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: arguments[3]), options: .mappedIfSafe) else {
        fail("can't read \(arguments[3])")
    }
    guard publicKey.isValidSignature(signature, for: data) else {
        fail("the signature doesn't match \(arguments[3]) under that public key")
    }
case ("new-test-key", 2):
    let key = Curve25519.Signing.PrivateKey()
    guard !FileManager.default.fileExists(atPath: arguments[1]) else { fail("\(arguments[1]) already exists") }
    guard FileManager.default.createFile(
        atPath: arguments[1], contents: Data(key.rawRepresentation.base64EncodedString().utf8),
        attributes: [.posixPermissions: 0o600]) else { fail("couldn't write \(arguments[1])") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
default:
    fail("usage: sparkle-ed25519.swift public-key <key-file> | verify <public-key> <signature> <file> | new-test-key <key-file>")
}
