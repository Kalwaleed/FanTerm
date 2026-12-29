import Dispatch
import FanCore

/// One boost level for the Mac, with a separate minimum and maximum for each fan.
/// A lower level must stay justified for ten seconds, even across slider changes.
struct CoolingCurve {
    private(set) var percent = 0
    private var lower: (percent: Int, since: DispatchTime)?

    mutating func update(core: Float, pressure: ThermalPressure, now: DispatchTime) {
        let demand: Int
        if pressure >= .moderate || core >= 95 { demand = 100 }
        else if core >= 90 { demand = 80 }
        else if core >= 85 { demand = 65 }
        else if core >= 80 { demand = 50 }
        else { demand = 0 }

        if demand >= percent {
            percent = demand
            lower = nil
        } else if let pending = lower, demand <= pending.percent {
            if now >= pending.since + 10 {
                percent = pending.percent
                lower = nil
            }
        } else {
            lower = (demand, now)
        }
    }
}

struct CoolingFault: Error {
    let reason: String
    let heat: Bool
    init(_ reason: String, heat: Bool = false) { self.reason = reason; self.heat = heat }
}

/// Used only on Mac17,10 without Ftst. Never use a manual target as an Apple demand sample.
struct AdaptiveCooling {
    private struct HeldFan {
        let automatic: Int
        var request: Int
        var target: Int
        var slowSince: DispatchTime?
    }
    private var held: [Int: HeldFan] = [:]
    private var curve = CoolingCurve()

    mutating func update(_ requests: [Int: Int], fans: FanController, heat: HeatSensor,
                         grace: Double, interrupted: () -> Bool, log: (String) -> Void) throws {
        let fullBlast = fans.limits.indices.allSatisfy { (requests[$0] ?? held[$0]?.request) == fans.limits[$0].max }
        let sample = try heat.coolingSample(fullBlast: fullBlast)
        let now = DispatchTime.now()
        curve.update(core: sample.core, pressure: sample.pressure, now: now)
        for fan in fans.limits.indices {
            guard held[fan] != nil || requests[fan] != nil else { continue }
            guard !interrupted() else { throw FanError.interrupted }
            let limits = fans.limits[fan]
            let state = try fans.state(fan)
            var value: HeldFan
            if let previous = held[fan] {
                guard state.mode == .manual, abs(state.target - previous.target) <= 1 else {
                    throw CoolingFault("fan \(fan) lost its target")
                }
                value = previous
                if state.rpm * 10 < previous.target * 7 {
                    let since = previous.slowSince ?? now
                    if now >= since + grace { throw CoolingFault("fan \(fan) did not reach speed") }
                    value.slowSince = since
                } else {
                    value.slowSince = nil
                }
            } else {
                guard state.mode == .automatic, state.target <= limits.max, let request = requests[fan] else {
                    throw CoolingFault("fan \(fan) Automatic target unavailable")
                }
                value = HeldFan(automatic: state.target, request: request, target: 0)
            }
            if let request = requests[fan] { value.request = request }
            let boost = (limits.max * curve.percent + 99) / 100
            let target = max(value.request, value.automatic, boost)
            if target != value.target {
                try fans.set(fan: fan, rpm: target)
                let confirmed = try fans.state(fan)
                guard confirmed.mode == .manual, abs(confirmed.target - target) <= 1 else {
                    throw CoolingFault("fan \(fan) did not confirm its target")
                }
                value.target = target
                if confirmed.rpm * 10 < target * 7 {
                    value.slowSince = value.slowSince ?? now
                }
                log("fan \(fan) request \(value.request), Automatic \(value.automatic), boost \(curve.percent)%, target \(target)")
            }
            held[fan] = value
        }
    }
}
