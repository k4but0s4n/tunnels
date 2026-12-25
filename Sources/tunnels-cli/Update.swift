import Foundation
import TunnelsCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// `tunnels update`: finds the latest release and installs it the way this
// copy was installed. A release download (get.sh, install.sh) is updated in
// place, in your home folder, without sudo. A .deb is downloaded, checked
// against its SHA-256 and handed to apt (with sudo, or pkexec from the
// panel); with the APT repository set up, apt gets it from there itself. The
// AUR's tunnels-bin is left to your AUR helper. `tunnels update --check` only looks.
//
// Updating restarts tunnelsd, so each running tunnel logs in once more:
// well within the 3-logins-per-10-minutes limit.

/// How this copy of `tunnels` got here.
enum InstallMethod: Equatable {
    case release(bindir: String)   // get.sh / install.sh, in the person's home
    case deb, aur
    case unknown(path: String)     // a system folder no package owns

    static func detect(selfPath: String = Spawn.selfPath) -> InstallMethod {
        let path = URL(fileURLWithPath: selfPath).resolvingSymlinksInPath().path
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        if access(dir, W_OK) == 0 && !path.hasPrefix("/usr/") { return .release(bindir: dir) }
        if let pacman = Spawn.which("pacman"), Spawn.run(pacman, ["-Qqo", path])?.status == 0 { return .aur }
        if let dpkg = Spawn.which("dpkg-query"), Spawn.run(dpkg, ["-S", path])?.status == 0 { return .deb }
        if access(dir, W_OK) == 0 { return .release(bindir: dir) }
        return .unknown(path: path)
    }
}

enum Arch {
    #if arch(arm64)
    static let release = "aarch64", deb = "arm64"
    #else
    static let release = "x86_64", deb = "amd64"
    #endif
}

/// The APT repository (see docs/linux.md).
enum AptRepository {
    static let url = "https://k4but0s4n.github.io/tunnels"

    /// Whether apt gets `tunnels` from it on this computer.
    static var isSetUp: Bool {
        guard let cache = Spawn.which("apt-cache"), let policy = Spawn.run(cache, ["policy", "tunnels"])?.stdout else { return false }
        return policy.split(separator: "\n").contains { $0.split(separator: " ").contains { $0 == url } }
    }

    /// The version of the installed package, without its revision ("-1").
    static func installed(_ package: String = "tunnels") -> String? {
        guard let query = Spawn.which("dpkg-query"),
              let out = Spawn.run(query, ["-W", "-f", "${db:Status-Status} ${Version}", package]), out.status == 0, out.stdout.hasPrefix("installed ") else { return nil }
        return out.stdout.dropFirst("installed ".count).split(separator: "-").first.map(String.init)
    }
}

/// The release files for a version and install method.
func updateAssetName(_ version: String, _ method: InstallMethod) -> String? {
    switch method {
    case .release: return "tunnels-\(version)-linux-\(Arch.release).tar.gz"
    case .deb: return "tunnels_\(version)-1_\(Arch.deb).deb"
    case .aur, .unknown: return nil
    }
}

/// The window's file for a version, when this copy came with the window: a
/// package of its own, or `tunnels-app` in the same folder.
func windowAssetName(_ version: String, _ method: InstallMethod) -> String? {
    switch method {
    case .release(let dir) where access(dir + "/tunnels-app", X_OK) == 0: return "tunnels-app-\(version)-linux-\(Arch.release).tar.gz"
    case .deb where AptRepository.installed("tunnels-app") != nil: return "tunnels-app_\(version)-1_\(Arch.deb).deb"
    default: return nil
    }
}

/// Fetches the latest version, saves what was found, and tells tunnelsd so
/// the panel and the TUI show it. nil when GitHub could not be reached.
func checkLatest() -> String? {
    if let v = ProcessInfo.processInfo.environment["TUNNELS_VERSION"], !v.isEmpty { return v }
    let found = UpdateCheck.fetchLatest()
    if let found {
        // The person is looking at the answer: no notification for it as well.
        var state = UpdateState.load()
        _ = state.record(latest: found)
        state.save()
    }
    _ = ask(ControlRequest(command: "update-reload"))
    return found
}

