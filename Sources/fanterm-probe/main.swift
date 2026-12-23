// The step 1 test tool. It answers the open hardware questions before the helper exists.
//   fanterm-probe read                 state, hottest core, thermal level (no root)
//   fanterm-probe is-automatic         exit 0 only if every fan was read and is on Automatic (no root)
//   fanterm-probe cpu <seconds> <pid>… exact CPU use of processes (root for root processes)
//   sudo fanterm-probe proof           the full hardware test, about 25 minutes. A second process (`guard`) returns the
//                                      fans to Automatic if the test ends with no notice, for example after `kill -9`
//   fanterm-probe rehearse             the same test, fast, with simulated fans (no root, no fan writes)
//   fanterm-probe baseline <seconds>   full CPU load with the fans on Automatic (no root, no fan writes)
//   fanterm-probe load-test            does macOS make the fans faster under load? 5 minutes, holds the Mac below about 95 C (no root, no fan writes)
//   fanterm-probe poll <key> <seconds> read one key on a timer until stopped, to measure the cost
//   sudo fanterm-probe auto            return all fans to Automatic
import CFanSys
import Darwin
import FanCore
import FanSim
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

nonisolated(unsafe) var stopRequested: sig_atomic_t = 0
for s in [SIGINT, SIGTERM, SIGHUP] { signal(s) { _ in stopRequested = 1 } }

struct Stopped: Error { let why: String }

let stopTemperature: Float = 95
// `load-test simulate` uses simulated fans that never turn, with the real load and temperatures of this Mac.
let simulateLoad = CommandLine.arguments.dropFirst().elementsEqual(["load-test", "simulate"])
let rehearsal = CommandLine.arguments.dropFirst().first == "rehearse" || simulateLoad
    || CommandLine.arguments.dropFirst().elementsEqual(["guard", "rehearse"])
let scale = rehearsal ? 0.04 : 1.0  // the rehearsal runs 25 times faster
let hardware = try SMC()
let smc: SMCPort = rehearsal ? SimulatedSMC(base: hardware) : hardware
let fans = try FanController(port: smc)
let thermal = ThermalMonitor()
let sensors = try hardware.allKeys().filter { $0.hasPrefix("Tp") || $0.hasPrefix("Tg") }
    .filter { ((try? smc.read($0))?.float ?? 0) > 5 }

func clock(_ id: clockid_t) -> Double { Double(clock_gettime_nsec_np(id)) / 1e9 }
var awake: Double { clock(CLOCK_UPTIME_RAW) }       // stops during sleep
var elapsed: Double { clock(CLOCK_MONOTONIC_RAW) }  // continues during sleep

/// The hottest core. Sensors can give no value for a short time after wake, so this tries for 1 s.
func hottest() throws -> Float {
    for _ in 0..<10 {
        let values = sensors.compactMap { (try? smc.read($0))?.float }.filter { $0 > 5 && $0 < 150 }
        if values.count >= sensors.count / 2, let top = values.max() { return top }
        usleep(100_000)
    }
    throw Stopped(why: "temperature sensors not readable")
}

let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()
func log(_ text: String) { print(stamp.string(from: Date()), text) }
func status() throws -> String {
    let s = try fans.limits.indices.map { f -> String in
        let s = try fans.state(f); return "fan\(f) \(s.mode) target \(s.target) rpm \(s.rpm)"
    }.joined(separator: " | ")
    return "\(s) | \(fans.raw) | hottest \(try hottest()) C | pressure \(thermal?.level.map { "\($0)" } ?? "unknown")"
}

/// Waits in short steps. Stops the test on a signal or on the temperature limit.
func wait(_ seconds: Double, every: Double = 0.2, _ body: () throws -> Void = {}) throws {
    let end = elapsed + seconds * scale
    while elapsed < end {
        if stopRequested != 0 { throw Stopped(why: "stop signal") }
        let t = try hottest()
        if t >= stopTemperature { throw Stopped(why: "temperature limit: \(t) C") }
        try body()
        usleep(UInt32(every * scale * 1e6))
    }
}

func shell(_ path: String, _ args: [String]) -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "" }
    let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
func powermetricsLevel() -> String {
    shell("/usr/bin/powermetrics", ["--samplers", "thermal", "-n", "1", "-i", "200"])
        .split(separator: "\n").last { $0.contains("pressure") }.map(String.init) ?? "powermetrics gave no level"
}

