import CTunnelsGTK
import Foundation
import TunnelsCore

/// AI in Tunnels: the connected AIs, and the explanations that were asked for.
/// Nothing here reaches an AI before one is connected and the person asks.
final class AI {
    static let shared = AI()

    let engine = AIEngine(secrets: DesktopKeyring())
    private(set) var settings = AISettings.load()
    /// Counts every change, for the pages that show it.
    private(set) var version = 0
    private(set) var talks: [UUID: Talk] = [:]
    /// Ollama on this computer, whether it was connected or not.
    private(set) var local: AIAccount?

    /// One explanation, and the questions after it.
    final class Talk {
        enum State { case asking, answer, problem(AIProblem) }
        var state = State.asking
        var account: AIAccount
        var explain: AIExplain
        var answer: AIAnswer?
        var more: [(question: String, answer: AIAnswer?)] = []
        var date = Date()
        var cancel = AICancel()
        /// What is being written, kept when the page is built again.
        var draft = ""
        /// Something was added at its end.
        var moved = false
        init(_ a: AIAccount, _ r: AIReport) { account = a; explain = AIExplain(r) }
        var asks: Bool { if case .asking = state { return true }; return false }
    }

    private func changed() { version += 1; MainWindow.shared.refresh() }

    func change(_ f: (inout AISettings) -> Void) {
        var s = settings
        f(&s)
        guard s != settings else { return }
        settings = s
        do { try s.save() } catch { MainWindow.shared.toast("The AI settings could not be saved: \(error.localizedDescription)") }
        changed()
    }

    func work<T>(_ f: @escaping () throws -> T, _ then: @escaping (Result<T, AIProblem>) -> Void) {
        background({ do { return Result<T, AIProblem>.success(try f()) } catch { return .failure(error as? AIProblem ?? .unclear) } }, then: then)
    }

    // MARK: Models

    /// The models each connected AI offers, once they were asked for.
    private(set) var offered: [String: [AIEngine.Model]] = [:]
    private var looked = Set<String>()

    func lookForModels(_ a: AIAccount, _ then: @escaping () -> Void) {
        guard a.canPickModel, looked.insert(a.id).inserted else { return }
        work({ [engine] in try engine.offered(a) }) { [self] r in
            guard let m = try? r.get(), !m.isEmpty else { looked.remove(a.id); return }
            offered[a.id] = m
            then()
        }
    }

    /// The model that answers from now on.
    func use(_ m: AIEngine.Model, for a: AIAccount) {
        change { s in if let i = s.accounts.firstIndex(where: { $0.id == a.id }) { s.accounts[i] = s.accounts[i].with(m) } }
    }

    /// The AI that answers first from now on.
    func prefer(_ a: AIAccount) {
        guard let i = settings.accounts.firstIndex(where: { $0.id == a.id }), i > 0 else { return }
        change { s in s.accounts.insert(s.accounts.remove(at: i), at: 0) }
    }

    // MARK: Connecting

    func add(_ a: AIAccount) {
        offered[a.id] = nil
        looked.remove(a.id)
        change { s in
            s.accounts.removeAll { $0.id == a.id || ($0.kind == a.kind && $0.kind != .key) }
            s.accounts.append(a)
        }
    }

    func disconnect(_ a: AIAccount) {
        for (id, t) in talks where t.account.id == a.id { close(id) }
        for s in Sessions.shared.all { s.ai?.left(a) }
        change { $0.accounts.removeAll { $0.id == a.id } }
        work({ [engine] in try engine.forget(a) }) { r in
            if case .success(false) = r { MainWindow.shared.toast(Wording.AI.signedOutHereOnly) }
            if case .failure(let p) = r { MainWindow.shared.toast(Wording.AI.problem(p, a)) }
        }
    }

    func lookForLocal(_ found: @escaping (AIAccount?) -> Void = { _ in }) {
        work({ [engine] in try engine.models(AIAccount(kind: .ollama)) }) { [self] r in
            let m = try? r.get().first
            local = m.map { AIAccount(kind: .ollama, model: $0.id) }
            found(local)
        }
    }

    // MARK: Explain

