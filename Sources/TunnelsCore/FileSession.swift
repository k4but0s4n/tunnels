import Foundation

/// One upload or download in the panel's list.
public struct Transfer: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case waiting
        /// How much of it is there, 0 to 1, once that is known.
        case running(Double?)
        case done(String)
        /// The person stopped it.
        case stopped
        /// In two words, and what that means for the files.
        case failed(String, String?)
    }
    public let id: Int
    public let direction: TransferDirection
    public var name: String
    public var state: State
    /// The downloaded file, to show in its folder.
    public var local: URL?

    public var isOver: Bool {
        switch state {
        case .waiting, .running: return false
        case .done, .stopped, .failed: return true
        }
    }
    public var hasFailed: Bool { if case .failed = state { return true }; return false }
    public var canRetry: Bool { hasFailed || state == .stopped }
}

/// What the Files panel of one session shows and does. The window draws it
/// and calls it, on the main thread; the work runs on queues of its own, over
/// the session's connection.
public final class FileSession: @unchecked Sendable {
    public enum Ask: Equatable, Sendable {
        case files(TakenQuestion)
        case folder(FolderQuestion)
        case delete(DeleteQuestion)
        case edited(EditedQuestion)
    }

    /// "web-1".
    public let server: String
    public private(set) var path = ""
    public private(set) var items: [RemoteFile] = []
    /// The picked file's name.
    public var selected: String? { didSet { if selected != oldValue { onChange() } } }
    public private(set) var isReading = false
    /// Looking what is there already, before an upload or a download.
    public var isChecking: Bool { checking > 0 }
    public private(set) var problem: String?
    public private(set) var transfers: [Transfer] = [] { didSet { tidySoon() } }
    public private(set) var ask: Ask?
    /// The files open in an editor, by their path: the editor's name.
    public var editing: [String: String] { edits.mapValues(\.app) }
    public var isConnected: Bool { link.files != nil }

    public var onChange: () -> Void = {}
    /// Something about a file in an editor, which is said even when the panel
    /// isn't open.
    public var tell: (String) -> Void = { _ in }
    /// Whether the person is at the list of transfers now, with the pointer or
    /// the keyboard. Nothing leaves it then.
    public var isAtTransfers: () -> Bool = { false }
    /// How long finished transfers stay in the list.
    var tidyAfter: TimeInterval = 15
    /// The folder the terminal is in, as its shell says it: "~/app".
    public var terminalFolder: () -> String? = { nil }

    /// "deploy"; empty when ssh picks the user.
    private let user: String
    /// "this Mac", for the questions.
    private let computer: String
    private let main: (@escaping () -> Void) -> Void
    private let link = Link()
    private let browsing = DispatchQueue(label: "files.browse")
    private let planning = DispatchQueue(label: "files.plan")
    private let moving = DispatchQueue(label: "files.transfer")
    private var home = ""
    private var reads = 0
    private var tidies = 0
    private var checking = 0 { didSet { if oldValue == 0 || checking == 0 { onChange() } } }
    private var next = 0
    private var jobs: [Int: Job] = [:]
    private var plans: [TransferPlan] = []
    private var merged: Set<Int> = []
    private var deleting: (path: String, isDirectory: Bool)?
    private var edits: [String: Edit] = [:]
    private var clash: String?
    private var watch: DispatchSourceTimer?

    /// `main` runs something on the window's thread.
    public init(server: String, user: String, computer: String, main: @escaping (@escaping () -> Void) -> Void) {
        (self.server, self.user, self.computer, self.main) = (server, user, computer, main)
    }

    deinit { watch?.cancel() }

    // MARK: The connection

    /// The session has a connection, the first or a new one.
    public func connected(_ files: RemoteFiles) {
        link.files = files
        problem = nil
        // What an upload left when the connection before this one ended.
        let left = link.takeLeft()
        if !left.isEmpty { moving.async { _ = files.run(left.map { "-rm " + RemoteFiles.quote($0) }) } }
        if path.isEmpty { start() } else { reload() }
        onChange()
    }

    /// The session ended: what was read stays, and nothing can be done with it.
    public func ended() {
        guard isConnected else { return }
        link.files = nil
        isReading = false
        cancel()
        onChange()
    }

    /// The session was closed for good.
    public func close() {
        link.files = nil
        for j in jobs.values { j.stop.stop() }
        watch?.cancel()
        watch = nil
        edits = [:]
    }

    private func background<T>(_ queue: DispatchQueue, _ job: @escaping (RemoteFiles) -> Result<T, RemoteFiles.Failure>,
                               then: @escaping (Result<T, RemoteFiles.Failure>) -> Void) {
        guard let f = link.files else { return then(.failure(.connectionGone)) }
        queue.async { [self] in
            let r = job(f)
            main { then(r) }
        }
    }

    // MARK: Looking around

