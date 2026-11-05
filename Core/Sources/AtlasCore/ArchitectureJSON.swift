import CryptoKit
import Foundation

/// Byte-level JSON for `architecture_map_v1`: a parser that applies the contract's
/// lexical stage while it builds a tree, and the canonical writer. Foundation is not
/// used for either: it accepts `1.0` as an integer, a byte-order mark and repeated
/// keys, and Swift `String` equality is canonical equivalence, so keys stay bytes.
indirect enum ArchitectureJSON: Equatable, Sendable {
    case object([[UInt8]: ArchitectureJSON])
    case array([ArchitectureJSON])
    case string(String)
    case integer(UInt64)
    case bool(Bool)

    static let maxDepth = 16
    static let maxTokens = 8_000_000
    static let maxInteger: UInt64 = (1 << 53) - 1

    /// Stage 2 and the tree. Reports the first failure in document order, matching
    /// `Runtime/src/architecture/lexical.rs`.
    static func parse(_ data: Data) throws -> ArchitectureJSON {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { throw ArchitectureError(.malformedJSON, "byte-order mark") }
        if bytes.contains(0) { throw ArchitectureError(.malformedJSON, "raw NUL byte") }
        if !String(decoding: bytes, as: UTF8.self).utf8.elementsEqual(bytes) { throw ArchitectureError(.malformedJSON, "invalid UTF-8") }
        var parser = Parser(bytes: bytes)
        parser.skipSpace()
        let value = try parser.value(depth: 0)
        parser.skipSpace()
        if parser.at != bytes.count { throw ArchitectureError(.malformedJSON, "trailing characters") }
        return value
    }

    private struct Parser {
        let bytes: [UInt8]
        var at = 0
        var tokens = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        var peek: UInt8? { at < bytes.count ? bytes[at] : nil }

        mutating func count() throws {
            tokens += 1
            if tokens > ArchitectureJSON.maxTokens { throw ArchitectureError(.tooLarge, "more than 8 million tokens") }
        }

        mutating func skipSpace() {
            while let byte = peek, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { at += 1 }
        }

        mutating func value(depth: Int) throws -> ArchitectureJSON {
            skipSpace()
            try count()
            switch peek {
            case UInt8(ascii: "{"):
                at += 1
                if depth >= ArchitectureJSON.maxDepth { throw ArchitectureError(.malformedJSON, "nesting deeper than 16") }
                var map: [[UInt8]: ArchitectureJSON] = [:]
                skipSpace()
                if peek == UInt8(ascii: "}") {
                    at += 1
                    return .object(map)
                }
                while true {
                    let key = try self.key(existing: map)
                    map[key] = try value(depth: depth + 1)
                    skipSpace()
                    switch peek {
                    case UInt8(ascii: ","):
                        at += 1
                        skipSpace()
                    case UInt8(ascii: "}"):
                        at += 1
                        return .object(map)
                    default:
                        throw ArchitectureError(.malformedJSON, "expected , or }")
                    }
                }
            case UInt8(ascii: "["):
                at += 1
                if depth >= ArchitectureJSON.maxDepth { throw ArchitectureError(.malformedJSON, "nesting deeper than 16") }
                var items: [ArchitectureJSON] = []
                skipSpace()
                if peek == UInt8(ascii: "]") {
                    at += 1
                    return .array(items)
                }
                while true {
                    items.append(try value(depth: depth + 1))
                    skipSpace()
                    switch peek {
                    case UInt8(ascii: ","): at += 1
                    case UInt8(ascii: "]"):
                        at += 1
                        return .array(items)
                    default:
                        throw ArchitectureError(.malformedJSON, "expected , or ]")
                    }
                }
            case UInt8(ascii: "\""):
                let decoded = try string()
                return .string(String(decoding: decoded, as: UTF8.self))
            case UInt8(ascii: "t"):
                try literal("true")
                return .bool(true)
            case UInt8(ascii: "f"):
                try literal("false")
                return .bool(false)
            case UInt8(ascii: "n"):
                try literal("null")
                throw ArchitectureError(.invalidValue, "null is not allowed")
            case let byte? where byte == UInt8(ascii: "-") || (0x30...0x39).contains(byte):
                return .integer(try number())
            default:
                throw ArchitectureError(.malformedJSON, "expected a value")
            }
        }

        mutating func key(existing: [[UInt8]: ArchitectureJSON]) throws -> [UInt8] {
            try count()
            if peek != UInt8(ascii: "\"") { throw ArchitectureError(.malformedJSON, "expected an object key") }
            let key = try string()
            skipSpace()
            if peek != UInt8(ascii: ":") { throw ArchitectureError(.malformedJSON, "expected :") }
            at += 1
            if existing[key] != nil {
                throw ArchitectureError(.duplicateField, "duplicate key \(String(decoding: key, as: UTF8.self))")
            }
            return key
        }

        mutating func string() throws -> [UInt8] {
            at += 1
            var out: [UInt8] = []
            while true {
                guard let byte = peek else { throw ArchitectureError(.malformedJSON, "unterminated string") }
                at += 1
                switch byte {
                case UInt8(ascii: "\""):
                    return out
                case UInt8(ascii: "\\"):
                    guard let escape = peek else { throw ArchitectureError(.malformedJSON, "unterminated escape") }
                    at += 1
                    switch escape {
                    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "u"):
                        let unit = try hex4()
                        var scalar = unit
                        if (0xD800...0xDBFF).contains(unit) {
                            guard at + 1 < bytes.count, bytes[at] == UInt8(ascii: "\\"), bytes[at + 1] == UInt8(ascii: "u") else {
                                throw ArchitectureError(.malformedJSON, "unpaired surrogate escape")
                            }
                            at += 2
                            let low = try hex4()
                            guard (0xDC00...0xDFFF).contains(low) else { throw ArchitectureError(.malformedJSON, "unpaired surrogate escape") }
                            scalar = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                        } else if (0xDC00...0xDFFF).contains(unit) {
                            throw ArchitectureError(.malformedJSON, "unpaired surrogate escape")
                        }
                        guard let character = Unicode.Scalar(scalar) else { throw ArchitectureError(.malformedJSON, "invalid escape") }
                        out.append(contentsOf: Array(String(Character(character)).utf8))
                    default:
                        throw ArchitectureError(.malformedJSON, "invalid escape")
                    }
                case 0x00...0x1F:
                    throw ArchitectureError(.malformedJSON, "control character in string")
                default:
                    out.append(byte)
                }
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard at + 4 <= bytes.count else { throw ArchitectureError(.malformedJSON, "short \\u escape") }
            let digits = bytes[at..<at + 4]
            at += 4
            var value: UInt32 = 0
            for digit in digits {
                guard let nibble = ArchitectureJSON.hexValue(digit) else { throw ArchitectureError(.malformedJSON, "invalid \\u escape") }
                value = value * 16 + nibble
            }
            return value
        }

        mutating func literal(_ word: String) throws {
            let expected = Array(word.utf8)
            guard at + expected.count <= bytes.count, Array(bytes[at..<at + expected.count]) == expected else {
                throw ArchitectureError(.malformedJSON, "invalid literal")
            }
            at += expected.count
        }

        /// Only `0|[1-9][0-9]{0,15}` up to 2^53−1.
        mutating func number() throws -> UInt64 {
            let start = at
            while let byte = peek, "-+.eE0123456789".utf8.contains(byte) { at += 1 }
            let token = Array(bytes[start..<at])
            let digitsOnly = token.allSatisfy { (0x30...0x39).contains($0) }
            let minimal = token == [0x30] || (token.first != 0x30 && token.count <= 16)
            guard digitsOnly, minimal else {
                throw ArchitectureError(.invalidValue, "number \(String(decoding: token, as: UTF8.self)) is not a non-negative integer")
            }
            let value = UInt64(String(decoding: token, as: UTF8.self)) ?? .max
            if value > ArchitectureJSON.maxInteger { throw ArchitectureError(.invalidValue, "integer above 2^53-1") }
            return value
        }
    }

    static func hexValue(_ byte: UInt8) -> UInt32? {
        switch byte {
        case 0x30...0x39: return UInt32(byte - 0x30)
        case 0x41...0x46: return UInt32(byte - 0x41 + 10)
        case 0x61...0x66: return UInt32(byte - 0x61 + 10)
        default: return nil
        }
    }
}

