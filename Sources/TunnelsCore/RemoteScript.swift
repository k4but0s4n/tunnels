import Foundation

/// Runs one fixed script on a server over a session's open connection, never
/// with a login of its own: without that connection it fails. The script goes
/// to `sh` as its input, so the person's login shell (fish, csh) never reads
/// it. The answer is the server's, so only its start is kept and it gets a
/// limited time.
public struct RemoteScript: Sendable {
    public let tunnel: Tunnel
    public let controlPath: String
    public let builder: SSHCommandBuilder
    public var sshPath = SSHCommandBuilder.systemSSH
    public var timeout: TimeInterval = 20
    /// In bytes. 200 containers with long names take more than the usual 64 KB.
    public var longest = 65_536

    public init(tunnel: Tunnel, controlPath: String, builder: SSHCommandBuilder = SSHCommandBuilder()) {
        self.tunnel = tunnel
        self.controlPath = controlPath
        self.builder = builder
    }

    /// The connection is there.
    public var isReady: Bool { SupervisorSocket.exists(controlPath) }

    /// What it printed, or nil when it couldn't run or took too long.
    public func run(_ script: String) -> String? {
        guard isReady else { return nil }
        return Self.run(sshPath, builder.scriptArguments(for: tunnel, over: controlPath), input: script, timeout: timeout, longest: longest)
    }

    static func run(_ path: String, _ arguments: [String], input: String, timeout: TimeInterval, longest longestAnswer: Int = 65_536) -> String? {
        // A file, not a pipe: a server that never reads can't hold us up.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-script-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: Data(input.utf8), attributes: [.posixPermissions: 0o600]) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let stdin = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? stdin.close() }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.standardInput = stdin
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let late = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: late)
        var data = Data()
        while data.count < longestAnswer {
            let more = out.fileHandleForReading.availableData
            if more.isEmpty { break }
            data.append(more)
        }
        if data.count >= longestAnswer { p.terminate() }
        p.waitUntilExit()
        late.cancel()
        guard p.terminationStatus == 0, p.terminationReason == .exit else { return nil }
        return String(decoding: data.prefix(longestAnswer), as: UTF8.self)
    }
}
