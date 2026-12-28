import Foundation
import LoblollyEngine
import NIOCore
import NIOSSL
import PostgresNIO

/// Watches a connection for the notices PostgresNIO would drop, and passes
/// everything on untouched.
///
/// Only ever used on the event loop that owns the channel.
final class NoticeCollector: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private var scanner = NoticeScanner()
    private var notices: [ServerNotice] = []

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        notices += scanner.scan(unwrapInboundIn(data).readableBytesView)
        context.fireChannelRead(data)
    }

    /// Starts watching a channel whose connection is up and idle; any other time
    /// and this could begin reading in the middle of a message.
    static func attach(to channel: any Channel) async throws -> NoticeCollector {
        let collector = NoticeCollector()
        try await channel.eventLoop.submit {
            let pipeline = channel.pipeline.syncOperations
            // With TLS the bytes only make sense once they are decrypted.
            if let tls = try? pipeline.handler(type: NIOSSLClientHandler.self) {
                try pipeline.addHandler(collector, position: .after(tls))
            } else {
                try pipeline.addHandler(collector, position: .first)
            }
        }.get()
        return collector
    }

    /// What has arrived since the last call.
    func take(on channel: any Channel) async throws -> [ServerNotice] {
        try await channel.eventLoop.submit {
            defer { self.notices = [] }
            return self.notices
        }.get()
    }
}