    /// "Explain this": what is sent is shown first, unless it stays here or
    /// the person turned that off.
    func explain(_ id: UUID) {
        guard settings.canExplain, let a = settings.accounts.first else { return }
        let names = settings.replaceNames, ask = settings.showsFirst(a), all = Service.shared.tunnels
        background({ () -> AIReport? in
            guard let d = (try? ControlClient().send(ControlRequest(command: "get", name: id.uuidString)))?.details else { return nil }
            return AIReport(AIReport.Facts(d), tunnels: all, replaceNames: names, environment: .current(appVersion: TunnelsVersion.string))
        }) { [self] r in
            guard let r else { return MainWindow.shared.toast(Service.notRunning) }
            if ask { sendSheet(id, r, a) } else { begin(id, r, a) }
        }
    }

    /// "Explain this" for a computer that uses this one.
    func explain(computer m: ConnectFile.PairedMac) {
        guard settings.canExplain, let a = settings.accounts.first else { return }
        let names = settings.replaceNames, ask = settings.showsFirst(a), all = Service.shared.tunnels
        background({ () -> AIReport? in
            guard let s = (try? ControlClient().send(ControlRequest(command: "connect-log", name: m.id.uuidString)))?.connect?.first(where: { $0.id == m.id }) else { return nil }
            return AIReport(AIReport.Facts(s, m), tunnels: all, replaceNames: names, environment: .current(appVersion: TunnelsVersion.string))
        }) { [self] r in
            guard let r else { return MainWindow.shared.toast(Service.notRunning) }
            if ask { sendSheet(m.id, r, a) } else { begin(m.id, r, a) }
        }
    }

    /// "Explain this" for one request to a shared link. `id` is the
    /// explanation's own: a link can have many.
    func explain(_ e: ShareInspector.Exchange, share: Tunnel, as id: UUID) {
        guard settings.canExplainRequests, let a = settings.accounts.first else { return }
        var t = share
        (t.id, t.name) = (id, SafeText.line("\(e.method) \(e.path)", limit: 60))
        let r = AIReport(e, share: t)
        if settings.showsFirst(a) { sendSheet(id, r, a) } else { begin(id, r, a) }
    }

    func begin(_ id: UUID, _ r: AIReport, _ a: AIAccount) {
        talks[id]?.cancel.cancel()
        talks[id] = Talk(a, r)
        if r.facts.request != nil { MainWindow.shared.show(.shared) } else if r.facts.computer == nil { showTunnel(id) } else { MainWindow.shared.show(.connect); ConnectPage.current?.pick(computer: id) }
        run(id, nil)
    }

    /// The AI that was picked comes first the next time.
    func send(_ id: UUID, _ r: AIReport, _ a: AIAccount) {
        change { s in
            guard let i = s.accounts.firstIndex(where: { $0.id == a.id }) else { return }
            s.accounts.remove(at: i)
            s.accounts.insert(a, at: 0)
        }
        begin(id, r, a)
    }

    func again(_ id: UUID, with a: AIAccount? = nil) {
        guard let t = talks[id] else { return }
        let a = a ?? t.account
        if settings.showsAgain(t.account, a) { return sendSheet(id, t.explain.report, a) }
        prefer(a)
        begin(id, t.explain.report, a)
    }

    func followUp(_ id: UUID) {
        guard let t = talks[id], case .answer = t.state else { return }
        let q = t.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        t.draft = ""
        t.more.append((q, nil))
        t.moved = true
        t.state = .asking
        run(id, q)
    }

    private func run(_ id: UUID, _ question: String?) {
        guard let t = talks[id] else { return }
        let cancel = t.cancel, before = t.explain, account = t.account
        changed()
        work({ [engine] () -> (AIAccount, AIExplain, AIAnswer) in
            var e = before
            let who = try engine.ready(account)
            let a = try e.ask(engine, who, followUp: question, cancel: cancel)
            return (who, e, a)
        }) { [self] r in
            // Closed, stopped, or asked again meanwhile.
            guard talks[id] === t, t.cancel === cancel else { return }
            switch r {
            case .success(let (who, e, a)):
                t.account = who
                t.explain = e
                if question == nil { t.answer = a } else { t.more[t.more.count - 1].answer = a; t.moved = true }
                t.state = .answer
                t.date = Date()
            case .failure(let p):
                t.state = .problem(p)
                if p == .limitReached { lookForLocal { [self] _ in changed() } }
            }
            changed()
        }
    }