func runUpdate(_ args: [String]) -> Never {
    let current = TunnelsVersion.string
    if args.contains("--check") {
        guard let latest = checkLatest() else {
            fail("Could not reach GitHub to check for updates. Try again later.")
        }
        if UpdateCheck.isNewer(latest, than: current) {
            print("Tunnels \(latest) is available (you have \(current)). Run: tunnels update")
        } else {
            print("Tunnels is up to date (\(current)).")
        }
        exit(0)
    }

    #if !os(Linux)
    print("""
    On a Mac, the Tunnels app updates itself: in its panel, open ⋯ and choose
    Check for Updates… (or Install update X… when one is waiting).
    Installed with Homebrew? This works too:
      brew upgrade --cask --greedy k4but0s4n/tap/tunnels
    Or download the new .dmg from \(UpdateCheck.latestURL.absoluteString)
    """)
    exit(0)
    #else
    let wait = args.contains("--wait")
    // From the panel or a notification there is no terminal for questions
    // and passwords: open one, like `tunnels ui` does.
    if isatty(0) != 1 || isatty(1) != 1 {
        let tail = [Spawn.selfPath, "update", "--wait"] + args.filter { $0 == "--force" }
        if let launcher = Spawn.which("omarchy-launch-or-focus-tui") {
            execArgv([launcher, "--app-id=org.omarchy.tunnels"] + tail)
        }
        if let term = Spawn.which("xdg-terminal-exec") { execArgv([term] + tail) }
        fail("tunnels update needs a terminal. Run it in one.")
    }
    let code = performUpdate(current: current, yes: args.contains("--yes") || args.contains("-y"),
                             force: args.contains("--force"))
    if wait {
        print("\nPress Enter to close.", terminator: "")
        fflush(stdout)
        _ = readLine()
    }
    exit(code)
    #endif
}

