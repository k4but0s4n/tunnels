import AppKit
import SwiftUI
import TunnelsCore

// "Ask", beside a session's terminal, or under it where that is narrow: a
// question about the session, and selected lines explained. Nothing here
// presses Return.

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
    /// The most it may take from the terminal above it; nil: beside it.
    let room: CGFloat?
    @ObservedObject private var ai = AIModel.shared
    @State private var sentence = ""
    @State private var question = ""
    @State private var editing = false
    @FocusState private var typing: Bool
    /// The panel has the keyboard while there is no field in it, so that Esc
    /// closes it and nothing goes to the server.
    @FocusState private var here: Bool

    /// Beside a terminal, and how wide a pane has to be for that.
    static let width: CGFloat = 372, besideFrom: CGFloat = 820

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(Wording.AI.ask).font(.system(size: 13.5, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                models
                Button(action: close) { Icon(.close, 15) }.buttonStyle(.round(.ghost, 24)).accessibilityLabel("Close").help("Close (Esc)")
            }
            scrolled {
                switch shell.stage {
                case .starts: starts
                case .asks: asks
                case .shows: shows
                case .doubt: doubt
                case .allow: allow
                case .answer: answer
                }
            }
            if shell.stage == .asks {
                note(Wording.AI.askGets(shell.server, reads: reads, names: ai.settings.replaceNames, commands: true))
                field($sentence, Wording.AI.askHint) { ai.askShell(tab, sentence) }
            } else if shell.stage == .answer, shell.answer != nil {
                if reads == true, let lines = shell.lines, !lines.seesNothing { taken(lines) }
                field($question, Wording.AI.followUp) { ai.followUpShell(tab, question); question = "" }
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
        .frame(width: room == nil ? Self.width : nil)
        .frame(maxHeight: room == nil ? .infinity : nil, alignment: .top)
        .foregroundStyle(Tint.text)
        // The shadow is the box's alone, not that of each thing in it.
        .background(shape.fill(Tint.window).shadow(color: .black.opacity(room == nil ? 0 : 0.14), radius: 15, y: 10))
        .overlay(shape.strokeBorder(Tint.edge))
        .environment(\.aiScreen, true)
        .focusable(shell.stage != .asks).focused($here).focusEffectDisabled()
        .onExitCommand(perform: close)
        .onAppear {
            let draft = ai.drafts[tab.id]
            if shell.stage == .asks { sentence = draft ?? shell.sentence } else { question = draft ?? "" }
            let to = AskKeyboard.back(inTerminal: !ai.takesKeyboard(tab), hasField: hasField, focused: TerminalModel.shared.layout(with: tab)?.focus == tab.id)
            Task {
                if to == .field { typing = true } else if to == .panel { here = true }
                guard to == .field, draft?.isEmpty == false else { return }
                // A field that gets the keyboard selects its text: the next key would replace it.
                try? await Task.sleep(for: .milliseconds(60))
                if typing, let t = tab.pane?.window?.firstResponder as? NSTextView, t.string == draft { t.setSelectedRange(NSRange(location: (t.string as NSString).length, length: 0)) }
            }
        }
        .onChange(of: sentence) { _, s in if shell.stage == .asks { ai.drafts[tab.id] = s } }
        .onChange(of: question) { _, s in if shell.stage != .asks { ai.drafts[tab.id] = s } }
        // A follow-up that was stopped is back in the field. Only then: what
        // was typed there also becomes the draft, and would come back as it is sent.
        .onChange(of: ai.given[tab.id]) { _, _ in if hasField, shell.stage == .answer, question.isEmpty, let d = ai.drafts[tab.id] { question = d } }
        .onChange(of: typing || here) { _, on in if on { ai.hasKeyboard(tab, terminal: false) } }
        // Someone typing in the terminal keeps typing there.
        .onChange(of: shell.busy) { _, busy in if !busy, here, shell.answer != nil { typing = true } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Wording.AI.ask)
    }

    private func close() { ai.closeShell(tab) }
    private var hasField: Bool { shell.stage == .asks || shell.stage == .answer && shell.answer != nil }

    /// Which AI and model. After an answer it is asked the same again.
    @ViewBuilder private var models: some View {
        let a = shell.account, done = shell.stage == .answer, others = ai.settings.others(than: a)
        if a.canPickModel || !others.isEmpty {
            ModelMenu(account: a, title: done ? Wording.AI.askAgainWith : nil, others: others, other: { if done { ai.againShell(tab, with: $0) } else { ai.setShell(tab, $0) } }) { m in
                guard done else { return ai.setShell(tab, a.with(m)) }
                ai.use(m, for: a)
                ai.againShell(tab, with: a.with(m))
            }
        } else {
            Text(a.name).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1)
        }
    }

    /// Beside the terminal it has all the height; under it, as much as its
    /// text needs, up to what the session can miss.
    @ViewBuilder private func scrolled<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        let all = VStack(alignment: .leading, spacing: 12) { c() }.frame(maxWidth: .infinity, alignment: .leading)
        ScrollViewReader { at in
            Group {
                if let room {
                    ScrollView { all; Color.clear.frame(height: 0).id("end") }.frame(maxHeight: max(70, room - 130)).fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView { all; Color.clear.frame(height: 0).id("end") }.frame(maxHeight: .infinity)
                }
            }
            // The newest is at the end.
            .onAppear { if shell.stage == .answer, shell.earlier || shell.exact { DispatchQueue.main.async { at.scrollTo("end", anchor: .bottom) } } }
            .onChange(of: shell.earlier || shell.exact && shell.stage == .answer) { _, all in if all { DispatchQueue.main.async { at.scrollTo("end", anchor: .bottom) } } }
        }
    }

    /// The question, and what it can see now.
    @ViewBuilder private func field(_ text: Binding<String>, _ hint: String, _ send: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let reads {
                HStack(spacing: 6) {
                    Icon(.eye, 14)
                    Text(reads ? Wording.AI.readsNow(shell.last) : never ? Wording.AI.readsNever : Wording.AI.readsNot).font(.system(size: 12)).fixedSize()
                    if reads, let last = shell.last { Text(verbatim: last).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.tail).help(last) }
                    Spacer(minLength: 4)
                    if !never { LinkButton(reads ? Wording.AI.stopReading : Wording.AI.startReading, size: 12) { ai.setReading(tab, !reads) } }
                }
                .foregroundStyle(Tint.dim)
            }
            AskField(hint: hint, text: text, busy: shell.busy, typing: $typing, send: send)
        }
    }

    // MARK: From a warning on Servers

    @ViewBuilder private var starts: some View {
        me(shell.sentence)
        if shell.watch?.ran == true {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                dim(Wording.AI.running)
            }
        } else { dim(Wording.AI.whenRun) }
        Button { ai.askShell(tab, shell.sentence) } label: { Tag(Wording.AI.askNow, .up) }.buttonStyle(.pill())
        note(Wording.AI.askGets(shell.server, reads: reads, names: ai.settings.replaceNames, commands: true))
    }

    // MARK: What do you want to do?

    @ViewBuilder private var asks: some View {
        if let last = shell.last {
            VStack(alignment: .leading, spacing: 4) {
                Text(Wording.AI.lastCommand).font(.system(size: 12)).foregroundStyle(Tint.dim)
                mono(last)
            }
        }
        VStack(spacing: 8) {
            ForEach((shell.last == nil ? [] : [Wording.AI.askWhatItPrinted]) + Wording.AI.askThis, id: \.self) { q in
                AskLine(text: q) { ai.askShell(tab, q) }
            }
        }
    }

    private func note(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Icon(.lock, 14)
            Text(s).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Tint.dim)
    }

    // MARK: Whether it reads the session

    private var reads: Bool? { ai.reads(tab, shell.account) }
    private var never: Bool { AIModel.never(tab) }

    /// What was taken out, and the text as it goes.
    private func taken(_ lines: AILines) -> some View {
        HStack(spacing: 6) {
            Icon(.lock, 14)
            Text(Wording.AI.secretsHidden(lines.hidden)).font(.system(size: 12)).fixedSize()
            Spacer(minLength: 4)
            LinkButton(shell.exact ? Wording.AI.hideText : Wording.AI.seeText, size: 12) { ai.showExact(tab) }
        }
        .foregroundStyle(Tint.dim)
    }

    @ViewBuilder private var doubt: some View {
        if let lines = shell.lines {
            me(shell.picked != nil ? Wording.AI.explain(lines: lines.count) : shell.waiting == nil ? shell.sentence : shell.more.last?.question ?? shell.sentence)
            words(Wording.AI.doubtTitle(lines.doubts.count), bold: true)
            CodeBox(text: lines.doubts.joined(separator: "\n"), wide: true)
            note(Wording.AI.doubtText)
            HStack(spacing: 8) {
                Button { ai.settle(tab, hide: true) } label: { Tag(Wording.AI.hideIt(lines.doubts.count), .lock) }.buttonStyle(.pill(.primary))
                Button(Wording.AI.sendAnyway) { ai.settle(tab, hide: false) }.buttonStyle(.pill())
            }
            LinkButton("Cancel") { ai.cancelReading(tab) }.padding(.leading, -4)
        }
    }

    @ViewBuilder private var allow: some View {
        // A follow-up, or a command's result, is asked about in its own words.
        me(shell.waiting == nil ? shell.sentence : shell.more.last?.question ?? shell.sentence)
        words(Wording.AI.letItSee(shell.account), bold: true)
        if shell.account.modelText != nil || shell.account.isLocal { dim(Wording.AI.whereItIs(shell.account)).lineLimit(1).truncationMode(.middle).padding(.top, -8) }
        note(Wording.AI.seesWhat(names: ai.settings.replaceNames) + " " + Wording.AI.askedOnce(shell.account))
        if let lines = shell.lines { taken(lines) }
        if shell.exact, let lines = shell.lines { CodeBox(text: lines.shown, wide: true) }
        HStack(spacing: 8) {
            Button { ai.allowReading(tab, true) } label: { Tag(Wording.AI.allowRead, .up) }.buttonStyle(.pill(.primary))
            Button(Wording.AI.withoutRead) { ai.allowReading(tab, false) }.buttonStyle(.pill())
        }
        LinkButton("Cancel") { ai.cancelReading(tab) }.padding(.leading, -4)
    }

    // MARK: What is sent

    @ViewBuilder private var shows: some View {
        if let lines = shell.lines {
            words(Wording.AI.sendLines(lines.count, shell.account), bold: true)
            if editing {
                let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                TextEditor(text: Binding(get: { lines.text }, set: { ai.editLines(tab, $0) }))
                    .font(.system(size: 12, weight: .medium, design: .monospaced)).lineSpacing(3).scrollContentBackground(.hidden)
                    .padding(EdgeInsets(top: 9, leading: 6, bottom: 9, trailing: 6)).frame(height: 200)
                    .background(Tint.card, in: shape).overlay(shape.strokeBorder(Tint.line))
                    .accessibilityLabel("What is sent")
            } else {
                CodeBox(text: lines.text, wide: true)
            }
            note(shell.account.isLocal ? Wording.AI.askText : Wording.AI.linesNote(names: ai.settings.replaceNames))
            HStack(spacing: 8) {
                Button { ai.sendLines(tab) } label: { Tag(shell.account.isLocal ? "Ask" : "Send", .up) }.buttonStyle(.pill(.primary)).disabled(lines.isEmpty)
                Button("Cancel", action: close).buttonStyle(.pill())
                Spacer(minLength: 4)
                if !editing { LinkButton(Wording.AI.editText) { editing = true } }
            }
        }
    }

    // MARK: The answer

    @ViewBuilder private var answer: some View {
        let first = shell.isAsk ? shell.sentence : Wording.AI.explain(lines: shell.lines?.count ?? 0)
        let turns = [(question: first, answer: shell.answer)] + shell.more, hidden = turns.count - 1
        if hidden > 0 { LinkButton(shell.earlier ? Wording.AI.onlyNewest : Wording.AI.earlier(hidden)) { ai.showEarlier(tab) }.padding(.leading, -4) }
        ForEach(shell.earlier ? Array(turns.indices) : [hidden], id: \.self) { i in
            me(turns[i].question)
            if let a = turns[i].answer {
                ForEach(Array(a.looked.enumerated()), id: \.offset) { _, c in
                    HStack(spacing: 6) { Icon(.eye, 14); Text(verbatim: Wording.AI.lookedUp(c)).font(.system(size: 12)).lineLimit(1).truncationMode(.tail) }
                        .foregroundStyle(Tint.dim).help(c)
                }
                if !a.title.isEmpty { words(a.title, bold: true) }
                if !a.text.isEmpty { words(a.text) }
                ForEach(a.commands) { command($0, a.title, newest: i == hidden) }
            }
        }
        if shell.exact, reads == true, let lines = shell.lines { CodeBox(text: lines.shown, wide: true) }
        if shell.busy {
            AIWaiting(account: shell.account, since: shell.since) { ai.stopShell(tab) }
        }
        if let p = shell.problem {
            AIProblemText(problem: p, account: shell.account) { if shell.answer == nil { ai.againShell(tab) } else { again() } }
        } else if shell.isUnanswered { AIUnanswered { again() } }
    }

    /// Its words may be back in the field: they go now.
    private func again() {
        if question == shell.more.last?.question { question = "" }
        ai.tryAgain(tab)
    }

    private func words(_ s: String, bold: Bool = false) -> some View { AIWords(s, bold: bold) }
    private func mono(_ s: String) -> some View { AIWords(s, mono: true) }
    private func me(_ s: String) -> some View { AIQuestionBubble(text: s) }

    @ViewBuilder private func command(_ c: AIShellAnswer.Command, _ title: String, newest: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous), deletes = c.command.deletes
        let watched = shell.watch.flatMap { $0.command == c.text ? $0 : nil }, there = shell.atPrompt == c.text
        VStack(alignment: .leading, spacing: 9) {
            mono(c.text)
            // The newest can be run again.
            if !newest, shell.ran.contains(c.text) {
                HStack(spacing: 6) { Icon(.check, 14); Text(Wording.AI.wasRun).font(.system(size: 12.5)) }.foregroundStyle(Tint.green)
            } else if newest {
                if watched?.ran == true {
                    HStack(spacing: 8) {
                        dim(Wording.AI.running)
                        Spacer(minLength: 4)
                        LinkButton(Wording.AI.readNow) { ai.readResult(tab) }.fixedSize()
                    }
                } else if c.canBeTyped {
                    dim(there ? Wording.AI.atPromptText(read: watched != nil) : watched != nil ? Wording.AI.whenRun : Wording.AI.does(c))
                    HStack(spacing: 8) {
                        Button { ai.putCommand(tab, c) } label: { Tag(there ? Wording.AI.atPrompt : Wording.AI.putAtPrompt, there ? .check : .enter) }
                            .buttonStyle(.pill(there ? .soft : .primary)).disabled(tab.phase != .connected).help(Wording.AI.notRun)
                        Button { ai.copyCommand(tab, c) } label: { Tag("Copy", .copy) }.buttonStyle(.pill())
                        Button { save(c, title) } label: { Icon(.snippets, 15) }.buttonStyle(.round(.soft, 30)).help(Wording.AI.saveSnippet).accessibilityLabel(Wording.AI.saveSnippet)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Icon(.warning, 14).foregroundStyle(Tint.amber)
                        dim(Wording.AI.carefulText(c.command))
                    }
                    Button { ai.copyCommand(tab, c) } label: { Tag("Copy", .copy) }.buttonStyle(.pill(.primary))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(deletes ? Tint.amberBack : Tint.card, in: shape)
        .overlay(shape.strokeBorder(deletes ? .clear : Tint.line))
    }

    private func dim(_ s: String) -> some View { Text(s).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true) }

    private func save(_ c: AIShellAnswer.Command, _ title: String) {
        let m = TerminalModel.shared
        m.snippets.append(Snippet(name: title.isEmpty ? c.text : title, command: c.text))
        m.saveSnippets()
        AppModel.shared.showToast(Wording.AI.snippetSaved)
    }
}