    /// Opens where the terminal is, or the home folder.
    private func start() {
        isReading = true
        background(browsing, { $0.home() }) { [self] r in
            switch r {
            case .success(let h):
                home = h
                let said = RemoteFiles.folder(terminalFolder(), home: h) ?? h
                read(said) { [self] ok in if !ok, said != h { read(h) } }
            case .failure(let e):
                isReading = false
                problem = e.description
                onChange()
            }
        }
    }

    public func open(_ dir: String) { read(dir) }
    public func up() { if path != "/", !path.isEmpty { read(RemoteFiles.parent(path)) } }
    public func reload() { if path.isEmpty { start() } else { read(path) } }

    /// A folder opens; so does a link to one. False: it is a file.
    public func open(_ f: RemoteFile, orFile: @escaping () -> Void) {
        let p = RemoteFiles.join(path, f.name)
        if f.isDirectory { return read(p) }
        guard f.isLink else { return orFile() }
        background(browsing, { $0.stat(p) }) { [self] r in
            if case .success(let t?) = r, t.isDirectory { read(p) } else { orFile() }
        }
    }

    public func goToTerminalFolder() {
        guard let f = RemoteFiles.folder(terminalFolder(), home: home) else {
            problem = Wording.filesNoTerminalFolder
            return onChange()
        }
        read(f)
    }

    private func read(_ dir: String, then: ((Bool) -> Void)? = nil) {
        reads += 1
        let mine = reads
        isReading = true
        onChange()
        background(browsing, { $0.list(dir) }) { [self] r in
            guard mine == reads else { return }
            isReading = false
            switch r {
            case .success(let list):
                if dir != path { selected = nil }
                path = dir
                items = list.filter { !link.isLeft(RemoteFiles.join(dir, $0.name)) }
                if !items.contains(where: { $0.name == selected }) { selected = nil }
                problem = nil
            case .failure(let e):
                problem = Wording.filesCantRead(dir, e, user: user)
            }
            onChange()
            then?(problem == nil)
        }
    }

    public var selectedFile: RemoteFile? { items.first { $0.name == selected } }
    /// The whole path of a file in the folder that is open.
    public func whole(_ f: RemoteFile) -> String { RemoteFiles.join(path, f.name) }

    private func said(_ s: String?) { problem = s; onChange() }

    // MARK: Changes on the server

    /// Why a name can't be used, or nil.
    public func refuses(_ name: String) -> String? {
        if !RemoteFiles.isPlainName(name) { return Wording.filesBadName }
        return items.contains { $0.name == name } ? Wording.filesNameTaken(name) : nil
    }

    public func newFolder(_ name: String) { change(name) { $0.makeFolder($1) } }

    public func rename(_ f: RemoteFile, to name: String) {
        let old = whole(f)
        change(name) { $0.rename(old, to: $1) }
    }

    private func change(_ name: String, _ job: @escaping (RemoteFiles, String) -> Result<Void, RemoteFiles.Failure>) {
        if let no = refuses(name) { return said(no) }
        let dir = path, target = RemoteFiles.join(dir, name)
        background(browsing, { job($0, target) }) { [self] r in
            switch r {
            case .success:
                if path == dir { read(dir) { [self] _ in if path == dir { selected = name } } }
            case .failure(.exists): said(Wording.filesNameTaken(name))
            case .failure(let e): said(Wording.filesCantWrite(dir, e, user: user))
            }
        }
    }

    /// Asks first, and says how much a folder holds.
    public func delete(_ f: RemoteFile) {
        let p = whole(f), dir = path
        guard ask == nil else { return }
        func question(_ n: Int) {
            deleting = (p, f.isDirectory)
            ask = .delete(DeleteQuestion(name: f.name, folder: dir, server: server, isDirectory: f.isDirectory, inside: n))
            onChange()
        }
        guard f.isDirectory else { return question(0) }
        background(browsing, { $0.tree(p) }) { [self] r in
            switch r {
            case .success(let all): if ask == nil { question(all.filter { !$0.file.isDirectory }.count) }
            case .failure(let e): said(Wording.filesCantRead(p, e, user: user))
            }
        }
    }

    // MARK: Uploads and downloads

    /// Checks what is there already, asks about it, and only then uploads.
    /// `folder` is the open one when nil.
    public func upload(_ urls: [URL], to folder: String? = nil) {
        let dir = folder ?? path
        guard !dir.isEmpty, !urls.isEmpty else { return }
        checking += 1
        background(planning, { f -> Result<TransferPlan, RemoteFiles.Failure> in
            var plan = TransferPlan(direction: .up, folder: dir, items: [])
            for u in urls {
                switch LocalFiles.item(u) {
                case .success(let i): plan.items.append(i)
                case .failure(let e): return .failure(e)
                }
            }
            plan.number()
            return f.list(dir).flatMap { top in
                var there = ["": Self.sides(top)]
                for i in plan.items where i.isDirectory {
                    guard let t = top.first(where: { $0.name == i.name }), t.isDirectory else { continue }
                    switch f.tree(RemoteFiles.join(dir, t.name)) {
                    case .failure(let e): return .failure(e)
                    case .success(let all):
                        there[i.name] = [:]
                        for (p, file) in all {
                            let (rel, _) = TransferPlan.split(i.name + "/" + p)
                            there[rel, default: [:]][file.name] = Self.side(file)
                            if file.isDirectory { there[i.name + "/" + p] = there[i.name + "/" + p] ?? [:] }
                        }
                    }
                }
                plan.compare { there[$0] }
                return .success(plan)
            }
        }) { [self] r in
            checking -= 1
            switch r {
            case .success(let p): consider(p)
            case .failure(let e): said(Wording.filesCantRead(dir, e, user: user))
            }
        }
    }

