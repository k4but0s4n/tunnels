import CTunnelsGTK
import Foundation
import TunnelsCore

// AI in a session, in a box under its terminal: a question about the session,
// and selected lines explained. Nothing here presses Return.

/// What is open under a session's terminal.
final class SessionAI {
    /// The question is being written, the lines are shown before they are
    /// sent, the person chooses whether it reads the session, or it was asked.
    enum Stage { case asks, shows, allow, answer }
    unowned let session: Session
    private(set) var stage: Stage
    private var account: AIAccount
    private var sentence = ""
    /// Selected lines, or the session's; nil before a question.
    private var lines: AILines?
    /// Opened with "Ask", not for selected lines.
    private let isAsk: Bool
    /// A follow-up that waits for that choice.
    private var pending: String?
    private var answer: AIShellAnswer?
    private var more: [(question: String, answer: AIShellAnswer?)] = []
    private var busy = false
    private var problem: AIProblem?
    private var cancel = AICancel()
    private var draft = ""
    private var moved = false
    /// Counts what changed, so that it is only built again for that.
    private(set) var version = 0

    private var ai: AI { AI.shared }

    private init(_ s: Session, _ stage: Stage, _ a: AIAccount, _ l: AILines? = nil) { session = s; self.stage = stage; account = a; lines = l; isAsk = l == nil }

    private func changed() { version += 1; MainWindow.shared.refresh() }

    // MARK: Opening and closing

    static func ask(_ s: Session) {
        let set = AI.shared.settings
        guard set.canUseTerminal, let a = set.accounts.first, s.phase == .connected else { return }
        s.ai?.cancel.cancel()
        let me = SessionAI(s, .asks, a)
        s.ai = me
        me.changed()
        guard s.serverKind == nil, let cp = s.controlPath else { return }
        // Over the session's own connection: no login.
        let r = RemoteScript(tunnel: s.host.server, controlPath: cp, builder: SSHCommandBuilder(controlDirectory: AppPaths.controlDirectory))
        background({ AITerminal.kind(r.run(AITerminal.kindScript)) }) { [weak s, weak me] k in
            guard let k else { return }
            s?.serverKind = k
            if let me, me.stage == .asks, let l = me.gets { setText(l, me.getsText) }
        }
    }

    /// "Explain these lines…": they are shown first, by the same rule as a
    /// report about a tunnel.
    static func explain(_ selected: String, _ s: Session) {
        let set = AI.shared.settings
        guard set.canUseTerminal, let a = set.accounts.first else { return }
        let l = AILines(ServerSays.copied(selected), on: s.host, tunnels: Service.shared.tunnels, prompt: s.term?.lineToCursor ?? "", replaceNames: set.replaceNames)
        guard !l.isEmpty else { return }
        s.ai?.cancel.cancel()
        let me = SessionAI(s, .shows, a, l)
        s.ai = me
        if set.showsFirst(a) { me.changed() } else { me.run() }
    }

    func close() {
        cancel.cancel()
        guard session.ai === self else { return }
        session.ai = nil
        MainWindow.shared.refresh()
        session.term?.focus()
    }

    func left(_ a: AIAccount) { if account.id == a.id { cancel.cancel(); session.ai = nil } }

    // MARK: Asking

    /// Another AI or model, before it is asked.
    private func set(_ a: AIAccount) {
        account = a
        ai.change { s in if let i = s.accounts.firstIndex(where: { $0.id == a.id }) { s.accounts[i] = a } }
        ai.prefer(a)
        if stage == .allow { begin(pending) } else { changed() }
    }

    private func ask() {
        sentence = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sentence.isEmpty { begin(nil) }
    }

    // MARK: Whether it reads the session

    private var reads: Bool? { ai.settings.reads(account, session.aiReads) }
    private var getsText: String { Wording.AI.askGets(session.serverKind, reads: reads, names: ai.settings.replaceNames) }

    /// Takes the session as it is now with the question or the follow-up, when
    /// this AI may read it. The first time the person sees it and chooses.
    private func begin(_ question: String?) {
        let may = reads, now = session.term?.recentText ?? ""
        attach(may == false ? "" : now, question)
        guard may == nil, !now.isEmpty else { return run(question) }
        (stage, pending) = (.allow, question)
        changed()
    }

