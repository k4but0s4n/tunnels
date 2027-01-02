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

// tunnels-app: the window for Linux desktops. It needs GTK 4, libadwaita,
// VTE and libsecret, which a server has no use for, so it is built only when
// asked: TUNNELS_APP=1 swift build --product tunnels-app
if Context.environment["TUNNELS_APP"] == "1" {
    products.append(.executable(name: "tunnels-app", targets: ["tunnels-app"]))
    targets.append(.systemLibrary(name: "CTunnelsGTK", pkgConfig: "libadwaita-1 vte-2.91-gtk4 libsecret-1"))
    targets.append(.executableTarget(name: "tunnels-app", dependencies: ["TunnelsCore", "CTunnelsGTK"], path: "Sources/TunnelsWindow"))
}
#endif

#if os(macOS)
// Sparkle 2 (MIT): signed automatic updates for the menu bar app only. The
// core and the `tunnels` command have no dependencies.
dependencies.append(.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.2"))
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
