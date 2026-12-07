// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "simpane",
    platforms: [.macOS(.v14)],
    targets: [
        // shm_open is variadic in C, so Swift cannot call it directly.
        .target(name: "CShim", linkerSettings: [.linkedFramework("AudioToolbox")]),
        // Terminal parsing, geometry, touch state, flow control, stats. No simulator, no terminal.
        .target(name: "SimpaneCore"),
        // Everything that touches Apple's private simulator frameworks lives here and nowhere else.
        .target(name: "SimBridge"),
        // The Android emulator, over its gRPC endpoint: a small HTTP/2 client, HPACK and protobuf by hand.
        .target(name: "EmuBridge"),
        .executableTarget(name: "simpane", dependencies: ["CShim", "SimpaneCore", "SimBridge", "EmuBridge"]),
        .testTarget(name: "SimpaneCoreTests", dependencies: ["SimpaneCore"]),
        .testTarget(name: "EmuBridgeTests", dependencies: ["EmuBridge"]),
    ],
    swiftLanguageModes: [.v5]
)
