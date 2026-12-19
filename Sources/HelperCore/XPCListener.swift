import Foundation
import XPC

/// One client of the helper. `send` never blocks, and is false when the client is gone.
public protocol ClientLink: AnyObject {
    func send(_ line: String) -> Bool
    func close()
    /// True when the client is gone already, but `ended` did not arrive yet. A command in progress asks this.
    var isGone: Bool { get }
}

/// All of these run on the queue of the server.
public struct ClientEvents {
    public let connected: (ClientLink) -> Void
    public let received: (ClientLink, [UInt8]) -> Void
    public let ended: (ClientLink) -> Void
}

/// Where the clients come from. The helper uses XPC. The tests and the simulation use a socket.
public protocol ClientListener: AnyObject {
    func start(on queue: DispatchQueue, events: ClientEvents)
    func stop()
}

/// The launchd service of the helper. macOS drops each message whose sender does not have the right signature,
/// so a program becomes a client only with its first valid message.
public final class XPCListener: ClientListener {
    private final class Peer: ClientLink {
        let connection: xpc_connection_t
        var known = false // only on the XPC queue
        init(_ connection: xpc_connection_t) { self.connection = connection }
        func send(_ line: String) -> Bool {
            let message = xpc_dictionary_create_empty()
            xpc_dictionary_set_string(message, "line", line)
            xpc_connection_send_message(connection, message)
            return true
        }
        func close() { xpc_connection_cancel(connection) }
        let gone = Flag()
        var isGone: Bool { gone.isSet }
    }

    private let name: String, rule: String
    private let log: (String) -> Void
    /// Not the queue of the server, so that refused programs cannot delay a heat check.
    private let queue = DispatchQueue(label: "fanterm.xpc")
    private var listener: xpc_connection_t?

    public init(name: String, rule: String, log: @escaping (String) -> Void) { self.name = name; self.rule = rule; self.log = log }

    public func start(on server: DispatchQueue, events: ClientEvents) {
        let listener = xpc_connection_create_mach_service(name, queue, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        self.listener = listener
        xpc_connection_set_event_handler(listener) { [rule, log, queue] connection in
            guard xpc_get_type(connection) == XPC_TYPE_CONNECTION else { return log("XPC listener fault") }
            // Without the rule, anybody could send a command.
            guard xpc_connection_set_peer_code_signing_requirement(connection, rule) == 0 else {
                log("the signature rule was not accepted")
                return xpc_connection_cancel(connection)
            }
            let peer = Peer(connection)
            xpc_connection_set_target_queue(connection, queue)
            xpc_connection_set_event_handler(connection) { event in
                if xpc_get_type(event) == XPC_TYPE_DICTIONARY {
                    // The first message is only a greeting.
                    if !peer.known { peer.known = true; return server.async { events.connected(peer) } }
                    guard let text = xpc_dictionary_get_string(event, "line") else { return }
                    let bytes = Array(String(cString: text).utf8.prefix(64)) + [10]
                    server.async { events.received(peer, bytes) }
                } else {
                    if !peer.known { log("refused a program") }
                    xpc_connection_cancel(connection)
                    guard peer.known else { return }
                    peer.known = false
                    peer.gone.set(true)
                    server.async { events.ended(peer) }
                }
            }
            xpc_connection_activate(connection)
        }
        xpc_connection_activate(listener)
    }
    public func stop() { if let listener { xpc_connection_cancel(listener) }; listener = nil }
}