/// Sets a fan. On an M4 this can wait 40 s for macOS, so it looks at the signal and the temperature limit too.
func set(_ fan: Int, _ rpm: Int) throws {
    let start = elapsed
    try fans.set(fan: fan, rpm: rpm) { stopRequested == 0 && ((try? hottest()) ?? 999) < stopTemperature }
    if fans.hasSwitch { log(String(format: "fan \(fan) set to \(rpm) in %.1f s", elapsed - start)) }
}
func returnFans() throws {
    try fans.automatic()
    if fans.hasSwitch { log("Automatic (\(fans.raw))") }
}

/// Starts the guard: this program one more time, with its input on a pipe from here.
/// The pipe closes when this process ends in any way, also after `kill -9` or a crash. The guard then writes Automatic.
/// The guard opens the SMC and reads the fans first, and that can fail. So this waits until the guard says that it is ready.
/// Returns the end of the pipe that this process must keep open.
func startGuard() throws -> FileHandle {
    guard let program = Bundle.main.executableURL else { throw Stopped(why: "the path of this program is not known") }
    let process = Process(), pipe = Pipe(), ready = Pipe()
    process.executableURL = program
    process.arguments = rehearsal ? ["guard", "rehearse"] : ["guard"]
    process.standardInput = pipe
    // The guard writes its log to the same output as the test, so the ready byte comes on the error output.
    process.standardError = ready
    try process.run()
    try pipe.fileHandleForReading.close() // the guard has its own
    try ready.fileHandleForWriting.close() // so that the end of the guard is seen here
    var wait = pollfd(fd: ready.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0), byte: UInt8 = 0
    guard poll(&wait, 1, 15_000) > 0, read(wait.fd, &byte, 1) == 1 else {
        kill(process.processIdentifier, SIGKILL)
        throw Stopped(why: "the guard did not get ready")
    }
    return pipe.fileHandleForWriting
}

/// The work of the guard. One byte on the input: the test returned the fans itself. The end of the input with no byte: it did not.
func guardFans() -> Never {
    // Ctrl-C and a closed terminal go to the guard too, and it must stay until the test is gone.
    for s in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] { signal(s, SIG_IGN) }
    // The SMC is open and the fans are read: tell the test that it can start.
    var byte: UInt8 = 1, count = 0
    guard write(2, &byte, 1) == 1 else { exit(1) }
    repeat { count = read(0, &byte, 1) } while count < 0 && errno == EINTR
    if count > 0 { exit(0) }
    let end = elapsed + 30
    while true {
        do {
            try fans.automatic()
            log("GUARD: the test ended with no notice. Automatic (\(fans.raw))")
            exit(0)
        } catch {
            guard elapsed < end else { log("GUARD: AUTOMATIC FAILED: \(error). Run: sudo \(CommandLine.arguments[0]) auto"); exit(1) }
            usleep(500_000)
        }
    }
}

/// Puts fan 0 in manual mode, target first, and times each state until the target is correct.
func transition() throws {
    // The direct write below does not go through FanController, which refuses a speed outside the limits.
    guard fans.limits[0].contains(2500) else { throw Stopped(why: "2500 RPM is outside the limits of fan 0 (\(fans.limits[0]))") }
    log("before: \(try status())")
    if fans.hasSwitch {
        try set(0, 2500)
    } else { try smc.write("F0Tg", .rpm(2500)) }
    let start = elapsed
    if !fans.hasSwitch { try smc.write(fans.modeKey(0), .mode(.manual)) }
    var seen: [String] = []
    while elapsed - start < 1 {
        let s = try fans.state(0), text = "\(s.mode) target \(s.target)"
        if seen.last?.hasSuffix(text) != true { seen.append(String(format: "%.1f ms ", (elapsed - start) * 1000) + text) }
        usleep(200)
    }
    log("seen: \(seen.joined(separator: " -> "))")
    try wait(8)
    log("after 8 s: \(try status())")
}

func sysctlText(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
    var b = [CChar](repeating: 0, count: size)
    sysctlbyname(name, &b, &size, nil, 0)
    return String(cString: b)
}
/// The results apply only to the same Mac model, so each log names its Mac.
func machine() -> String {
    "\(sysctlText("hw.model")), \(sysctlText("machdep.cpu.brand_string")), macOS \(sysctlText("kern.osproductversion")) "
        + "| mode key \(fans.modeKey(0)) | unlock key Ftst \((try? smc.read("Ftst")) == nil ? "absent" : "present")"
}

