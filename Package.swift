// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Porthole",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "GridSnap"),
        .target(name: "MQTTKit"),
        .target(name: "RTSPKit"),
        .target(name: "StreamSource"),
        .executableTarget(
            name: "Porthole",
            dependencies: ["GridSnap", "MQTTKit", "RTSPKit", "StreamSource"]
        ),
        .executableTarget(
            name: "rtsp-probe",
            dependencies: ["RTSPKit"]
        ),
        .testTarget(name: "GridSnapTests", dependencies: ["GridSnap"]),
        .testTarget(name: "MQTTKitTests", dependencies: ["MQTTKit"]),
        .testTarget(name: "RTSPKitTests", dependencies: ["RTSPKit"]),
        .testTarget(name: "StreamSourceTests", dependencies: ["StreamSource"]),
        .testTarget(name: "PortholeTests", dependencies: ["Porthole", "MQTTKit", "StreamSource"]),
    ],
    swiftLanguageModes: [.v5]
)