    private func attach(_ now: String, _ question: String?) {
        let prompt = session.term?.lineToCursor ?? ""
        if question != nil { return lines?.look(now, prompt: prompt, small: account.isLocal) ?? () }
        lines = AILines(session: now, asked: sentence, server: session.serverKind, on: session.host, tunnels: Service.shared.tunnels, prompt: prompt, replaceNames: ai.settings.replaceNames, small: account.isLocal)
    }

    /// The person's choice. What was shown is what goes.
    private func allow(_ yes: Bool) {
        guard stage == .allow else { return }
        session.aiReads[account.id] = yes
        let q = pending
        pending = nil
        if !yes { attach("", q) }
        run(q)
    }

    /// Back from that choice, with nothing sent.
    private func back() {
        pending = nil
        more.removeAll { $0.answer == nil }
        stage = answer == nil ? .asks : .answer
        changed()
    }

    /// Changes it. Let it: the next question shows what goes first.
    private func reading() -> W? {
        guard let r = reads else { return nil }
        return button(r ? Wording.AI.stopReading : Wording.AI.startReading, nil, .link) { [self] in session.aiReads[account.id] = r ? false : nil; moved = !more.isEmpty; changed() }
    }

    /// The same question again, also to another AI.
    private func again(_ a: AIAccount? = nil) {
        let a = a ?? account, first = !isAsk && ai.settings.showsAgain(account, a)
        cancel.cancel()
        (account, answer, more, busy, problem, lines) = (a, nil, [], false, nil, isAsk ? nil : lines?.fresh)
        ai.prefer(a)
        if isAsk { return begin(nil) }
        guard first else { return run() }
        stage = .shows
        changed()
    }

    private func followUp() {
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy, answer != nil else { return }
        draft = ""
        more.append((q, nil))
        begin(q)
    }

    private func run(_ question: String? = nil) {
        guard !busy else { return }
        let mine = AICancel(), who = account, before = lines, engine = ai.engine
        (stage, busy, problem, cancel, moved) = (.answer, true, nil, mine, question != nil)
        changed()
        ai.work({ () -> (AIAccount, AILines?, AIShellAnswer) in
            guard var l = before else { throw AIProblem.unclear }
            let who = try engine.ready(who)
            let a = try l.ask(engine, who, followUp: question, cancel: mine)
            return (who, l, a)
        }) { [weak self] r in
            // Closed, stopped, or asked again meanwhile.
            guard let self, cancel === mine, session.ai === self else { return }
            busy = false
            switch r {
            case .success(let (who, l, a)):
                (account, lines) = (who, l)
                if question == nil { answer = a } else { more[more.count - 1].answer = a; moved = true }
            case .failure(let p):
                if question != nil { more.removeLast() }
                problem = p
            }
            changed()
        }
    }

    /// Stops a question. What was answered before stays.
    private func stop() {
        cancel.cancel()
        (cancel, busy) = (AICancel(), false)
        if answer != nil { more.removeAll { $0.answer == nil } } else { stage = isAsk ? .asks : .shows }
        changed()
    }

    // MARK: The box

    /// The line that says what is sent, while the box for a sentence is there.
    private var gets: W?

    /// `room`: the most it may take from the terminal. `had`: the keyboard was
    /// in it, so it stays there. Someone typing in the terminal keeps typing.
    func box(_ room: Int, had: Bool) -> W {
        let head = hbox(8, pad(top(css("acc", drawn(.spark, 16))), 5, 0, 0, 0), wide(para(title, "sb", selectable: true)), top(iconButton(.close, "Close (Esc)", .flat, small: true) { [self] in close() }))
        let out = css("aibox", vbox(11, head))
        gets = nil
        for w in stage == .asks ? asks() : stage == .shows ? shows(room) : stage == .allow ? allows(room) : answered(room, had) { tg_append(out, w) }
        if stage == .answer, had, busy || more.isEmpty { gtk_widget_set_focusable(out, 1); onMain { gtk_widget_grab_focus(out) } }
        onKey(out, first: true) { [weak self] k, _ in if k == Key.escape { self?.close(); return true }; return false }
        return out
    }

