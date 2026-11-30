// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Sidefade",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Sidefade", targets: ["Sidefade"])],
    targets: [
        .target(name: "SidefadeCore"),
        .executableTarget(name: "Sidefade", dependencies: ["SidefadeCore"]),
        .executableTarget(name: "SidefadeChecks", dependencies: ["SidefadeCore"], path: "Tests/SidefadeCoreTests"),
        .executableTarget(name: "BrightnessLiveChecks", dependencies: ["SidefadeCore"], path: "Tests/BrightnessLiveChecks")
    ]
)
