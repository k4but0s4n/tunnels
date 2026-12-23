import Foundation
import TunnelsCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// `tunnels update`: finds the latest release and installs it the way this
// copy was installed. A release download (get.sh, install.sh) is updated in
// place, in your home folder, without sudo. A .deb or .rpm is downloaded,
// checked against its SHA-256 and handed to apt, dnf or zypper (with sudo,
// or pkexec from the panel). The AUR's tunnels-bin is left to your AUR
// helper. `tunnels update --check` only looks.
//
// Updating restarts tunnelsd, so each running tunnel logs in once more:
// well within the 3-logins-per-10-minutes limit.

/// How this copy of `tunnels` got here.
enum InstallMethod: Equatable {
    case release(bindir: String)   // get.sh / install.sh, in the person's home
    case deb, rpm, aur
    case unknown(path: String)     // a system folder no package owns

    static func detect(selfPath: String = Spawn.selfPath) -> InstallMethod {
        let path = URL(fileURLWithPath: selfPath).resolvingSymlinksInPath().path
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        if access(dir, W_OK) == 0 && !path.hasPrefix("/usr/") { return .release(bindir: dir) }
        if let pacman = Spawn.which("pacman"), Spawn.run(pacman, ["-Qqo", path])?.status == 0 { return .aur }
        if let dpkg = Spawn.which("dpkg-query"), Spawn.run(dpkg, ["-S", path])?.status == 0 { return .deb }
        if let rpm = Spawn.which("rpm"), Spawn.run(rpm, ["-qf", path])?.status == 0 { return .rpm }
        if access(dir, W_OK) == 0 { return .release(bindir: dir) }
        return .unknown(path: path)
    }
}

enum Arch {
    #if arch(arm64)
    static let release = "aarch64", deb = "arm64", rpm = "aarch64"
    #else
    static let release = "x86_64", deb = "amd64", rpm = "x86_64"
    #endif
}

/// The release files for a version and install method.
func updateAssetName(_ version: String, _ method: InstallMethod) -> String? {
    switch method {
    case .release: return "tunnels-\(version)-linux-\(Arch.release).tar.gz"
    case .deb: return "tunnels_\(version)-1_\(Arch.deb).deb"
    case .rpm: return "tunnels-\(version)-1.\(Arch.rpm).rpm"
    case .aur, .unknown: return nil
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

    let how: String
    switch method {
    case .release(let dir): how = "the release download in \(dir)"
    case .deb: how = "the .deb package (needs your password)"
    default: how = "the .rpm package (needs your password)"
    }
    bold("Update Tunnels \(current) → \(latest)")
    print("From \(UpdateCheck.releasePage(latest))\nUpdating \(how). Your tunnels reconnect once.")
    if !yes {
        print("Continue? [Y/n] ", terminator: "")
        fflush(stdout)
        let answer = (readLine() ?? "n").trimmingCharacters(in: .whitespaces).lowercased()
        if !(answer.isEmpty || answer == "y" || answer == "yes") { print("Nothing changed."); return 0 }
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

    let env = ProcessInfo.processInfo.environment
    let base = env["TUNNELS_BASE_URL"].flatMap { $0.isEmpty ? nil : $0 }
        ?? "https://github.com/\(UpdateCheck.repository)/releases/download/v\(latest)"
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

    let file = "\(tmp)/\(asset)"
    let pluginDir = (env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.config")
        + "/omarchy/plugins/k4but0s4n.tunnels"
    let hasPlugin = FileManager.default.fileExists(atPath: pluginDir)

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
    case .deb, .rpm:
        let install: [String]
        if method == .deb {
            install = Spawn.which("apt-get").map { [$0, "install", "-y", file] }
                ?? ["dpkg", "-i", file]
        } else if let dnf = Spawn.which("dnf") {
            install = [dnf, "install", "-y", file]
        } else if let zypper = Spawn.which("zypper") {
            install = [zypper, "--non-interactive", "install", "--allow-unsigned-rpm", file]
        } else {
            install = ["rpm", "-U", file]
        }
        let asRoot: [String]
        if getuid() == 0 { asRoot = install }
        else if let sudo = Spawn.which("sudo") { asRoot = [sudo] + install }
        else if let pkexec = Spawn.which("pkexec") { asRoot = [pkexec] + install }
        else {
            let keep = NSHomeDirectory() + "/" + asset
            _ = Spawn.run("/bin/cp", [file, keep])
            return problem("""
            Installing a package needs root, and neither sudo nor pkexec is here.
            The checked package is in \(keep). Install it as root with:
              \(([install[0].split(separator: "/").last.map(String.init) ?? install[0]] + install.dropFirst().dropLast() + [keep]).joined(separator: " "))
            """)
        }
        bold("Installing: \(asRoot.joined(separator: " "))")
        let path = asRoot[0].hasPrefix("/") ? asRoot[0] : (Spawn.which(asRoot[0]) ?? asRoot[0])
        guard runAttached(path, Array(asRoot.dropFirst())) == 0 else {
            return problem("The package manager stopped (see above). Nothing else changed.")
        }
        // The package only replaces files; each person's service picks up
        // the new tunnelsd on a restart, and the bar plugin is a copy.
        if let systemctl = Spawn.which("systemctl"), Spawn.run(systemctl, ["--user", "is-enabled", "tunnels"])?.status == 0 {
            bold("Restarting the service (your tunnels reconnect)…")
            _ = runAttached(systemctl, ["--user", "restart", "tunnels"])
        }
        if hasPlugin, FileManager.default.isExecutableFile(atPath: "/usr/share/tunnels/install.sh") {
            _ = runAttached("/bin/bash", ["/usr/share/tunnels/install.sh", "--omarchy-only"])
        }
    default: break
    }
    print("")
    bold("Tunnels is now \(latest).")
    return 0
}
#endif
