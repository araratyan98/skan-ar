// swift-tools-version: 6.0
import PackageDescription

// Learns an invented shop on a real graphics chip and compares it with the truth.
let package = Package(
    name: "WalkTest", platforms: [.macOS(.v15)],
    dependencies: [.package(name: "Msplat", path: "../../Vendor/msplat/swift")],
    targets: [.executableTarget(name: "WalkTest", dependencies: ["Msplat"], swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-O"])])]
)