    /// Stops a question. What was answered before stays.
    func stop(_ id: UUID) {
        guard let t = talks[id] else { return }
        t.cancel.cancel()
        if t.answer == nil { talks[id] = nil } else {
            t.cancel = AICancel()
            t.more.removeAll { $0.answer == nil }
            t.state = .answer
        }
        changed()
    }

    func close(_ id: UUID) {
        talks[id]?.cancel.cancel()
        talks[id] = nil
        changed()
    }
}

// MARK: - Pieces

/// A square with an icon or two letters, before a name.
func tile(_ g: Glyph? = nil, _ letters: String = "", _ s: Int = 34) -> W {
    let b = css(g == nil ? "tile ink" : "tile", size(hbox(0), s, s))
    let i = g.map { drawn($0, s / 2, weight: 2) } ?? css("b s", tg_label(letters))
    gtk_widget_set_hexpand(i, 1)
    center(i)
    tg_append(b, i)
    return b
}
func tile(_ a: AIAccount, _ s: Int = 34) -> W {
    switch a.kind {
    case .chatgpt: return tile(nil, "Ch", s)
    case .grok: return tile(nil, "Gr", s)
    case .apple, .ollama: return tile(.laptop, "", s)
    case .key: return tile(a.provider == .compatible ? .server : .key, "", s)
    }
}

/// The model that answers, the others that the same AI offers, and other AIs.
/// Only its name until they are known; `again` builds the place once they are.
func modelMenu(_ a: AIAccount, others: [AIAccount] = [], other: @escaping (AIAccount) -> Void = { _ in }, again: @escaping () -> Void, _ pick: @escaping (AIEngine.Model) -> Void) -> W? {
    guard a.canPickModel || !others.isEmpty else { return nil }
    let list = AI.shared.offered[a.id]
    if list == nil { AI.shared.lookForModels(a, again) }
    guard list != nil || !others.isEmpty else { return a.modelText.map { text($0, "dim s") } }
    let c = AIEngine.choices(a, list ?? [])
    // The one that answered is always there, to have something selected.
    let own = c.all.isEmpty ? [a.name] : c.all.map(\.name)
    return named(choice(own + others.map { Wording.AI.nameAndModel($0) }, at: c.at) { i in
        onMain { if i >= own.count { other(others[i - own.count]) } else if i != c.at { pick(c.all[i]) } }
    }, Wording.AI.model)
}

/// Words that a server or a program wrote.
func codeBox(_ s: String) -> W { css("codebox", para(s, "mono s", selectable: true)) }

func explainButtons(_ id: UUID, before: @escaping () -> Void = {}) -> W {
    hbox(7, AI.shared.settings.canExplain ? button(Wording.AI.explain, .spark, .primary, small: true) { before(); AI.shared.explain(id) } : nil,
         button(Wording.AI.seeLog, .menu, .soft, small: true) { before(); showLog(id) })
}

/// The tunnel is up, and nothing answers behind it.
func serviceNote(_ t: Tunnel) -> W { css("note warn", vbox(10, para(Wording.serviceDown(t), selectable: true), explainButtons(t.id))) }

// MARK: - Before it is sent

