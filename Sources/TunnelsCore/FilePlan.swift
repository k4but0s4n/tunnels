import Foundation

// What an upload or a download would do, before it does it: which files are
// new, and which are there already. Those are asked about, always.

public enum TransferDirection: Equatable, Sendable { case up, down }

/// What to do with a file whose name is taken.
public enum TakenChoice: String, CaseIterable, Sendable {
    case replace, keepBoth, skip
}

/// A file as the questions show it.
public struct FileSide: Equatable, Sendable {
    public var size: Int64
    public var date: Date?
    public var isDirectory = false

    public init(size: Int64, date: Date?, isDirectory: Bool = false) {
        (self.size, self.date, self.isDirectory) = (size, date, isDirectory)
    }
}

/// One file to upload or download, with the folder part inside what was
/// picked: "assets/img/logo.svg".
public struct PlannedFile: Equatable, Sendable, Identifiable {
    public var id: Int
    public var path: String
    public var from: String
    public var size: Int64
    public var date: Date?
    /// What has its name already, where it goes.
    public var there: FileSide?
    public var choice = TakenChoice.keepBoth
    /// Its name when both are kept: "nginx 2.conf".
    public var second = ""

    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    /// Newer there than here, as far as both times are known.
    public var isOlder: Bool {
        guard let a = there?.date, let b = date else { return false }
        return a.timeIntervalSince(b) >= 60
    }
    /// Only a file can be replaced by a file.
    public var canReplace: Bool { there?.isDirectory != true }

    /// Where it goes, under the folder it goes to; nil when it is skipped.
    var target: String? {
        guard there != nil else { return path }
        switch choice {
        case .replace: return canReplace ? path : nil
        case .skip: return nil
        case .keepBoth:
            guard let slash = path.lastIndex(of: "/") else { return second }
            return path[...slash] + second
        }
    }
}

/// One thing that was picked: a file, or a folder with what is in it.
public struct PlannedItem: Equatable, Sendable {
    public var name: String
    public var isDirectory: Bool
    /// The folders to make for it, itself first, each after the one it is in.
    public var folders: [String]
    public var files: [PlannedFile]
    /// A folder whose name is taken: by a folder, which it can go into, or by
    /// something else.
    public var there: FileSide?
    /// The free name for it: "assets 2".
    public var second = ""
    /// Links in a folder, which aren't followed.
    public var links = 0
    /// Where an uploaded folder is on this computer.
    var root = ""
    /// The folders that are there, which need no making.
    var known: Set<String> = []

    public var taken: [PlannedFile] { files.filter { $0.there != nil } }

    /// Under its second name nothing is in the way.
    mutating func rename() {
        let new = second
        func moved(_ p: String) -> String { new + p.dropFirst(name.count) }
        folders = folders.map(moved)
        for i in files.indices {
            files[i].path = moved(files[i].path)
            files[i].there = nil
        }
        name = new
        there = nil
        known = []
    }
}

public struct TransferPlan: Equatable, Sendable {
    public var direction: TransferDirection
    /// The folder everything goes to, here or on the server.
    public var folder: String
    public var items: [PlannedItem]

    /// "nginx 2.conf", "backup 2.tar.gz", ".env 2", or the next that is free.
    public static func second(_ name: String, isDirectory: Bool = false, taken: (String) -> Bool) -> String {
        var stem = name, tail = ""
        if !isDirectory, let dot = name.lastIndex(of: "."), dot != name.startIndex {
            (stem, tail) = (String(name[..<dot]), String(name[dot...]))
            if let d = stem.lastIndex(of: "."), d != stem.startIndex, stem[d...] == ".tar" {
                (stem, tail) = (String(stem[..<d]), stem[d...] + tail)
            }
        }
        var n = 2
        while taken("\(stem) \(n)\(tail)") { n += 1 }
        return "\(stem) \(n)\(tail)"
    }

