import Foundation
import ServiceManagement

/// The part of SMAppService that the setup uses. The tests have their own.
protocol HelperRegistration: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister(completionHandler: @escaping @Sendable (Error?) -> Void)
}
extension SMAppService: HelperRegistration {}

/// Registers the helper and makes sure that it runs. Use it on the main queue only.
///
/// macOS ends a removal later than it reports it. On a Mac16,5, a registration 30 ms after the removal was removed too,
/// and the status still said that the helper was allowed. So this waits after a removal, and only an answer of the helper counts.
final class HelperSetup: @unchecked Sendable {
    enum Result: Equatable { case ready, needsPermission, failed }

    private let service: HelperRegistration
    private let answers: (@escaping (Bool) -> Void) -> Void
    private let pause: TimeInterval, log: (String) -> Void

    /// - Parameter answers: asks the helper for an answer, and calls back one time on the main queue.
    /// - Parameter pause: the time after a removal. It is longer for each new try.
    init(service: HelperRegistration, pause: TimeInterval = 3, log: @escaping (String) -> Void = { _ in }, answers: @escaping (@escaping (Bool) -> Void) -> Void) {
        self.service = service; self.pause = pause; self.log = log; self.answers = answers
    }

    /// - Parameter renew: after an update, macOS needs a new registration.
    func run(renew: Bool, done: @escaping (Result) -> Void) {
        guard service.status == .enabled else { return register(1, done) }
        if renew { replace(1, done) } else { check(1, done) }
    }

    private func replace(_ number: Int, _ done: @escaping (Result) -> Void) {
        service.unregister { [self] error in
            if let error { log("remove \(number): \(error)") }
            DispatchQueue.main.asyncAfter(deadline: .now() + pause * Double(number)) { [self] in register(number, done) }
        }
    }
    private func register(_ number: Int, _ done: @escaping (Result) -> Void) {
        do { try service.register() } catch { log("register \(number): \(error)") }
        if service.status == .requiresApproval { return done(.needsPermission) }
        check(number, done)
    }
    private func check(_ number: Int, _ done: @escaping (Result) -> Void) {
        answers { [self] answered in
            if answered { return done(.ready) }
            log("no answer of the helper, try \(number), status \(service.status.rawValue)")
            if service.status == .requiresApproval { return done(.needsPermission) }
            guard number < 3 else { return done(.failed) }
            replace(number + 1, done)
        }
    }
}
