import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

// PH4: one SSH channel to the paired Mac. The phone authenticates with its own Ed25519
// key, accepts only the Mac's pinned host key, and asks to run a command; the key's
// forced command on the Mac replaces it and joins the channel to Noon's phone socket.

public enum SSHLinkError: LocalizedError, Equatable {
    case hostKeyChanged
    case refused
    case unreachable(String)
    case closed

    public var errorDescription: String? {
        switch self {
        case .hostKeyChanged: "This Mac’s SSH identity changed. Pair again from Noon’s Settings on the Mac."
        case .refused: "The Mac didn’t accept this phone. Pair again from Noon’s Settings on the Mac."
        case let .unreachable(reason): reason
        case .closed: "The connection to the Mac closed."
        }
    }
}

public final class SSHLink: @unchecked Sendable {
    private let channel: Channel
    private let child: Channel

    private init(channel: Channel, child: Channel) { self.channel = channel; self.child = child }

    /// Connects, authenticates and opens the channel. `onData` gets the Mac's bytes and
    /// `onClose` is called once, when the channel ends for any reason.
    public static func connect(host: String, port: Int, user: String, key: Curve25519.Signing.PrivateKey, hostKey: String,
                               timeout: TimeAmount = .seconds(8),
                               onData: @escaping @Sendable (Data) -> Void,
                               onClose: @escaping @Sendable (Error?) -> Void) async throws -> SSHLink {
        let expected: NIOSSHPublicKey
        do { expected = try NIOSSHPublicKey(openSSHPublicKey: hostKey) }
        catch { throw SSHLinkError.hostKeyChanged }
        let errors = ErrorBox()
        let auth = KeyAuthentication(user: user, key: NIOSSHPrivateKey(ed25519Key: key), errors: errors)
        let hostCheck = PinnedHostKey(expected: expected, errors: errors)
        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(timeout)
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandlers([
                        NIOSSHHandler(role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: hostCheck)),
                                      allocator: channel.allocator, inboundChildChannelInitializer: nil),
                        RootErrorHandler(errors: errors),
                    ])
                }
            }
        let channel: Channel
        do { channel = try await bootstrap.connect(host: host, port: port).get() }
        catch { throw SSHLinkError.unreachable(Self.describe(error)) }

        let handler = ChannelHandlerBox(onData: onData, onClose: onClose)
        do {
            let child: Channel = try await channel.eventLoop.flatSubmit {
                let promise = channel.eventLoop.makePromise(of: Channel.self)
                do {
                    let ssh = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                    ssh.createChannel(promise) { child, type in
                        guard type == .session else { return child.eventLoop.makeFailedFuture(SSHLinkError.refused) }
                        return child.eventLoop.makeCompletedFuture {
                            try child.pipeline.syncOperations.addHandler(ExecHandler(box: handler))
                        }
                    }
                } catch { promise.fail(error) }
                return promise.futureResult
            }.get()
            _ = try await child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).get()
            try await child.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: "noon", wantReply: true)).get()
            // The connection closing closes the channel too.
            channel.closeFuture.whenComplete { _ in child.close(promise: nil) }
            return SSHLink(channel: channel, child: child)
        } catch {
            channel.close(promise: nil)
            // Only a refused key or a changed host key is the Mac's answer; anything else
            // (a reset, a timeout) says the Mac couldn't be reached properly.
            if let known = errors.error as? SSHLinkError { throw known }
            throw SSHLinkError.unreachable(Self.describe(errors.error ?? error))
        }
    }

    public func send(_ data: Data) {
        let child = child
        child.eventLoop.execute {
            var buffer = child.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)
            child.writeAndFlush(buffer, promise: nil)
        }
    }

    public func close() {
        child.close(promise: nil)
        channel.close(promise: nil)
    }

    /// What to tell the user when no SSH connection was made: never NIO's own words, but
    /// what happened and what to do about it.
    static func describe(_ error: Error) -> String {
        if let known = error as? SSHLinkError { return known.errorDescription ?? "\(known)" }
        return Unreachable(error).message
    }
}

/// Why a connection couldn't be made, from what the socket said.
struct Unreachable {
    enum Kind { case refused, noRoute, timedOut, notFound, other }
    let kind: Kind

    init(_ error: Error) { kind = Self.kind(of: error) }