func proof() throws {
    log("MAC \(machine())")
    log("START \(try status())")
    log("limits \(fans.limits)  sensors \(sensors.count)  stop at \(stopTemperature) C")
    log("powermetrics: \(powermetricsLevel())")

    log("== 1. Automatic, then manual")
    try returnFans()
    for s in [1, 20] { try wait(Double(s)); log("Automatic: \(try status())") }
    try transition()

    log("== 2. One write of 2500, hold for 10 minutes")
    try returnFans(); try wait(2)
    for f in fans.limits.indices { try set(f, 2500) }
    var held = true, next = elapsed
    try wait(600, every: 1) {
        for f in fans.limits.indices {
            let s = try fans.state(f)
            if s.mode != .manual || s.target != 2500 { if held { log("NOT HELD: \(try status())") }; held = false }
        }
        if elapsed >= next { log(try status()); next += 60 * scale }
    }
    log("RESULT hold while awake: \(held)")

    log("== 3. Sleep. Use the Apple menu > Sleep now. Wake the Mac after 1 minute. (Limit: 10 minutes)")
    for f in fans.limits.indices where try fans.state(f).mode != .manual { try set(f, 2500) }
    let base = elapsed - awake, limit = awake + 600 * scale
    var slept = 0.0
    while slept < 20, awake < limit { try wait(0.5, every: 0.1); slept = (elapsed - awake) - base }
    if slept < 20 { log("RESULT sleep: not tested, no sleep seen") } else {
        log("slept \(Int(slept)) s. At wake: \(try status())")
        for s in [2, 5, 20] { try wait(Double(s)); log("after wake: \(try status())") }
        let ok = try fans.limits.indices.allSatisfy { let s = try fans.state($0); return s.mode == .manual && s.target == 2500 }
        log("RESULT hold through sleep: \(ok)")
    }

    log("== 4. Minimum speed with a growing CPU load, 10 minutes or \(stopTemperature) C")
    for f in fans.limits.indices { try set(f, fans.limits[f].min) }
    try wait(10)
    let cores = ProcessInfo.processInfo.activeProcessorCount
    let load = Load(); defer { load.stop() }
    var level = thermal?.level, nextStep = elapsed
    do {
        try wait(600, every: 0.25) {
            if thermal?.level != level {
                level = thermal?.level
                log("PRESSURE CHANGE: \(try status()) | powermetrics: \(powermetricsLevel())")
            }
            if let level, level >= .heavy { throw Stopped(why: "pressure is \(level)") }
            if elapsed >= nextStep {
                log("load \(load.count)/\(cores): \(try status())")
                if load.count < cores { load.add(2) }
                nextStep += 15 * scale
            }
        }
        log("RESULT heat: 10 minutes complete, \(try status())")
    } catch let stop as Stopped where stopRequested == 0 {
        // Fans first, then the report.
        try fans.automatic(); load.stop()
        log("RESULT heat: \(stop.why) | load \(load.count)/\(cores) | pressure \(thermal?.level.map { "\($0)" } ?? "unknown")")
    }
    log("powermetrics: \(powermetricsLevel())")
}

/// Shows how warm this Mac gets when macOS controls the fans, and which single key follows the hottest core.
func baseline(_ seconds: Double) throws {
    for f in fans.limits.indices where try fans.state(f).mode != .automatic { throw Stopped(why: "fan \(f) is not on Automatic") }
    if fans.isSwitchOn { throw Stopped(why: "the switch Ftst is still on") }
    let keys = try hardware.allKeys().filter { $0.hasPrefix("TC") || $0.hasPrefix("TV") || $0.hasPrefix("TP") || $0.hasPrefix("Ts") || $0.hasPrefix("TH") }
        .filter { ((try? hardware.read($0))?.float ?? 0) > 5 }
    var error = [String: Float](), low = [String: Float](), samples: Float = 0
    let load = Load(); defer { load.stop() }
    let start = elapsed
    var peak: Float = 0
    while elapsed - start < seconds, stopRequested == 0 {
        if elapsed - start > 5, load.count == 0 { load.add(ProcessInfo.processInfo.activeProcessorCount) }
        let top = try hottest(); peak = max(peak, top); samples += 1
        for k in keys { if let v = (try? hardware.read(k))?.float { error[k, default: 0] += abs(v - top); low[k] = min(low[k] ?? 999, v - top) } }
        if Int(samples) % 5 == 1 { log(try status()) }
        usleep(2_000_000)
    }
    load.stop()
    log("RESULT baseline: peak \(peak) C")
    for (k, e) in error.sorted(by: { $0.value < $1.value }).prefix(6) { log("\(k): mean distance \(e / samples) C, lowest \(low[k]!) C") }
}

