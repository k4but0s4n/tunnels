import AppKit
import Security
import SwiftUI
import TunnelsCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// AI in Tunnels: the connected AIs, and the explanations that were asked for.
/// Nothing here reaches an AI before one is connected and the person asks.
@MainActor
final class AIModel: ObservableObject {
    static let shared = AIModel()

    @Published private(set) var settings = AISettings.load()
    /// Signing in, or looking for a program: the word to show meanwhile.
    @Published private(set) var connecting: AIAccount.Kind?
    @Published var connectProblem: String?
    /// "You're using your ChatGPT plan", after the first sign-in.
    @Published var planNotice: AIAccount?
    /// The question that is shown before it is sent.
    @Published var draft: Draft?
    /// What is open in place of a tunnel's details.
    @Published private(set) var talks: [UUID: Talk] = [:]
    /// "Ask" and "Explain these lines…", by session.
    @Published private(set) var shells: [UUID: Shell] = [:] {
        didSet {
            guard shells.count < oldValue.count else { return }
            drafts = drafts.filter { shells[$0.key] != nil }
            inTerminal = inTerminal.filter { shells[$0] != nil }
        }
    }
    /// What is typed in a session's box and not sent. Never in a file.
    var drafts: [UUID: String] = [:]
    /// Counts the follow-ups given back to a session's field, as its draft.
    @Published private(set) var given: [UUID: Int] = [:]
    /// The sessions with "Ask" open whose terminal had the keyboard last.
    private(set) var inTerminal: Set<UUID> = []
    func hasKeyboard(_ tab: TerminalTab, terminal: Bool) {
        guard shells[tab.id] != nil else { return }
        if terminal { inTerminal.insert(tab.id) } else { inTerminal.remove(tab.id) }
    }
    /// The box takes the keyboard when the session comes back.
    func takesKeyboard(_ tab: TerminalTab) -> Bool { shells[tab.id] != nil && !inTerminal.contains(tab.id) }
    /// The sessions that `follow` looks at.
    private var following: Set<UUID> = []
    /// A model on this Mac that can answer, whether it was connected or not.
    @Published private(set) var local: AIAccount?

    /// A question that waits for "Send".
    struct Draft: Identifiable {
        let id = UUID()
        var tunnel: Tunnel
        var report: AIReport
        var account: AIAccount
        var isRequest: Bool { report.facts.request != nil }
    }

    /// The question for one window: the others leave it alone.
    func sheet(where mine: @escaping (Draft) -> Bool) -> Binding<Draft?> {
        Binding(get: { self.draft.flatMap { mine($0) ? $0 : nil } }, set: { new in if new == nil, let d = self.draft, mine(d) { self.draft = nil } })
    }

    /// One explanation, and the questions after it.
    struct Talk {
        enum State { case asking, answer, problem(AIProblem) }
        var state: State = .asking
        var account: AIAccount
        var explain: AIExplain
        var answer: AIAnswer?
        var more: [(question: String, answer: AIAnswer?)] = []
        var date = Date()
        var cancel = AICancel()
    }

    /// What is open beside a session's terminal.
    struct Shell {
        /// A question from Servers waits for the command at the prompt, the
        /// question is being written, the lines are shown before they are
        /// sent, the person says whether something is a password, or chooses
        /// whether it reads the session, or it was asked.
        enum Stage { case starts, asks, shows, doubt, allow, answer }
        var stage: Stage
        var account: AIAccount
        var sentence = ""
        /// What a question from Servers waits for, at the prompt.
        var command: String?
        /// "Ubuntu 24.04", once it is known.
        var server: String?
        /// Selected lines, or the session's; nil before a question.
        var lines: AILines?
        /// A follow-up that waits for that choice.
        var waiting: String?
        /// The saved hosts' passwords, which never go; nil until they are read.
        var known: [String]?
        /// The selected lines as they are, while something in them may be a password.
        var picked: String?
        /// Opened with "Ask", not for selected lines.
        var isAsk = true
        var answer: AIShellAnswer?
        var more: [(question: String, answer: AIShellAnswer?)] = []
        /// The newest follow-up as it goes, until it is answered.
        var asked: String?
        /// It failed or was stopped, and waits for "Try again".
        var isUnanswered: Bool { !busy && stage == .answer && asked != nil && more.last.map { $0.answer == nil } == true }
        /// Shown with the newest answer; and the exact text, before it reads.
        var earlier = false, exact = false
        /// A suggested command that may run, and those that did.
        var watch: CommandWatch?
        var ran: Set<String> = []
        /// The newest answer's command, while it is at the prompt.
        var atPrompt: String?
        /// The last command that can be seen.
        var last: String?
        var busy = false, since = Date()
        var problem: AIProblem?
        var cancel = AICancel()
    }

    nonisolated let engine: AIEngine = {
        let e = AIEngine(secrets: MacSecrets())
        e.builtIn = AppleModel.ask
        return e
    }()

    private var signIn: AICancel?
    /// The models each connected AI offers, once they were asked for.
    @Published private(set) var offered: [String: [AIEngine.Model]] = [:]

    func lookForModels(_ a: AIAccount) {
        guard a.canPickModel, offered[a.id] == nil else { return }
        let engine = self.engine
        Task { if case .success(let m) = await work({ try engine.offered(a) }), !m.isEmpty { offered[a.id] = m } }
    }