    var message: String {
        switch kind {
        case .refused:
            "The Mac answered, but its SSH server didn’t. Turn on Remote Login on the Mac (System Settings → General → Sharing)."
        case .noRoute:
            "This iPhone can’t reach the Mac on this network. Check that Noon may use the local network (Settings → Privacy & Security → Local Network), or turn on Tailscale on the Mac and this iPhone, then pair again."
        case .timedOut:
            "The Mac didn’t answer. If both are on the same Wi-Fi, the network may keep devices apart (many offices, schools and some mesh systems do): turn on Tailscale on the Mac and this iPhone, then pair again. Also check the Mac is awake."
        case .notFound:
            "This iPhone couldn’t find the Mac by its name on this network. Turn on Tailscale on the Mac and this iPhone, then pair again."
        case .other:
            "This iPhone couldn’t connect to the Mac. Check the Mac is awake and Remote Login is on; away from its network, turn on Tailscale on both and pair again."
        }
    }

    private static func kind(of error: Error) -> Kind {
        if let connection = error as? NIOConnectionError {
            let kinds = connection.connectionErrors.map { kind(of: $0.error) }
            // The most telling: a Mac that answered, then a route problem, then silence.
            for preferred in [Kind.refused, .noRoute, .timedOut] where kinds.contains(preferred) { return preferred }
            return kinds.isEmpty ? .notFound : (kinds.first ?? .other)
        }
        if let channel = error as? ChannelError, case .connectTimeout = channel { return .timedOut }
        if let io = error as? IOError {
            switch io.errnoCode {
            case ECONNREFUSED: return .refused
            case EHOSTUNREACH, ENETUNREACH, ENETDOWN, EHOSTDOWN, EPERM, EACCES: return .noRoute
            case ETIMEDOUT: return .timedOut
            default: return .other
            }
        }
        if error is SocketAddressError { return .notFound }
        return .other
    }
}

// MARK: - NIO handlers

private final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Error?
    var error: Error? { lock.withLock { stored } }
    func record(_ error: Error) { lock.withLock { if stored == nil { stored = error } } }
}

private final class KeyAuthentication: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    let user: String; let key: NIOSSHPrivateKey; let errors: ErrorBox; var offered = false
    init(user: String, key: NIOSSHPrivateKey, errors: ErrorBox) { self.user = user; self.key = key; self.errors = errors }
    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        // Refused once: fail now, rather than wait for the server's login grace time.
        guard !offered, availableMethods.contains(.publicKey) else {
            errors.record(SSHLinkError.refused)
            nextChallengePromise.fail(SSHLinkError.refused)
            return
        }
        offered = true
        nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(username: user, serviceName: "", offer: .privateKey(.init(privateKey: key))))
    }
}

private final class PinnedHostKey: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let expected: NIOSSHPublicKey; let errors: ErrorBox
    init(expected: NIOSSHPublicKey, errors: ErrorBox) { self.expected = expected; self.errors = errors }
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        if hostKey == expected { validationCompletePromise.succeed(()) }
        else { errors.record(SSHLinkError.hostKeyChanged); validationCompletePromise.fail(SSHLinkError.hostKeyChanged) }
    }
}

private final class RootErrorHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any
    let errors: ErrorBox
    init(errors: ErrorBox) { self.errors = errors }
    func errorCaught(context: ChannelHandlerContext, error: Error) {
        errors.record(error)
        context.close(promise: nil)
    }
}

/// Calls `onClose` once.
private final class ChannelHandlerBox: @unchecked Sendable {
    let onData: @Sendable (Data) -> Void
    private let onClose: @Sendable (Error?) -> Void
    private let lock = NSLock()
    private var closed = false
    init(onData: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        self.onData = onData; self.onClose = onClose
    }
    func close(_ error: Error?) {
        let first = lock.withLock { () -> Bool in defer { closed = true }; return !closed }
        if first { onClose(error) }
    }
}

private final class ExecHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData
    let box: ChannelHandlerBox
    init(box: ChannelHandlerBox) { self.box = box }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard message.type == .channel, case var .byteBuffer(buffer) = message.data,
              let bytes = buffer.readBytes(length: buffer.readableBytes) else { return }
        box.onData(Data(bytes))
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let event = event as? ChannelEvent, case .inputClosed = event { context.close(promise: nil); return }
        if event is ChannelFailureEvent { box.close(SSHLinkError.refused); context.close(promise: nil); return }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        box.close(nil)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        box.close(error)
        context.close(promise: nil)
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let buffer = unwrapOutboundIn(data)
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(buffer))), promise: promise)
    }
}