/// Does macOS make the fans faster when the Mac gets hot? It writes no fan key. At 95 C the load stops, and continues with half of it.
/// It grows slowly, because the cores of an M4 Max became 10 C hotter in 5 s.
func loadTest(_ seconds: Double) throws {
    guard fans.isAutomatic else { throw Stopped(why: "the fans are not on Automatic (\(fans.raw))") }
    log("MAC \(machine())")
    log("START \(try status())")
    var rise = FanRise(limits: fans.limits), load = Load(heavy: true), again = 0
    let all = ProcessInfo.processInfo.activeProcessorCount
    defer { load.stop() }
    let start = elapsed
    var last = start, nextStep = start, nextLog = start, risen: Double?
    while elapsed - start < seconds, risen.map({ elapsed - $0 < 5 }) ?? true {
        if stopRequested != 0 { throw Stopped(why: "stop signal") }
        let top = try hottest(), now = elapsed
        guard fans.isAutomatic else { throw Stopped(why: "another program changed the fans (\(fans.raw))") }
        rise.add(speeds: try fans.limits.indices.map { try fans.state($0).rpm }, hottest: top, seconds: now - last)
        last = now
        if rise.verdict == .rises, risen == nil { risen = now; log("FASTER: \(try status())") }
        if top >= stopTemperature, load.count > 0 {
            again = max(load.count / 2, 1)
            load.stop(); load = Load(heavy: true); nextStep = now + 2
            log("\(top) C, load stopped")
        } else if now >= nextStep, top < stopTemperature - 2, load.count < all {
            load.add(load.count == 0 && again > 0 ? again : 1); nextStep = now + (top < 80 ? 3 : 6)
        }
        if now >= nextLog { log("load \(load.count): \(try status())"); nextLog = now + 10 }
        usleep(250_000)
    }
    load.stop()
    let facts = "highest speeds \(rise.highest) RPM, \(Int(rise.timeHot)) s at \(Int(FanRise.hot)) C or more"
    switch rise.verdict {
    case .rises: log("RESULT load test: PASSED. macOS makes the fans faster (\(facts))")
    case .stays: log("RESULT load test: NOT PASSED. A fan stayed slow. This does not prove a fault, because macOS can wait for a higher temperature (\(facts))")
    case .unknown: log("RESULT load test: NOT PASSED. The Mac did not get hot enough to tell (\(facts))")
    }
    log("END \(try status())")
    if rise.verdict != .rises { exit(1) }
}

/// Busy threads. They stop when `running` becomes false.
final class Load: @unchecked Sendable {
    private let running = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    private(set) var count = 0
    /// Vector work makes more heat than the simple loop. The measurements in docs/RESULTS.md used the simple loop.
    private let heavy: Bool
    init(heavy: Bool = false) { self.heavy = heavy; running.pointee = 1 }
    func add(_ n: Int) {
        for _ in 0..<n {
            let flag = running, heavy = heavy
            let t = Thread {
                if heavy {
                    var v = (0..<8).map { SIMD4<Double>(repeating: 1 + Double($0) / 100) }
                    let factor = SIMD4<Double>(repeating: 0.999999), step = SIMD4<Double>(repeating: 1e-6)
                    v.withUnsafeMutableBufferPointer { v in
                        while OSAtomicAdd32(0, flag) == 1 {
                            var a = v[0], b = v[1], c = v[2], d = v[3], e = v[4], f = v[5], g = v[6], h = v[7]
                            for _ in 0..<1_000_000 {
                                a = step.addingProduct(a, factor); b = step.addingProduct(b, factor); c = step.addingProduct(c, factor); d = step.addingProduct(d, factor)
                                e = step.addingProduct(e, factor); f = step.addingProduct(f, factor); g = step.addingProduct(g, factor); h = step.addingProduct(h, factor)
                            }
                            v[0] = a; v[1] = b; v[2] = c; v[3] = d; v[4] = e; v[5] = f; v[6] = g; v[7] = h
                        }
                    }
                    return
                }
                var x = 1.000001
                while OSAtomicAdd32(0, flag) == 1 { for _ in 0..<2_000_000 { x = x * 1.0000001 + 1e-9 }; if x > 1e300 { x = 1 } }
            }
            t.qualityOfService = .userInitiated; t.start(); count += 1
        }
    }
    func stop() { OSAtomicCompareAndSwap32(1, 0, running) }
}