    /// The model that answers from now on.
    func use(_ m: AIEngine.Model, for a: AIAccount) {
        change { s in if let i = s.accounts.firstIndex(where: { $0.id == a.id }) { s.accounts[i] = s.accounts[i].with(m) } }
    }

    func change(_ f: (inout AISettings) -> Void) {
        var s = settings
        f(&s)
        s.dropOldReaders()
        guard s != settings else { return }
        settings = s
        // It may no longer read a session: what a command prints there isn't waited for.
        for t in TerminalModel.shared.tabs { if let h = shells[t.id], h.stage == .answer, h.watch != nil, reads(t, h.account) != true { shells[t.id]?.watch = nil } }
        do { try s.save() } catch { AppModel.shared.notice = "The AI settings could not be saved: \(error.localizedDescription)" }
    }

    func setting(_ k: WritableKeyPath<AISettings, Bool>) -> Binding<Bool> {
        Binding(get: { self.settings[keyPath: k] }, set: { v in self.change { $0[keyPath: k] = v } })
    }

    // MARK: Connecting

    func work<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async -> Result<T, AIProblem> {
        await Task.detached { do { return .success(try f()) } catch { return .failure(error as? AIProblem ?? .unclear) } }.value
    }

    private func add(_ a: AIAccount) {
        offered[a.id] = nil
        change { s in
            s.accounts.removeAll { $0.id == a.id || ($0.kind == a.kind && $0.kind != .key) }
            s.accounts.append(a)
        }
    }

    /// OpenAI's page opens in the browser, and comes back to this app.
    func continueWithChatGPT(done: @escaping () -> Void) {
        guard connecting == nil else { return }
        let cancel = AICancel(), before = settings.accounts.first { $0.kind == .chatgpt }, engine = self.engine
        signIn = cancel
        connecting = .chatgpt
        connectProblem = nil
        Task {
            let r = await work { try engine.chatGPT.signIn(again: before, cancel: cancel) { u in DispatchQueue.main.async { NSWorkspace.shared.open(u) } } }
            connecting = nil
            signIn = nil
            switch r {
            case .success(let a):
                add(a)
                NSApp.activate(ignoringOtherApps: true)
                if !settings.sawPlanNotice { planNotice = a }
                done()
            case .failure(.cancelled): break
            case .failure(let p): connectProblem = Wording.AI.problem(p, AIAccount(kind: .chatgpt))
            }
        }
    }

    func stopConnecting() { signIn?.cancel() }

    /// Who is signed in to Grok Build here; nothing is connected yet.
    func findGrok(_ found: @escaping (AIAccount) -> Void) {
        guard connecting == nil else { return }
        connecting = .grok
        connectProblem = nil
        let engine = self.engine
        Task {
            let who = await Task.detached { GrokBuild.find() == nil ? nil : engine.grok.who() }.value
            connecting = nil
            guard let who else { connectProblem = Wording.AI.grokInstall; return }
            guard !who.isEmpty else { connectProblem = Wording.AI.grokSignIn; return }
            found(AIAccount(kind: .grok, email: who.contains("@") ? who : nil))
        }
    }

    func use(_ a: AIAccount) { add(a) }

    /// Apple's model, or the first one Ollama has.
    func lookForLocal(_ found: ((AIAccount?) -> Void)? = nil) {
        let engine = self.engine
        if found != nil { connecting = .apple; connectProblem = nil }
        Task {
            var a: AIAccount?
            if AppleModel.isThere { a = AIAccount(kind: .apple) } else if case .success(let m) = await work({ try engine.models(AIAccount(kind: .ollama)) }), let first = m.first {
                a = AIAccount(kind: .ollama, model: first.id)
            }
            local = a
            guard let found else { return }
            connecting = nil
            if a == nil { connectProblem = AppleModel.why + " " + Wording.AI.ollamaInstall }
            found(a)
        }
    }

    /// Whether a key works, and which models it can use.
    func models(_ a: AIAccount, key: String) async -> Result<[AIEngine.Model], AIProblem> {
        let engine = self.engine
        return await work { try engine.models(a, key: key) }
    }

    /// Nil when it was kept.
    func add(_ a: AIAccount, key: String) -> String? {
        do { try engine.keep(key, for: a) } catch { return Wording.AI.problem(error as? AIProblem ?? .unclear, a) }
        change { $0.accounts.append(a) }
        return nil
    }

    func disconnect(_ a: AIAccount) {
        change { $0.accounts.removeAll { $0.id == a.id } }
        for (id, t) in talks where t.account.id == a.id { close(id) }
        for (id, s) in shells where s.account.id == a.id { s.cancel.cancel(); shells[id] = nil }
        let engine = self.engine
        Task {
            let r = await work { try engine.forget(a) }
            if case .success(false) = r { AppModel.shared.showToast(Wording.AI.signedOutHereOnly) }
            if case .failure(let p) = r { AppModel.shared.notice = Wording.AI.problem(p, a) }
        }
    }

    // MARK: Describe a tunnel

    /// Fills in the form of New tunnel. What it may use is decided by
    /// `AIDescribe`.
    func describe(_ sentence: String, _ a: AIAccount, _ cancel: AICancel) async -> Result<AIDraft, AIProblem> {
        let engine = self.engine, tunnels = AppModel.shared.tunnels
        return await work { try AIDescribe.ask(sentence, engine, a, tunnels: tunnels, cancel: cancel).0 }
    }