    /// Downloads into `folder`, asking about what is there already.
    public func download(_ f: RemoteFile, to folder: URL) {
        let from = whole(f)
        checking += 1
        background(planning, { r -> Result<TransferPlan, RemoteFiles.Failure> in
            Self.item(f, at: from, r).flatMap { item in
                var plan = TransferPlan(direction: .down, folder: folder.path, items: [item])
                plan.number()
                return Self.look(plan).map { .success($0) } ?? .failure(.failed(Wording.filesCantLook(folder.lastPathComponent)))
            }
        }) { [self] r in
            checking -= 1
            switch r {
            case .success(let p): consider(p)
            case .failure(let e): said(Wording.filesCantRead(from, e, user: user))
            }
        }
    }

    /// Downloads to a place picked in a save dialog, which asked already when
    /// something is there.
    public func download(_ f: RemoteFile, as target: URL) {
        let from = whole(f)
        guard !f.isDirectory else { return download(f, to: target) }
        var file = PlannedFile(id: 0, path: target.lastPathComponent, from: from, size: f.size, date: f.date)
        if let t = LocalFiles.side(target) { (file.there, file.choice) = (t, .replace) }
        begin(TransferPlan(direction: .down, folder: target.deletingLastPathComponent().path,
                           items: [PlannedItem(name: file.name, isDirectory: false, folders: [], files: [file])]))
    }

    private static func item(_ f: RemoteFile, at from: String, _ files: RemoteFiles) -> Result<PlannedItem, RemoteFiles.Failure> {
        guard RemoteFiles.isPlainName(f.name) else { return .failure(.failed(Wording.filesBadName)) }
        var real = f
        if f.isLink {
            switch files.stat(from) {
            case .success(let t?): real = t
            case .success(nil): return .failure(.missing)
            case .failure(let e): return .failure(e)
            }
        }
        guard real.isDirectory else {
            return .success(PlannedItem(name: f.name, isDirectory: false, folders: [],
                                        files: [PlannedFile(id: 0, path: f.name, from: from, size: real.size, date: real.date)]))
        }
        return files.tree(from).map { all in
            var i = PlannedItem(name: f.name, isDirectory: true, folders: [f.name], files: [])
            for (p, file) in all {
                let rel = f.name + "/" + p
                if file.isDirectory { i.folders.append(rel) } else if file.isLink { i.links += 1 } else {
                    i.files.append(PlannedFile(id: 0, path: rel, from: RemoteFiles.join(from, p), size: file.size, date: file.date))
                }
            }
            return i
        }
    }

    /// What is in a download's way on this computer.
    private static func look(_ p: TransferPlan) -> TransferPlan? {
        var p = p
        let folder = URL(fileURLWithPath: p.folder)
        guard let top = LocalFiles.contents(folder) else { return nil }
        #if os(macOS)
        let anyCase = true
        #else
        let anyCase = false
        #endif
        p.compare(anyCase: anyCase) { $0.isEmpty ? top : LocalFiles.contents(folder.appendingPathComponent($0)) }
        return p
    }

    private static func side(_ f: RemoteFile) -> FileSide { FileSide(size: f.size, date: f.date, isDirectory: f.isDirectory) }
    private static func sides(_ l: [RemoteFile]) -> [String: FileSide] { Dictionary(l.map { ($0.name, side($0)) }, uniquingKeysWith: { a, _ in a }) }

    // MARK: Asking

    private func consider(_ p: TransferPlan) {
        plans.append(p)
        if plans.count == 1, ask == nil { nextQuestion() }
        onChange()
    }

    private func place(_ p: TransferPlan) -> String {
        p.direction == .up ? server : URL(fileURLWithPath: p.folder).lastPathComponent
    }

    /// First each folder whose name is taken, then all the files together.
    private func nextQuestion() {
        ask = nil
        while ask == nil, let p = plans.first {
            if let i = p.items.indices.first(where: { p.items[$0].there != nil && p.items[$0].isDirectory && !merged.contains($0) }) {
                let it = p.items[i]
                ask = .folder(FolderQuestion(direction: p.direction, place: place(p), name: it.name, second: it.second,
                                             fresh: it.files.count - it.taken.count, taken: it.taken.count, canMerge: it.there?.isDirectory == true))
                return
            }
            let all = p.items.flatMap(\.files), rows = all.filter { $0.there != nil }
            if rows.isEmpty { finishPlan(p) } else {
                ask = .files(TakenQuestion(direction: p.direction, place: place(p), folder: p.direction == .up ? p.folder : computer,
                                           server: server, rows: rows, fresh: all.filter { $0.there == nil }.map(\.name)))
            }
        }
    }

