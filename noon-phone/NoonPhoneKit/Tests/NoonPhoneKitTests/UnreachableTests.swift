import NIOCore
import NIOPosix
@testable import NoonPhoneKit
import CryptoKit
import XCTest

/// What the phone says when it can't connect: plain words and what to do, never NIO's.
final class UnreachableTests: XCTestCase {
    func testEachSocketFailureSaysWhatToDo() {
        XCTAssertEqual(Unreachable(IOError(errnoCode: ECONNREFUSED, reason: "connect")).kind, .refused)
        XCTAssertEqual(Unreachable(IOError(errnoCode: EHOSTUNREACH, reason: "connect")).kind, .noRoute)
        XCTAssertEqual(Unreachable(ChannelError.connectTimeout(.seconds(5))).kind, .timedOut)
        XCTAssertTrue(Unreachable(IOError(errnoCode: ECONNREFUSED, reason: "connect")).message.contains("Remote Login"))
        XCTAssertTrue(Unreachable(ChannelError.connectTimeout(.seconds(5))).message.contains("Tailscale"))
        XCTAssertTrue(Unreachable(IOError(errnoCode: EHOSTUNREACH, reason: "connect")).message.contains("Local Network"))
    }

    func testNIOsOwnTextNeverReachesTheUser() async throws {
        // A real failure: nothing listens on this port.
        let port = try await { () async throws -> Int in
            let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .bind(host: "127.0.0.1", port: 0).get()
            let port = server.localAddress!.port!
            try await server.close()
            return port
        }()
        let key = Curve25519.Signing.PrivateKey()
        do {
            _ = try await SSHLink.connect(host: "127.0.0.1", port: port, user: "x", key: key, hostKey: "ssh-ed25519 AAAA",
                                          onData: { _ in }, onClose: { _ in })
            XCTFail("connected to a closed port")
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertTrue(text.contains("Remote Login"), text)
            XCTAssertFalse(text.contains("NIO"), text)
        }
    }
}