    /// Fills in the form of Share a port. What it may use is decided by
    /// `AIShare`; the names of the servers stay here.
    func describeShare(_ sentence: String, _ a: AIAccount, servers: [String], times: [TimeInterval], _ cancel: AICancel) async -> Result<AIShareDraft, AIProblem> {
        let engine = self.engine, own = Set(AppModel.shared.tunnels.flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) })
        return await work { try AIShare.ask(sentence, engine, a, running: LocalServer.filter(LocalServer.scan(), excluding: own), servers: servers, times: times, cancel: cancel).0 }
    }

    /// The AI that answers first from now on.
    func prefer(_ a: AIAccount) {
        guard let i = settings.accounts.firstIndex(where: { $0.id == a.id }), i > 0 else { return }
        change { s in s.accounts.insert(s.accounts.remove(at: i), at: 0) }
    }

    // MARK: Explain

    var canExplain: Bool { settings.canExplain }

    func facts(_ t: Tunnel) -> AIReport.Facts { AIReport.Facts(AppModel.shared.manager.details(t)) }

    /// "Explain this": what is sent is shown first, unless it stays here or
    /// the person turned that off.
    func explain(_ t: Tunnel) {
        guard canExplain, let a = settings.accounts.first else { return }
        MainNav.shared.tunnel = t.id
        AppModel.shared.show(.main(.tunnels))
        let names = settings.replaceNames, ask = settings.showsFirst(a)
        let facts = self.facts(t), all = AppModel.shared.tunnels
        Task {
            // Reads the versions of macOS and ssh, which starts a program.
            let report = await Task.detached { AIReport(facts, tunnels: all, replaceNames: names, environment: .current(appVersion: Self.version)) }.value
            if ask { draft = Draft(tunnel: t, report: report, account: a) } else { start(t.id, report, a) }
        }
    }

    /// For a computer that uses this Mac, on the Connect page.
    func explain(_ m: ConnectStatus) {
        let out = OutgoingModel.shared
        guard canExplain, let a = settings.accounts.first, let saved = out.saved[m.id] else { return }
        out.picked = m.id
        IncomingModel.shared.picked = nil
        let names = settings.replaceNames, ask = settings.showsFirst(a), all = AppModel.shared.tunnels
        var now = m
        now.log = out.log(m.id)
        let facts = AIReport.Facts(now, saved)
        Task {
            let report = await Task.detached { AIReport(facts, tunnels: all, replaceNames: names, environment: .current(appVersion: Self.version)) }.value
            if ask { draft = Draft(tunnel: facts.tunnel, report: report, account: a) } else { start(m.id, report, a) }
        }
    }

    /// For one request to a shared link. `id` is the explanation's own: a
    /// link can have many.
    func explain(_ e: ShareInspector.Exchange, share: Tunnel, as id: UUID) {
        guard settings.canExplainRequests, let a = settings.accounts.first else { return }
        var t = share
        (t.id, t.name) = (id, SafeText.line("\(e.method) \(e.path)", limit: 60))
        let report = AIReport(e, share: t)
        if settings.showsFirst(a) { draft = Draft(tunnel: t, report: report, account: a) } else { start(id, report, a) }
    }

    nonisolated static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? TunnelsVersion.string }

    /// "Send". The AI that was picked comes first the next time.
    func send(_ d: Draft) {
        draft = nil
        if let i = settings.accounts.firstIndex(where: { $0.id == d.account.id }) {
            change { s in s.accounts.remove(at: i); s.accounts.insert(d.account, at: 0) }
        }
        start(d.tunnel.id, d.report, d.account)
    }

    func start(_ id: UUID, _ report: AIReport, _ a: AIAccount) {
        talks[id]?.cancel.cancel()
        talks[id] = Talk(account: a, explain: AIExplain(report))
        run(id, nil)
    }

    /// The same question again, also to another AI.
    func again(_ id: UUID, with a: AIAccount? = nil) {
        guard let t = talks[id] else { return }
        let a = a ?? t.account
        let f = t.explain.report.facts
        if settings.showsAgain(t.account, a), let tunnel = f.computer != nil || f.request != nil ? f.tunnel : AppModel.shared.tunnels.first(where: { $0.id == id }) {
            draft = Draft(tunnel: tunnel, report: t.explain.report, account: a)
            return
        }
        prefer(a)
        start(id, t.explain.report, a)
    }

    func followUp(_ id: UUID, _ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, case .answer? = talks[id]?.state else { return }
        talks[id]?.more.append((q, nil))
        talks[id]?.state = .asking
        run(id, q)
    }

    private func run(_ id: UUID, _ question: String?) {
        guard let t = talks[id] else { return }
        let engine = self.engine
        Task {
            let r = await work { () -> (AIAccount, AIExplain, AIAnswer) in
                var e = t.explain
                let who = try engine.ready(t.account)
                let a = try e.ask(engine, who, followUp: question, cancel: t.cancel)
                return (who, e, a)
            }
            // Closed, or asked again meanwhile.
            guard let now = talks[id], now.cancel === t.cancel else { return }
            switch r {
            case .success(let (who, e, a)):
                talks[id]?.account = who
                talks[id]?.explain = e
                if question == nil { talks[id]?.answer = a } else { talks[id]?.more[now.more.count - 1].answer = a }
                talks[id]?.state = .answer
                talks[id]?.date = Date()
                AccessibilityNotification.Announcement(question == nil ? a.title : a.cause).post()
            case .failure(let p):
                if case .limitReached = p { lookForLocal() }
                talks[id]?.state = .problem(p)
            }
        }
    }

    /// Stops a question. What was answered before stays.
    func stop(_ id: UUID) {
        guard let t = talks[id] else { return }
        t.cancel.cancel()
        guard t.answer != nil else { talks[id] = nil; return }
        talks[id]?.cancel = AICancel()
        talks[id]?.more.removeAll { $0.answer == nil }
        talks[id]?.state = .answer
    }

    func close(_ id: UUID) {
        talks[id]?.cancel.cancel()
        talks[id] = nil
    }

    // MARK: In a session

    /// "Ask": opens the box for a sentence.
    /// `question`: one from Servers. It goes when `command`, which is put at
    /// the prompt, was run by the person and has ended. Nothing goes before.
    func openShell(_ tab: TerminalTab, question: String? = nil, after command: String? = nil) {
        guard settings.canUseTerminal, let a = settings.accounts.first else { return }
        shells[tab.id]?.cancel.cancel()
        var new = Shell(stage: .asks, account: a, server: tab.serverKind)
        if let question, let command { (new.stage, new.sentence, new.command) = (.starts, question, command) }
        drafts[tab.id] = nil
        shells[tab.id] = new
        // Return has to get to the command in the terminal.
        hasKeyboard(tab, terminal: new.stage == .starts)
        follow(tab)
        learn(tab) {}
        guard tab.serverKind == nil, let cp = tab.controlPath else { return }
        // Over the session's own connection: no login.
        let r = RemoteScript(tunnel: tab.host.server, controlPath: cp, builder: SSHCommandBuilder(controlDirectory: AppPaths.controlDirectory))
        Task {
            guard let kind = await Task.detached(operation: { AITerminal.kind(r.run(AITerminal.kindScript)) }).value else { return }
            tab.serverKind = kind
            if let s = shells[tab.id]?.stage, [.starts, .asks].contains(s) { shells[tab.id]?.server = kind }
        }
    }

    func closeShell(_ tab: TerminalTab) {
        guard let s = shells.removeValue(forKey: tab.id) else { return }
        s.cancel.cancel()
        // The keyboard goes back to where the box took it from.
        if let v = tab.pane, let w = v.window, w.isKeyWindow { DispatchQueue.main.async { w.makeFirstResponder(v) } }
    }

    /// Another AI or model, before it is asked.
    func setShell(_ tab: TerminalTab, _ a: AIAccount) {
        shells[tab.id]?.account = a
        if let s = shells[tab.id], [.allow, .doubt].contains(s.stage), s.picked == nil { begin(tab, s.waiting) }
        change { s in if let i = s.accounts.firstIndex(where: { $0.id == a.id }) { s.accounts[i] = a } }
        prefer(a)
    }

    func showEarlier(_ tab: TerminalTab) { shells[tab.id]?.earlier.toggle() }
    func showExact(_ tab: TerminalTab) { shells[tab.id]?.exact.toggle() }

    // MARK: Following the session

    /// While the panel is open: which command ran last, and whether a
    /// suggested one has ended. Nothing is sent for the first.
    private func follow(_ tab: TerminalTab) {
        look(tab)
        guard following.insert(tab.id).inserted else { return }
        let id = tab.id
        Task { [weak tab] in
            while shells[id] != nil, let t = tab {
                look(t)
                try? await Task.sleep(for: .milliseconds(500))
            }
            following.remove(id)
        }
    }

    private func look(_ tab: TerminalTab) {
        guard let s = shells[tab.id], let pane = tab.pane else { return }
        let line = pane.lineToCursor, full = pane.getTerminal().isCurrentBufferAlternate
        if !full, let last = ShellPrompt(line)?.last(in: pane.lastRows), last != s.last { shells[tab.id]?.last = last }
        if !full { watchStart(tab, pane.wholeLine) }
        let c = (s.more.last { $0.answer != nil }?.answer ?? s.answer)?.commands.first?.text
        let there = full ? nil : c.flatMap { PromptPut.isThere($0, line: line, after: pane.lineAfterCursor) || pane.lastPut.map { l in l.command == c && l.isOnItsWay(Date()) } == true ? $0 : nil }
        if there != shells[tab.id]?.atPrompt { shells[tab.id]?.atPrompt = there }
        guard var w = shells[tab.id]?.watch, w.ran else { return }
        let ended = w.ended(line, full: full)
        if w != shells[tab.id]?.watch { shells[tab.id]?.watch = w }
        if ended { readResult(tab) }
    }

    /// The command of a question from Servers, once it shows at the prompt.
    private func watchStart(_ tab: TerminalTab, _ line: String) {
        guard let s = shells[tab.id], s.stage == .starts, s.watch == nil, let c = s.command, line.contains(c) else { return }
        shells[tab.id]?.watch = CommandWatch(c, line: line)
    }

    /// Return goes to a session. Before it does: the line is still what the
    /// person saw.
    func pressedReturn(in pane: TunnelsTerminalView) {
        guard let tab = TerminalModel.shared.tabs.first(where: { $0.pane === pane }), shells[tab.id] != nil else { return }
        // Pressed before the next look at it.
        let line = pane.wholeLine
        watchStart(tab, line)
        guard var w = shells[tab.id]?.watch, !w.ran else { return }
        w.pressedReturn(line)
        if w.ran { shells[tab.id]?.watch = w }
    }

    /// A command from an answer: its output is read when it ends, if this AI
    /// may read the session.
    func putCommand(_ tab: TerminalTab, _ c: AIShellAnswer.Command) {
        guard let before = TerminalModel.shared.put(c.command, in: tab) else { return }
        if shells[tab.id] != nil { shells[tab.id]?.atPrompt = c.text }
        // Pressed again: what waits for its result goes on waiting.
        if let w = shells[tab.id]?.watch, w.command == c.text, !w.ran { return }
        watch(tab, CommandWatch(c.text, line: before))
    }

    func copyCommand(_ tab: TerminalTab, _ c: AIShellAnswer.Command) {
        AppModel.shared.copy(c.text, toast: "Copied")
        watch(tab, CommandWatch(c.text, line: tab.pane?.lineToCursor ?? ""))
    }

    private func watch(_ tab: TerminalTab, _ w: CommandWatch?) {
        guard let s = shells[tab.id], reads(tab, s.account) == true else { return }
        shells[tab.id]?.watch = w
    }

    /// Goes on with what it printed.
    func readResult(_ tab: TerminalTab) {
        // The question from Servers goes now, or the choice whether it reads.
        if let s = shells[tab.id], s.stage == .starts, let w = s.watch {
            shells[tab.id]?.watch = nil
            shells[tab.id]?.ran.insert(w.command)
            // Shut to AI meanwhile: only the person sends it.
            guard reads(tab, s.account) != false else { shells[tab.id]?.stage = .asks; return }
            return askShell(tab, s.sentence)
        }
        guard let s = shells[tab.id], let w = s.watch, reads(tab, s.account) == true, !s.busy, s.answer != nil else { return }
        shells[tab.id]?.watch = nil
        shells[tab.id]?.ran.insert(w.command)
        add(tab, Wording.AI.after(w.command), AITerminal.ran(w.command))
    }

    // MARK: Asking

    func editLines(_ tab: TerminalTab, _ text: String) { shells[tab.id]?.lines?.text = text }

    func askShell(_ tab: TerminalTab, _ sentence: String) {
        let q = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, shells[tab.id] != nil else { return }
        drafts[tab.id] = nil
        shells[tab.id]?.sentence = q
        shells[tab.id]?.lines = nil
        begin(tab, nil)
    }

    /// Whether this AI reads the session; nil: not asked yet.
    func reads(_ tab: TerminalTab, _ a: AIAccount) -> Bool? { settings.reads(a, tab.aiReads, never: Self.never(tab)) }
    /// No AI reads this host.
    static func never(_ tab: TerminalTab) -> Bool { tab.host.neverAI(HostsModel.shared.hosts) }

    /// The saved hosts' passwords, read once, away from the window.
    private func learn(_ tab: TerminalTab, _ then: @escaping () -> Void) {
        guard let s = shells[tab.id] else { return }
        if s.known != nil { return then() }
        Task {
            let k = await Self.passwords()
            // Closed, or asked otherwise meanwhile.
            guard shells[tab.id]?.cancel === s.cancel else { return }
            shells[tab.id]?.known = k
            then()
        }
    }
    static func passwords() async -> [String] {
        await Task.detached { SavedHostStore().passwordAccounts().compactMap(TerminalKeychain.read) }.value
    }

    /// Takes the session as it is now with the question or the follow-up, when
    /// this AI may read it. The first time the person sees it and chooses.
    private func begin(_ tab: TerminalTab, _ followUp: String?) {
        guard let s = shells[tab.id] else { return }
        guard s.known != nil else { return learn(tab) { [self] in begin(tab, followUp) } }
        let reads = reads(tab, s.account), text = tab.pane?.recentText ?? ""
        attach(tab, reads == false ? "" : text, followUp, reads == false ? nil : tab.commands.now(tab))
        if reads != false, shells[tab.id]?.lines?.doubts.isEmpty == false {
            shells[tab.id]?.stage = .doubt
            shells[tab.id]?.waiting = followUp
            TerminalModel.shared.note(.needsYou, tab.id)
            return
        }
        guard reads == nil, shells[tab.id]?.lines?.seesNothing == false else { return runShell(tab.id, followUp) }
        shells[tab.id]?.stage = .allow
        shells[tab.id]?.waiting = followUp
        TerminalModel.shared.note(.needsYou, tab.id)
    }

    private func attach(_ tab: TerminalTab, _ text: String, _ followUp: String?, _ memory: SessionMemory?) {
        guard let s = shells[tab.id] else { return }
        let prompt = tab.pane?.lineToCursor ?? "", known = (s.known ?? []) + tab.aiHides
        if followUp != nil {
            shells[tab.id]?.lines?.look(text, prompt: prompt, small: s.account.isLocal, known: known, fine: tab.aiFine, today: Date(), memory: memory)
        } else {
            shells[tab.id]?.lines = AILines(session: text, asked: s.sentence, server: s.server, on: tab.host, tunnels: AppModel.shared.tunnels, prompt: prompt, replaceNames: settings.replaceNames, small: s.account.isLocal, known: known, fine: tab.aiFine, today: Date(), memory: memory)
        }
    }

    /// Whether what looked like a password is one. Then it goes on.
    func settle(_ tab: TerminalTab, hide: Bool) {
        guard let s = shells[tab.id], s.stage == .doubt, let d = s.lines?.doubts else { return }
        if hide { tab.aiHides += d } else { tab.aiFine.formUnion(d) }
        if linesAreKept(tab) { return }
        if let p = s.picked { return explainLines(p, in: tab) }
        begin(tab, s.waiting)
    }

    /// The answer in a session. Yes counts for all sessions and for Servers, no
    /// for this session. What was shown is what goes.
    func allowReading(_ tab: TerminalTab, _ yes: Bool) {
        guard let s = shells[tab.id], s.stage == .allow else { return }
        // The host may have been shut to AI while this was asked.
        let yes = yes && !Self.never(tab)
        tab.aiReads[s.account.id] = yes ? nil : false
        if yes {
            change { $0.setReads(s.account, true) }
            // Disconnected meanwhile: nothing goes.
            guard reads(tab, s.account) == true else { return cancelReading(tab) }
        }
        shells[tab.id]?.exact = false
        if !yes { attach(tab, "", s.waiting, nil) }
        shells[tab.id]?.waiting = nil
        runShell(tab.id, s.waiting)
    }

    /// "Stop" and "Let it" beside the question.
    func setReading(_ tab: TerminalTab, _ yes: Bool) {
        guard let s = shells[tab.id] else { return }
        // Let it: unless it may read all sessions, the next question asks first.
        tab.aiReads[s.account.id] = yes ? nil : false
        shells[tab.id]?.watch = nil
        objectWillChange.send()
    }

    /// Back from that choice, with nothing sent.
    func cancelReading(_ tab: TerminalTab) {
        guard let s = shells[tab.id], s.stage == .allow || s.stage == .doubt else { return }
        if !s.isAsk, s.answer == nil { return closeShell(tab) }
        shells[tab.id]?.waiting = nil
        shells[tab.id]?.exact = false
        if s.answer == nil { drafts[tab.id] = nil; shells[tab.id]?.stage = .asks; return }
        shells[tab.id]?.stage = .answer
        giveBack(tab)
    }

    /// "Explain these lines…": they are shown first, by the same rule as a
    /// report about a tunnel.
    func explainLines(_ selected: String, in tab: TerminalTab) {
        guard settings.canUseTerminal, !Self.never(tab), let a = settings.accounts.first else { return }
        let prompt = tab.pane?.lineToCursor ?? ""
        Task {
            let known = await Self.passwords()
            let lines = AILines(ServerSays.copied(selected), on: tab.host, tunnels: AppModel.shared.tunnels, prompt: prompt, replaceNames: settings.replaceNames, known: known + tab.aiHides, fine: tab.aiFine)
            guard !lines.isEmpty, !Self.never(tab), TerminalModel.shared.tabs.contains(where: { $0 === tab }) else { return }
            let sure = lines.doubts.isEmpty
            shells[tab.id]?.cancel.cancel()
            drafts[tab.id] = nil
            shells[tab.id] = Shell(stage: sure ? .shows : .doubt, account: a, lines: lines, known: known, picked: sure ? nil : selected, isAsk: false)
            hasKeyboard(tab, terminal: false)
            follow(tab)
            if sure, !settings.showsFirst(a) { runShell(tab.id) }
        }
    }

    func sendLines(_ tab: TerminalTab) {
        guard !linesAreKept(tab) else { return }
        if shells[tab.id]?.lines?.isEmpty == false { runShell(tab.id) }
    }

    /// Selected lines of a host that was shut to AI meanwhile: they stay here.
    private func linesAreKept(_ tab: TerminalTab) -> Bool {
        guard let s = shells[tab.id], !s.isAsk, Self.never(tab) else { return false }
        closeShell(tab)
        AppModel.shared.showToast(Wording.AI.readsNever)
        return true
    }

    /// The same question again, also to another AI.
    func againShell(_ tab: TerminalTab, with a: AIAccount? = nil) {
        guard !linesAreKept(tab), let s = shells[tab.id] else { return }
        let a = a ?? s.account
        s.cancel.cancel()
        var new = Shell(stage: .answer, account: a, sentence: s.sentence, server: s.server)
        (new.isAsk, new.last, new.known) = (s.isAsk, s.last, s.known)
        if !s.isAsk { new.lines = s.lines?.fresh }
        if !s.isAsk, settings.showsAgain(s.account, a) { new.stage = .shows }
        prefer(a)
        shells[tab.id] = new
        if s.isAsk { begin(tab, nil) } else if new.stage == .answer { runShell(tab.id) }
    }

    func followUpShell(_ tab: TerminalTab, _ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let s = shells[tab.id], s.answer != nil, !s.busy else { return }
        drafts[tab.id] = nil
        shells[tab.id]?.watch = nil
        add(tab, q, q)
    }

    /// One more turn. One that got no answer goes: it was never part of what
    /// the AI is told was said.
    private func add(_ tab: TerminalTab, _ question: String, _ words: String) {
        shells[tab.id]?.more.removeAll { $0.answer == nil }
        shells[tab.id]?.more.append((question, nil))
        shells[tab.id]?.asked = words
        shells[tab.id]?.problem = nil
        begin(tab, words)
    }

    /// "Try again" under a follow-up without an answer: with the session as it
    /// is now, and what has to be asked first is asked again.
    func tryAgain(_ tab: TerminalTab) {
        guard !linesAreKept(tab), let s = shells[tab.id], s.isUnanswered, let words = s.asked else { return }
        shells[tab.id]?.problem = nil
        begin(tab, words)
    }

    /// The words of a follow-up that was stopped, unless something else is
    /// being typed. A command's result has none of the person's.
    private func giveBack(_ tab: TerminalTab) {
        guard let s = shells[tab.id], let words = s.asked, s.more.last?.question == words, drafts[tab.id]?.isEmpty != false else { return }
        drafts[tab.id] = words
        given[tab.id, default: 0] += 1
    }

    private func runShell(_ id: UUID, _ followUp: String? = nil) {
        guard var s = shells[id], !s.busy else { return }
        (s.stage, s.busy, s.since, s.problem, s.cancel) = (.answer, true, Date(), nil, AICancel())
        shells[id] = s
        let engine = self.engine, asked = s
        Task {
            let r = await work { () -> (AIAccount, AILines?, AIShellAnswer) in
                guard var lines = asked.lines else { throw AIProblem.unclear }
                let who = try engine.ready(asked.account)
                let a = try lines.ask(engine, who, followUp: followUp, cancel: asked.cancel)
                return (who, lines, a)
            }
            // Closed, stopped, or asked again meanwhile.
            guard let now = shells[id], now.cancel === asked.cancel else { return }
            shells[id]?.busy = false
            if case .success = r { TerminalModel.shared.note(.done, id) } else { TerminalModel.shared.note(.needsYou, id) }
            switch r {
            case .success(let (who, lines, a)):
                shells[id]?.account = who
                shells[id]?.lines = lines
                shells[id]?.asked = nil
                if followUp == nil { shells[id]?.answer = a } else { shells[id]?.more[now.more.count - 1].answer = a }
                AccessibilityNotification.Announcement(a.title.isEmpty ? a.text : a.title).post()
            case .failure(let p):
                shells[id]?.problem = p
            }
        }
    }

    /// Stops a question. What was answered before stays, and so does a follow-up.
    func stopShell(_ tab: TerminalTab) {
        guard let s = shells[tab.id] else { return }
        s.cancel.cancel()
        shells[tab.id]?.busy = false
        shells[tab.id]?.cancel = AICancel()
        if s.answer != nil { giveBack(tab) } else { drafts[tab.id] = nil; shells[tab.id]?.stage = s.isAsk ? .asks : .shows }
    }

    /// `tunnels explain`, which asks this app. On the socket's own thread.
    nonisolated static func command(_ r: ControlRequest, _ manager: TunnelManager, _ engine: AIEngine) -> ControlResponse {
        let g = manager.handle(ControlRequest(command: "get", name: r.name))
        guard let d = g.details else { return g }
        return AIExplain.run(d, tunnels: manager.tunnels, settings: .load(), engine: engine, environment: .current(appVersion: version), show: r.show == true)
    }
}

