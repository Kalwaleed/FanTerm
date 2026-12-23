#if DEBUG
import AppCore
import Darwin
import FanCore
import FanSim
import Foundation
import HelperCore

/// `FanTerm --simulate`: simulated fans and a helper in the same process. It writes nothing to this Mac.
/// `--m4` simulates an M4, with the beta check.
/// `kill -USR1 <pid>` starts and stops a simulated overheat.
enum Simulation {
    private static var keep: [Any] = []
    private static var hot = false

    static func makeSession() throws -> FanSession {
        let m4 = CommandLine.arguments.contains("--m4")
        let smc = m4 ? SimulatedSMC.m4(releaseDelay: 5, stopDelay: 20) : SimulatedSMC(), path = NSTemporaryDirectory() + "fanterm-sim-\(getpid()).sock"
        guard let listener = SocketListener(path: path) else { throw ClientError.notInstalled }
        let heat = HeatSensor(quick: { hot ? 110 : 50 }, hottestCore: { hot ? 106 : 50 }, pressure: { .nominal })
        let server = HelperServer(listener: listener, fans: try FanController(port: smc), heat: heat, adaptiveCooling: !m4,
                                  log: { print("helper:", $0) }, exit: {})
        server.start()
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { hot.toggle(); print("simulated heat:", hot) }
        source.resume()
        keep = [server, source]
        return FanSession(fans: try FanController(port: smc), client: HelperClient(path: path),
                          settings: Settings(defaults: UserDefaults(suiteName: "local.fanterm.simulation")!), betaModel: m4 ? "simulated M4" : nil, adaptiveCooling: !m4)
    }
}
#endif