// MARK: - Shared with Ask on the Servers page

/// What the AI wrote, or a command.
struct AIWords: View {
    let text: String
    var bold = false, mono = false
    init(_ text: String, bold: Bool = false, mono: Bool = false) { (self.text, self.bold, self.mono) = (text, bold, mono) }
    var body: some View {
        Text(verbatim: text).font(mono ? .system(size: 12, weight: .medium, design: .monospaced) : .system(size: 13, weight: bold ? .semibold : .regular))
            .lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

/// What the person asked.
struct AIQuestionBubble: View {
    let text: String
    var body: some View {
        AIWords(text).padding(.horizontal, 12).padding(.vertical, 8)
            .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// "Asking…", and after half a minute how long it has been. The seconds are
/// for the eye: they are not read aloud.
struct AIWaiting: View {
    let account: AIAccount
    let since: Date
    let stop: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            TimelineView(.periodic(from: since, by: 1)) { t in
                let s = max(0, Int(t.date.timeIntervalSince(since)))
                Text(Wording.AI.waiting(account, s)).font(.system(size: 13)).monospacedDigit().foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(s < 30 ? Wording.AI.asking : Wording.AI.waiting(account))
            }
            Spacer(minLength: 4)
            LinkButton("Stop", action: stop)
        }
    }
}

/// Under a follow-up that was stopped. Nothing goes by itself.
struct AIUnanswered: View {
    let again: () -> Void
    var body: some View {
        Text(Wording.AI.noAnswerYet).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        Button(action: again) { Tag("Try again", .retry) }.buttonStyle(.pill())
    }
}

struct AIProblemText: View {
    let problem: AIProblem
    let account: AIAccount
    let again: () -> Void
    var body: some View {
        AIWords(Wording.AI.title(problem), bold: true)
        AIWords(Wording.AI.problem(problem, account))
        HStack(spacing: 8) {
            if problem == .limitReached, account.kind == .chatgpt {
                Button { if let u = URL(string: ChatGPTSignIn.usage) { NSWorkspace.shared.open(u) } } label: { Tag(Wording.AI.manageUsage, .open) }.buttonStyle(.pill(.primary))
                retry(.soft)
            } else if [.signInAgain, .planNotShared, .noModel, .notInstalled].contains(problem) {
                Button("Open Settings") { MainNav.shared.go(.settings(.agents)); MainNav.shared.reveal() }.buttonStyle(.pill(.primary))
                retry(.soft)
            } else { retry(.primary) }
        }
    }

    private func retry(_ kind: Pill.Kind) -> some View { Button(action: again) { Tag("Try again", .retry) }.buttonStyle(.pill(kind)) }
}

/// A question to press, before the first one.
struct AskLine: View {
    let text: String
    let action: () -> Void
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            Text(text).font(.system(size: 13)).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 9)
                .background(Tint.card, in: shape).overlay(shape.strokeBorder(Tint.line)).contentShape(shape)
        }
        .buttonStyle(.plain)
    }
}
