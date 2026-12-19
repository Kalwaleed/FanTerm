// swift-tools-version: 6.0
import PackageDescription

// Swift Testing ships with the Command Line Tools outside the default search path.
let cltFrameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let cltLibraries = "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
let cltPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"

func tests(_ name: String, _ dependencies: [Target.Dependency]) -> Target {
    .testTarget(
        name: name,
        dependencies: dependencies,
        swiftSettings: [.unsafeFlags(["-F", cltFrameworks, "-plugin-path", cltPlugins])],
        linkerSettings: [.unsafeFlags([
            "-F", cltFrameworks,
            "-Xlinker", "-rpath", "-Xlinker", cltFrameworks,
            "-Xlinker", "-rpath", "-Xlinker", cltLibraries,
        ])]
    )
}

let package = Package(
    name: "FanTerm",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "CFanSys", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "FanCore", dependencies: ["CFanSys"]),
        .target(name: "FanSim", dependencies: ["FanCore", "HelperCore", "AppCore"]),
        .target(name: "HelperCore", dependencies: ["FanCore"]),
        .target(name: "AppCore", dependencies: ["FanCore"]),
        .executableTarget(
            name: "FanTerm",
            dependencies: ["AppCore", "FanCore",
                           // Only the debug build uses these, for `FanTerm --simulate`.
                           "HelperCore", "FanSim"],
            linkerSettings: [.linkedFramework("AppKit")]),
        .executableTarget(name: "fanterm-helper", dependencies: ["HelperCore", "FanCore", "CFanSys"]),
        .executableTarget(name: "fanterm-probe", dependencies: ["FanCore", "CFanSys", "FanSim"]),
        tests("FanCoreTests", ["FanCore", "FanSim"]),
        tests("FanTermTests", ["FanTerm", "AppCore", "FanCore", "FanSim"]),
        tests("HelperCoreTests", ["AppCore", "HelperCore", "FanCore", "FanSim"]),
    ],
    swiftLanguageModes: [.v5]
)
