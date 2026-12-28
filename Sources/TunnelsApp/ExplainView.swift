import AppKit
import SwiftUI
import TunnelsCore

// "Explain this": what is sent, the answer in place of a tunnel's details,
// and what to do when the plan has no usage left.

/// A square with an icon or two letters, before a name.
struct Tile: View {
    var glyph: Glyph?
    var letters = ""
    var size: CGFloat = 34

    init(_ g: Glyph, _ size: CGFloat = 34) { glyph = g; self.size = size }
    init(_ letters: String, _ size: CGFloat = 34) { self.letters = letters; self.size = size }
    init(_ a: AIAccount, _ size: CGFloat = 34) {
        self.size = size
        switch a.kind {
        case .chatgpt: letters = "Ch"
        case .grok: letters = "Gr"
        case .apple, .ollama: glyph = .laptop
        case .key: glyph = a.provider == .compatible ? .host : .key
        }
    }

    var body: some View {
        Group {
            if let glyph { Icon(glyph, (size * 0.5).rounded(.down), weight: 2) } else { Text(letters).font(.system(size: (size * 0.36).rounded(.down), weight: .bold)) }
        }
        .foregroundStyle(glyph == nil ? Tint.window : Tint.blueText)
        .frame(width: size, height: size)
        .background(glyph == nil ? Tint.text : Tint.blueBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// A question over the window: its title and ✕, its text, and its buttons.
struct ModalCard<Content: View, Foot: View>: View {
    let title: String
    let width: CGFloat
    let close: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let foot: Foot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 16, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button(action: close) { Icon(.close, 15) }.buttonStyle(.round()).accessibilityLabel("Close").keyboardShortcut(.cancelAction)
            }
            .padding(EdgeInsets(top: 16, leading: 22, bottom: 4, trailing: 16))
            VStack(alignment: .leading, spacing: 14) { content }
                .padding(EdgeInsets(top: 6, leading: 22, bottom: 18, trailing: 22))
            if Foot.self != EmptyView.self {
                Rule()
                HStack(spacing: 8) { foot }.padding(EdgeInsets(top: 14, leading: 18, bottom: 16, trailing: 18))
            }
        }
        .frame(width: width)
        .foregroundStyle(Tint.text)
        .background(Tint.window)
        .tint(Tint.blue)
        .environment(\.aiScreen, true)
    }
}

extension ModalCard where Foot == EmptyView {
    init(title: String, width: CGFloat, close: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(title: title, width: width, close: close, content: content) { EmptyView() }
    }
}

/// Words that a server or a program wrote.
struct CodeBox: View {
    let text: String
    var padding = EdgeInsets(top: 11, leading: 11, bottom: 11, trailing: 11)
    var wide = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Text(verbatim: text).font(.system(size: 12, weight: .medium, design: .monospaced)).lineSpacing(3)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
            .padding(padding)
            .background(Tint.card, in: shape).overlay(shape.strokeBorder(Tint.line))
    }
}

/// The two buttons that go with a problem.
struct ExplainButtons: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ai = AIModel.shared
    let tunnel: Tunnel
    /// "See the log" without its icon, as in the menu.
    var plainLog = false

    var body: some View {
        HStack(spacing: 7) {
            if ai.canExplain {
                Button { ai.explain(tunnel) } label: { Tag(Wording.AI.explain, .spark) }.buttonStyle(.pill(.primary, 26, padding: 11))
            }
            Button { model.show(.log(tunnel.id)) } label: { if plainLog { Text(Wording.AI.seeLog) } else { Tag(Wording.AI.seeLog, .log) } }.buttonStyle(.pill(.soft, 26, padding: 11))
        }
        .environment(\.aiScreen, true)
    }
}

