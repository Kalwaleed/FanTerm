// The root helper. launchd owns its XPC service and starts it when the app connects.
// It has no network or shell access. It accepts `set <fan> <rpm>`, `full` and `auto` only from the signed app.
import CFanSys
import Darwin
import FanCore
import Foundation
import HelperCore
import IOKit.pwr_mgt
import os

let logger = Logger(subsystem: FanTermID.helper, category: "fans")
func log(_ text: String) { logger.notice("\(text, privacy: .public)") }
/// launchd starts the helper again after code 1, and not after code 0.
func fail(_ text: String, again: Bool = false) -> Never { logger.error("\(text, privacy: .public)"); exit(again ? 1 : 0) }

umask(0o077)
guard geteuid() == 0 else { fail("not root") }
guard MacSupport.current != .none else { fail("this Mac is not supported: \(MacSupport.model), \(MacSupport.chip)") }
guard let rule = ClientSignature.rule(app: FanTermID.app) else { fail("the helper has no developer signature") }

/// After a crash the fans can still be manual, so a short SMC fault must not end the helper.
func openFans() -> (SMC, FanController) {
    var last = ""
    for _ in 0..<5 {
        do { let smc = try SMC(); return (smc, try FanController(port: smc)) } catch { last = "\(error)"; sleep(1) }
    }
    fail(last, again: true)
}
let (smc, fans) = openFans()
let server = HelperServer(listener: XPCListener(name: FanTermID.helper, rule: rule, log: log), fans: fans,
                          heat: .hardware(smc, limit: MacSupport.current.heatLimit),
                          adaptiveCooling: MacSupport.supportsAdaptiveCooling, log: log, exit: { exit(0) })

signal(SIGPIPE, SIG_IGN)
let signals = [SIGTERM, SIGINT].map { number -> DispatchSourceSignal in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { exit(server.stop() ? 0 : 1) }
    source.resume()
    return source
}

// Sleep: Automatic first, so that the fans can stop, then permit the sleep. macOS waits for the answer.
// The values of the IOKit message macros, which Swift does not import.
let canSleep: UInt32 = 0xE000_0270, willSleep: UInt32 = 0xE000_0280
let willPowerOn: UInt32 = 0xE000_0320, hasPoweredOn: UInt32 = 0xE000_0300
var powerPort: IONotificationPortRef?
var powerNotifier: io_object_t = 0
var rootPower: io_connect_t = 0
rootPower = IORegisterForSystemPower(nil, &powerPort, { _, _, message, argument in
    switch message {
    case canSleep:
        IOAllowPowerChange(rootPower, Int(bitPattern: argument))
    case willSleep:
        if !server.willSleep() { log("sleep: Automatic not confirmed, the heat timer keeps trying") }
        IOAllowPowerChange(rootPower, Int(bitPattern: argument))
    case willPowerOn, hasPoweredOn:
        server.didWake()
    default: break
    }
}, &powerNotifier)
if rootPower == 0 { log("no sleep notices: the fans keep the speed in sleep") }
else { IONotificationPortSetDispatchQueue(powerPort, .main) }

var token: Int32 = 0
notify_register_dispatch(kOSThermalNotificationPressureLevelName, &token, .main) { _ in server.pressureChanged() }

server.start()
withExtendedLifetime(signals) { dispatchMain() }