private func sendSheet(_ id: UUID, _ report: AIReport, _ first: AIAccount) {
    var r = report, a = first
    let ai = AI.shared, accounts = ai.settings.accounts, isRequest = report.facts.request != nil
    func title() -> String { a.isLocal ? Wording.AI.askTitle(a) : Wording.AI.sendTitle(a.name) }
    let d = Dialog(title(), width: 640)
    let words = para("", "dim")
    func say() {
        setText(d.heading, title())
        setText(words, isRequest ? Wording.AI.requestText : a.isLocal ? Wording.AI.askText : Wording.AI.sendText(names: ai.settings.replaceNames))
    }
    say()
    let shown = codeBox(r.text)
    let area = textArea(r.text, height: 300) { r.text = $0 }
    named(area.view, "What is sent")
    visible(area.box, false)
    let send = button("Send", .up, .primary) { d.quiet(); ai.send(id, r, a) }
    var edit: W!
    edit = button(Wording.AI.editText, nil, .link) { visible(shown, false); visible(area.box, true); visible(edit, false); gtk_widget_grab_focus(area.view) }
    let models = hbox(0)
    func showModels() { let id = a.id; fill(models, [modelMenu(a, again: { if d.showing, a.id == id { showModels() } }) { a = a.with($0); showModels() }].compactMap { $0 }) }
    showModels()
    let pick = accounts.count > 1 ? choice(accounts.map(\.name), at: accounts.firstIndex { $0.id == a.id } ?? 0) { a = accounts[$0]; say(); showModels() } : nil
    d.add(words, shown, area.box, css("dim s", hbox(8, drawn(.lock, 15), wide(para(isRequest ? Wording.AI.requestNever : Wording.AI.sendNever)))))
    d.foot(hbox(8, edit, pick, models), button("Cancel") { d.close() }, send)
    d.open(focus: send)
}

// MARK: - The answer, in place of a tunnel's details

extension AI {
    func panel(_ t: Tunnel, _ k: Talk, bare: Bool) -> W {
        let id = t.id
        var title = Wording.AI.asking, detail = t.name + " · " + k.account.name
        if let a = k.answer {
            title = a.title
            let ago = Date().timeIntervalSince(k.date)
            detail = t.name + " · " + (ago < 60 ? "just now" : Wording.duration(ago) + " ago")
        } else if case .problem(let p) = k.state {
            title = Wording.AI.title(p)
            detail = t.name + (p == .limitReached ? " · " + Wording.AI.noAnswer : "")
        }
        let head = hbox(11, top(tile(.spark)), wide(vbox(1, para(title, "b m", selectable: true), text(detail, "dim s"))),
                        top(iconButton(.close, "Close the explanation", .flat, small: true) { [self] in close(id) }))
        let inner = vbox(14)
        if case .problem(let p) = k.state, k.answer == nil { fill(inner, problem(t, k, p)) } else { fill(inner, answer(t, k)) }
        let out = vbox(14, head)
        tg_append(out, bare ? inner : keptAnswer(inner))
        for w in foot(k, id) { tg_append(out, w) }
        // A new question, or its answer: that is what is read now.
        if k.moved {
            k.moved = false
            after(0.15) { [self] in if let s = tg_find(out, "answer"), let q = last(inner, "asked") { tg_scroll_top(s, q) } }
        }
        return out
    }
    private func last(_ box: W, _ name: String) -> W? {
        var w = gtk_widget_get_last_child(box)
        while let x = w, String(cString: gtk_widget_get_name(x)) != name { w = gtk_widget_get_prev_sibling(x) }
        return w
    }
    private func keptAnswer(_ w: W) -> W { let s = scroll(w); gtk_widget_set_name(s, "answer"); return s }

    private func words(_ s: String, _ c: String = "") -> W { para(s, c, selectable: true) }

    private func answer(_ t: Tunnel, _ k: Talk) -> [W] {
        var out: [W] = []
        if let a = k.answer {
            out.append(words(a.cause))
            if let e = a.evidence {
                out += [text(Wording.AI.shows, "sb"), codeBox(e)]
                if let n = a.evidenceNote, !n.isEmpty { out.append(para(n, "dim s")) }
            }
            if !a.steps.isEmpty { out += [rule(), text(Wording.AI.tryThis, "sb")] + a.steps.map { step(t, $0) } }
            for m in k.more {
                let q = end(css("me", para(m.question, selectable: true)))
                gtk_widget_set_name(q, "asked")
                out.append(q)
                if let x = m.answer { out.append(words(x.cause)); out += x.steps.map { step(t, $0) } }
            }
        }
        if k.asks { out.append(hbox(8, wide(text(Wording.AI.asking, "dim")), button("Stop", nil, .link) { [self] in stop(t.id) })) }
        if case .problem(let p) = k.state { out.append(words(Wording.AI.problem(p, k.account), "warn")) }
        return out
    }