    private var title: String {
        switch stage {
        case .asks: return Wording.AI.askWhat(session.host.name)
        case .allow: return Wording.AI.letItRead(account)
        case .shows: return Wording.AI.sendLines(lines?.count ?? 0, account)
        case .answer:
            if let a = answer { return a.title.isEmpty ? sentence : a.title }
            if let p = problem { return Wording.AI.title(p) }
            return sentence.isEmpty ? Wording.AI.asking : sentence
        }
    }

    private func fitted(_ w: W, _ room: Int) -> W {
        let s = tg_scroll(w, 0)!
        tg_scroll_natural(s, Int32(max(70, room - 150)))
        return s
    }
    private func lock(_ s: String) -> (W, W) {
        let l = para(s, "dim s")
        return (css("dim", hbox(8, top(drawn(.lock, 14)), wide(l))), l)
    }

    private func asks() -> [W] {
        let go = button(Wording.AI.ask, nil, .primary) { [self] in ask() }
        let can = { [self] in enabled(go, !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
        let e = entry(sentence, hint: Wording.AI.askHint) { [self] in sentence = $0; can() }
        named(e, Wording.AI.askWhat(session.host.name))
        on(e, "activate") { [self] in ask() }
        can()
        onMain { gtk_widget_grab_focus(e) }
        let (row, l) = lock(getsText)
        gets = l
        return [css("askbox", hbox(6, wide(e), go)), hbox(8, wide(row), reading()), rule(), usage({ [self] in set($0) }) { [self] in set(account.with($0)) }]
    }

    private func pickers() -> [W?] {
        let all = ai.settings.accounts
        let pick = all.count > 1 ? choice(all.map(\.name), at: all.firstIndex { $0.id == account.id } ?? 0) { [self] i in onMain { [self] in set(all[i]) } } : nil
        return [pick, modelMenu(account, again: { [weak self] in self?.changed() }) { [self] in set(account.with($0)) }]
    }

    private func allows(_ room: Int) -> [W] {
        guard let l = lines else { return [] }
        let p = pickers(), yes = button(Wording.AI.allowRead, .up, .primary) { [self] in allow(true) }
        onMain { gtk_widget_grab_focus(yes) }
        // The newest lines are the ones on the screen.
        let shown = fitted(codeBox(l.next), room)
        after(0.05) { [weak self] in if let self, session.ai === self, stage == .allow { tg_scroll_to(shown, 1e9) } }
        return [shown, lock(Wording.AI.readNote(account, names: ai.settings.replaceNames)).0,
                hbox(8, p[0], p[1], spacer(), button("Cancel") { [self] in back() }, button(Wording.AI.withoutRead) { [self] in allow(false) }, yes)]
    }

    private func shows(_ room: Int) -> [W] {
        guard let l = lines else { return [] }
        let shown = fitted(codeBox(l.text), room), area = textArea(l.text, height: max(80, min(220, room / 2))) { [self] in lines?.text = $0 }
        named(area.view, "What is sent")
        visible(area.box, false)
        var edit: W!
        edit = button(Wording.AI.editText, nil, .link) { visible(shown, false); visible(area.box, true); visible(edit, false); gtk_widget_grab_focus(area.view) }
        let p = pickers()
        let send = button(account.isLocal ? "Ask" : "Send", .up, .primary) { [self] in if lines?.isEmpty == false { run() } }
        onMain { gtk_widget_grab_focus(send) }
        return [shown, area.box, lock(account.isLocal ? Wording.AI.askText : Wording.AI.linesNote(names: ai.settings.replaceNames)).0,
                hbox(8, edit, spacer(), p[0], p[1], button("Cancel") { [self] in close() }, send)]
    }

    private func words(_ s: String, _ c: String = "") -> W { para(s, c, selectable: true) }

    private func answered(_ room: Int, _ had: Bool) -> [W] {
        let models = usage({ [self] in again($0) }) { [self] m in ai.use(m, for: account); again(account.with(m)) }
        let waiting = hbox(8, wide(text(Wording.AI.asking + " " + account.name, "dim")), button("Stop", nil, .link) { [self] in stop() })
        guard let a = answer else {
            guard let p = problem else { return [waiting] }
            let b: W
            if p == .limitReached, account.kind == .chatgpt { b = button(Wording.AI.manageUsage, .open, .primary) { openLink(ChatGPTSignIn.usage) } } else if [.signInAgain, .planNotShared, .noModel, .notInstalled].contains(p) {
                b = button("Open Settings", nil, .primary) { MainWindow.shared.show(.settings(.agents)) }
            } else { b = button("Try again", .retry, .primary) { [self] in again() } }
            return [words(Wording.AI.problem(p, account)), start(b), rule(), models]
        }
        let one = isAsk && a.commands.count == 1, inner = vbox(11)
        if !a.text.isEmpty { tg_append(inner, words(a.text)) }
        a.commands.forEach { tg_append(inner, command($0, one)) }
        var last: W?
        for m in more {
            let q = end(css("me", para(m.question, selectable: true)))
            last = q
            tg_append(inner, q)
            guard let x = m.answer else { continue }
            if !x.text.isEmpty { tg_append(inner, words(x.text)) }
            x.commands.forEach { tg_append(inner, command($0, false)) }
        }
        let s = fitted(inner, room)
        if moved, let last { moved = false; after(0.15) { [weak self] in if self?.session.ai === self, self != nil { tg_scroll_top(s, last) } } }
        var out = [s]
        if busy { out.append(waiting) }
        if let p = problem { out.append(words(Wording.AI.problem(p, account), "warn")) }
        do {
            let send = iconButton(.up, "Send", .primary, small: true) { [self] in followUp() }
            let can = { [self] in enabled(send, !busy && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            let e = entry(draft, hint: Wording.AI.followUp) { [self] in draft = $0; can() }
            named(e, Wording.AI.followUp)
            on(e, "activate") { [self] in followUp() }
            can()
            if had, !busy, !more.isEmpty { onMain { gtk_widget_grab_focus(e) } }
            out.append(css("askbox", hbox(6, wide(e), send)))
        }
        if let r = reading() { out.append(css("dim", hbox(6, drawn(.lock, 13), text(reads == true ? Wording.AI.readsNow : Wording.AI.readsNot, "dim s"), r, spacer()))) }
        return out + [models]
    }

    private func command(_ c: AIShellAnswer.Command, _ one: Bool) -> W {
        let code = wide(codeBox(c.text)), copyIt = middle(button("Copy", .copy) { copy(c.text) })
        guard c.canBeTyped else {
            return css("note warn", vbox(9, hbox(8, css("warn", drawn(.warning, 16)), wide(text(Wording.AI.carefulTitle(c.command), "sb")), text(c.does, "dim s")),
                                         hbox(8, code, copyIt), para(Wording.AI.carefulText(c.command), "dim s")))
        }
        let put = middle(help(button(Wording.AI.putAtPrompt, .enter, .primary) { [self] in _ = Sessions.shared.put(c.command, session) }, Wording.AI.notRun))
        guard one else { return vbox(5, hbox(8, code, put), para(Wording.AI.does(c), "dim s")) }
        let keep = button(Wording.AI.saveSnippet, .code) { [self] in
            do { try SnippetStore().save(SnippetStore().load() + [Snippet(name: title, command: c.text)]); MainWindow.shared.toast(Wording.AI.snippetSaved) } catch { MainWindow.shared.toast("Couldn't save the snippets: \(error)") }
        }
        return vbox(11, code, para(Wording.AI.does(c), "dim s"), hbox(8, put, copyIt, keep, spacer(), text(Wording.AI.notRun, "dim s")))
    }

    /// Whose plan or key it is, and which model.
    private func usage(_ other: @escaping (AIAccount) -> Void, _ pick: @escaping (AIEngine.Model) -> Void) -> W {
        let menu = modelMenu(account, others: ai.settings.others(than: account), other: other, again: { [weak self] in self?.changed() }, pick)
        let s = menu != nil ? Wording.AI.usage(account) : Wording.AI.usageAndModel(account), l = text(s.hasPrefix("Using ") ? String(s.dropFirst(6)) : s, "dim s")
        gtk_widget_set_hexpand(l, 0)
        return hbox(6, css("dim", drawn(.spark, 13)), l, menu.map(middle), spacer(), account.kind == .chatgpt ? button(Wording.AI.manageUsage, nil, .link) { openLink(ChatGPTSignIn.usage) } : nil)
    }
}
