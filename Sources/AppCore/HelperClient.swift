import Darwin
import Dispatch
import FanCore
import Foundation

public enum ClientError: Error, Equatable, CustomStringConvertible {
    case notInstalled, busy, noAnswer, lost, refused(String)

    public var description: String {
        switch self {
        case .notInstalled: return "The helper does not run. Quit FanTerm and open it again"
        case .busy: return "Another program controls the fans through the helper"
        case .noAnswer: return "The helper does not answer"
        // The app cannot confirm it: the helper writes Automatic when it starts again, and macOS starts it again.
        case .lost: return "The helper stopped. Automatic is expected, but not confirmed"
        case .refused(let text): return "The helper refused: \(text)"
        }
    }
}

/// The helper ended the manual speed.
public struct Cancelled: Equatable {
    public let heat: Bool       // false: a sensor fault
    public let confirmed: Bool  // the SMC confirmed Automatic
    public let why: String
}

/// The connection to the root helper. It opens on the first command. Callbacks run on the main queue.
public final class HelperClient {
    public var onCancelled: (Cancelled) -> Void = { _ in }
    /// The same event, immediately and on the client queue, so that a blocked main thread cannot delay it.
    public var onCancelledNow: (Cancelled) -> Void = { _ in }
    /// The helper ended the connection while no command was in progress.
    public var onLost: () -> Void = {}

    private let connect: () -> HelperTransport
    private let readyTimeout: TimeInterval, replyTimeout: TimeInterval
    private let queue = DispatchQueue(label: "local.fanterm.client")
    private var connection: HelperTransport?
    private var input: [UInt8] = []
    private var ready = false
    private var job: (commands: [FanCommand], done: (Result<Void, ClientError>) -> Void)?
    private var timeout: DispatchWorkItem?

    /// - Parameter readyTimeout: launchd can wait 10 s before it starts the helper again, so this is longer.
    /// - Parameter replyTimeout: on an M4, use 60. The helper can wait 40 s until macOS releases the fans.
    public init(readyTimeout: TimeInterval = 20, replyTimeout: TimeInterval = 25, connect: @escaping () -> HelperTransport) {
        self.connect = connect; self.readyTimeout = readyTimeout; self.replyTimeout = replyTimeout
    }

    /// Sends the commands in order and stops at the first failure. Run one job at a time.
    public func run(_ commands: [FanCommand], done: @escaping (Result<Void, ClientError>) -> Void) {
        queue.async { [self] in
            guard job == nil else { return DispatchQueue.main.async { done(.failure(.noAnswer)) } }
            job = (commands, done)
            if connection != nil, ready { sendNext() } else if let error = open() { finish(.failure(error)) }
        }
    }

    /// Ends the connection. The helper then returns the fans to Automatic.
    /// A command in progress gets no callback.
    public func close() { queue.async { self.job = nil; self.disconnect() } }
    public func closeAndWait() { queue.sync { job = nil; disconnect() } }

    private func open() -> ClientError? {
        disconnect()
        let new = connect()
        connection = new
        let opened = new.open(on: queue, received: { [weak self, weak new] bytes in
            if let self, let new, connection === new { receive(bytes, from: new) }
        }, ended: { [weak self, weak new] error in
            if let self, let new, connection === new { ended(error) }
        })
        guard opened else { connection = nil; return .notInstalled }
        startTimeout(readyTimeout)
        return nil
    }

    private func disconnect() {
        timeout?.cancel(); timeout = nil
        connection?.close()
        connection = nil
        ready = false
        input = []
    }

    private func sendNext() {
        guard let command = job?.commands.first, let connection else { return finish(.success(())) }
        guard connection.send(command.line) else { disconnect(); return finish(.failure(.lost)) }
        startTimeout(replyTimeout)
    }

    private func receive(_ bytes: [UInt8], from source: HelperTransport) {
        guard input.count < 1024 else { return ended(.lost) }
        input += bytes
        while connection === source, let end = input.firstIndex(of: 10) {
            let line = String(decoding: input[..<end], as: UTF8.self)
            input.removeSubrange(...end)
            handle(line)
        }
    }

    private func ended(_ error: ClientError) {
        disconnect()
        if job != nil { finish(.failure(error)) } else { DispatchQueue.main.async { self.onLost() } }
    }

    private func handle(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first {
        case "ready": ready = true; sendNext()
        case "busy": disconnect(); finish(.failure(.busy))
        case "ok":
            timeout?.cancel()
            if job?.commands.isEmpty == false { job?.commands.removeFirst() }
            if job != nil { sendNext() }
        case "error": finish(.failure(.refused(parts.count > 1 ? parts[1] : "")))
        case "cancelled":
            let fields = line.split(separator: " ", maxSplits: 3).map(String.init)
            guard fields.count == 4 else { return }
            let event = Cancelled(heat: fields[1] == "heat", confirmed: fields[2] == "yes", why: fields[3])
            onCancelledNow(event)
            DispatchQueue.main.async { self.onCancelled(event) }
        default: break
        }
    }

    private func startTimeout(_ seconds: TimeInterval) {
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.disconnect(); self?.finish(.failure(.noAnswer)) }
        timeout = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func finish(_ result: Result<Void, ClientError>) {
        timeout?.cancel(); timeout = nil
        guard let done = job?.done else { return }
        job = nil
        DispatchQueue.main.async { done(result) }
    }
}