/// Keys and sign-ins, in the Keychain: this Mac only, and only this app.
struct MacSecrets: AISecrets {
    static let service = "io.github.k4but0s4n.Tunnels.AI"

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: account]
    }
    private func check(_ s: OSStatus) throws {
        guard s == errSecSuccess else { throw AIProblem.keyring(SecCopyErrorMessageString(s, nil) as String? ?? "error \(s)") }
    }

    func load(_ account: String) throws -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        if s == errSecItemNotFound { return nil }
        try check(s)
        return (out as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    func save(_ secret: String, _ account: String) throws {
        let data = Data(secret.utf8)
        let s = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard s == errSecItemNotFound else { return try check(s) }
        var q = query(account)
        q[kSecValueData as String] = data
        q[kSecAttrLabel as String] = "Tunnels: AI"
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        try check(SecItemAdd(q as CFDictionary, nil))
    }

    func forget(_ account: String) throws {
        let s = SecItemDelete(query(account) as CFDictionary)
        if s != errSecItemNotFound { try check(s) }
    }
}

/// Apple's model on this Mac (macOS 26 and later, with Apple Intelligence on).
enum AppleModel {
    static var isThere: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return SystemLanguageModel.default.availability == .available }
        #endif
        return false
    }

    static var why: String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .unavailable(let r) = SystemLanguageModel.default.availability {
            switch r {
            case .appleIntelligenceNotEnabled: return "Apple’s model is off: turn on Apple Intelligence in System Settings."
            case .modelNotReady: return "Apple’s model is still being downloaded."
            default: return "This Mac doesn’t have Apple’s model."
            }
        }
        #endif
        return "Apple’s model needs macOS 26 and Apple Intelligence."
    }

    /// Blocks until it has answered.
    static let ask: AIBuiltIn = { q, cancel in
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard isThere else { throw AIProblem.notInstalled }
            let done = DispatchSemaphore(value: 0), out = Result2()
            let task = Task.detached {
                do {
                    let s = LanguageModelSession(instructions: q.instructions)
                    // What was said before is one text: its window is small.
                    let text = q.messages.map { ($0.fromPerson ? "" : "Your earlier answer:\n") + $0.text }.joined(separator: "\n\n---\n\n")
                    let options = GenerationOptions(temperature: q.again ? 0.5 : 0, maximumResponseTokens: 600)
                    switch q.wants {
                    case .answer: out.set(.success(try await s.respond(to: text, generating: Explained.self, options: options).content.json))
                    case .draft: out.set(.success(try await s.respond(to: text, generating: Described.self, options: options).content.json))
                    // Never offered to look something up: its window is small.
                    case .shell, .session: out.set(.success(try await s.respond(to: text, generating: Commands.self, options: options).content.json))
                    case .share: out.set(.success(try await s.respond(to: text, generating: Shared.self, options: options).content.json))
                    }
                } catch let e as LanguageModelSession.GenerationError {
                    switch e {
                    case .guardrailViolation, .refusal: out.set(.failure(.declined))
                    case .rateLimited, .concurrentRequests: out.set(.failure(.busy))
                    case .assetsUnavailable: out.set(.failure(.notInstalled))
                    default: out.set(.failure(.unclear))
                    }
                } catch { out.set(.failure(.unclear)) }
                done.signal()
            }
            cancel?.onCancel { task.cancel(); out.set(.failure(.cancelled)); done.signal() }
            guard done.wait(timeout: .now() + 120) == .success else { task.cancel(); throw AIProblem.slow(2) }
            return try out.get()
        }
        #endif
        throw AIProblem.notInstalled
    }

    /// The first result counts.
    private final class Result2: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<String, AIProblem>?
        func set(_ r: Result<String, AIProblem>) { lock.lock(); if value == nil { value = r }; lock.unlock() }
        func get() throws -> String { lock.lock(); defer { lock.unlock() }; return try (value ?? .failure(.unclear)).get() }
    }
}