    private func finishPlan(_ p: TransferPlan) {
        plans.removeFirst()
        merged = []
        begin(p)
    }

    /// The folder's answer: into the one that is there, or beside it.
    public func answerFolder(merge: Bool) {
        guard case .folder(let q)? = ask, !plans.isEmpty,
              let i = plans[0].items.indices.first(where: { plans[0].items[$0].name == q.name && plans[0].items[$0].there != nil }) else { return }
        if merge, q.canMerge { merged.insert(i) } else { plans[0].items[i].rename() }
        nextQuestion()
        onChange()
    }

    public func answer(_ rows: [PlannedFile]) {
        guard case .files? = ask, var p = plans.first else { return }
        let choice = Dictionary(rows.map { ($0.id, $0.choice) }, uniquingKeysWith: { a, _ in a })
        for i in p.items.indices {
            for j in p.items[i].files.indices { if let c = choice[p.items[i].files[j].id] { p.items[i].files[j].choice = c } }
        }
        finishPlan(p)
        nextQuestion()
        onChange()
    }

    /// Yes, delete it.
    public func answerDelete() {
        guard case .delete(let q)? = ask, let d = deleting else { return }
        cancel()
        background(browsing, { $0.delete(d.path, isDirectory: d.isDirectory) }) { [self] r in
            if case .failure(let e) = r {
                let why = Wording.filesCantDelete(q, e, user: user)
                read(path) { [self] _ in said(why) }
            } else if path == q.folder { read(path) }
        }
    }

    /// Cancel, for any question: nothing happens.
    public func cancel() {
        guard let a = ask else { return }
        ask = nil
        deleting = nil
        clash = nil
        switch a {
        case .files, .folder:
            if !plans.isEmpty { plans.removeFirst() }
            merged = []
        case .delete, .edited: break
        }
        nextQuestion()
        onChange()
    }

    // MARK: The list

    /// "Transfers", or what went wrong.
    public var transfersTitle: String { Wording.transfersTitle(transfers) }

    public func stop(_ id: Int) {
        guard let j = jobs[id], let i = transfers.firstIndex(where: { $0.id == id }), !transfers[i].isOver else { return }
        j.stop.stop()
        if transfers[i].state == .waiting { set(id, .stopped) }
    }

    public func retry(_ id: Int) {
        guard let j = jobs[id], let t = transfers.first(where: { $0.id == id }), t.canRetry, isConnected else { return }
        if j.taken {
            // Something took the name in the meantime: ask, like the first time.
            transfers.removeAll { $0.id == id }
            jobs[id] = nil
            if j.plan.direction == .up, j.edit == nil {
                return upload(j.plan.items[0].isDirectory ? [URL(fileURLWithPath: j.root)] : j.plan.items[0].files.map { URL(fileURLWithPath: $0.from) }, to: j.plan.folder)
            }
            if j.plan.direction == .down {
                let p = Self.look(j.plan)
                return p.map(consider) ?? said(Wording.filesCantLook(place(j.plan)))
            }
        }
        j.stop = Stopper()
        j.again = true
        set(id, .waiting)
        enqueue(j)
    }

    public func clearFinished() {
        for t in transfers where t.isOver { jobs[t.id] = nil }
        transfers.removeAll(where: \.isOver)
        onChange()
    }

