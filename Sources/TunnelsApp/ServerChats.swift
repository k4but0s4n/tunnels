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

    /// A chat for each server, and for each container of it.
    struct Key: Hashable { var server: ServerKey; var box: String? }

    /// The server or the container a question is about, as its panel shows it.
    struct About {
        let key: ServerKey
        /// Its Terminal host; none for a machine that only Proxmox knows.
        let host: HostList.Host?
        var item: ProxmoxReading.Item?
        let health: ServerHealth
        let kind: ProxmoxReading.Item.Kind?
        let trend: HealthBook.Trend?
        let readAt: Date?
        /// As the page calls it, and the server of a container. Only for the
        /// screen: no name goes to an AI.
        let name: String
        var server: String?
        /// Then only this container's readings go, and nothing of its server.
        var box: (container: ServerHealth.Container, use: ContainerUse?)?

        var id: Key { Key(server: key, box: box?.container.id) }
        var questions: [String] { box.map { ServerReadings.questions($0.container) } ?? ServerReadings.questions(health) }
        var text: String { box.map { ServerReadings.text($0.container, $0.use, readAt: readAt) } ?? ServerReadings.text(health, kind: kind, trend: trend, readAt: readAt) }
        /// A host that is no longer there, or got a flag since, counts as now.
        @MainActor var never: Bool {
            if let item, host == nil, let h = item.host(in: TerminalModel.shared.allHosts().all) { return h.neverAI(HostsModel.shared.hosts) }
            return host?.neverAI(HostsModel.shared.hosts) == true
        }
    }

    /// The question names another server on the page.
    struct Other: Equatable { var name: String; var key: ServerKey; var question: String; var canAsk: Bool }

    struct Chat {
        var other: Other?
        enum Stage { case asks, allow, answer }
        var stage = Stage.asks
        var account: AIAccount
        var host: HostList.Host?
        var question = ""
        var lines: AILines?
        var answer: AIShellAnswer?
        var more: [(question: String, answer: AIShellAnswer?)] = []
        /// A stopped follow-up's words, for the field.
        var back: String?
        var earlier = false, busy = false, since = Date()
        /// The newest follow-up failed or was stopped, and waits for "Try again".
        var isUnanswered: Bool { !busy && stage == .answer && more.last.map { $0.answer == nil } == true }
        var problem: AIProblem?
        var cancel = AICancel()
        /// Back in the panel, with the chat kept until you quit.
        var isOpen = true
        /// The person ticked "Don't ask again", which counts with "Allow".
        var dontAsk = false
        /// The exact text shows.
        var exact = false
        /// What goes, or went last, to the letter.
        var text: String { more.isEmpty ? lines?.first ?? "" : lines?.shown ?? "" }
        var last: String { more.last?.question ?? question }
    }

    @Published private(set) var chats: [Key: Chat] = [:]
    /// A question on its way to the server it is about, which isn't asked yet.
    @Published private(set) var carried: (key: ServerKey, question: String)?
    /// The AIs that may see a server's readings, until you quit.
    private var allowed: [Key: Set<String>] = [:]
    private var ai: AIModel { .shared }

    /// The person allowed it for this server until they quit, or for all.
    func mayRead(_ k: Key, _ who: AIAccount) -> Bool { allowed[k]?.contains(who.id) == true || ai.settings.readsServers(who) }

    func chat(_ k: Key) -> Chat? { chats[k].flatMap { $0.isOpen && ai.settings.canUseTerminal ? $0 : nil } }

    func open(_ a: About) {
        guard ai.settings.canUseTerminal, !a.never, let who = ai.settings.accounts.first else { return }
        if chats[a.id]?.answer != nil { chats[a.id]?.isOpen = true } else { fresh(a.id, who, a.host) }
    }

    private func fresh(_ k: Key, _ who: AIAccount, _ host: HostList.Host?) {
        chats[k]?.cancel.cancel()
        chats[k] = Chat(account: who, host: host)
    }

    func close(_ k: Key) {
        stop(k)
        chats[k]?.isOpen = false
    }

    func startOver(_ a: About) { if let c = chats[a.id] { fresh(a.id, c.account, a.host) } }
    func showEarlier(_ k: Key) { chats[k]?.earlier.toggle() }
    func showExact(_ k: Key) { chats[k]?.exact.toggle() }
    func dontAsk(_ k: Key) -> Binding<Bool> { Binding(get: { self.chats[k]?.dontAsk == true }, set: { self.chats[k]?.dontAsk = $0 }) }

    /// A server that is gone.
    func drop(_ gone: (ServerKey) -> Bool) {
        for k in Set(chats.keys).union(allowed.keys) where gone(k.server) {
            chats[k]?.cancel.cancel()
            chats[k] = nil
            allowed[k] = nil
        }
    }

    /// Those whose host was shut to AI.
    func sweep(_ hosts: [SavedHost]) { drop { k in chats.contains { $0.key.server == k && $0.value.host?.neverAI(hosts) == true } } }

    // MARK: Asking

    /// `sure`: the person saw that it names another server.
    func ask(_ a: About, _ question: String, sure: Bool = false) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let c = chats[a.id], !c.busy, c.stage != .allow else { return }
        guard may(a) else { return }
        let other = sure ? nil : other(q, a)
        chats[a.id]?.other = other
        guard other == nil else { return }
        chats[a.id]?.problem = nil
        if c.answer != nil, mayRead(a.id, c.account) {
            chats[a.id]?.lines?.look(a.text, today: Date())
            // One without an answer was never part of what the AI is told was said.
            chats[a.id]?.more.removeAll { $0.answer == nil }
            chats[a.id]?.more.append((q, nil))
            return run(a, q)
        }
        first(a, q)
    }

    /// As the first question. Also when it was turned off in Settings that
    /// this AI may read: it is asked for again.
    private func first(_ a: About, _ q: String) {
        guard let c = chats[a.id] else { return }
        if c.answer != nil { fresh(a.id, c.account, a.host) }
        chats[a.id]?.question = q
        begin(a)
    }

    /// Looked for here, before anything goes.
    private func other(_ q: String, _ a: About) -> Other? {
        let health = HealthModel.shared, pve = ProxmoxModel.shared, saved = HostsModel.shared.hosts, all = TerminalModel.shared.hostList().all
        let here = { (k: ServerKey) in k == a.key || pve.isRow(k, a.key) || pve.isRow(a.key, k) }
        let boxes = health.book[a.key].latest?.containers ?? []
        let own = [a.name, a.server, a.host?.name, a.item?.name].compactMap { $0 } + (a.box.map { [$0.container.name] } ?? []) + boxes.map(\.name) + boxes.compactMap(\.project)
        var others: [(name: String, key: ServerKey, canAsk: Bool)] = []
        for s in pve.servers {
            for i in pve.states[s.id]?.reading?.items ?? [] where i.kind != .storage {
                let k = i.key(s.id), h = pve.placed(k)?.host ?? i.host(in: all)
                if !here(k) { others.append((i.name, k, i.isUp && h?.neverAI(saved) != true)) }
            }
        }
        for s in health.servers where !here(s.key) { others.append((s.name, s.key, !s.host.neverAI(saved))) }
        return OtherServer.named(in: q, own: own, others: others.map(\.name)).map { Other(name: others[$0].name, key: others[$0].key, question: q, canAsk: others[$0].canAsk) }
    }

    /// Picks the one that was meant, with the question. Its panel asks it, and
    /// what goes is shown first there, as for any server.
    func carry(_ o: Other, from k: Key) {
        chats[k]?.other = nil
        carried = (o.key, o.question)
        MainNav.shared.show(server: o.key)
    }

    /// For the panel that is on screen.
    func take(_ a: About) {
        guard let c = carried, a.box == nil, a.key == c.key || ProxmoxModel.shared.isRow(a.key, c.key) || ProxmoxModel.shared.isRow(c.key, a.key) else { return }
        carried = nil
        open(a)
        ask(a, c.question, sure: true)
    }

    /// Another AI, or another model. After an answer the first question goes to
    /// it, once it may see the readings.
    func use(_ who: AIAccount, _ a: About) {
        guard let c = chats[a.id], may(a) else { return }
        c.cancel.cancel()
        ai.change { s in if let i = s.accounts.firstIndex(where: { $0.id == who.id }) { s.accounts[i] = who } }
        ai.prefer(who)
        var new = Chat(account: who, host: a.host)
        new.question = c.question
        chats[a.id] = new
        if c.stage != .asks { begin(a) }
    }

    func again(_ a: About) { if chats[a.id]?.busy == false, may(a) { begin(a) } }

    /// "Try again" under a follow-up without an answer, with the readings as
    /// they are now.
    func tryAgain(_ a: About) {
        guard let c = chats[a.id], c.isUnanswered, let q = c.more.last?.question, may(a) else { return }
        guard mayRead(a.id, c.account) else { return first(a, q) }
        chats[a.id]?.lines?.look(a.text, today: Date())
        run(a, q)
    }

    /// The words of a stopped follow-up, once.
    func takeBack(_ k: Key) -> String? {
        guard let b = chats[k]?.back else { return nil }
        chats[k]?.back = nil
        return b
    }

    /// The person saw what goes, and that is what goes.
    func allow(_ a: About) {
        guard let c = chats[a.id], c.stage == .allow, may(a) else { return }
        if c.dontAsk { ai.change { $0.setReadsServers(c.account, true) } } else { allowed[a.id, default: []].insert(c.account.id) }
        run(a, nil)
    }

    func cancelAllow(_ k: Key) { if chats[k]?.stage == .allow { chats[k]?.stage = .asks } }

    /// Shut to AI while the chat was open: it goes, and nothing is sent.
    private func may(_ a: About) -> Bool {
        guard a.never || !ai.settings.canUseTerminal else { return true }
        drop { $0 == a.key }
        return false
    }

    private func begin(_ a: About) {
        guard let c = chats[a.id] else { return }
        // Busy while the saved passwords are read, which never go.
        let cancel = AICancel()
        var wait = c
        (wait.busy, wait.since, wait.problem, wait.cancel, wait.stage) = (true, Date(), nil, cancel, .answer)
        chats[a.id] = wait
        Task {
            let known = await AIModel.passwords()
            guard chats[a.id]?.cancel === cancel, may(a) else { return }
            chats[a.id]?.busy = false
            chats[a.id]?.lines = AILines(readings: a.text, asked: c.question, on: a.host, tunnels: AppModel.shared.tunnels, replaceNames: ai.settings.replaceNames, known: known, today: Date())
            if mayRead(a.id, c.account) { run(a, nil) } else { chats[a.id]?.stage = .allow }
        }
    }

    private func run(_ a: About, _ followUp: String?) {
        guard var c = chats[a.id], !c.busy, let start = c.lines, mayRead(a.id, c.account) else { return }
        let cancel = AICancel(), engine = ai.engine, who = c.account
        (c.stage, c.busy, c.since, c.problem, c.cancel, c.back) = (.answer, true, Date(), nil, cancel, nil)
        chats[a.id] = c
        Task {
            let r = await ai.work { () -> (AIAccount, AILines, AIShellAnswer) in
                var lines = start
                let who = try engine.ready(who)
                let answer = try lines.ask(engine, who, followUp: followUp, cancel: cancel)
                return (who, lines, answer)
            }
            // Stopped, dropped, or asked again meanwhile.
            guard let now = chats[a.id], now.cancel === cancel else { return }
            chats[a.id]?.busy = false
            switch r {
            case .success(let (who, lines, answer)):
                chats[a.id]?.account = who
                chats[a.id]?.lines = lines
                if followUp == nil { chats[a.id]?.answer = answer } else { chats[a.id]?.more[now.more.count - 1].answer = answer }
                AccessibilityNotification.Announcement(answer.title.isEmpty ? answer.text : answer.title).post()
            case .failure(let p):
                chats[a.id]?.problem = p
            }
        }
    }

    /// What was answered before stays, and so does a follow-up.
    func stop(_ k: Key) {
        guard var c = chats[k], c.busy else { return }
        c.cancel.cancel()
        (c.busy, c.cancel) = (false, AICancel())
        if c.answer != nil { c.back = c.isUnanswered ? c.more.last?.question : nil } else { c.stage = .asks }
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
            Button { ServerChats.shared.open(about) } label: { Tag(Wording.AI.ask, .spark) }.onAppear { ServerChats.shared.take(about) }.help(about.box == nil ? Wording.AI.askServerHelp : Wording.AI.askContainerHelp)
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
                Button { model.close(about.id) } label: { Tag("Back", .back) }.buttonStyle(.pill(.soft, 28, padding: 11)).help("Back to its readings (Esc)")
                Spacer(minLength: 4)
                models
            }
            ScrollViewReader { at in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch chat.stage {
                        case .asks: ForEach(about.questions, id: \.self) { q in AskLine(text: q) { model.ask(about, q) } }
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
            if let o = chat.other { otherServer(o) }
            if chat.stage == .asks {
                note(Wording.AI.askGets(box: about.box != nil, asks: !model.mayRead(about.id, chat.account)))
                AskField(hint: Wording.AI.askHint(about.name, on: about.server), text: $text, busy: chat.busy, typing: $typing, send: send)
            } else if chat.stage == .answer, chat.answer != nil {
                AskField(hint: Wording.AI.followUp, text: $text, busy: chat.busy, typing: $typing, send: send)
            }
        }
        .environment(\.aiScreen, true)
        .onExitCommand { model.close(about.id) }
        .onAppear { if chat.stage == .asks { typing = true }; giveBack(); model.take(about) }
        .onChange(of: chat.back) { giveBack() }
        .accessibilityElement(children: .contain).accessibilityLabel(Wording.AI.ask)
    }

    private func send() {
        model.ask(about, text)
        text = ""
    }

    /// A follow-up that was stopped is back in the field, unless something
    /// else is being typed.
    private func giveBack() { if let b = model.takeBack(about.id), text.isEmpty { text = b } }

    private func again() {
        if text == chat.more.last?.question { text = "" }
        model.tryAgain(about)
    }

    private func otherServer(_ o: ServerChats.Other) -> some View {
        InfoBox {
            Text(verbatim: Wording.AI.otherServer(o.name, about.name)).font(.system(size: 13)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                if o.canAsk { Button { model.carry(o, from: about.id) } label: { Text(verbatim: Wording.AI.askHint(o.name)).lineLimit(1) }.buttonStyle(.pill(.primary, 28)) }
                Button { model.ask(about, o.question, sure: true) } label: { Text(verbatim: Wording.AI.askAnyway(about.name)).lineLimit(1) }.buttonStyle(.pill(.soft, 28))
            }
        }
        .onAppear { AccessibilityNotification.Announcement(Wording.AI.otherServer(o.name, about.name)).post() }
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
        AIWords(Wording.AI.letItSee(chat.account, about: about.name), bold: true)
        if chat.account.modelText != nil || chat.account.isLocal { Text(Wording.AI.whereItIs(chat.account)).font(.system(size: 12)).foregroundStyle(Tint.dim).lineLimit(1).truncationMode(.middle).padding(.top, -8) }
        note(Wording.AI.seesWhat(box: about.box != nil) + " " + Wording.AI.seeNote(chat.account, always: chat.dontAsk))
        exact
        Toggle(isOn: model.dontAsk(about.id)) { Text(Wording.AI.dontAskAgain(chat.account)).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true) }
            .toggleStyle(.checkbox).tint(Tint.blue).help(Wording.AI.dontAskHelp)
        if chat.dontAsk { Text(Wording.AI.dontAskHelp).font(.system(size: 12)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true) }
        HStack(spacing: 8) {
            Button { model.allow(about) } label: { Tag(Wording.AI.allowRead, .up) }.buttonStyle(.pill(.primary))
            Button("Cancel") { model.cancelAllow(about.id) }.buttonStyle(.pill())
        }
    }

    /// The text as it goes, to the letter, or as it went last.
    @ViewBuilder private var exact: some View {
        LinkButton(chat.exact ? Wording.AI.hideText : Wording.AI.seeText, size: 12) { model.showExact(about.id) }.padding(.leading, -4)
        if chat.exact { CodeBox(text: chat.text, wide: true) }
    }

    @ViewBuilder private var answer: some View {
        let turns = [(question: chat.question, answer: chat.answer)] + chat.more, hidden = turns.count - 1
        if chat.answer != nil, !chat.busy {
            HStack {
                if hidden > 0 { LinkButton(chat.earlier ? Wording.AI.onlyNewest : Wording.AI.earlier(hidden)) { model.showEarlier(about.id) } }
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
            AIWaiting(account: chat.account, since: chat.since) { model.stop(about.id) }
        } else if chat.answer != nil { exact }
        if let p = chat.problem {
            AIProblemText(problem: p, account: chat.account) { if chat.answer == nil { model.again(about) } else { again() } }
        } else if chat.isUnanswered { AIUnanswered { again() } }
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
