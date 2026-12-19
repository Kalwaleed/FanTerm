import AppCore
import Darwin
import Foundation
import HelperCore

/// The helper protocol on a Unix socket, for the tests and the simulation. The real helper does not contain this.
public final class SocketListener: ClientListener {
    private final class Link: ClientLink {
        let fd: Int32
        var source: DispatchSourceRead!
        init(_ fd: Int32) { self.fd = fd }
        func send(_ line: String) -> Bool { let b = Array((line + "\n").utf8); return write(fd, b, b.count) == b.count }
        func close() { source.cancel() }
        var isGone: Bool { var byte: UInt8 = 0; return recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0 }
    }
    private let path: String, listener: Int32
    private var accepting: DispatchSourceRead?

    public init?(path: String) {
        self.path = path
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard withAddress(path, { bind(listener, $0, $1) }) == 0, listen(listener, 64) == 0 else { return nil }
        _ = fcntl(listener, F_SETFL, O_NONBLOCK)
    }
    deinit { unlink(path) }

    public func start(on queue: DispatchQueue, events: ClientEvents) {
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        source.setEventHandler { [listener] in
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            prepare(fd)
            let link = Link(fd)
            link.source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            link.source.setEventHandler { [unowned link] in
                guard let bytes = readSome(fd) else { return }
                if bytes.isEmpty { events.ended(link) } else { events.received(link, bytes) }
            }
            link.source.setCancelHandler { Darwin.close(fd); _ = link } // the link lives until the source ends
            link.source.resume()
            events.connected(link)
        }
        source.setCancelHandler { [listener] in Darwin.close(listener) }
        source.resume()
        accepting = source
    }
    public func stop() { accepting?.cancel(); accepting = nil }
}

public final class SocketTransport: HelperTransport {
    private let path: String
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    public init(path: String) { self.path = path }

    public func open(on queue: DispatchQueue, received: @escaping ([UInt8]) -> Void, ended: @escaping (ClientError) -> Void) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard withAddress(path, { connect(fd, $0, $1) }) == 0 else { Darwin.close(fd); return false }
        prepare(fd)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            guard let bytes = readSome(fd) else { return }
            if bytes.isEmpty { ended(.lost) } else { received(bytes) }
        }
        source.setCancelHandler { Darwin.close(fd) }
        self.fd = fd; self.source = source
        source.resume()
        return true
    }
    public func send(_ line: String) -> Bool { let b = Array((line + "\n").utf8); return write(fd, b, b.count) == b.count }
    public func close() { source?.cancel(); source = nil }
}

extension HelperClient {
    public convenience init(path: String, readyTimeout: TimeInterval = 20, replyTimeout: TimeInterval = 10) {
        self.init(readyTimeout: readyTimeout, replyTimeout: replyTimeout) { SocketTransport(path: path) }
    }
}

private func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
    return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
}
private func prepare(_ fd: Int32) {
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    _ = fcntl(fd, F_SETFL, O_NONBLOCK)
}
/// nil: nothing to read. Empty: the other side ended.
private func readSome(_ fd: Int32) -> [UInt8]? {
    var buffer = [UInt8](repeating: 0, count: 256)
    let n = read(fd, &buffer, buffer.count)
    if n < 0, errno == EAGAIN || errno == EINTR { return nil }
    return Array(buffer.prefix(max(0, n)))
}
