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

var dependencies: [Package.Dependency] = []

#if os(Linux)
// tunnelsd: the Linux background service (systemd user unit) that runs the
// tunnels for `tunnels`, `tunnels ui` and the Omarchy bar plugin.
products.append(.executable(name: "tunnelsd", targets: ["tunnelsd"]))
targets.append(.executableTarget(name: "tunnelsd", dependencies: ["TunnelsCore"]))
#endif

#if os(macOS)
// Sparkle 2 (MIT): signed automatic updates for the menu bar app only. The
// core and the `tunnels` command have no dependencies.
dependencies.append(.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"))
// SwiftTerm (MIT): the built-in terminal's emulator, in the app only.
dependencies.append(.package(url: "https://github.com/migueldeicaza/SwiftTerm", .upToNextMinor(from: "1.21.0")))
products.append(.executable(name: "Tunnels", targets: ["Tunnels"]))
targets.append(.executableTarget(name: "Tunnels",
                                 dependencies: ["TunnelsCore", .product(name: "Sparkle", package: "Sparkle"),
                                                .product(name: "SwiftTerm", package: "SwiftTerm")],
                                 path: "Sources/TunnelsApp",
                                 linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]))
#endif

let package = Package(
    name: "Tunnels",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: dependencies,
    targets: targets
)