/// A canonical value; object keys are sorted by UTF-8 bytes when written.
indirect enum ArchitectureCanon {
    case object([(String, ArchitectureCanon)])
    case array([ArchitectureCanon])
    case text(String)
    case integer(UInt64)
    case bool(Bool)

    func write(into out: inout [UInt8]) {
        switch self {
        case .object(let fields):
            out.append(UInt8(ascii: "{"))
            let sorted = fields.sorted { ArchitectureBytes.less(Array($0.0.utf8), Array($1.0.utf8)) }
            for (index, field) in sorted.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                ArchitectureCanon.text(field.0).write(into: &out)
                out.append(UInt8(ascii: ":"))
                field.1.write(into: &out)
            }
            out.append(UInt8(ascii: "}"))
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                item.write(into: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .text(let text):
            let hex = Array("0123456789abcdef".utf8)
            out.append(UInt8(ascii: "\""))
            for byte in text.utf8 {
                switch byte {
                case UInt8(ascii: "\""): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\"")])
                case UInt8(ascii: "\\"): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\\")])
                case 0x00...0x1F:
                    out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "u"), 0x30, 0x30, hex[Int(byte >> 4)], hex[Int(byte & 15)]])
                default: out.append(byte)
                }
            }
            out.append(UInt8(ascii: "\""))
        case .integer(let value):
            out.append(contentsOf: Array(String(value).utf8))
        case .bool(let value):
            out.append(contentsOf: Array((value ? "true" : "false").utf8))
        }
    }

    var bytes: [UInt8] {
        var out: [UInt8] = []
        write(into: &out)
        return out
    }
}

