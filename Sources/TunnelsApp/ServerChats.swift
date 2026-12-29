import AppKit
import SwiftUI
import TunnelsCore

/// Ask on the Servers page: a question about one server, in its panel. It goes
/// the way a session's question does (`AILines`), with what Tunnels read from
/// the server in place of the session. Nothing goes before the person saw it
/// and allowed it, and nothing is saved.
@MainActor
final class ServerChats: ObservableObject {
    static let shared = ServerChats()

    /// The server a question is about, as its panel shows it.
    struct About {
        let key: ServerKey
        /// Its Terminal host; none for a machine that only Proxmox knows.
        let host: HostList.Host?
        var item: ProxmoxReading.Item?
        let health: ServerHealth
        let kind: ProxmoxReading.Item.Kind?
        let trend: HealthBook.Trend?
        let readAt: Date?

        var text: String { ServerReadings.text(health, kind: kind, trend: trend, readAt: readAt) }
        /// A host that is no longer there, or got a flag since, counts as now.
        @MainActor var never: Bool {
            if let item, host == nil, let h = item.host(in: TerminalModel.shared.allHosts().all) { return h.neverAI(HostsModel.shared.hosts) }
            return host?.neverAI(HostsModel.shared.hosts) == true
        }
    }

    struct Chat {
        enum Stage { case asks, allow, answer }
        var stage = Stage.asks
        var account: AIAccount
        var host: HostList.Host?
        var question = ""
        var lines: AILines?
        var answer: AIShellAnswer?
        var more: [(question: String, answer: AIShellAnswer?)] = []
        var earlier = false, busy = false
        var problem: AIProblem?
        var cancel = AICancel()
        /// Back in the panel, with the chat kept until you quit.
        var isOpen = true
        var last: String { more.last?.question ?? question }
    }

    @Published private(set) var chats: [ServerKey: Chat] = [:]
    /// The AIs that may see a server's readings, until you quit.
    private var allowed: [ServerKey: Set<String>] = [:]
    private var ai: AIModel { .shared }

    func chat(_ k: ServerKey) -> Chat? { chats[k].flatMap { $0.isOpen && ai.settings.canUseTerminal ? $0 : nil } }

    func open(_ a: About) {
        guard ai.settings.canUseTerminal, !a.never, let who = ai.settings.accounts.first else { return }
        if chats[a.key]?.answer != nil { chats[a.key]?.isOpen = true } else { fresh(a.key, who, a.host) }
    }

    private func fresh(_ k: ServerKey, _ who: AIAccount, _ host: HostList.Host?) {
        chats[k]?.cancel.cancel()
        chats[k] = Chat(account: who, host: host)
    }

    func close(_ k: ServerKey) {
        stop(k)
        chats[k]?.isOpen = false
    }

    func startOver(_ a: About) { if let c = chats[a.key] { fresh(a.key, c.account, a.host) } }
    func showEarlier(_ k: ServerKey) { chats[k]?.earlier.toggle() }

    /// A server that is gone.
    func drop(_ gone: (ServerKey) -> Bool) {
        for k in Set(chats.keys).union(allowed.keys) where gone(k) {
            chats[k]?.cancel.cancel()
            chats[k] = nil
            allowed[k] = nil
        }
    }

    /// Those whose host was shut to AI.
    func sweep(_ hosts: [SavedHost]) { drop { k in chats[k]?.host?.neverAI(hosts) == true } }

    // MARK: Asking

    func ask(_ a: About, _ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let c = chats[a.key], !c.busy, c.stage != .allow else { return }
        guard may(a) else { return }
        chats[a.key]?.problem = nil
        if c.answer != nil {
            chats[a.key]?.lines?.look(a.text)
            chats[a.key]?.more.append((q, nil))
            return run(a, q)
        }
        chats[a.key]?.question = q
        begin(a)
    }

    /// Another AI, or another model. After an answer the first question goes to
    /// it, once it may see the readings.
    func use(_ who: AIAccount, _ a: About) {
        guard let c = chats[a.key], may(a) else { return }
        c.cancel.cancel()
        ai.change { s in if let i = s.accounts.firstIndex(where: { $0.id == who.id }) { s.accounts[i] = who } }
        ai.prefer(who)
        var new = Chat(account: who, host: a.host)
        new.question = c.question
        chats[a.key] = new
        if c.stage != .asks { begin(a) }
    }

    func again(_ a: About) { if chats[a.key]?.busy == false, may(a) { begin(a) } }