#if os(Linux)
func performUpdate(current: String, yes: Bool, force: Bool) -> Int32 {
    func bold(_ s: String) { print("\u{1B}[1m\(s)\u{1B}[0m") }
    func problem(_ s: String) -> Int32 { FileHandle.standardError.write(Data((s + "\n").utf8)); return 1 }

    print("Checking for a new version…")
    guard let latest = checkLatest() else { return problem("Could not reach GitHub to check for updates. Try again later.") }
    if !force && !UpdateCheck.isNewer(latest, than: current) {
        print("Tunnels is up to date (\(current)).")
        return 0
    }

    let method = InstallMethod.detect()
    switch method {
    case .aur:
        print("""
        Tunnels \(latest) is available (you have \(current)).
        This copy came from the AUR (tunnels-bin); update it with your AUR helper:
          yay -Syu tunnels-bin       (or paru -Syu)
        """)
        return 0
    case .unknown(let path):
        return problem("""
        Tunnels \(latest) is available (you have \(current)), but \(path) is in a
        system folder no package owns, so it can't be updated from here. Reinstall
        it the way you installed it, or see \(UpdateCheck.releasePage(latest))
        """)
    default: break
    }

    let env = ProcessInfo.processInfo.environment
    let pluginDir = (env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.config")
        + "/omarchy/plugins/k4but0s4n.tunnels"
    let hasPlugin = FileManager.default.fileExists(atPath: pluginDir)
    let repository = method == .deb && AptRepository.isSetUp

    let how: String
    switch method {
    case .deb where repository: how = "with apt, from the Tunnels repository (needs your password)"
    case .release(let dir): how = "the release download in \(dir)"
    default: how = "the .deb package (needs your password)"
    }
    bold("Update Tunnels \(current) → \(latest)")
    print("From \(UpdateCheck.releasePage(latest))\nUpdating \(how). Your tunnels reconnect once.")
    if !yes {
        print("Continue? [Y/n] ", terminator: "")
        fflush(stdout)
        let answer = (readLine() ?? "n").trimmingCharacters(in: .whitespaces).lowercased()
        if !(answer.isEmpty || answer == "y" || answer == "yes") { print("Nothing changed."); return 0 }
    }

    // The window moves with the service.
    let window = windowAssetName(latest, method)

    if repository {
        guard let root = asRoot() else {
            return problem("""
            Installing a package needs root, and neither sudo nor pkexec is here. As root, run:
              apt-get update && apt-get install --only-upgrade tunnels\(window == nil ? "" : " tunnels-app")
            """)
        }
        // apt checks the repository's signature and the package itself.
        for step in [["update"], ["install", "--only-upgrade", "-y", "tunnels"] + (window == nil ? [] : ["tunnels-app"])] {
            let line = root + ["apt-get"] + step
            bold(line.joined(separator: " "))
            guard runAttached("/usr/bin/env", line) == 0 else { return problem("apt stopped (see above). Nothing else changed.") }
        }
        guard let now = AptRepository.installed(), !UpdateCheck.isNewer(latest, than: now) else {
            return problem("The repository doesn't have Tunnels \(latest) yet. Try again later.")
        }
        finishPackageUpdate(hasPlugin: hasPlugin)
        print("")
        bold("Tunnels is now \(now).")
        return 0
    }

    guard let curl = Spawn.which("curl") else { return problem("Updating needs curl.") }
    guard let sha = Spawn.which("sha256sum") else { return problem("Updating needs sha256sum (coreutils).") }
    guard let asset = updateAssetName(latest, method) else { return 1 }
    var template = Array((NSTemporaryDirectory() + "tunnels-update-XXXXXX").utf8CString)
    guard let made = mkdtemp(&template) else { return problem("Could not make a temporary folder.") }
    let tmp = String(cString: made)
    defer { _ = Spawn.run("/bin/rm", ["-rf", tmp]) }
    // apt reads the package as its own user: let it into the folder.
    chmod(tmp, 0o755)

    let base = env["TUNNELS_BASE_URL"].flatMap { $0.isEmpty ? nil : $0 }
        ?? "https://github.com/\(UpdateCheck.repository)/releases/download/v\(latest)"
    let assets = [asset] + (window.map { [$0] } ?? [])
    for asset in assets {
        bold("Downloading \(asset)…")
        for f in [asset, asset + ".sha256"] {
            if runAttached(curl, ["-fL", "--progress-bar", "-o", "\(tmp)/\(f)", "\(base)/\(f)"]) != 0 {
                return problem("The download failed (\(base)/\(f)). Nothing changed.")
            }
        }
        guard Spawn.run("/bin/sh", ["-c", "cd \"$0\" && \"$1\" -c --quiet \"$2\" 2>&1", tmp, sha, asset + ".sha256"])?.status == 0 else {
            return problem("The download's SHA-256 does not match its .sha256 file. Nothing changed.")
        }
        print("Checksum OK.")
        if !UpdateCheck.releaseKey.isEmpty {
            // The checksum comes from the same place as the download; the
            // signature is made with a key GitHub never has.
            guard let keygen = Spawn.which("ssh-keygen") else { return problem("Checking the download's signature needs ssh-keygen (openssh-client).") }
            guard runAttached(curl, ["-fsSL", "-o", "\(tmp)/\(asset).sig", "\(base)/\(asset).sig"]) == 0 else {
                return problem("This release isn't signed yet, so it can't be checked. Nothing changed. Try again later.")
            }
            do { try "\(UpdateCheck.releaseSigner) \(UpdateCheck.releaseKey)\n".write(toFile: "\(tmp)/signers", atomically: true, encoding: .utf8) }
            catch { return problem("Could not check the download's signature. Nothing changed.") }
            guard Spawn.run("/bin/sh", ["-c", "cd \"$0\" && \"$1\" -Y verify -f signers -I \"$3\" -n \"$4\" -s \"$2.sig\" <\"$2\"", tmp, keygen, asset,
                                        UpdateCheck.releaseSigner, UpdateCheck.releaseNamespace])?.status == 0 else {
                return problem("The download's signature is not from Tunnels. Nothing changed.")
            }
            print("Signature OK.")
        }
    }

    let file = "\(tmp)/\(asset)", files = assets.map { "\(tmp)/\($0)" }
    switch method {
    case .release(let bindir):
        guard let tar = Spawn.which("tar"), runAttached(tar, ["-xzf", file, "-C", tmp]) == 0 else {
            return problem("Could not unpack \(asset). Nothing changed.")
        }
        let folder = "\(tmp)/" + asset.replacingOccurrences(of: ".tar.gz", with: "")
        setenv("TUNNELS_BINDIR", bindir, 1)
        // Someone who skipped the bar plugin on Omarchy keeps it skipped.
        let onOmarchy = Spawn.which("omarchy-shell") != nil
            || FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.local/share/omarchy")
        let extra = onOmarchy && !hasPlugin ? ["--no-omarchy"] : []
        bold("Installing…")
        guard runAttached("/bin/bash", ["\(folder)/install.sh"] + extra) == 0 else {
            return problem("install.sh failed (see above). Your earlier version may still be in place.")
        }
        if let window {
            guard runAttached(tar, ["-xzf", "\(tmp)/\(window)", "-C", tmp]) == 0,
                  runAttached("/bin/bash", ["\(tmp)/" + window.replacingOccurrences(of: ".tar.gz", with: "") + "/install.sh"]) == 0 else {
                return problem("Tunnels is updated, but its window isn't (see above). The earlier window still works.")
            }
        }
    case .deb:
        let install = Spawn.which("apt-get").map { [$0, "install", "-y"] } ?? ["dpkg", "-i"]
        guard let root = asRoot() else {
            let keep = assets.map { NSHomeDirectory() + "/" + $0 }
            _ = Spawn.run("/bin/cp", files + [NSHomeDirectory()])
            return problem("""
            Installing a package needs root, and neither sudo nor pkexec is here.
            The checked package is in \(keep.joined(separator: " and ")). Install it as root with:
              \(([install[0].split(separator: "/").last.map(String.init) ?? install[0]] + install.dropFirst() + keep).joined(separator: " "))
            """)
        }
        let line = root + install + files
        bold("Installing: \(line.joined(separator: " "))")
        guard runAttached("/usr/bin/env", line) == 0 else {
            return problem("The package manager stopped (see above). Nothing else changed.")
        }
        finishPackageUpdate(hasPlugin: hasPlugin)
    default: break
    }
    print("")
    bold("Tunnels is now \(latest).")
    return 0
}

/// What goes before a command that needs root: nothing, sudo or pkexec. nil
/// when there is no way.
private func asRoot() -> [String]? {
    getuid() == 0 ? [] : (Spawn.which("sudo") ?? Spawn.which("pkexec")).map { [$0] }
}

/// A package only replaces files; each person's service picks up the new
/// tunnelsd on a restart, and the bar plugin is a copy.
private func finishPackageUpdate(hasPlugin: Bool) {
    if let systemctl = Spawn.which("systemctl"), Spawn.run(systemctl, ["--user", "is-enabled", "tunnels"])?.status == 0 {
        print("\u{1B}[1mRestarting the service (your tunnels reconnect)…\u{1B}[0m")
        _ = runAttached(systemctl, ["--user", "restart", "tunnels"])
    }
    if hasPlugin, FileManager.default.isExecutableFile(atPath: "/usr/share/tunnels/install.sh") {
        _ = runAttached("/bin/bash", ["/usr/share/tunnels/install.sh", "--omarchy-only"])
    }
}
#endif
