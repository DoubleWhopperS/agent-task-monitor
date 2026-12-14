// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "AgentTaskMonitor",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "atm-probe", targets: ["atm-probe"]),
        .executable(name: "AgentTaskMonitor", targets: ["AgentTaskMonitor"]),
    ],
    targets: [
        .target(
            name: "MonitorCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "atm-probe",
            dependencies: ["MonitorCore"]
        ),
        .executableTarget(
            name: "AgentTaskMonitor",
            dependencies: ["MonitorCore"]
        ),
        .testTarget(
            name: "MonitorCoreTests",
            // atm-probe is a dependency so that its executable is built for ProbeReadOnlyTests.
            dependencies: ["MonitorCore", "atm-probe"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
