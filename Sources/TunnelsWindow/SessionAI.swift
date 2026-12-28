import CTunnelsGTK
import Foundation
import TunnelsCore

// "Ask", beside a session's terminal, or under it where that is narrow: a
// question about the session, and selected lines explained. Nothing here
// presses Return.

/// What is open for a session.
final class SessionAI {
    /// The question is being written, the lines are shown before they are
    /// sent, the person says whether something is a password, or chooses
    /// whether it reads the session, or it was asked.
    enum Stage { case asks, shows, doubt, allow, answer }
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
    /// The field had the keyboard once: then it stays where the person put it.
    private var opened = false
    /// Shown with the newest answer.
    private var earlier = false, exact = false
    /// A suggested command that may run, and those that did.
    private var watch: CommandWatch?
    private var ran: Set<String> = []
    /// The selected lines as they are, while something in them may be a password.
    private var picked: String?
    /// The saved hosts' passwords, which never go; nil until they are read.
    private var known: [String]?
    /// The last command that can be seen.
    private var last: String?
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
        me.follow()
        me.learn {}
        me.changed()
        guard s.serverKind == nil, let cp = s.controlPath else { return }
        // Over the session's own connection: no login.
        let r = RemoteScript(tunnel: s.host.server, controlPath: cp, builder: SSHCommandBuilder(controlDirectory: AppPaths.controlDirectory))
        background({ AITerminal.kind(r.run(AITerminal.kindScript)) }) { [weak s, weak me] k in
            guard let k else { return }
            s?.serverKind = k
            if me?.stage == .asks { me?.changed() }
        }
    }

    /// "Explain these lines…": they are shown first, by the same rule as a
    /// report about a tunnel.
    static func explain(_ selected: String, _ s: Session) {
        let set = AI.shared.settings
        guard set.canUseTerminal, !s.neverAI, let a = set.accounts.first else { return }
        let prompt = s.term?.lineToCursor ?? ""
        background(passwords) { [weak s] known in
            guard let s, !s.neverAI else { return }
            let l = AILines(ServerSays.copied(selected), on: s.host, tunnels: Service.shared.tunnels, prompt: prompt, replaceNames: set.replaceNames, known: known + s.aiHides, fine: s.aiFine)
            guard !l.isEmpty else { return }
            s.ai?.cancel.cancel()
            let me = SessionAI(s, l.doubts.isEmpty ? .shows : .doubt, a, l)
            me.known = known
            if !l.doubts.isEmpty { me.picked = selected }
            s.ai = me
            me.follow()
            if set.showsFirst(a) || !l.doubts.isEmpty { me.changed() } else { me.run() }
        }
    }

    private static func passwords() -> [String] { SavedHostStore().passwordAccounts().compactMap(Keyring.load) }
    private func learn(_ then: @escaping () -> Void) {
        if known != nil { return then() }
        background(Self.passwords) { [weak self] k in
            guard let self, session.ai === self else { return }
            known = k
            then()
        }
    }

    func close() {
        cancel.cancel()
        guard session.ai === self else { return }
        session.ai = nil
        MainWindow.shared.refresh()
        session.term?.focus()
    }

    func left(_ a: AIAccount) { if account.id == a.id { cancel.cancel(); session.ai = nil } }

    // MARK: Following the session

    /// While it is open: which command ran last, and whether a suggested one
    /// has ended. Nothing is sent for the first.
    private func follow() {
        look()
        session.term?.onReturn = { [weak self] line in
            guard let self, session.ai === self, watch != nil else { return }
            watch?.pressedReturn(line)
            if watch?.ran == true { changed() }
        }
        every(0.5) { [weak self] in
            guard let self, session.ai === self else { return false }
            look()
            return true
        }
    }

    private func look() {
        guard let t = session.term else { return }
        let line = t.lineToCursor, seen = t.isFull ? last : ShellPrompt(line)?.last(in: t.lastRows) ?? last
        if seen != last { last = seen; changed() }
        if watch?.ended(line, full: t.isFull) == true { result() }
    }

    /// A command from an answer: its output is read when it ends, if this AI
    /// may read the session.
    private func suggest(_ c: AICommand) {
        guard reads == true, let t = session.term else { return }
        watch = CommandWatch(c.text, line: t.lineToCursor)
        changed()
    }

    /// Goes on with what it printed.
    private func result() {
        guard let w = watch, reads == true, !busy, answer != nil else { return }
        watch = nil
        ran.insert(w.command)
        more.append((Wording.AI.after(w.command), nil))
        begin(AITerminal.ran(w.command))
    }

    // MARK: Asking

    /// Another AI or model, before it is asked.
    private func set(_ a: AIAccount) {
        account = a
        ai.change { s in if let i = s.accounts.firstIndex(where: { $0.id == a.id }) { s.accounts[i] = a } }
        ai.prefer(a)
        if [.allow, .doubt].contains(stage) { begin(pending) } else { changed() }
    }

    private func ask() {
        sentence = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sentence.isEmpty { begin(nil) }
    }

    // MARK: Whether it reads the session

    private var reads: Bool? { ai.settings.reads(account, session.aiReads, never: session.neverAI) }
    private var getsText: String { Wording.AI.askGets(session.serverKind, reads: reads, names: ai.settings.replaceNames) }

    /// Takes the session as it is now with the question or the follow-up, when
    /// this AI may read it. The first time the person sees it and chooses.
    private func begin(_ question: String?) {
        guard known != nil else { return learn { [self] in begin(question) } }
        let may = reads, now = session.term?.recentText ?? ""
        attach(may == false ? "" : now, question)
        if may != false, lines?.doubts.isEmpty == false {
            (stage, pending) = (.doubt, question)
            return changed()
        }
        guard may == nil, !now.isEmpty else { return run(question) }
        (stage, pending) = (.allow, question)
        changed()
    }

    private func attach(_ now: String, _ question: String?) {
        let prompt = session.term?.lineToCursor ?? ""
        let known = (known ?? []) + session.aiHides
        if question != nil { return lines?.look(now, prompt: prompt, small: account.isLocal, known: known, fine: session.aiFine) ?? () }
        lines = AILines(session: now, asked: sentence, server: session.serverKind, on: session.host, tunnels: Service.shared.tunnels, prompt: prompt, replaceNames: ai.settings.replaceNames, small: account.isLocal, known: known, fine: session.aiFine)
    }

    /// Whether what looked like a password is one. Then it goes on.
    private func settle(hide: Bool) {
        guard stage == .doubt, let d = lines?.doubts else { return }
        if hide { session.aiHides += d } else { session.aiFine.formUnion(d) }
        if linesAreKept() { return }
        if let picked { return Self.explain(picked, session) }
        begin(pending)
    }

    /// The person's choice. What was shown is what goes.
    private func allow(_ yes: Bool) {
        guard stage == .allow else { return }
        // The host may have been shut to AI while this was asked.
        let yes = yes && !session.neverAI
        session.aiReads[account.id] = yes
        exact = false
        let q = pending
        pending = nil
        if !yes { attach("", q) }
        run(q)
    }

    /// Back from that choice, with nothing sent.
    private func back() {
        if !isAsk, answer == nil { return close() }
        (pending, exact) = (nil, false)
        more.removeAll { $0.answer == nil }
        stage = answer == nil ? .asks : .answer
        changed()
    }

    /// Changes it. Let it: the next question shows what goes first.
    private func reading() -> W? {
        guard let r = reads, !session.neverAI else { return nil }
        return button(r ? Wording.AI.stopReading : Wording.AI.startReading, nil, .link) { [self] in session.aiReads[account.id] = r ? false : nil; watch = nil; changed() }
    }

    /// The same question again, also to another AI.
    private func again(_ a: AIAccount? = nil) {
        if linesAreKept() { return }
        let a = a ?? account, first = !isAsk && ai.settings.showsAgain(account, a)
        cancel.cancel()
        (watch, ran, earlier) = (nil, [], false)
        (account, answer, more, busy, problem, lines) = (a, nil, [], false, nil, isAsk ? nil : lines?.fresh)
        ai.prefer(a)
        if isAsk { return begin(nil) }
        guard first else { return run() }
        stage = .shows
        changed()
    }

    /// Selected lines of a host that was shut to AI meanwhile: they stay here.
    private func linesAreKept() -> Bool {
        guard !isAsk, session.neverAI else { return false }
        close()
        MainWindow.shared.toast(Wording.AI.readsNever)
        return true
    }

    private func followUp() {
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy, answer != nil else { return }
        draft = ""
        watch = nil
        more.append((q, nil))
        begin(q)
    }

    private func run(_ question: String? = nil) {
        guard !busy, question != nil || !linesAreKept() else { return }
        let mine = AICancel(), who = account, before = lines, engine = ai.engine
        (stage, busy, problem, cancel) = (.answer, true, nil, mine)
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
                if question == nil { answer = a } else { more[more.count - 1].answer = a }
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

    // MARK: The panel

    /// `room`: the most it may take from the terminal above it; nil: beside
    /// it. `had`: the keyboard was in it, so it stays there. Someone typing in
    /// the terminal keeps typing.
    func box(_ room: Int?, had: Bool) -> W {
        let out = css(room == nil ? "aibox beside" : "aibox", vbox(12))
        if room == nil { tall(out) }
        tg_append(out, hbox(8, wide(text(Wording.AI.ask, "sb")), models(), iconButton(.close, "Close (Esc)", .flat, small: true) { [self] in close() }))
        let inner = vbox(12), foot = vbox(8)
        switch stage {
        case .asks: asks(inner, foot, had)
        case .shows: shows(inner)
        case .doubt: doubts(inner)
        case .allow: allows(inner)
        case .answer: answered(inner, foot, had)
        }
        let s = tg_scroll(inner, 0)!
        if let room { tg_scroll_natural(s, Int32(max(70, room - 130))) } else { tall(s) }
        tg_append(out, s)
        if gtk_widget_get_first_child(foot) != nil { tg_append(out, foot) }
        // The newest is at the end.
        if earlier || exact && stage == .answer { after(0.1) { [weak self] in if let self, session.ai === self { tg_scroll_to(s, 1e9) } } }
        if [.allow, .doubt].contains(stage) || stage == .answer && had && (busy || answer == nil) { gtk_widget_set_focusable(out, 1); keyboard(out) }
        onKey(out, first: true) { [weak self] k, _ in if k == Key.escape { self?.close(); return true }; return false }
        return out
    }

    /// Gives it the keyboard, unless the panel was built again meanwhile.
    private func keyboard(_ w: W, _ done: @escaping () -> Void = {}) {
        let mine = version
        onMain { [self] in if version == mine, session.ai === self { tg_focus_on(w); done() } }
    }

    /// Which AI and model. After an answer it is asked the same again.
    private func models() -> W? {
        let done = stage == .answer
        return modelMenu(account, others: ai.settings.others(than: account), other: { [self] in if done { again($0) } else { set($0) } }, again: { [weak self] in self?.changed() }) { [self] m in
            guard done else { return set(account.with(m)) }
            ai.use(m, for: account)
            again(account.with(m))
        } ?? text(account.name, "dim s")
    }

    private func words(_ s: String, _ c: String = "") -> W { para(s, c, selectable: true) }
    private func lock(_ s: String) -> W { css("dim", hbox(8, top(drawn(.lock, 14)), wide(para(s, "dim s")))) }
    private func me(_ s: String) -> W { end(css("me", para(s, selectable: true))) }

    /// The question, and what it can see now.
    private func field(_ foot: W, _ had: Bool) {
        let first = stage == .asks
        if !first, reads == true, let l = lines, !l.next.isEmpty { tg_append(foot, taken(l)) }
        if let reads {
            let link = reading()
            tg_append(foot, css("dim", hbox(6, drawn(.eye, 14), css("s", css("dim", tg_label(reads ? Wording.AI.readsNow(last) : session.neverAI ? Wording.AI.readsNever : Wording.AI.readsNot)!)), wide(text(reads ? last ?? "" : "", "mono s")), link)))
        }
        let send = iconButton(.up, "Send", .primary, small: true) { [self] in first ? ask() : followUp() }
        let can = { [self] in enabled(send, !busy && !(first ? sentence : draft).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
        let hint = first ? Wording.AI.askHint : Wording.AI.followUp
        let e = entry(first ? sentence : draft, hint: hint) { [self] in if first { sentence = $0 } else { draft = $0 }; can() }
        named(e, hint)
        on(e, "activate") { [self] in first ? ask() : followUp() }
        can()
        if first && !opened || had && !busy { keyboard(e) { [self] in opened = true } }
        tg_append(foot, css("askbox", hbox(6, wide(e), send)))
    }

    /// What was taken out, and the text as it goes.
    private func taken(_ l: AILines) -> W {
        css("dim", hbox(6, drawn(.lock, 14), wide(text(Wording.AI.secretsHidden(l.hidden), "dim s")), button(exact ? Wording.AI.hideText : Wording.AI.seeText, nil, .link) { [self] in exact.toggle(); changed() }))
    }

    private func doubts(_ inner: W) {
        guard let l = lines else { return }
        tg_append(inner, me(!isAsk && pending == nil ? Wording.AI.explain(lines: l.count) : pending.map { q in more.last?.question ?? q } ?? sentence))
        tg_append(inner, para(Wording.AI.doubtTitle(l.doubts.count), "sb"))
        tg_append(inner, codeBox(l.doubts.joined(separator: "\n")))
        tg_append(inner, lock(Wording.AI.doubtText))
        tg_append(inner, hbox(8, button(Wording.AI.hideIt(l.doubts.count), .lock, .primary) { [self] in settle(hide: true) }, button(Wording.AI.sendAnyway) { [self] in settle(hide: false) }))
        tg_append(inner, start(button("Cancel", nil, .link) { [self] in back() }))
    }

    private func asks(_ inner: W, _ foot: W, _ had: Bool) {
        if let last { tg_append(inner, vbox(4, text(Wording.AI.lastCommand, "dim s"), para(last, "mono s", selectable: true))) }
        let picks = vbox(8)
        for q in (last == nil ? [] : [Wording.AI.askWhatItPrinted]) + Wording.AI.askThis {
            let b = css("ask", button(q) { [self] in sentence = q; ask() })
            if let c = gtk_widget_get_first_child(b) { gtk_widget_set_halign(c, GTK_ALIGN_START) }
            tg_append(picks, b)
        }
        tg_append(inner, picks)
        tg_append(foot, lock(getsText))
        field(foot, had)
    }

    private func allows(_ inner: W) {
        guard let l = lines else { return }
        tg_append(inner, me(pending.map { q in more.last?.question ?? q } ?? sentence))
        tg_append(inner, para(Wording.AI.letItRead(account), "sb"))
        tg_append(inner, lock(Wording.AI.readNote(account, names: ai.settings.replaceNames)))
        tg_append(inner, taken(l))
        if exact { tg_append(inner, codeBox(l.next)) }
        let yes = button(Wording.AI.allowRead, .up, .primary) { [self] in allow(true) }
        tg_append(inner, hbox(8, yes, button(Wording.AI.withoutRead) { [self] in allow(false) }))
        tg_append(inner, start(button("Cancel", nil, .link) { [self] in back() }))
    }

    private func shows(_ inner: W) {
        guard let l = lines else { return }
        let shown = codeBox(l.text), area = textArea(l.text, height: 200) { [self] in lines?.text = $0 }
        named(area.view, "What is sent")
        visible(area.box, false)
        var edit: W!
        edit = button(Wording.AI.editText, nil, .link) { visible(shown, false); visible(area.box, true); visible(edit, false); gtk_widget_grab_focus(area.view) }
        let send = button(account.isLocal ? "Ask" : "Send", .up, .primary) { [self] in if lines?.isEmpty == false { run() } }
        keyboard(send)
        for w in [para(Wording.AI.sendLines(l.count, account), "sb"), shown, area.box, lock(account.isLocal ? Wording.AI.askText : Wording.AI.linesNote(names: ai.settings.replaceNames)),
                  hbox(8, send, button("Cancel") { [self] in close() }, spacer(), edit)] { tg_append(inner, w) }
    }

    private func answered(_ inner: W, _ foot: W, _ had: Bool) {
        let first = isAsk ? sentence : Wording.AI.explain(lines: lines?.count ?? 0)
        let turns = [(question: first, answer: answer)] + more, hidden = turns.count - 1
        if hidden > 0 { tg_append(inner, start(button(earlier ? Wording.AI.onlyNewest : Wording.AI.earlier(hidden), nil, .link) { [self] in earlier.toggle(); changed() })) }
        for (i, t) in turns.enumerated() where earlier || i == hidden {
            tg_append(inner, me(t.question))
            guard let a = t.answer else { continue }
            if !a.title.isEmpty { tg_append(inner, words(a.title, "sb")) }
            if !a.text.isEmpty { tg_append(inner, words(a.text)) }
            a.commands.forEach { tg_append(inner, command($0, a.title, i == hidden)) }
        }
        if busy { tg_append(inner, hbox(8, wide(text(Wording.AI.asking, "dim")), button("Stop", nil, .link) { [self] in stop() })) }
        if let p = problem {
            tg_append(inner, words(Wording.AI.title(p), "sb"))
            tg_append(inner, words(Wording.AI.problem(p, account)))
            if p == .limitReached, account.kind == .chatgpt { tg_append(inner, start(button(Wording.AI.manageUsage, .open, .primary) { openLink(ChatGPTSignIn.usage) })) } else if [.signInAgain, .planNotShared, .noModel, .notInstalled].contains(p) {
                tg_append(inner, start(button("Open Settings", nil, .primary) { MainWindow.shared.show(.settings(.agents)) }))
            } else if answer == nil { tg_append(inner, start(button("Try again", .retry, .primary) { [self] in again() })) }
        }
        if exact, reads == true, let l = lines { tg_append(inner, codeBox(l.next)) }
        if answer != nil { field(foot, had) }
    }

    private func command(_ c: AIShellAnswer.Command, _ title: String, _ newest: Bool) -> W {
        let deletes = c.command.deletes, out = css(deletes ? "note warn" : "codebox", vbox(9, para(c.text, "mono s", selectable: true)))
        // The newest can be run again.
        if !newest {
            if ran.contains(c.text) { tg_append(out, css("ok", hbox(6, drawn(.check, 14), text(Wording.AI.wasRun, "s")))) }
            return out
        }
        let watched = watch.flatMap { $0.command == c.text ? $0 : nil }
        if watched?.ran == true {
            tg_append(out, hbox(8, wide(para(Wording.AI.running, "dim s")), button(Wording.AI.readNow, nil, .link) { [self] in result() }))
            return out
        }
        let copyIt = button("Copy", .copy, c.canBeTyped ? .soft : .primary) { [self] in copy(c.text); suggest(c.command) }
        if c.canBeTyped {
            let put = help(button(Wording.AI.putAtPrompt, .enter, .primary) { [self] in
                let before = session.term?.lineToCursor ?? ""
                guard Sessions.shared.put(c.command, session), reads == true else { return }
                watch = CommandWatch(c.text, line: before)
                changed()
            }, Wording.AI.notRun)
            let keep = iconButton(.code, Wording.AI.saveSnippet, .soft) {
                do { try SnippetStore().save(SnippetStore().load() + [Snippet(name: title.isEmpty ? c.text : title, command: c.text)]); MainWindow.shared.toast(Wording.AI.snippetSaved) } catch { MainWindow.shared.toast("Couldn't save the snippets: \(error)") }
            }
            tg_append(out, para(watched != nil ? Wording.AI.whenRun : Wording.AI.does(c), "dim s"))
            tg_append(out, hbox(8, put, copyIt, keep))
        } else {
            tg_append(out, hbox(7, css("warn", top(drawn(.warning, 14))), wide(para(Wording.AI.carefulText(c.command), "dim s"))))
            tg_append(out, start(copyIt))
        }
        return out
    }
}