    private func step(_ t: Tunnel, _ s: AIAnswer.Step) -> W {
        let n = css("num", size(hbox(0, center(wide(css("b xs", tg_label("\(s.id)"))))), 20, 20))
        return hbox(10, top(n), wide(vbox(7, words(s.text), s.command.map { start(codeBox($0)) },
                                          s.risk == .careful ? para(Wording.AI.careful, "warn s") : nil, s.action.map { start(act(t, $0, s)) })))
    }

    private func act(_ t: Tunnel, _ x: AIAnswer.Action, _ s: AIAnswer.Step) -> W {
        func b(_ g: Glyph, _ f: @escaping () -> Void) -> W { button(Wording.AI.button(x), g, .soft, small: true, f) }
        switch x {
        case .ports: return b(.ports) { showPorts(t) }
        case .log: return b(.menu) { showLog(t.id) }
        case .edit: return b(.edit) { editTunnel(t.id) }
        case .key: return b(.key) { editTunnel(t.id) }
        case .identity: return b(.shield) { showTrust(t) }
        case .reconnect where talks[t.id]?.explain.report.facts.computer != nil: return b(.retry) { MacLinks.shared.tell("connect-start", t.id) }
        case .log where talks[t.id]?.explain.report.facts.computer != nil: return b(.menu) { showLinkLog(t.id, t.name) }
        case .pair: return b(.plus) { pasteInvitation() }
        case .reconnect: return b(.retry) { Service.shared.run("reconnect", t.id.uuidString, quiet: true) }
        case .test: return b(.check) { showTest(t) }
        case .replay: return b(.retry) { [self] in if let e = talks[t.id]?.explain.report.facts.request { SharedPage.current?.send(ShareInspector.Request(e)) } }
        case .resend: return b(.edit) { [self] in if let e = talks[t.id]?.explain.report.facts.request { SharedPage.current?.resend(ShareInspector.Request(e)) } }
        case .command:
            let c = s.command ?? ""
            // Tunnels never presses Return for it.
            if s.risk == .careful { return button("Copy", .copy, .soft, small: true) { copy(c) } }
            return b(.terminal) { Sessions.shared.open(tunnel: t, typing: c) }
        }
    }

    private func problem(_ t: Tunnel, _ k: Talk, _ p: AIProblem) -> [W] {
        let first: W
        if p == .limitReached, k.account.kind == .chatgpt {
            first = button(Wording.AI.manageUsage, .open, .primary) { openLink(ChatGPTSignIn.usage) }
        } else if [.signInAgain, .planNotShared, .noModel, .notInstalled].contains(p) {
            first = button("Open Settings", nil, .primary) { MainWindow.shared.show(.settings(.agents)) }
        } else {
            first = button("Try again", .retry, .primary) { [self] in again(t.id) }
        }
        var rows: [W] = []
        for a in settings.accounts where a.id != k.account.id {
            let w = Wording.AI.instead(a)
            rows.append(line(w.0, w.1, button("Use", small: true) { [self] in again(t.id, with: a) }))
        }
        if let l = local, !(settings.accounts + [k.account]).contains(where: { $0.kind == l.kind }) { rows.append(line(Wording.AI.localInstead.0, Wording.AI.localInstead.1, button("Use", small: true) { [self] in again(t.id, with: l) })) }
        let isRequest = k.explain.report.facts.request != nil
        let g = k.explain.report.facts.isServiceDown ? Wording.AI.guide : Wording.AI.guideStopped
        if !isRequest { rows.append(line(g.0, g.1, button("Open", small: true) { openLink(Wording.AI.guideAddress) })) }
        return [words(Wording.AI.problem(p, k.account)), start(first)] + (rows.isEmpty ? [] : [rule(), text("Without \(k.account.name)", "sb"), card(rows)])
    }

