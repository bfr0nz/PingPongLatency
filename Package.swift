// swift-tools-version: 6.0
import PackageDescription

#if !os(macOS) || !arch(arm64)
  #error("Ping Pong Latency requires Apple silicon and a native arm64 toolchain.")
#endif

let package = Package(
  name: "PingPongLatency",
  platforms: [.macOS(.v14)],
  targets: [
    .target(name: "Echo"),
    .target(name: "Monitor", dependencies: ["Echo"]),
    .executableTarget(name: "Latency", dependencies: ["Monitor"]),
    .testTarget(name: "MonitorTests", dependencies: ["Monitor"]),
    .testTarget(name: "LatencyTests", dependencies: ["Latency", "Monitor"]),
  ]
)