    /// The person saw what goes, and that is what goes.
    func allow(_ a: About) {
        guard let c = chats[a.key], c.stage == .allow, may(a) else { return }
        allowed[a.key, default: []].insert(c.account.id)
        run(a, nil)
    }

    func cancelAllow(_ k: ServerKey) { if chats[k]?.stage == .allow { chats[k]?.stage = .asks } }

    /// Shut to AI while the chat was open: it goes, and nothing is sent.
    private func may(_ a: About) -> Bool {
        guard a.never || !ai.settings.canUseTerminal else { return true }
        drop { $0 == a.key }
        return false
    }

    private func begin(_ a: About) {
        guard let c = chats[a.key] else { return }
        // Busy while the saved passwords are read, which never go.
        let cancel = AICancel()
        var wait = c
        (wait.busy, wait.problem, wait.cancel, wait.stage) = (true, nil, cancel, .answer)
        chats[a.key] = wait
        Task {
            let known = await AIModel.passwords()
            guard chats[a.key]?.cancel === cancel, may(a) else { return }
            chats[a.key]?.busy = false
            chats[a.key]?.lines = AILines(readings: a.text, asked: c.question, on: a.host, tunnels: AppModel.shared.tunnels, replaceNames: ai.settings.replaceNames, known: known)
            if allowed[a.key]?.contains(c.account.id) == true { run(a, nil) } else { chats[a.key]?.stage = .allow }
        }
    }

    private func run(_ a: About, _ followUp: String?) {
        guard var c = chats[a.key], !c.busy, let start = c.lines, allowed[a.key]?.contains(c.account.id) == true else { return }
        let cancel = AICancel(), engine = ai.engine, who = c.account
        (c.stage, c.busy, c.problem, c.cancel) = (.answer, true, nil, cancel)
        chats[a.key] = c
        Task {
            let r = await ai.work { () -> (AIAccount, AILines, AIShellAnswer) in
                var lines = start
                let who = try engine.ready(who)
                let answer = try lines.ask(engine, who, followUp: followUp, cancel: cancel)
                return (who, lines, answer)
            }
            // Stopped, dropped, or asked again meanwhile.
            guard let now = chats[a.key], now.cancel === cancel else { return }
            chats[a.key]?.busy = false
            switch r {
            case .success(let (who, lines, answer)):
                chats[a.key]?.account = who
                chats[a.key]?.lines = lines
                if followUp == nil { chats[a.key]?.answer = answer } else { chats[a.key]?.more[now.more.count - 1].answer = answer }
                AccessibilityNotification.Announcement(answer.title.isEmpty ? answer.text : answer.title).post()
            case .failure(let p):
                if followUp != nil { chats[a.key]?.more.removeLast() }
                chats[a.key]?.problem = p
            }
        }
    }

    /// What was answered before stays.
    func stop(_ k: ServerKey) {
        guard var c = chats[k], c.busy else { return }
        c.cancel.cancel()
        (c.busy, c.cancel) = (false, AICancel())
        if c.answer != nil { c.more.removeAll { $0.answer == nil } } else { c.stage = .asks }
        chats[k] = c
    }
}

/// "Ask", for a server or a machine. Only once an AI is connected, and not for
/// a host that no AI may read.
struct AskAboutServer: View {
    @ObservedObject private var ai = AIModel.shared
    @ObservedObject private var hosts = HostsModel.shared
    let about: ServerChats.About
    var body: some View {
        if ai.settings.canUseTerminal, !about.never {
            Button { ServerChats.shared.open(about) } label: { Tag(Wording.AI.ask, .spark) }.help(Wording.AI.askServerHelp)
        }
    }
}