#if canImport(FoundationModels)
/// The shape of an answer, which this model can't leave.
@available(macOS 26.0, *)
@Generable
private struct Explained {
    @Generable
    struct Step {
        @Guide(description: "one short sentence that tells the person what to check or change, not the name of a button")
        var text: String
        @Guide(description: "the button in your list that does what the sentence says, or none")
        var button: String
        @Guide(description: "only with the button command: one short command that looks at something on the server; else empty")
        var command: String
    }
    @Guide(description: "the one log line that reports the error, copied exactly without its time, or empty")
    var evidence: String
    @Guide(description: "one or two short sentences: what that line says is wrong, in plain words, and nothing that the report does not show")
    var cause: String
    @Guide(description: "at most 8 words that say what failed")
    var title: String
    @Guide(description: "what to try, the most useful first", .count(1...3))
    var steps: [Step]

    var json: String {
        let o: [String: Any] = ["title": title, "cause": cause, "evidence": evidence, "steps": steps.map { ["text": $0.text, "button": $0.button, "command": $0.command] }]
        return (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// Words, and commands for a session.
@available(macOS 26.0, *)
@Generable
private struct Commands {
    @Generable
    struct One {
        @Guide(description: "one plain line for a shell on the server, without variables or placeholders")
        var command: String
        @Guide(description: "at most 8 words that say what the command does or shows")
        var does: String
    }
    @Guide(description: "a short title, as the instructions say")
    var title: String
    @Guide(description: "one to three short, plain sentences, or empty where the instructions say so")
    var text: String
    @Guide(description: "the commands, the one that only looks first", .maximumCount(3))
    var commands: [One]

    var json: String {
        let o: [String: Any] = ["title": title, "text": text, "commands": commands.map { ["command": $0.command, "does": $0.does] }]
        return (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// The parts of a shared link that was described.
@available(macOS 26.0, *)
@Generable
private struct Shared {
    @Guide(description: "the port on this computer: from the sentence, or of the one under Running here that it means, or 0")
    var port: Int
    @Guide(description: "relay only if the sentence asks for the free relay, server if it asks for the person's own server or names one, else none", .anyOf(["server", "relay", "none"]))
    var through: String
    @Guide(description: "the server's name exactly as it is in the sentence, or empty")
    var server: String
    @Guide(description: "true only if the sentence asks for a password")
    var password: Bool
    @Guide(description: "how long it stays shared, in minutes; -1 if until the person stops it; 0 if the sentence says nothing about time")
    var minutes: Int

    var json: String {
        let o: [String: Any] = ["port": port, "through": through, "server": server, "password": password, "minutes": minutes]
        return (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// The parts of a tunnel that was described.
@available(macOS 26.0, *)
@Generable
private struct Described {
    @Guide(description: "forward to reach something on the server, reverse when the server should reach this computer, socks for a proxy", .anyOf(["forward", "reverse", "socks"]))
    var kind: String
    @Guide(description: "a short name for the tunnel, at most 4 words")
    var name: String
    @Guide(description: "the server to log in to: a name from Known servers, or as written in the sentence, or empty")
    var server: String
    @Guide(description: "the jump host or bastion to go through, or empty")
    var through: String
    @Guide(description: "the user name to log in with, or empty")
    var user: String
    @Guide(description: "the port of SSH itself if the sentence gives it, or 0")
    var sshPort: Int
    @Guide(description: "the service's address if it is on another machine than the server, or empty")
    var target: String
    @Guide(description: "the service's port on the server's side, or 0")
    var there: Int
    @Guide(description: "the port on this computer if the sentence gives one, or 0")
    var here: Int

    var json: String {
        let o: [String: Any] = ["kind": kind, "name": name, "server": server, "through": through, "user": user, "sshPort": sshPort, "target": target, "there": there, "here": here]
        return (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
#endif
