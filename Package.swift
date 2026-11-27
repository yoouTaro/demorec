// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "demorec",
    platforms: [.macOS("15.2")],
    targets: [
        .target(name: "DemorecCore", path: "Sources/DemorecCore"),
        .executableTarget(name: "demorec", dependencies: ["DemorecCore"], path: "Sources/demorec"),
        .executableTarget(name: "DemorecApp", dependencies: ["DemorecCore"], path: "Sources/DemorecApp"),
    ]
)
