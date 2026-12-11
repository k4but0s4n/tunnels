// swift-tools-version:5.9
import PackageDescription

// TunnelsCore holds all the logic (ssh arguments, reconnect rules, the
// login limiter, ~/.ssh/config parsing, storage, the process supervisor and
// the local control socket). It only uses Foundation, so it builds and is
// tested on Linux too. The menu bar app (SwiftUI) is macOS only.

var products: [Product] = [
    .executable(name: "tunnels-cli", targets: ["tunnels-cli"]),
    .library(name: "TunnelsCore", targets: ["TunnelsCore"]),
]

var targets: [Target] = [
    .target(name: "TunnelsCore"),
    // Built as "tunnels-cli" so it never collides with "Tunnels" on a
    // case-insensitive disk; the bundle script installs it as `tunnels`.
    .executableTarget(name: "tunnels-cli", dependencies: ["TunnelsCore"]),
    .testTarget(name: "TunnelsCoreTests", dependencies: ["TunnelsCore"]),
]

#if os(macOS)
products.append(.executable(name: "Tunnels", targets: ["Tunnels"]))
targets.append(.executableTarget(name: "Tunnels", dependencies: ["TunnelsCore"], path: "Sources/TunnelsApp"))
#endif

let package = Package(
    name: "Tunnels",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
