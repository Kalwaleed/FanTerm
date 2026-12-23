import Foundation
import ServiceManagement
import Testing
@testable import AppCore
@testable import FanTerm

/// The registration as seen on the Mac16,5: a removal ends `removalTime` after its callback, and then it takes a new registration with it.
private final class FakeRegistration: HelperRegistration {
    var status: SMAppService.Status, runs: Bool
    let removalTime: TimeInterval
    /// The status stays `enabled` although the helper is gone.
    var statusLies = true, registers = 0, removals = 0, broken = false
    init(_ status: SMAppService.Status, removalTime: TimeInterval = 0) { self.status = status; runs = status == .enabled; self.removalTime = removalTime }
    func register() throws {
        registers += 1
        if status == .requiresApproval { return }
        status = .enabled; runs = !broken
    }
    func unregister(completionHandler: @escaping @Sendable (Error?) -> Void) {
        removals += 1; runs = false
        if !statusLies { status = .notRegistered }
        DispatchQueue.main.async { completionHandler(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + removalTime) { self.runs = false; if !self.statusLies { self.status = .notRegistered } }
    }
}

@MainActor @Suite struct Setup {
    /// - Parameter scale: makes all times longer, for a test that depends on the order of two timers.
    private func run(_ fake: FakeRegistration, renew: Bool, scale: Double = 1) async -> HelperSetup.Result {
        let setup = HelperSetup(service: fake, pause: 0.1 * scale) { done in DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * scale) { done(fake.runs) } }
        return await withCheckedContinuation { c in setup.run(renew: renew) { c.resume(returning: $0) } }
    }
    @Test func aRunningHelperIsNotTouched() async {
        let fake = FakeRegistration(.enabled)
        #expect(await run(fake, renew: false) == .ready)
        #expect(fake.registers == 0 && fake.removals == 0)
    }
    @Test func anUpdateWaitsUntilTheRemovalEnds() async {
        let fake = FakeRegistration(.enabled, removalTime: 0.06)
        #expect(await run(fake, renew: true) == .ready)
        #expect(fake.registers == 1 && fake.removals == 1 && fake.runs)
    }
    @Test(arguments: [true, false]) func aSlowRemovalIsRepaired(statusLies: Bool) async {
        // The removal ends after the new registration, as after the update to build 5.
        // The registration comes after 0.4 s and the question after 0.6 s. The removal ends between them, with 0.1 s on each side:
        // with 10 ms, other tests that run at the same time changed the order.
        let fake = FakeRegistration(.enabled, removalTime: 0.5); fake.statusLies = statusLies
        #expect(await run(fake, renew: true, scale: 4) == .ready)
        #expect(fake.removals == 2 && fake.runs)
    }
    @Test func theFirstStartAsksForThePermission() async {
        #expect(await run(FakeRegistration(.requiresApproval), renew: true) == .needsPermission)
        let new = FakeRegistration(.notRegistered)
        #expect(await run(new, renew: true) == .ready)
        #expect(new.removals == 0)
    }
    @Test func aHelperThatNeverAnswersIsReported() async {
        let fake = FakeRegistration(.enabled); fake.broken = true
        #expect(await run(fake, renew: true) == .failed)
        #expect(fake.registers == 3)
    }

    private final class FakeTransport: HelperTransport {
        let answer: String?, ends: Bool; var closed = 0
        init(answer: String?, ends: Bool = false) { self.answer = answer; self.ends = ends }
        func open(on queue: DispatchQueue, received: @escaping ([UInt8]) -> Void, ended: @escaping (ClientError) -> Void) -> Bool {
            queue.async { if let answer = self.answer { received(Array(answer.utf8)) }; if self.ends { ended(.notInstalled) } }
            return true
        }
        func send(_ line: String) -> Bool { true }
        func close() { closed += 1 }
    }
    @Test func onlyAnAnswerCounts() async {
        func ask(_ t: FakeTransport) async -> Bool { await withCheckedContinuation { c in XPCTransport.ask(t, limit: 0.1) { c.resume(returning: $0) } } }
        let good = FakeTransport(answer: "ready\n", ends: true)
        #expect(await ask(good))
        #expect(good.closed == 1)
        #expect(await !ask(FakeTransport(answer: nil, ends: true)))
        #expect(await !ask(FakeTransport(answer: nil)))
    }
}