func cpu(_ seconds: Double, _ pids: [Int32]) {
    let names = pids.map { pid -> String in
        var b = [CChar](repeating: 0, count: 1024); proc_name(pid, &b, 1024); return String(cString: b)
    }
    let first = pids.map(fan_cpu_nanoseconds), start = elapsed
    usleep(UInt32(seconds * 1e6))
    let time = elapsed - start
    for (i, pid) in pids.enumerated() {
        let last = fan_cpu_nanoseconds(pid)
        guard first[i] >= 0, last >= 0 else { print("\(pid) \(names[i]): not readable (use sudo)"); continue }
        let used = Double(last - first[i]) / 1e9
        print(String(format: "%d %@: %.4f s CPU in %.1f s = %.4f%% of one core", pid, names[i], used, time, used / time * 100))
    }
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "read":
    print(machine()); print(MacSupport.product); print("limits \(fans.limits)  sensors \(sensors.count)"); print(try status())
    if let t = (try? hardware.read("TVDM"))?.float { print("TVDM \(t) C, hottest core \(try hottest()) C") }
case "is-automatic":
    exit(fans.isAutomatic ? 0 : 1)
case "cpu":
    guard args.count >= 3, let s = Double(args[1]), s > 0, s <= 4000 else { print("cpu <seconds> <pid>…"); exit(2) }
    cpu(s, args.dropFirst(2).compactMap { Int32($0) })
case "baseline":
    do { try baseline(args.count > 1 ? Double(args[1]) ?? 120 : 120) } catch { print("\(error)"); exit(1) }
case "load-test":
    // The Mac must not sleep, and a stopped test must not keep the load.
    let awakeNow = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "fan test")
    do { try loadTest(300) } catch { log("STOPPED: \((error as? Stopped)?.why ?? "\(error)")"); exit(1) }
    ProcessInfo.processInfo.endActivity(awakeNow)
case "poll":
    guard args.count == 3, let interval = Double(args[2]), interval >= 0.5 else { print("poll <key> <seconds>"); exit(2) }
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(Int(interval * 200)))
    timer.setEventHandler { if stopRequested != 0 || (try? hardware.read(args[1])) == nil { exit(0) } }
    timer.resume()
    dispatchMain()
case "auto":
    try returnFans(); print(try status())
case "proof", "rehearse":
    guard rehearsal || geteuid() == 0 else { print("run with sudo"); exit(2) }
    guard rehearsal || MacSupport.current != .none else { print("This Mac is not supported: \(machine())"); exit(2) }
    for app in ["Macs Fan Control", "FanTerm"] where !rehearsal && !shell("/usr/bin/pgrep", ["-x", app]).isEmpty { print("Quit \(app) first."); exit(2) }
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
    // Before the first write to a fan. With no guard there is no test.
    let guardPipe: FileHandle
    do { guardPipe = try startGuard() } catch { print("No test: \((error as? Stopped)?.why ?? "the guard did not start: \(error)")"); exit(2) }
    var code: Int32 = 0
    do { try proof() } catch { log("STOPPED: \((error as? Stopped)?.why ?? "\(error)")"); code = 1 }
    do {
        try returnFans()
        // Automatic is confirmed, so the guard has nothing to do. With no byte it tries Automatic again.
        try? guardPipe.write(contentsOf: Data([1]))
        usleep(2_000_000); log("END \(try status())")
    } catch { log("AUTOMATIC FAILED: \(error). Run: sudo \(CommandLine.arguments[0]) auto"); code = 1 }
    exit(code)
case "guard":
    // Started by `proof` and `rehearse` only.
    guardFans()
default:
    print("fanterm-probe read | load-test | cpu <seconds> <pid>… | rehearse | proof | auto"); exit(2)
}
