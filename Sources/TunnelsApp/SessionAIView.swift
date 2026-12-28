import AppKit
import SwiftUI
import TunnelsCore

// AI in a session, in a box under its terminal: a question about the session,
// and selected lines explained. Nothing here presses Return.

/// "Ask", first among a session's tools. Only once an AI is connected.
struct AskButton: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject private var ai = AIModel.shared

    var body: some View {
        if ai.settings.canUseTerminal {
            let open = ai.shells[tab.id] != nil
            Button { if open { ai.closeShell(tab) } else { ai.openShell(tab) } } label: {
                ViewThatFits(in: .horizontal) {
                    Tag(Wording.AI.ask, .spark)
                    Icon(.spark, 15)
                }
            }
            .buttonStyle(.pill(open ? .primary : .soft, 32))
            .disabled(!open && tab.phase != .connected)
            .help(Wording.AI.askHelp)
            .accessibilityLabel(Wording.AI.ask)
            .accessibilityAddTraits(open ? .isSelected : [])
        }
    }
}

struct SessionAIBox: View {
    @ObservedObject var tab: TerminalTab
    let shell: AIModel.Shell
    /// The most it may take from the terminal.
    let room: CGFloat
    @ObservedObject private var ai = AIModel.shared
    @State private var sentence = ""
    @State private var question = ""
    @State private var editing = false
    @FocusState private var typing: Bool
    /// The box has the keyboard while there is no field in it, so that Esc
    /// closes it and nothing goes to the server.
    @FocusState private var here: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 8) {
                Icon(.spark, 16).foregroundStyle(Tint.link).padding(.top, 1)
                Text(title).font(.system(size: 13.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
                Button(action: close) { Icon(.close, 15) }.buttonStyle(.round(.ghost, 24)).accessibilityLabel("Close").help("Close (Esc)")
            }
            switch shell.stage {
            case .asks: asks
            case .shows: shows
            case .allow: allow
            case .answer: answer
            }
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
        .foregroundStyle(Tint.text)
        // The shadow is the box's alone, not that of each thing in it.
        .background(shape.fill(Tint.window).shadow(color: .black.opacity(0.14), radius: 15, y: 10))
        .overlay(shape.strokeBorder(Tint.edge))
        .environment(\.aiScreen, true)
        .focusable(shell.stage != .asks).focused($here).focusEffectDisabled()
        .onExitCommand(perform: close)
        .onAppear {
            sentence = shell.sentence
            if shell.stage != .asks { Task { here = true } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Wording.AI.ask)
    }

    private func close() { ai.closeShell(tab) }

    private var title: String {
        switch shell.stage {
        case .asks: return Wording.AI.askWhat(tab.title)
        case .allow: return Wording.AI.letItRead(shell.account)
        case .shows: return Wording.AI.sendLines(shell.lines?.count ?? 0, shell.account)
        case .answer:
            if let a = shell.answer { return a.title.isEmpty ? shell.sentence : a.title }
            if let p = shell.problem { return Wording.AI.title(p) }
            return shell.sentence.isEmpty ? Wording.AI.asking : shell.sentence
        }
    }

    // MARK: What do you want to do?

    @ViewBuilder private var asks: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let empty = sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(spacing: 10) {
            TextField("", text: $sentence, prompt: Text(Wording.AI.askHint).foregroundColor(Tint.dim)).textFieldStyle(.plain).font(.system(size: 13.5))
                .focused($typing).onSubmit(ask).accessibilityLabel(Wording.AI.askWhat(tab.title))
            Button(Wording.AI.ask, action: ask).buttonStyle(.pill(.primary)).disabled(empty)
        }
        .padding(EdgeInsets(top: 6, leading: 13, bottom: 6, trailing: 6))
        .background(Tint.card, in: shape).overlay(shape.strokeBorder(Tint.link))
        .onAppear { Task { typing = true } }
        note(Wording.AI.askGets(shell.server, reads: reads, names: ai.settings.replaceNames)) { reading }
        Rule()
        usage(title: nil, other: { ai.setShell(tab, $0) }) { ai.setShell(tab, shell.account.with($0)) }
    }

    private func ask() { ai.askShell(tab, sentence) }

    private func note(_ s: String) -> some View { note(s) { EmptyView() } }
    private func note<L: View>(_ s: String, @ViewBuilder _ link: () -> L) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Icon(.lock, 14)
            Text(s).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            link()
        }
        .foregroundStyle(Tint.dim)
    }

    // MARK: Whether it reads the session

    private var reads: Bool? { ai.settings.reads(shell.account, tab.aiReads) }
    /// Changes it. Before the first question there is nothing to change yet.
    @ViewBuilder private var reading: some View {
        if let reads { LinkButton(reads ? Wording.AI.stopReading : Wording.AI.startReading) { ai.setReading(tab, !reads) } }
    }

    @ViewBuilder private var allow: some View {
        // The newest lines are the ones on the screen.
        if let lines = shell.lines { fitted { CodeBox(text: lines.next, wide: true) }.defaultScrollAnchor(.bottom) }
        note(Wording.AI.readNote(shell.account, names: ai.settings.replaceNames))
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { pickers; Spacer(minLength: 8); choices }
            VStack(alignment: .leading, spacing: 8) { HStack(spacing: 8) { pickers }; HStack(spacing: 8) { choices } }
        }
    }
    @ViewBuilder private var choices: some View {
        Button("Cancel") { ai.cancelReading(tab) }.buttonStyle(.pill())
        Button(Wording.AI.withoutRead) { ai.allowReading(tab, false) }.buttonStyle(.pill())
        Button { ai.allowReading(tab, true) } label: { Tag(Wording.AI.allowRead, .up) }.buttonStyle(.pill(.primary))
    }

    // MARK: What is sent

    @ViewBuilder private var shows: some View {
        if let lines = shell.lines {
            if editing {
                let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                TextEditor(text: Binding(get: { lines.text }, set: { ai.editLines(tab, $0) }))
                    .font(.system(size: 12, weight: .medium, design: .monospaced)).lineSpacing(3).scrollContentBackground(.hidden)
                    .padding(EdgeInsets(top: 9, leading: 6, bottom: 9, trailing: 6)).frame(height: max(80, min(220, room * 0.5)))
                    .background(Tint.card, in: shape).overlay(shape.strokeBorder(Tint.line))
                    .accessibilityLabel("What is sent")
            } else {
                fitted { CodeBox(text: lines.text, wide: true) }
            }
            note(shell.account.isLocal ? Wording.AI.askText : Wording.AI.linesNote(names: ai.settings.replaceNames))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { edit; Spacer(minLength: 8); pickers; send }
                VStack(alignment: .leading, spacing: 8) { HStack(spacing: 8) { edit; pickers }; HStack(spacing: 8) { send } }
            }
        }
    }

    @ViewBuilder private var edit: some View { if !editing { LinkButton(Wording.AI.editText, size: 13) { editing = true } } }
    @ViewBuilder private var pickers: some View {
        let a = shell.account
        if ai.settings.accounts.count > 1 { PickMenu(a.name) { ForEach(ai.settings.accounts) { x in Button(x.name) { ai.setShell(tab, x) } } } }
        if a.canPickModel { ModelMenu(account: a) { ai.setShell(tab, a.with($0)) } }
    }
    @ViewBuilder private var send: some View {
        Button("Cancel", action: close).buttonStyle(.pill())
        Button { ai.sendLines(tab) } label: { Tag(shell.account.isLocal ? "Ask" : "Send", .up) }.buttonStyle(.pill(.primary))
            .disabled(shell.lines?.isEmpty != false)
    }

    /// As high as its text, up to what the session can miss.
    private func fitted<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        ScrollView { c().frame(maxWidth: .infinity, alignment: .leading) }
            .frame(maxHeight: max(70, room - 150)).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: The answer

    @ViewBuilder private var answer: some View {
        if let a = shell.answer {
            let one = shell.isAsk && a.commands.count == 1
            ScrollViewReader { at in
                fitted {
                    VStack(alignment: .leading, spacing: 11) {
                        if !a.text.isEmpty { words(a.text) }
                        ForEach(a.commands) { command($0, one: one) }
                        ForEach(shell.more.indices, id: \.self) { i in
                            words(shell.more[i].question).padding(.horizontal, 12).padding(.vertical, 8)
                                .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .frame(maxWidth: .infinity, alignment: .trailing).id("question \(i)")
                            if let m = shell.more[i].answer {
                                if !m.text.isEmpty { words(m.text) }
                                ForEach(m.commands) { command($0, one: false) }
                            }
                        }
                    }
                }
                .onChange(of: shell.more.count) { _, n in if n > 0 { at.scrollTo("question \(n - 1)", anchor: .top) } }
                // Again when its answer is there: only then is there enough below it.
                .onChange(of: shell.busy) { _, busy in
                    let n = shell.more.count
                    if !busy, n > 0 { DispatchQueue.main.async { at.scrollTo("question \(n - 1)", anchor: .top) } }
                }
            }
            if shell.busy { waiting }
            if let p = shell.problem { words(Wording.AI.problem(p, shell.account)).foregroundStyle(Tint.amber) }
            AskField(hint: Wording.AI.followUp, text: $question, busy: shell.busy) { ai.followUpShell(tab, question); question = "" }
            if let reads {
                HStack(spacing: 4) {
                    Icon(.lock, 13)
                    Text(reads ? Wording.AI.readsNow : Wording.AI.readsNot).font(.system(size: 12))
                    reading
                }
                .foregroundStyle(Tint.dim)
            }
            usage(title: Wording.AI.askAgainWith, other: { ai.againShell(tab, with: $0) }) { m in
                ai.use(m, for: shell.account)
                ai.againShell(tab, with: shell.account.with(m))
            }
        } else if let p = shell.problem {
            words(Wording.AI.problem(p, shell.account))
            HStack(spacing: 8) {
                if p == .limitReached, shell.account.kind == .chatgpt {
                    Button { open(ChatGPTSignIn.usage) } label: { Tag(Wording.AI.manageUsage, .open) }.buttonStyle(.pill(.primary))
                } else if [.signInAgain, .planNotShared, .noModel, .notInstalled].contains(p) {
                    Button("Open Settings") { MainNav.shared.go(.settings(.agents)); MainNav.shared.reveal() }.buttonStyle(.pill(.primary))
                } else {
                    Button { ai.againShell(tab) } label: { Tag("Try again", .retry) }.buttonStyle(.pill(.primary))
                }
            }
            Rule()
            usage(title: Wording.AI.askAgainWith, other: { ai.againShell(tab, with: $0) }) { m in
                ai.use(m, for: shell.account)
                ai.againShell(tab, with: shell.account.with(m))
            }
        } else {
            waiting
        }
    }

    private var waiting: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(shell.account.name).font(.system(size: 13)).foregroundStyle(Tint.dim)
            LinkButton("Stop") { ai.stopShell(tab) }
        }
    }

    private func words(_ s: String) -> some View {
        Text(s).font(.system(size: 13)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    @ViewBuilder private func command(_ c: AIShellAnswer.Command, one: Bool) -> some View {
        if !c.canBeTyped {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Icon(.warning, 16, weight: 2).foregroundStyle(Tint.amber)
                    Text(Wording.AI.carefulTitle(c.command)).font(.system(size: 13, weight: .semibold)).fixedSize()
                    Spacer(minLength: 8)
                    Text(c.does).font(.system(size: 12)).foregroundStyle(Tint.dim).multilineTextAlignment(.trailing)
                }
                HStack(spacing: 8) {
                    CodeBox(text: c.text, wide: true)
                    copy(c)
                }
                Text(Wording.AI.carefulText(c.command)).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(Tint.amberBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else if one {
            CodeBox(text: c.text, wide: true)
            Text(Wording.AI.does(c)).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { put(c); copy(c); snippet(c); Spacer(minLength: 8); notRun }
                VStack(alignment: .leading, spacing: 8) { put(c); HStack(spacing: 8) { copy(c); snippet(c) }; notRun }
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    CodeBox(text: c.text, wide: true)
                    put(c)
                }
                Text(Wording.AI.does(c)).font(.system(size: 12)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var notRun: some View { Text(Wording.AI.notRun).font(.system(size: 12)).foregroundStyle(Tint.dim).fixedSize() }
    /// The box stays: what the command prints goes with the next question.
    private func put(_ c: AIShellAnswer.Command) -> some View {
        Button { _ = TerminalModel.shared.put(c.command, in: tab) } label: { Tag(Wording.AI.putAtPrompt, .enter) }
            .buttonStyle(.pill(.primary)).disabled(tab.phase != .connected).help(Wording.AI.notRun)
    }
    private func copy(_ c: AIShellAnswer.Command) -> some View {
        Button { AppModel.shared.copy(c.text, toast: "Copied") } label: { Tag("Copy", .copy) }.buttonStyle(.pill())
    }
    private func snippet(_ c: AIShellAnswer.Command) -> some View {
        Button {
            let m = TerminalModel.shared
            m.snippets.append(Snippet(name: title, command: c.text))
            m.saveSnippets()
            AppModel.shared.showToast(Wording.AI.snippetSaved)
        } label: { Tag(Wording.AI.saveSnippet, .snippets) }.buttonStyle(.pill())
    }

    private func usage(title: String?, other: @escaping (AIAccount) -> Void, pick: @escaping (AIEngine.Model) -> Void) -> some View {
        UsageLine(account: shell.account, short: true, link: shell.account.kind == .chatgpt, title: title, other: other, pick: pick)
    }
    private func open(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }
}