    /// Once everything is over, the list empties by itself. What failed stays:
    /// it may be the only place that says so.
    private func tidySoon() {
        tidies += 1
        let n = tidies
        guard transfers.contains(where: { !$0.hasFailed }), transfers.allSatisfy(\.isOver) else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + tidyAfter) { [weak self] in
            self?.main { [weak self] in
                guard let self, n == tidies else { return }
                if isAtTransfers() { return tidySoon() }
                for t in transfers where !t.hasFailed { jobs[t.id] = nil }
                transfers.removeAll { !$0.hasFailed }
                onChange()
            }
        }
    }

    private func set(_ id: Int, _ s: Transfer.State) {
        guard let i = transfers.firstIndex(where: { $0.id == id }), transfers[i].state != s else { return }
        transfers[i].state = s
        onChange()
    }

    // MARK: Doing it

    private final class Job: @unchecked Sendable {
        let id: Int
        let plan: TransferPlan
        /// The folder on this computer an upload is from.
        var root = ""
        var stop = Stopper()
        var again = false
        /// It failed because the name was taken in the meantime.
        var taken = false
        var done: Set<Int> = []
        /// The path of the edited file this saves.
        var edit: String?
        var force = false
        init(id: Int, plan: TransferPlan) { (self.id, self.plan) = (id, plan) }

        var files: [(file: PlannedFile, target: String)] { plan.items[0].files.compactMap { f in f.target.map { (f, $0) } } }
    }

    /// The connection, for the queues.
    private final class Link: @unchecked Sendable {
        private let lock = NSLock()
        private var now: RemoteFiles?
        private var left: Set<String> = []
        var files: RemoteFiles? {
            get { lock.lock(); defer { lock.unlock() }; return now }
            set { lock.lock(); now = newValue; lock.unlock() }
        }
        /// The temporary files of uploads.
        func add(_ p: String) { lock.lock(); left.insert(p); lock.unlock() }
        func remove(_ p: String) { lock.lock(); left.remove(p); lock.unlock() }
        func isLeft(_ p: String) -> Bool { lock.lock(); defer { lock.unlock() }; return left.contains(p) }
        func takeLeft() -> [String] { lock.lock(); defer { left = []; lock.unlock() }; return left.sorted() }
    }

    private func begin(_ p: TransferPlan) {
        for item in p.items {
            next += 1
            let j = Job(id: next, plan: TransferPlan(direction: p.direction, folder: p.folder, items: [item]))
            j.root = item.isDirectory ? item.root : ""
            guard item.isDirectory || !j.files.isEmpty else { continue }
            let name = item.isDirectory ? item.name : TransferPlan.split(j.files[0].target).name
            add(j, name)
        }
        onChange()
    }

    private func add(_ j: Job, _ name: String) {
        jobs[j.id] = j
        transfers.insert(Transfer(id: j.id, direction: j.plan.direction, name: name, state: .waiting), at: 0)
        enqueue(j)
    }

    private struct Trouble { var why: RemoteFiles.Failure; var detail: String? }

    private func enqueue(_ j: Job) {
        moving.async { [self] in
            guard !j.stop.isStopped else { return }
            guard let f = link.files else {
                return main { [self] in set(j.id, .failed(Wording.transferFailed(.connectionGone, at: nil), nil)) }
            }
            var fraction: Double?
            func follow(_ x: Double?) {
                fraction = x
                main { [self] in if transfers.first(where: { $0.id == j.id })?.isOver == false { set(j.id, .running(x)) } }
            }
            follow(j.files.count > 1 || j.files.contains { $0.file.size > 0 } ? 0 : nil)
            var clashed = false
            let trouble: Trouble?
            if j.edit != nil { (trouble, clashed) = save(j, f, follow) } else if j.plan.direction == .up { trouble = up(j, f, follow) } else { trouble = down(j, f, follow) }
            main { [self] in over(j, trouble, at: fraction, clashed: clashed) }
        }
    }

    private func over(_ j: Job, _ t: Trouble?, at fraction: Double?, clashed: Bool) {
        guard let i = transfers.firstIndex(where: { $0.id == j.id }) else { return }
        if clashed, let p = j.edit {
            transfers.remove(at: i)
            jobs[j.id] = nil
            if ask == nil { ask = .edited(EditedQuestion(name: (p as NSString).lastPathComponent, server: server)); clash = p; tell(Wording.editChanged(j.plan.items[0].name, server: server)) }
        } else if let t {
            j.taken = t.why == .exists
            if j.edit != nil, t.why != .stopped { tell(Wording.editNotSaved(j.plan.items[0].name, server: server)) }
            transfers[i].state = t.why == .stopped ? .stopped : .failed(Wording.transferFailed(t.why, at: fraction), t.detail)
        } else {
            let item = j.plan.items[0]
            if j.plan.direction == .down {
                let top = item.isDirectory ? item.name : j.files[0].target
                transfers[i].local = URL(fileURLWithPath: j.plan.folder).appendingPathComponent(top)
            }
            let replaced = !item.isDirectory && item.files[0].there != nil && item.files[0].choice == .replace
            transfers[i].state = .done(j.edit != nil ? Wording.transferSaved
                : Wording.transferDone(j.plan.direction, place: place(j.plan), replaced: replaced, files: item.isDirectory ? j.files.count : nil, links: item.links))
        }
        onChange()
        if j.plan.direction == .up, isConnected, path == j.plan.folder || path.hasPrefix(j.plan.folder + "/") { read(path) }
    }

    /// Follows the bytes of several files as one.
    private final class Meter {
        let total: Int64
        var before: Int64 = 0
        let tell: (Double?) -> Void
        init(_ sizes: [Int64], _ tell: @escaping (Double?) -> Void) { total = sizes.reduce(0, +); self.tell = tell }
        func now(_ n: Int64) { if total > 0 { tell(min(1, Double(before + n) / Double(total))) } }
        func finished(_ n: Int64) { before += n; now(0) }
    }

    private func up(_ j: Job, _ f: RemoteFiles, _ follow: @escaping (Double?) -> Void) -> Trouble? {
        let item = j.plan.items[0], base = j.plan.folder
        func whole(_ rel: String) -> String { RemoteFiles.join(base, rel) }
        if j.again, item.isDirectory {
            // What got there before it stopped.
            switch f.tree(whole(item.name), stop: j.stop) {
            case .success(let all):
                let there = Dictionary(all.map { (item.name + "/" + $0.path, $0.file) }, uniquingKeysWith: { a, _ in a })
                for (file, target) in j.files where file.there == nil && there[target]?.size == file.size { j.done.insert(file.id) }
            case .failure(.missing): break
            case .failure(let e): return Trouble(why: e, detail: nil)
            }
        }
        let folders = item.folders.filter { !item.known.contains($0) }.map(whole)
        if folders.count == 1 || j.again || (!folders.isEmpty && !succeeds(f.run(folders.map { "mkdir " + RemoteFiles.quote($0) }, stop: j.stop))) {
            for d in folders {
                switch f.makeFolder(d) {
                case .success, .failure(.exists): break
                case .failure(let e): return Trouble(why: e, detail: Wording.filesCantWrite(RemoteFiles.parent(d), e, user: user))
                }
            }
        }
        let todo = j.files.filter { !j.done.contains($0.file.id) }
        let meter = Meter(j.files.map(\.file.size), follow)
        meter.finished(j.files.filter { j.done.contains($0.file.id) }.map(\.file.size).reduce(0, +))
        func trouble(_ e: RemoteFiles.Failure, _ file: PlannedFile, _ target: String, safe: Bool) -> Trouble {
            Trouble(why: e, detail: Wording.uploadTrouble(e, name: item.isDirectory ? item.name : TransferPlan.split(target).name, folder: RemoteFiles.parent(whole(target)), server: server, user: user,
                                                          replacing: file.there != nil && file.choice == .replace, safe: safe,
                                                          done: item.isDirectory ? j.done.count : nil, of: j.files.count))
        }
        // Small new files go together: one sftp for each would be slow.
        var together: [(file: PlannedFile, target: String)] = []
        func flush() -> Trouble? {
            guard !together.isEmpty else { return nil }
            defer { together = [] }
            if together.count > 1 {
                switch f.uploadNew(together.map { (URL(fileURLWithPath: $0.file.from), whole($0.target)) }, stop: j.stop) {
                case .success:
                    for t in together { j.done.insert(t.file.id); meter.finished(t.file.size) }
                    return nil
                case .failure(let e) where e == .stopped || e == .connectionGone: return trouble(e, together[0].file, together[0].target, safe: true)
                case .failure: break
                }
            }
            let some = together.count > 1
            for (file, target) in together {
                switch f.upload(URL(fileURLWithPath: file.from), to: whole(target), replacing: false, stop: j.stop) {
                case .success: break
                // Went in the round above.
                case .failure(.exists) where some && size(f, whole(target)) == file.size: break
                case .failure(let e): return trouble(e, file, target, safe: true)
                }
                j.done.insert(file.id)
                meter.finished(file.size)
            }
            return nil
        }
        var weight: Int64 = 0
        for (file, target) in todo {
            let replacing = file.there != nil && file.choice == .replace
            if item.isDirectory, !replacing, file.size < 1_000_000 {
                together.append((file, target))
                weight += file.size
                if together.count >= 40 || weight > 8_000_000 {
                    if let t = flush() { return t }
                    weight = 0
                }
                continue
            }
            if let t = flush() { return t }
            var at = "", safe = true
            let r = f.upload(URL(fileURLWithPath: file.from), to: whole(target), replacing: replacing, stop: j.stop, at: { [link] p, s in
                (at, safe) = (p, s)
                if s { link.add(p) }
            }, every: { if let n = self.size(f, at) { meter.now(n) } })
            switch r {
            case .success: break
            case .failure(let e):
                // Only a connection that ended leaves it there.
                if e != .connectionGone { link.remove(at) }
                return trouble(e, file, target, safe: safe)
            }
            link.remove(at)
            j.done.insert(file.id)
            meter.finished(file.size)
        }
        return flush()
    }

    private func succeeds<T>(_ r: Result<T, RemoteFiles.Failure>) -> Bool { if case .success = r { return true }; return false }
    private func size(_ f: RemoteFiles, _ p: String) -> Int64? { if case .success(let s?) = f.stat(p) { return s.size }; return nil }

    private func down(_ j: Job, _ f: RemoteFiles, _ follow: @escaping (Double?) -> Void) -> Trouble? {
        let item = j.plan.items[0], base = URL(fileURLWithPath: j.plan.folder)
        let m = FileManager.default
        for d in item.folders {
            do { try m.createDirectory(at: base.appendingPathComponent(d), withIntermediateDirectories: true) } catch {
                return Trouble(why: .notAllowed, detail: Wording.filesCantWriteHere(base.lastPathComponent))
            }
        }
        let meter = Meter(j.files.map(\.file.size), follow)
        for (file, target) in j.files {
            if j.done.contains(file.id) { meter.finished(file.size); continue }
            let to = base.appendingPathComponent(target), dir = to.deletingLastPathComponent()
            let part = dir.appendingPathComponent(".tunnels-download-" + UUID().uuidString.prefix(8).lowercased())
            defer { try? m.removeItem(at: part) }
            let replacing = file.there != nil && file.choice == .replace
            func trouble(_ e: RemoteFiles.Failure) -> Trouble {
                let here = !m.isWritableFile(atPath: dir.path)
                return Trouble(why: here ? .notAllowed : e, detail: here ? Wording.filesCantWriteHere(base.lastPathComponent)
                    : Wording.downloadTrouble(e, name: TransferPlan.split(target).name, place: base.lastPathComponent, user: user, replacing: replacing,
                                              done: item.isDirectory ? j.done.count : nil, of: j.files.count))
            }
            if case .failure(let e) = f.download(file.from, to: part, stop: j.stop, every: { if let s = LocalFiles.side(part) { meter.now(s.size) } }) { return trouble(e) }
            EditCopy.markDownloaded(part)
            // Without `replacing`, nothing that is there is ever touched.
            if !replacing, LocalFiles.side(to) != nil { return trouble(.exists) }
            guard Foundation.rename(part.path, to.path) == 0 else { return trouble(errno == EISDIR || errno == EEXIST ? .exists : .notAllowed) }
            j.done.insert(file.id)
            meter.finished(file.size)
        }
        return nil
    }

    // MARK: Editing

    private struct Edit {
        var local: URL
        var app: String
        /// The server's file as this copy knows it.
        var expected: RemoteFile?
        /// The copy as it was last saved to the server, and last looked at.
        var saved: LocalFiles.Print?
        var seen: LocalFiles.Print?
        var tried: LocalFiles.Print?
    }

    public static let editLimit: Int64 = 5_000_000
    public func canEdit(_ f: RemoteFile) -> Bool { !f.isDirectory && f.size < Self.editLimit }

    /// Opens a copy in the person's editor. Each save goes back to the
    /// server, unless the file there changed: then it asks.
    public func edit(_ f: RemoteFile, app: String, open: @escaping (URL) -> Void) {
        let p = whole(f)
        if let e = edits[p] { return open(e.local) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-edit-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let local = RemoteFiles.localCopy(of: f.name, in: dir) else { return said(Wording.filesBadName) }
        background(browsing, { files -> Result<RemoteFile?, RemoteFiles.Failure> in
            // Looked at before the copy: what changes after it is noticed.
            files.stat(p).flatMap { now in
                if now?.isDirectory == true || (now?.size ?? 0) >= Self.editLimit { return .failure(.failed(Wording.filesTooBigToEdit)) }
                return files.download(p, to: local).flatMap {
                    EditCopy.makeEditable(local) ? .success(now) : .failure(.failed("The downloaded copy can't be opened safely."))
                }
            }
        }) { [self] r in
            switch r {
            case .failure(let e): said(Wording.filesCantRead(p, e, user: user))
            case .success(let now):
                let print = LocalFiles.Print(local)
                edits[p] = Edit(local: local, app: app, expected: now, saved: print, seen: print, tried: nil)
                open(local)
                watchEdits()
                onChange()
            }
        }
    }

    private func watchEdits() {
        guard watch == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.main { [weak self] in self?.lookAtEdits() }
        }
        watch = t
        t.resume()
    }

    /// A copy that changed, and stayed the same for a second, was saved.
    private func lookAtEdits() {
        for (p, e) in edits {
            // While an editor puts a new file in its place, there is none.
            guard let now = LocalFiles.Print(e.local) else { continue }
            edits[p]?.seen = now
            guard isConnected, now == e.seen, now != e.saved, now != e.tried, clash != p else { continue }
            edits[p]?.tried = now
            save(p, force: false)
        }
    }

    private func save(_ p: String, force: Bool) {
        guard let e = edits[p] else { return }
        next += 1
        let name = (p as NSString).lastPathComponent
        let file = PlannedFile(id: 0, path: name, from: e.local.path, size: LocalFiles.side(e.local)?.size ?? 0, date: nil)
        let j = Job(id: next, plan: TransferPlan(direction: .up, folder: RemoteFiles.parent(p), items: [PlannedItem(name: name, isDirectory: false, folders: [], files: [file])]))
        (j.edit, j.force) = (p, force)
        // One line for a file, however often it is saved.
        for t in transfers where t.isOver && jobs[t.id]?.edit == p { jobs[t.id] = nil; transfers.removeAll { $0.id == t.id } }
        add(j, name)
        onChange()
    }

    private func save(_ j: Job, _ f: RemoteFiles, _ follow: (Double?) -> Void) -> (Trouble?, Bool) {
        guard let p = j.edit else { return (nil, false) }
        let done = DispatchSemaphore(value: 0)
        var edit: Edit?
        main { [self] in edit = edits[p]; done.signal() }
        done.wait()
        guard let edit, let print = LocalFiles.Print(edit.local) else { return (Trouble(why: .missing, detail: nil), false) }
        switch f.uploadEdited(edit.local, to: p, expected: edit.expected, force: j.force, stop: j.stop) {
        case .success(true):
            let now = f.stat(p)
            main { [self] in
                if case .success(let s?) = now { edits[p]?.expected = s }
                edits[p]?.saved = print
            }
            return (nil, false)
        case .success(false): return (nil, true)
        case .failure(let e):
            let name = (p as NSString).lastPathComponent
            return (Trouble(why: e, detail: Wording.uploadTrouble(e, name: name, folder: RemoteFiles.parent(p), server: server, user: user, replacing: true, safe: true, done: nil, of: 1)), false)
        }
    }

    /// The server's copy changed: put the person's in its place, or leave it.
    public func answerEdited(replace: Bool) {
        guard case .edited? = ask, let p = clash else { return }
        cancel()
        if replace { save(p, force: true) }
    }
}