enum ArchitectureBytes {
    static func less(_ a: [UInt8], _ b: [UInt8]) -> Bool { a.lexicographicallyPrecedes(b) }

    static func less(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

    static func equal(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    static func equal(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return equal(a, b)
        default: return false
        }
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        for byte in bytes {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func sha256Label(_ bytes: [UInt8]) -> String { "sha256:" + hex(SHA256.hash(data: bytes)) }

    /// `H(tag, fields…)`: each part as an 8-byte big-endian length then its bytes; an
    /// absent field is zero-length.
    static func derived(_ tag: String, _ fields: [[UInt8]?]) -> String {
        var hasher = SHA256()
        for part in [Array(tag.utf8)] + fields.map({ $0 ?? [] }) {
            var length = UInt64(part.count).bigEndian
            withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
            hasher.update(data: part)
        }
        return hex(hasher.finalize())
    }

    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    static func base64URL(_ raw: [UInt8]) -> String {
        var out: [UInt8] = []
        out.reserveCapacity((raw.count * 4 + 2) / 3)
        var index = 0
        while index < raw.count {
            let count = min(3, raw.count - index)
            var value = UInt32(raw[index]) << 16
            if count > 1 { value |= UInt32(raw[index + 1]) << 8 }
            if count > 2 { value |= UInt32(raw[index + 2]) }
            for position in 0...count { out.append(alphabet[Int((value >> (18 - 6 * UInt32(position))) & 63)]) }
            index += 3
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Symbol values by byte; 255 marks a byte outside the alphabet.
    private static let symbolValues: [UInt8] = {
        var table = [UInt8](repeating: 255, count: 256)
        for (value, symbol) in alphabet.enumerated() { table[Int(symbol)] = UInt8(value) }
        return table
    }()

    /// Decodes unpadded base64url; `nil` unless the text is the canonical encoding.
    static func decodeBase64URL(_ text: String) -> [UInt8]? {
        let symbols = Array(text.utf8)
        guard symbols.count % 4 != 1 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(symbols.count * 3 / 4)
        var index = 0
        while index < symbols.count {
            let count = min(4, symbols.count - index)
            var value: UInt32 = 0
            for position in 0..<count {
                let symbol = symbolValues[Int(symbols[index + position])]
                if symbol == 255 { return nil }
                value |= UInt32(symbol) << (18 - 6 * UInt32(position))
            }
            for position in 0..<(count - 1) { out.append(UInt8((value >> (16 - 8 * UInt32(position))) & 0xFF)) }
            // Canonical encoding: the bits below the last whole byte are zero.
            if count == 2, value & 0xFFFF != 0 { return nil }
            if count == 3, value & 0xFF != 0 { return nil }
            index += 4
        }
        return out
    }
}