/// The tunnel is up, and nothing answers behind it.
struct ServiceBox: View {
    let tunnel: Tunnel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Wording.serviceDown(tunnel)).font(.system(size: 13)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            ExplainButtons(tunnel: tunnel)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.amberBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// The model that answers, the others that the same AI offers, and other AIs.
struct ModelMenu: View {
    @ObservedObject private var ai = AIModel.shared
    let account: AIAccount
    /// In a line of small text, without a button around it.
    var small = false
    /// Said over the list.
    var title: String?
    var others: [AIAccount] = []
    var other: (AIAccount) -> Void = { _ in }
    let pick: (AIEngine.Model) -> Void

    var body: some View {
        let c = AIEngine.choices(account, ai.offered[account.id] ?? [])
        let now = c.all.indices.contains(c.at) ? c.all[c.at] : nil
        Group {
            if small {
                Menu { list(c.all, now) } label: {
                    HStack(spacing: 3) { Text(now?.name ?? (account.canPickModel ? Wording.AI.model : Wording.AI.change)).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle); Icon(.down, 12) }
                        .foregroundStyle(Tint.text).contentShape(Rectangle())
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
            } else {
                PickMenu(now?.name ?? (account.canPickModel ? Wording.AI.model : account.name), shrinks: true) { list(c.all, now) }
            }
        }
        .accessibilityLabel(Wording.AI.model + ": " + (now?.name ?? "not known yet"))
        .help(Wording.AI.model)
        .onAppear { ai.lookForModels(account) }
        .onChange(of: account.id) { ai.lookForModels(account) }
    }

    @ViewBuilder private func list(_ all: [AIEngine.Model], _ now: AIEngine.Model?) -> some View {
        if !all.isEmpty {
            Section(title ?? Wording.AI.model) {
                ForEach(all) { m in
                    Button { if m != now { pick(m) } } label: { if m == now { Label(m.name, systemImage: "checkmark") } else { Text(m.name) } }
                }
            }
        }
        if !others.isEmpty {
            Section(all.isEmpty ? title ?? Wording.AI.anotherAI : Wording.AI.anotherAI) {
                ForEach(others) { x in Button(Wording.AI.nameAndModel(x)) { other(x) } }
            }
        }
    }
}

// MARK: - Before it is sent

struct SendSheet: View {
    @ObservedObject private var ai = AIModel.shared
    @State var draft: AIModel.Draft
    @State private var editing = false

    var body: some View {
        let a = draft.account
        ModalCard(title: a.isLocal ? Wording.AI.askTitle(a) : Wording.AI.sendTitle(a.name), width: 640, close: close) {
            Text(draft.isRequest ? Wording.AI.requestText : a.isLocal ? Wording.AI.askText : Wording.AI.sendText(names: ai.settings.replaceNames))
                .font(.system(size: 13)).lineSpacing(3).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            Group {
                if editing {
                    TextEditor(text: $draft.report.text).font(.system(size: 12, weight: .medium, design: .monospaced)).lineSpacing(3)
                        .scrollContentBackground(.hidden).padding(EdgeInsets(top: 17, leading: 12, bottom: 17, trailing: 12))
                        .frame(height: 300)
                        .accessibilityLabel("What is sent")
                } else {
                    ScrollView {
                        Text(verbatim: draft.report.text).font(.system(size: 12, weight: .medium, design: .monospaced)).lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(EdgeInsets(top: 17, leading: 17, bottom: 17, trailing: 17))
                    }
                    .frame(maxHeight: 380)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .background(Tint.card, in: shape).overlay(shape.strokeBorder(Tint.line))
            HStack(spacing: 8) {
                Icon(.lock, 15)
                Text(draft.isRequest ? Wording.AI.requestNever : Wording.AI.sendNever).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Tint.dim)
        } foot: {
            if !editing { LinkButton(Wording.AI.editText, size: 13) { editing = true } }
            if ai.settings.accounts.count > 1 {
                PickMenu(a.name) {
                    ForEach(ai.settings.accounts) { x in Button(x.name) { draft.account = x } }
                }
            }
            if a.canPickModel { ModelMenu(account: a) { draft.account = a.with($0) } }
            Spacer(minLength: 8)
            Button("Cancel", action: close).buttonStyle(.pill())
            Button { ai.send(draft) } label: { Tag(a.isLocal ? "Ask" : "Send", .up) }
                .buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
                .disabled(draft.report.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func close() { ai.draft = nil }
}

// MARK: - The answer

struct ExplainPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ai = AIModel.shared
    let tunnel: Tunnel
    let talk: AIModel.Talk
    /// About one request: sends it again as it is, or lets it be changed.
    var resend: ((_ asIs: Bool) -> Void)?
    @State private var question = ""

    var body: some View {
        Group {
            if resend == nil { all.detailsPanel(width: 372) } else {
                all.padding(18).frame(width: 372).frame(maxHeight: .infinity, alignment: .top).background(Tint.side)
            }
        }
        .environment(\.aiScreen, true)
    }

    private var all: some View {
        VStack(alignment: .leading, spacing: 12) {
            head
            ScrollViewReader { at in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if case .problem(let p) = talk.state, talk.answer == nil { problem(p) } else { answer }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
                // The new question at the top, with the room under it for its answer.
                .onChange(of: talk.more.count) { at.scrollTo("end", anchor: .bottom) }
                .onChange(of: talk.date) { if !talk.more.isEmpty { withAnimation { at.scrollTo(talk.more.count - 1, anchor: .top) } } }
            }
            foot
        }
    }

    private var title: String {
        if let a = talk.answer { return a.title }
        if case .problem(let p) = talk.state { return Wording.AI.title(p) }
        return Wording.AI.asking
    }
    private var detail: String {
        if case .problem(let p) = talk.state, talk.answer == nil {
            return tunnel.name + (p == .limitReached ? " · " + Wording.AI.noAnswer : "")
        }
        if talk.answer == nil { return tunnel.name + " · " + talk.account.name }
        let ago = model.now.timeIntervalSince(talk.date)
        return tunnel.name + " · " + (ago < 60 ? "just now" : Wording.duration(ago) + " ago")
    }

    private var head: some View {
        HStack(alignment: .top, spacing: 11) {
            Tile(.spark, 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 15, weight: .bold)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            Spacer(minLength: 0)
            Button { ai.close(tunnel.id) } label: { Icon(.close, 15) }.buttonStyle(.round()).accessibilityLabel("Close").help("Back to \(tunnel.name)")
        }
    }

    // MARK: What it said

    @ViewBuilder private var answer: some View {
        if let a = talk.answer {
            words(a.cause)
            if let e = a.evidence {
                heading(Wording.AI.shows)
                CodeBox(text: e, wide: true)
                if let n = a.evidenceNote, !n.isEmpty { Text(n).font(.system(size: 12)).foregroundStyle(Tint.dim) }
            }
            if !a.steps.isEmpty {
                Rule()
                heading(Wording.AI.tryThis)
                steps(a.steps)
            }
            ForEach(talk.more.indices, id: \.self) { i in
                Text(talk.more[i].question).font(.system(size: 13)).lineSpacing(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Tint.blueBack, in: UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12, bottomTrailingRadius: 4, topTrailingRadius: 12))
                    .padding(.leading, 46).frame(maxWidth: .infinity, alignment: .trailing)
                    .id(i)
                if let m = talk.more[i].answer {
                    words(m.cause)
                    steps(m.steps)
                }
            }
        }
        if case .asking = talk.state {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(Wording.AI.asking).font(.system(size: 13)).foregroundStyle(Tint.dim)
                LinkButton("Stop") { ai.stop(tunnel.id) }
            }
        }
        if case .problem(let p) = talk.state, talk.answer != nil {
            words(Wording.AI.problem(p, talk.account)).foregroundStyle(Tint.amber)
        }
        Color.clear.frame(height: 1).id("end")
    }

    private func words(_ s: String) -> some View {
        Text(s).font(.system(size: 13)).lineSpacing(3.5).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
    private func heading(_ s: String) -> some View { Text(s).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader) }

    private func steps(_ list: [AIAnswer.Step]) -> some View {
        ForEach(list) { s in
            HStack(alignment: .top, spacing: 10) {
                Text("\(s.id)").font(.system(size: 11.5, weight: .bold)).foregroundStyle(Tint.blueText).frame(width: 20, height: 20).background(Tint.blueBack, in: Circle())
                VStack(alignment: .leading, spacing: 7) {
                    words(s.text).padding(.top, 1)
                    if let c = s.command {
                        CodeBox(text: c)
                        if s.risk == .careful { Text(Wording.AI.careful).font(.system(size: 12)).foregroundStyle(Tint.amber).fixedSize(horizontal: false, vertical: true) }
                    }
                    if let x = s.action { button(x, s) }
                }
            }
        }
    }

    @ViewBuilder private func button(_ x: AIAnswer.Action, _ s: AIAnswer.Step) -> some View {
        let id = tunnel.id
        Group {
            switch x {
            case .ports: act(x, .ports) { model.show(.ports(id)) }
            case .log where link: act(x, .log) {
                IncomingModel.shared.problem = nil
                if let m = OutgoingModel.shared.macs.first(where: { $0.id == id }) { IncomingModel.shared.sheet = .outgoingLog(m) }
            }
            case .reconnect where link: act(x, .retry) { OutgoingModel.shared.connect(id, true) }
            case .pair: Button { IncomingModel.shared.problem = nil; IncomingModel.shared.sheet = .paste } label: { Text(Wording.AI.button(x)) }
            case .log: act(x, .log) { model.show(.log(id)) }
            case .edit: act(x, .edit) { model.show(.editor(EditorTarget(id: id))) }
            case .key: act(x, .key) { model.show(.editor(EditorTarget(id: id))) }
            case .identity: act(x, .shield) {
                model.show(.trust(TrustTarget(kind: model.hostKeyProblem(id) ?? .unknown, host: tunnel.host, port: tunnel.port, tunnelID: id)))
            }
            case .reconnect: act(x, .retry) { model.reconnect(id) }
            case .test: act(x, .check) { model.show(.test(id)) }
            case .replay: act(x, .retry) { resend?(true) }
            case .resend: act(x, .edit) { resend?(false) }
            case .command:
                // Tunnels never presses Return for it.
                if s.risk == .careful {
                    Button { model.copy(s.command ?? "", toast: "Copied") } label: { Tag("Copy", .copy) }
                } else {
                    act(x, .terminal) { model.openTyping(s.command ?? "", on: id) }
                }
            }
        }
        .buttonStyle(.pill(.soft, 26, padding: 11))
    }
    /// About a computer under Connect, and not a tunnel.
    private var link: Bool { talk.explain.report.facts.computer != nil }
    private func act(_ x: AIAnswer.Action, _ g: Glyph, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Tag(Wording.AI.button(x), g) }
    }

    // MARK: No answer

    @ViewBuilder private func problem(_ p: AIProblem) -> some View {
        words(Wording.AI.problem(p, talk.account))
        HStack(spacing: 6) {
            if p == .limitReached, talk.account.kind == .chatgpt {
                Button { open(ChatGPTSignIn.usage) } label: { Tag(Wording.AI.manageUsage, .open) }.buttonStyle(.pill(.primary))
            } else if [.signInAgain, .planNotShared, .noModel, .notInstalled].contains(p) {
                Button("Open Settings") { model.show(.main(.settings(.agents))) }.buttonStyle(.pill(.primary))
            } else {
                Button { ai.again(tunnel.id) } label: { Tag("Try again", .retry) }.buttonStyle(.pill(.primary))
            }
        }
        Rule()
        heading("Without \(talk.account.name)")
        VStack(spacing: 0) {
            ForEach(ai.settings.accounts.filter { $0.id != talk.account.id }) { a in
                other(Wording.AI.instead(a), "Use") { ai.again(tunnel.id, with: a) }
                Rule()
            }
            if let l = ai.local, !(ai.settings.accounts + [talk.account]).contains(where: { $0.kind == l.kind }) {
                other(Wording.AI.localInstead, "Use") { ai.again(tunnel.id, with: l) }
                Rule()
            }
            if resend == nil { other(talk.explain.report.facts.isServiceDown ? Wording.AI.guide : Wording.AI.guideStopped, "Open") { open(Wording.AI.guideAddress) } }
        }
        .whiteCard()
    }

    private func other(_ w: (String, String), _ button: String, _ f: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(w.0).font(.system(size: 13.5, weight: .medium))
                Text(w.1).font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.vertical, 1.5)
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button(button, action: f).buttonStyle(.pill(.soft, 26, padding: 11))
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    // MARK: Below

    @ViewBuilder private var foot: some View {
        if case .problem(let p) = talk.state, talk.answer == nil {
            let limit = p == .limitReached && talk.account.kind == .chatgpt
            usage(limit ? Wording.AI.usageLimit : nil, link: false)
        } else {
            if talk.answer != nil {
                VStack(alignment: .leading, spacing: 12) {
                    Text(Wording.AI.canBeWrong).font(.system(size: 12)).foregroundStyle(Tint.dim)
                    AskField(hint: Wording.AI.followUp, text: $question, busy: { if case .asking = talk.state { return true }; return false }()) {
                        ai.followUp(tunnel.id, question)
                        question = ""
                    }
                }
            }
            usage(nil, link: talk.account.kind == .chatgpt)
        }
    }

    private func usage(_ s: String?, link: Bool) -> some View {
        let a = talk.account
        return UsageLine(account: a, words: s, link: link, title: Wording.AI.askAgainWith, other: { ai.again(tunnel.id, with: $0) }) { m in
            ai.use(m, for: a)
            ai.again(tunnel.id, with: a.with(m))
        }
    }

    private func open(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }
}

/// Whose plan or key it is, and which model. The model's name is what
/// matters: "Using" goes when there is no room for all of it.
struct UsageLine: View {
    @ObservedObject private var ai = AIModel.shared
    let account: AIAccount
    /// In place of all that, with nothing to choose.
    var words: String?
    /// Always without "Using".
    var short = false
    let link: Bool
    /// Said over the models.
    var title: String?
    let other: (AIAccount) -> Void
    let pick: (AIEngine.Model) -> Void

    var body: some View {
        let others = ai.settings.others(than: account), picks = words == nil && (account.canPickModel || !others.isEmpty)
        let all = words ?? (picks ? Wording.AI.usage(account) + " ·" : Wording.AI.usageAndModel(account))
        let less = all.hasPrefix("Using ") ? all.dropFirst(6) : all[...]
        let brief = less.prefix(1).uppercased() + less.dropFirst()
        ViewThatFits(in: .horizontal) {
            if !short { line(all, others, picks) }
            line(brief, others, picks)
        }
        .foregroundStyle(Tint.dim).frame(height: 20)
    }

    private func line(_ words: String, _ others: [AIAccount], _ picks: Bool) -> some View {
        HStack(spacing: 6) {
            Icon(.spark, 13)
            Text(words).font(.system(size: 12)).lineLimit(1).layoutPriority(1)
            if picks {
                // Before the empty space beside it.
                ModelMenu(account: account, small: true, title: title, others: others, other: other, pick: pick).layoutPriority(0.5)
            }
            Spacer(minLength: 4)
            if link {
                LinkButton(Wording.AI.manageUsage, size: 12) { if let u = URL(string: ChatGPTSignIn.usage) { NSWorkspace.shared.open(u) } }
                    .padding(.trailing, -4).layoutPriority(1)
            }
        }
    }
}

/// A field with a round Send button in it.
struct AskField: View {
    let hint: String
    @Binding var text: String
    var busy = false
    /// Whether it has the keyboard, for whoever moves it there.
    var typing: FocusState<Bool>.Binding?
    let send: () -> Void
    @FocusState private var own: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 8) {
            TextField("", text: $text, prompt: Text(hint).foregroundColor(Tint.dim), axis: .vertical).lineLimit(1...4)
                .textFieldStyle(.plain).font(.system(size: 13)).accessibilityLabel(hint)
                .focused(typing ?? $own)
                .onSubmit { if ready { send() } }
            Button(action: send) { Icon(.up, 15) }.buttonStyle(Pill(kind: .primary, height: 28, round: true, fades: false)).accessibilityLabel("Send").disabled(!ready)
        }
        .padding(EdgeInsets(top: 7, leading: 15, bottom: 7, trailing: 7))
        .background(Tint.card, in: shape).overlay(shape.strokeBorder(Tint.edge))
    }
    private var ready: Bool { !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