extension RemoteFiles {
    /// The folder a shell says it is in, whole: "~/app" under `home`. Nil
    /// when it says nothing, or shortens it ("~/…/src").
    public static func folder(_ said: String?, home: String) -> String? {
        guard let said, !said.contains("…"), !said.contains("...") else { return nil }
        if said.hasPrefix("/") { return said }
        guard home.hasPrefix("/") else { return nil }
        if said == "~" { return home }
        return said.hasPrefix("~/") ? join(home, String(said.dropFirst(2))) : nil
    }
}

/// Files on this computer, as the plan needs them.
enum LocalFiles {
    /// A copy's look: when any of it changes, the copy was written.
    struct Print: Equatable {
        var size: Int64, seconds: Int, nanos: Int, inode: UInt64
        init?(_ u: URL) {
            var st = stat()
            guard lstat(u.path, &st) == 0 else { return nil }
            (size, inode) = (Int64(st.st_size), UInt64(st.st_ino))
            #if os(macOS)
            (seconds, nanos) = (st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec)
            #else
            (seconds, nanos) = (st.st_mtim.tv_sec, st.st_mtim.tv_nsec)
            #endif
        }
    }

    static func side(_ u: URL) -> FileSide? {
        var st = stat()
        guard lstat(u.path, &st) == 0, let p = Print(u) else { return nil }
        // A link is there too, whatever it points to.
        let kind = st.st_mode & S_IFMT
        var isDirectory = kind == S_IFDIR
        if kind == S_IFLNK, stat(u.path, &st) == 0 { isDirectory = st.st_mode & S_IFMT == S_IFDIR }
        return FileSide(size: Int64(st.st_size), date: Date(timeIntervalSince1970: Double(p.seconds)), isDirectory: isDirectory)
    }

