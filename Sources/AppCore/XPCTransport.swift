import Foundation
import XPC

/// One connection to the helper. Callbacks run on the queue of the client.
public protocol HelperTransport: AnyObject {
    /// Returns false when there is no helper.
    func open(on queue: DispatchQueue, received: @escaping ([UInt8]) -> Void, ended: @escaping (ClientError) -> Void) -> Bool
    func send(_ line: String) -> Bool
    func close()
}

/// The connection to the launchd service of the helper. launchd starts the helper for the first message.
public final class XPCTransport: HelperTransport {
    private let name: String
    private var connection: xpc_connection_t?
    private var answered = false, greetings = 0
    public init(name: String) { self.name = name }

    public func open(on queue: DispatchQueue, received: @escaping ([UInt8]) -> Void, ended: @escaping (ClientError) -> Void) -> Bool {
        // `privileged`: only a service that root installed, so no other program can take the place of the helper.
        let connection = xpc_connection_create_mach_service(name, queue, UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
        self.connection = connection
        xpc_connection_set_event_handler(connection) { [weak self] event in
            guard let self, self.connection === connection else { return }
            if xpc_get_type(event) == XPC_TYPE_DICTIONARY {
                answered = true
                guard let text = xpc_dictionary_get_string(event, "line") else { return }
                received(Array(String(cString: text).utf8) + [10])
            } else if event === XPC_ERROR_CONNECTION_INTERRUPTED, !answered, greetings < 3 {
                greet() // the helper ended at the same moment, so launchd starts it again
            } else {
                close()
                ended(answered ? .lost : .notInstalled)
            }
        }
        xpc_connection_activate(connection)
        greet()
        return true
    }
    private func greet() { greetings += 1; _ = send("hello") }

    public func send(_ line: String) -> Bool {
        guard let connection else { return false }
        let message = xpc_dictionary_create_empty()
        xpc_dictionary_set_string(message, "line", line)
        xpc_connection_send_message(connection, message)
        return true
    }
    public func close() {
        guard let connection else { return }
        self.connection = nil
        xpc_connection_cancel(connection)
    }
}

extension XPCTransport {
    /// Asks the helper for a first answer, then ends the connection. Calls back one time on the main queue.
    /// launchd can wait 10 s before it starts a helper again, so the limit is longer.
    public static func helperAnswers(_ name: String, limit: TimeInterval = 15, _ done: @escaping (Bool) -> Void) {
        ask(XPCTransport(name: name), limit: limit, done)
    }
    static func ask(_ transport: HelperTransport, limit: TimeInterval, _ done: @escaping (Bool) -> Void) {
        let queue = DispatchQueue(label: "local.fanterm.ask")
        var finished = false // only on the queue
        func finish(_ answer: Bool) {
            guard !finished else { return }
            finished = true
            transport.close()
            DispatchQueue.main.async { done(answer) }
        }
        queue.async {
            // `busy` is an answer too.
            guard transport.open(on: queue, received: { _ in finish(true) }, ended: { _ in finish(false) }) else { return finish(false) }
            queue.asyncAfter(deadline: .now() + limit) { finish(false) }
        }
    }
}
