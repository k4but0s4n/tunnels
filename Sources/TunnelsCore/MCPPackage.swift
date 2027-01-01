import Foundation

/// A package with an MCP server in it (.mcpb): a zip file with a manifest. It
/// is somebody else's program, so who made it is shown before it runs.
public struct MCPPackage: Codable, Equatable, Sendable {
    public enum Problem: Error, Equatable { case unreadable, tooBig, notNode, notSASE(String), noNode, oldNode(String), notSaved }

    public var name: String
    public var version: String
    public var maker: String
    /// The name of its folder here.
    public var id: String
    /// What node is given, with the file to run first: "server/index.js".
    public var arguments: [String]

    /// Check Point's own, which is the one that Tunnels can read.
    static let sase = "harmony-sase"
    /// The oldest node that it runs with.
    public static let oldestNode = 20
    static let mostPacked = 100 << 20, mostUnpacked = 500 << 20, mostFiles = 50_000

    /// From its manifest.
    init(manifest: Data, id: String) throws {
        guard let m = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any], let kind = m["name"] as? String,
              let server = m["server"] as? [String: Any] else { throw Problem.unreadable }
        func line(_ v: Any?) -> String { String(((v as? String) ?? "").filter { !$0.isNewline && $0.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } }.prefix(80)) }
        let shown = line(m["display_name"])
        name = shown.isEmpty ? line(kind) : shown
        guard kind == Self.sase else { throw Problem.notSASE(name) }
        version = line(m["version"])
        maker = line((m["author"] as? [String: Any])?["name"])
        self.id = id
        let run = server["mcp_config"] as? [String: Any]
        guard server["type"] as? String == "node", run?["command"] as? String == "node" else { throw Problem.notNode }
        let here = "${__dirname}/"
        arguments = (run?["args"] as? [String] ?? []).map { $0.hasPrefix(here) ? String($0.dropFirst(here.count)) : $0 }
        // Only a file of its own, and nothing that node itself would take as an option.
        guard let first = arguments.first, !first.hasPrefix("-"), !first.hasPrefix("/"), !first.split(separator: "/").contains(".."), !arguments.contains(where: { $0.contains("${") }) else { throw Problem.unreadable }
    }

    public static var folder: URL { AppPaths.directory.appendingPathComponent("sase", isDirectory: true) }
    public func place(_ root: URL = MCPPackage.folder) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    public func isHere(_ root: URL = MCPPackage.folder) -> Bool {
        arguments.first.map { FileManager.default.fileExists(atPath: place(root).appendingPathComponent($0).path) } ?? false
    }

    /// Unpacks it where only this user can change it. Nothing in it runs.
    public static func unpack(_ file: URL, to root: URL = MCPPackage.folder) throws -> MCPPackage { try unpack(file, to: root, most: mostUnpacked) }

    static func unpack(_ file: URL, to root: URL, most: Int) throws -> MCPPackage {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? NSNumber, let unzip = Spawn.which("/usr/bin/unzip") else { throw Problem.unreadable }
        guard size.intValue <= mostPacked else { throw Problem.tooBig }
        // "2550 files, 15149302 bytes uncompressed, …"
        guard let said = Spawn.run(unzip, ["-Z", "-t", "--", file.path]), said.status == 0,
              let bytes = said.stdout.components(separatedBy: " bytes uncompressed").first?.split(separator: " ").last.flatMap({ Int($0) }) else { throw Problem.unreadable }
        guard bytes <= most else { throw Problem.tooBig }
        do { try AppPaths.makePrivateFolder(root) } catch { throw Problem.notSaved }
        let new = root.appendingPathComponent(".new-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: new) }
        // The file itself said how big it is, so what comes out is watched too.
        guard let run = Spawn.start(unzip, ["-qq", "-o", file.path, "-d", new.path]) else { throw Problem.unreadable }
        var fits = true
        while !run.wait(0.1) { if fits, !isWithin(most, new) { fits = false; run.stop() } }
        let r = run.result()
        guard fits, isWithin(most, new) else { throw Problem.tooBig }
        guard r.status <= 1 else { throw Problem.unreadable }
        // A link could lead out of its folder.
        guard let all = fm.enumerator(at: new, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { throw Problem.unreadable }
        for case let u as URL in all where (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != false { throw Problem.unreadable }
        guard let manifest = try? Data(contentsOf: new.appendingPathComponent("manifest.json")) else { throw Problem.unreadable }
        let p = try MCPPackage(manifest: manifest, id: UUID().uuidString.lowercased())
        guard p.arguments.first.map({ fm.fileExists(atPath: new.appendingPathComponent($0).path) }) == true else { throw Problem.unreadable }
        let place = p.place(root)
        do {
            try fm.moveItem(at: new, to: place)
        } catch { throw Problem.notSaved }
        return p
    }

    /// Whether all that is in a folder is no more than that many bytes, and not too many files.
    private static func isWithin(_ most: Int, _ folder: URL) -> Bool {
        var bytes = 0, files = 0
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return true }
        for case let u as URL in all {
            files += 1
            bytes += (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if bytes > most || files > mostFiles { return false }
        }
        return true
    }

    /// Takes away the folders that nothing uses any more.
    public static func tidy(keeping used: Set<String>, in root: URL = MCPPackage.folder) {
        let fm = FileManager.default
        for n in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where !used.contains(n) { try? fm.removeItem(at: root.appendingPathComponent(n)) }
    }

    // MARK: Node

    /// Where its installers put node. An app that was not started from a shell
    /// doesn't have these folders in its PATH.
    static func nodes(home: String) -> [String] {
        let fm = FileManager.default
        func under(_ root: String, _ rest: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(root)/\($0)/\(rest)" }
        }
        var all = [Spawn.which("node")].compactMap { $0 }
        all += ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/opt/local/bin/node", "\(home)/.volta/bin/node", "\(home)/.local/bin/node"]
        // "node@22" of Homebrew isn't in its bin folder.
        all += under("/opt/homebrew/opt", "bin/node").filter { $0.hasPrefix("/opt/homebrew/opt/node@") }
        for (root, rest) in [("\(home)/.nvm/versions/node", "bin/node"), ("\(home)/.local/share/mise/installs/node", "bin/node"), ("\(home)/.asdf/installs/nodejs", "bin/node"),
                             ("\(home)/Library/Application Support/fnm/node-versions", "installation/bin/node"), ("\(home)/.local/share/fnm/node-versions", "installation/bin/node")] {
            all += under(root, rest)
        }
        return all
    }

    /// "v22.24.0" is 22.
    static func major(_ said: String) -> Int? {
        let s = said.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.hasPrefix("v") ? s.dropFirst().split(separator: ".").first.flatMap { Int($0) } : nil
    }

    /// The first node here that is new enough.
    public static func node(home: String = NSHomeDirectory()) throws -> String {
        var old: String?, tried: Set<String> = []
        for p in nodes(home: home) where FileManager.default.isExecutableFile(atPath: p) && tried.insert(p).inserted {
            guard let said = Spawn.run(p, ["--version"]), said.status == 0, let m = major(said.stdout) else { continue }
            if m >= oldestNode { return p }
            old = old ?? said.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        throw old.map(Problem.oldNode) ?? .noNode
    }
}