    /// Fills in what is there already. `listed` answers with a folder's
    /// contents, by its path under `folder`; nil when there is no such folder.
    /// `anyCase` is for a disk where "Readme" and "README" are one file.
    mutating func compare(anyCase: Bool = false, with listed: (String) -> [String: FileSide]?) {
        func key(_ n: String) -> String { anyCase ? n.lowercased() : n }
        var seen: [String: [String: (name: String, side: FileSide)]] = [:]
        func contents(_ rel: String) -> [String: (name: String, side: FileSide)] {
            if let s = seen[rel] { return s }
            let s = Dictionary((listed(rel) ?? [:]).map { (key($0.key), (name: $0.key, side: $0.value)) }, uniquingKeysWith: { a, _ in a })
            seen[rel] = s
            return s
        }
        // Names given out by this plan are taken too.
        var given: [String: Set<String>] = [:]
        for i in items {
            given["", default: []].insert(key(i.name))
            for f in i.files { given[Self.split(f.path).folder, default: []].insert(key(f.name)) }
        }
        func free(_ name: String, in rel: String, isDirectory: Bool) -> String {
            let taken = given[rel, default: []].union(contents(rel).keys)
            let s = Self.second(name, isDirectory: isDirectory) { taken.contains(key($0)) }
            given[rel, default: []].insert(key(s))
            return s
        }
        for i in items.indices {
            if items[i].isDirectory, let t = contents("")[key(items[i].name)] {
                items[i].there = t.side
                items[i].second = free(items[i].name, in: "", isDirectory: true)
                // What is there isn't a folder: nothing can go into it.
                if !t.side.isDirectory { continue }
                items[i].known = Set(items[i].folders.filter { p in
                    let (rel, name) = Self.split(p)
                    return contents(rel)[key(name)]?.side.isDirectory == true
                })
            }
            for j in items[i].files.indices {
                let (rel, name) = Self.split(items[i].files[j].path)
                guard let t = contents(rel)[key(name)] else { continue }
                items[i].files[j].there = t.side
                items[i].files[j].second = free(name, in: rel, isDirectory: false)
                // "é" can be written in two ways: as it is there, to replace it.
                items[i].files[j].path = rel.isEmpty ? t.name : rel + "/" + t.name
            }
        }
    }

    /// Every file a number of its own, for the answers.
    mutating func number() {
        var n = 0
        for i in items.indices { for j in items[i].files.indices { items[i].files[j].id = n; n += 1 } }
    }

    static func split(_ path: String) -> (folder: String, name: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }
}

/// "2 of these 3 files are already on web-1": the question, its rows and its
/// words. The window only shows it and hands the answers back.
public struct TakenQuestion: Equatable, Sendable {
    public var direction: TransferDirection
    /// "web-1", or "Downloads".
    public var place: String
    /// "/home/deploy/app", or "this Mac".
    public var folder: String
    public var server: String
    public var rows: [PlannedFile]
    /// The files that are in nobody's way.
    public var fresh: [String]

    /// One file alone has a smaller dialog.
    public var isOne: Bool { rows.count == 1 && fresh.isEmpty }

    public mutating func all(_ c: TakenChoice) {
        for i in rows.indices where c != .replace || rows[i].canReplace { rows[i].choice = c }
    }

    public var going: Int { fresh.count + rows.filter { $0.target != nil }.count }
}

/// "assets is already a folder on web-1".
public struct FolderQuestion: Equatable, Sendable {
    public var direction: TransferDirection
    public var place: String
    public var name: String
    public var second: String
    public var fresh: Int
    public var taken: Int
    /// False when what has the name isn't a folder.
    public var canMerge: Bool
}

public struct DeleteQuestion: Equatable, Sendable {
    public var name: String
    public var folder: String
    public var server: String
    public var isDirectory: Bool
    /// What a folder holds.
    public var inside: Int
}

/// An edited file that changed on the server in the meantime.
public struct EditedQuestion: Equatable, Sendable {
    public var name: String
    public var server: String
}