    static func contents(_ dir: URL) -> [String: FileSide]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        return Dictionary(names.compactMap { n in side(dir.appendingPathComponent(n)).map { (n, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    /// What was picked to upload: a file, or a folder and all that is in it.
    static func item(_ picked: URL) -> Result<PlannedItem, RemoteFiles.Failure> {
        // Servers write "é" as one letter; a Mac's disk may have it as two.
        let name = picked.lastPathComponent.precomposedStringWithCanonicalMapping
        let u = picked.resolvingSymlinksInPath()
        guard RemoteFiles.isPlainName(name) else { return .failure(.failed(Wording.filesBadName)) }
        guard let s = side(u) else { return .failure(.failed(Wording.filesNotHere(name))) }
        guard s.isDirectory else {
            return .success(PlannedItem(name: name, isDirectory: false, folders: [], files: [PlannedFile(id: 0, path: name, from: u.path, size: s.size, date: s.date)]))
        }
        var item = PlannedItem(name: name, isDirectory: true, folders: [name], files: [])
        item.root = picked.path
        func walk(_ dir: URL, _ rel: String) -> RemoteFiles.Failure? {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return .failed(Wording.filesCantLook(dir.lastPathComponent)) }
            for n in names.sorted() where n != ".DS_Store" {
                let f = dir.appendingPathComponent(n), clean = n.precomposedStringWithCanonicalMapping
                var st = stat()
                guard lstat(f.path, &st) == 0 else { continue }
                guard RemoteFiles.isPlainName(clean) else { return .failed(Wording.filesBadName) }
                switch st.st_mode & S_IFMT {
                case S_IFLNK: item.links += 1
                case S_IFDIR:
                    item.folders.append(rel + "/" + clean)
                    if let e = walk(f, rel + "/" + clean) { return e }
                case S_IFREG:
                    guard let s = side(f) else { continue }
                    item.files.append(PlannedFile(id: 0, path: rel + "/" + clean, from: f.path, size: s.size, date: s.date))
                default: break
                }
                if item.files.count > 20_000 { return .failed(Wording.filesTooMany(20_000)) }
            }
            return nil
        }
        if let e = walk(u, name) { return .failure(e) }
        return .success(item)
    }
}