/// The chat, in place of the panel's readings.
struct ServerChatView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var ai = AIModel.shared
    let chat: ServerChats.Chat
    let about: ServerChats.About
    @State private var text = ""
    @FocusState private var typing: Bool
    private var model: ServerChats { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Button { model.close(about.key) } label: { Tag("Back", .back) }.buttonStyle(.pill(.soft, 28, padding: 11)).help("Back to its readings (Esc)")
                Spacer(minLength: 4)
                models
            }
            ScrollViewReader { at in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch chat.stage {
                        case .asks: ForEach(ServerReadings.questions(about.health), id: \.self) { q in AskLine(text: q) { model.ask(about, q) } }
                        case .allow: allow
                        case .answer: answer
                        }
                        Color.clear.frame(height: 0).id("end")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
                .onChange(of: chat.earlier) { _, all in if all { DispatchQueue.main.async { at.scrollTo("end", anchor: .bottom) } } }
            }
            if chat.stage == .asks {
                note(Wording.AI.askServerGets)
                AskField(hint: Wording.AI.askServerHint, text: $text, busy: chat.busy, typing: $typing, send: send)
            } else if chat.stage == .answer, chat.answer != nil {
                AskField(hint: Wording.AI.followUp, text: $text, busy: chat.busy, typing: $typing, send: send)
            }
        }
        .environment(\.aiScreen, true)
        .onExitCommand { model.close(about.key) }
        .onAppear { if chat.stage == .asks { typing = true } }
        .accessibilityElement(children: .contain).accessibilityLabel(Wording.AI.ask)
    }

    private func send() {
        model.ask(about, text)
        text = ""
    }

    @ViewBuilder private var models: some View {
        let a = chat.account, others = ai.settings.others(than: a)
        if a.canPickModel || !others.isEmpty {
            ModelMenu(account: a, title: chat.answer == nil ? nil : Wording.AI.askAgainWith, others: others, other: { model.use($0, about) }) { model.use(a.with($0), about) }
        } else { Text(a.name).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1) }
    }

    private func note(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Icon(.lock, 14)
            Text(s).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Tint.dim)
    }

    @ViewBuilder private var allow: some View {
        AIWords(Wording.AI.letItSee(chat.account), bold: true)
        CodeBox(text: chat.lines?.first ?? "", wide: true)
        note(Wording.AI.seeNote(chat.account))
        HStack(spacing: 8) {
            Button { model.allow(about) } label: { Tag(Wording.AI.allowRead, .up) }.buttonStyle(.pill(.primary))
            Button("Cancel") { model.cancelAllow(about.key) }.buttonStyle(.pill())
        }
    }

    @ViewBuilder private var answer: some View {
        let turns = [(question: chat.question, answer: chat.answer)] + chat.more, hidden = turns.count - 1
        if chat.answer != nil, !chat.busy {
            HStack {
                if hidden > 0 { LinkButton(chat.earlier ? Wording.AI.onlyNewest : Wording.AI.earlier(hidden)) { model.showEarlier(about.key) } }
                Spacer(minLength: 4)
                LinkButton("Start over") { model.startOver(about) }
            }
            .padding(.horizontal, -4)
        }
        ForEach(chat.earlier ? Array(turns.indices) : [hidden], id: \.self) { i in
            AIQuestionBubble(text: turns[i].question)
            if let a = turns[i].answer {
                if !a.title.isEmpty { AIWords(a.title, bold: true) }
                if !a.text.isEmpty { AIWords(a.text) }
                ForEach(a.commands) { command($0, turns[i].question) }
            }
        }
        if chat.busy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(Wording.AI.asking).font(.system(size: 13)).foregroundStyle(Tint.dim)
                Spacer(minLength: 4)
                LinkButton("Stop") { model.stop(about.key) }
            }
        }
        if let p = chat.problem { AIProblemText(problem: p, account: chat.account, again: chat.answer == nil ? { model.again(about) } : nil) }
    }

    private func command(_ c: AIShellAnswer.Command, _ question: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous), deletes = c.command.deletes
        return VStack(alignment: .leading, spacing: 9) {
            AIWords(c.text, mono: true)
            if c.canBeTyped { dim(Wording.AI.does(c)) } else {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Icon(.warning, 14).foregroundStyle(Tint.amber)
                    dim(Wording.AI.carefulText(c.command))
                }
            }
            HStack(spacing: 8) {
                if c.canBeTyped, let host = about.host {
                    Button { app.openTyping(c.text, on: host, asking: question) } label: { Tag(Wording.AI.putInTerminal, .enter) }.buttonStyle(.pill(.primary, padding: 13)).help(Wording.AI.putCommandNote)
                }
                Button { app.copy(c.text, toast: "Copied") } label: { Tag("Copy", .copy) }.buttonStyle(.pill(padding: 13))
            }
            if c.canBeTyped { dim(about.host == nil ? Wording.AI.noHostForIt : Wording.AI.putCommandNote) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(deletes ? Tint.amberBack : Tint.card, in: shape)
        .overlay(shape.strokeBorder(deletes ? .clear : Tint.line))
    }

    private func dim(_ s: String) -> some View { Text(s).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true) }
}
