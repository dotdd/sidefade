// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Sidefade",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Sidefade", targets: ["Sidefade"])],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        .target(name: "SidefadeCore"),
        .executableTarget(
            name: "Sidefade",
            dependencies: ["SidefadeCore", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .executableTarget(name: "SidefadeChecks", dependencies: ["SidefadeCore"], path: "Tests/SidefadeCoreTests"),
        .executableTarget(name: "BrightnessLiveChecks", dependencies: ["SidefadeCore"], path: "Tests/BrightnessLiveChecks")
    ]
)