    private func foot(_ k: Talk, _ id: UUID) -> [W] {
        let a = k.account
        /// Whose plan or key it was, and which model.
        func usage(_ s: String?, _ link: Bool) -> W {
            let menu = s == nil ? modelMenu(a, others: settings.others(than: a), other: { [self] in again(id, with: $0) }, again: { [self] in changed() }) { [self] m in use(m, for: a); again(id, with: a.with(m)) } : nil
            return hbox(6, css("dim", drawn(.spark, 13)), wide(text(s ?? (menu != nil ? Wording.AI.usage(a) : Wording.AI.usageAndModel(a)), "dim s")), menu.map(middle), link ? button(Wording.AI.manageUsage, nil, .link) { openLink(ChatGPTSignIn.usage) } : nil)
        }
        let gpt = k.account.kind == .chatgpt
        if case .problem(let p) = k.state, k.answer == nil { return [usage(p == .limitReached && gpt ? Wording.AI.usageLimit : nil, false)] }
        guard k.answer != nil else { return [usage(nil, gpt)] }
        let send = iconButton(.up, "Send", .primary, small: true) { [self] in followUp(id) }
        let can = { enabled(send, !k.asks && !k.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
        let e = entry(k.draft, hint: Wording.AI.followUp) { k.draft = $0; can() }
        named(e, Wording.AI.followUp)
        gtk_widget_set_name(e, "ask:" + id.uuidString)
        on(e, "activate") { [self] in followUp(id) }
        can()
        return [para(Wording.AI.canBeWrong, "dim s"), css("askbox", hbox(6, e, send)), usage(nil, gpt)]
    }
}

// MARK: - Settings

/// Which half of the page is shown.
var showsAgents = false

func aiSettings() -> [W?] {
    let seg = segments([Wording.AI.inTunnels, Wording.AI.agents], at: showsAgents ? 1 : 0) { i in onMain { showsAgents = i == 1; MainWindow.shared.refresh() } }
    css(seg, "pick")
    size(seg, 440)
    gtk_box_set_homogeneous(tg_box(seg), 1)
    for b in [gtk_widget_get_first_child(seg), gtk_widget_get_last_child(seg)] {
        guard let b else { continue }
        wide(b)
        if let l = gtk_widget_get_first_child(b) { center(l) }
    }
    let rows = showsAgents ? agentSettings() : AI.shared.settings.accounts.isEmpty ? offer() : connected()
    return [seg] + rows
}

private func offer() -> [W?] {
    let icons: [Glyph] = [.lock, .shield, .pause]
    return [card([css("row", hbox(16, middle(tile(.spark, "", 46)), middle(wide(vbox(4, text(Wording.AI.offerTitle, "b m"), para(Wording.AI.offer, "dim")))), button(Wording.AI.connect, nil, .primary) { chooseAI() }))]),
            heading(Wording.AI.neverTitle),
            card(zip(Wording.AI.never, icons).map { line($0.0, $0.1, css("dim", drawn($1, 17))) }),
            css("dim s", hbox(8, top(drawn(.info, 15)), wide(para(Wording.AI.noService))))]
}

private func connected() -> [W?] {
    let ai = AI.shared
    func set(_ w: (String, String), _ k: WritableKeyPath<AISettings, Bool>) -> W { line(w.0, w.1, toggle(ai.settings[keyPath: k], w.0) { v in onMain { ai.change { $0[keyPath: k] = v } } }) }
    return [heading(Wording.AI.yourAI),
            card(ai.settings.accounts.flatMap { a -> [W] in
                let m = modelMenu(a, again: { MainWindow.shared.refresh() }) { ai.use($0, for: a) }
                return [line(a.name, Wording.AI.account(a), left: middle(tile(a)), a.kind == .chatgpt ? button(Wording.AI.manageUsage, .open) { openLink(ChatGPTSignIn.usage) } : nil,
                     named(button("Disconnect") { ai.disconnect(a) }, "Disconnect \(a.name)"))] + (m.map { [line(Wording.AI.modelFor(a).0, Wording.AI.modelFor(a).1, $0)] } ?? [])
            } + [line(Wording.AI.another.0, Wording.AI.another.1, button("Add…") { chooseAI() })]),
            heading(Wording.AI.mayInclude), card([set(Wording.AI.showFirst, \.showFirst), set(Wording.AI.replaceNames, \.replaceNames)]),
            heading(Wording.AI.helps), card([set((Wording.AI.explainProblem, Wording.AI.explainWhere), \.explain), set((Wording.AI.fromSentence, ""), \.describe), set(Wording.AI.terminalHelp, \.terminal), set(Wording.AI.requestsHelp, \.requests)])]
}

// MARK: - Connecting one

private func chooseAI() {
    let ai = AI.shared
    let d = Dialog(Wording.AI.connectTitle, width: 620)
    let said = vbox(0)
    let cancel = AICancel()
    var buttons: [W] = []
    func tell(_ s: String, _ tone: Tone = .info) { fill(said, [note(s, tone)]) }
    func busy(_ yes: Bool) { buttons.forEach { enabled($0, !yes) } }
    func option(_ t: W, _ name: String, _ words: String, _ cost: String, _ b: W) -> W {
        buttons.append(b)
        let title = text(name, "sb")
        gtk_widget_set_hexpand(title, 0)
        tg_label_ellipsis_off(title)
        return css("row", hbox(13, middle(t), middle(wide(vbox(2, hbox(8, title, text(cost, cost == Wording.AI.paid ? "dim xs sb" : "ok xs sb")), para(words, "dim s")))), b))
    }
    tell(Wording.AI.otherPlans)
    d.add(card([
        option(tile(nil, "Ch", 36), "ChatGPT", Wording.AI.chatgpt, Wording.AI.noExtra, button(Wording.AI.continueWithChatGPT, nil, .primary) {
            let before = ai.settings.accounts.first { $0.kind == .chatgpt }
            busy(true)
            tell(Wording.AI.waitingForBrowser)
            ai.work({ try ai.engine.chatGPT.signIn(again: before, cancel: cancel) { u in onMain { openLink(u.absoluteString) } } }) { r in
                busy(false)
                switch r {
                case .success(let a):
                    ai.add(a)
                    MainWindow.shared.present()
                    d.quiet()
                    if !ai.settings.sawPlanNotice { planNotice(a) }
                case .failure(.cancelled): break
                case .failure(let p): tell(Wording.AI.problem(p, AIAccount(kind: .chatgpt)), .warn)
                }
            }
        }),
        option(tile(nil, "Gr", 36), "Grok", Wording.AI.grok, Wording.AI.noExtra, button("Set up…") {
            busy(true)
            background({ GrokBuild.find() == nil ? nil : ai.engine.grok.who() }) { who in
                busy(false)
                guard d.showing else { return }
                guard let who else { return tell(Wording.AI.grokInstall, .warn) }
                guard !who.isEmpty else { return tell(Wording.AI.grokSignIn, .warn) }
                d.quiet()
                grokPlan(AIAccount(kind: .grok, email: who.contains("@") ? who : nil))
            }
        }),
        option(tile(.laptop, "", 36), Wording.AI.here, Wording.AI.local, Wording.AI.free, button("Use") {
            busy(true)
            ai.lookForLocal { a in
                busy(false)
                guard let a else { return tell(Wording.AI.ollamaInstall, .warn) }
                ai.add(a)
                d.quiet()
            }
        }),
        option(tile(.server, "", 36), Wording.AI.own, Wording.AI.ownText, Wording.AI.free, button("Add…") { d.quiet(); addKey(own: true) }),
        option(tile(.key, "", 36), "API key", Wording.AI.key, Wording.AI.paid, button("Add a key…") { d.quiet(); addKey() }),
    ]), said)
    d.closing { cancel.cancel() }
    d.foot(button(Wording.AI.setThatUp, nil, .link) { d.close(); showsAgents = true; MainWindow.shared.refresh() }, button("Cancel") { d.close() })
    d.open()
}

private func factWell(_ rows: [(String, String)]) -> W { css("well", vbox(5, list: rows.map { fact($0.0, $0.1) })) }

private func planNotice(_ a: AIAccount) {
    let d = Dialog(Wording.AI.planTitle, width: 460)
    d.add(para(Wording.AI.plan), factWell([("Signed in as", a.email ?? "Your ChatGPT account"), ("Sign-in kept", Wording.AI.kept), ("Can read", Wording.AI.canRead)]))
    d.closing { AI.shared.change { $0.sawPlanNotice = true } }
    d.foot(button(Wording.AI.manageUsage, nil, .link) { openLink(ChatGPTSignIn.usage) }, button("Got it", nil, .primary) { d.close() })
    d.open()
}

/// What it means to use Grok this way, before it is connected.
private func grokPlan(_ a: AIAccount) {
    let d = Dialog(Wording.AI.grokTitle, width: 460)
    d.add(para(Wording.AI.grokPlan), factWell([("Signed in as", a.email ?? "Your Grok account"), ("Can do", Wording.AI.grokCanDo), ("Keeps", Wording.AI.grokCopy)]))
    d.foot(button("Cancel") { d.close() }, button("Connect", nil, .primary) { AI.shared.add(a); d.close() })
    d.open()
}

/// An API key, or the address of a server of your own, with or without a key.
private func addKey(own: Bool = false) {
    let ai = AI.shared, all = AIAccount.Provider.allCases.filter { $0 != .compatible }
    var provider = own ? AIAccount.Provider.compatible : .claude, models: [AIEngine.Model] = [], model = 0, asked = 0
    let d = Dialog(own ? Wording.AI.own : "Add an API key", width: 460)
    let key = css("field", wide(tg_password_entry()!)), where_ = entry("", hint: Wording.AI.ownHint)
    let check = own ? "Check the server" : "Check the key"
    let pick = vbox(0), said = vbox(0)
    var go = {}
    let ok = button(check, nil, .primary) { go() }
    func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    func ready() { enabled(ok, own ? !trimmed(value(where_)).isEmpty : !trimmed(value(key)).isEmpty) }
    func label() { if let l = gtk_widget_get_first_child(gtk_widget_get_first_child(ok)) { setText(l, models.isEmpty ? check : "Connect") } }
    func reset() { asked += 1; models = []; tg_clear(pick); fill(said, [own && account().isReadable ? note(Wording.AI.ownReadable, .warn) : note(own ? Wording.AI.ownNote : Wording.AI.keyNote)]); label(); ready() }
    func bad(_ s: String) { fill(said, [note(s, .warn)]) }
    func account() -> AIAccount {
        let a = AIAccount(kind: .key, provider: provider, address: own ? AIAccount.address(value(where_)) : nil)
        return models.isEmpty ? a : a.with(models[model])
    }
    /// The list of its models shows that the key works, and costs nothing.
    func next() {
        let a = account(), k = trimmed(value(key))
        enabled(ok, false)
        guard models.isEmpty else {
            ai.work({ try ai.engine.keep(k, for: a) }) { r in
                ready()
                if case .failure(let p) = r { return bad(Wording.AI.problem(p, a)) }
                ai.add(a)
                d.close()
            }
            return
        }
        if own, let p = AIAccount.problem(address: a.address ?? "") { ready(); return bad(p) }
        asked += 1
        let mine = asked
        ai.work({ try ai.engine.models(a, key: k) }) { r in
            guard mine == asked else { return }
            ready()
            switch r {
            case .success(let m) where !m.isEmpty:
                (models, model) = (m, 0)
                fill(pick, [field("Model", choice(m.map(\.name), at: 0, search: m.count > 8) { model = $0 })])
                label()
            case .success: bad(Wording.AI.problem(.noModel, a))
            case .failure(.signInAgain): bad(Wording.AI.keyRefused(a.name))
            case .failure(let p): bad(Wording.AI.problem(p, a))
            }
        }
    }
    go = next
    on(key, "changed") { reset() }
    on(where_, "changed") { reset() }
    on(key, "activate") { if gtk_widget_get_sensitive(ok) != 0 { next() } }
    on(where_, "activate") { if gtk_widget_get_sensitive(ok) != 0 { next() } }
    d.add(own ? field("Address", where_) : field("Provider", choice(all.map(\.name), at: 0) { provider = all[$0]; reset() }),
          field("API key", key), pick, said)
    d.foot(button("Cancel") { d.close() }, ok)
    reset()
    d.open(focus: own ? where_ : key)
}
