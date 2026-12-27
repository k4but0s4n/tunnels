import CTunnelsGTK
import Foundation
import TunnelsCore

/// Where the invitation led and what ssh said; never the invitation.
func pairingReport(_ p: Pairing.Problem, _ i: Invitation, _ said: [String]) -> AIReport {
    AIReport(AIReport.Facts(pairing: p, host: i.host, port: i.port, said: said), tunnels: Service.shared.tunnels, replaceNames: AI.shared.settings.replaceNames,
             environment: .current(appVersion: TunnelsVersion.string))
}

/// "Explain this" for a pairing that failed, in the window it failed in.
final class PairingAI {
    private let d: Dialog, place: W, tryAgain: () -> Void
    private var report: AIReport, explain: AIExplain, account: AIAccount
    private var answer: AIAnswer?, more: [(question: String, answer: AIAnswer?)] = []
    private var problem: AIProblem?, cancel = AICancel(), busy = false, draft = "", asksMore = false

    init?(_ d: Dialog, _ place: W, _ r: AIReport, tryAgain: @escaping () -> Void) {
        guard let a = AI.shared.settings.accounts.first else { return nil }
        (self.d, self.place, self.tryAgain, report, explain, account) = (d, place, tryAgain, r, AIExplain(r), a)
        begin()
    }

    func close() { cancel.cancel() }

    private func begin() { if AI.shared.settings.showsFirst(account) { shows() } else { run() } }

    private func head(_ title: String) -> W {
        hbox(11, top(tile(.spark)), wide(vbox(1, para(title, "b m", selectable: true), text(Wording.AI.pairingWith(report.facts.tunnel.host) + " · " + (busy ? account.name : "just now"), "dim s"))))
    }
    private func line(_ s: String) -> W { css("dim", hbox(8, top(drawn(.lock, 14)), wide(para(s, "dim s")))) }

    /// What is sent, by the same rule as for a tunnel.
    private func shows() {
        let all = AI.shared.settings.accounts, shown = codeBox(report.text), area = textArea(report.text, height: 220) { [self] in report.text = $0 }
        named(area.view, "What is sent")
        visible(area.box, false)
        var edit: W!
        edit = button(Wording.AI.editText, nil, .link) { visible(shown, false); visible(area.box, true); visible(edit, false); gtk_widget_grab_focus(area.view) }
        fill(place, [para(account.isLocal ? Wording.AI.askTitle(account) : Wording.AI.sendTitle(account.name), "b m"),
                     para(account.isLocal ? Wording.AI.askText : Wording.AI.sendText(names: AI.shared.settings.replaceNames), "dim"), shown, area.box, hbox(8, wide(line(Wording.AI.sendNever)), edit)])
        let pick = all.count > 1 ? choice(all.map(\.name), at: all.firstIndex { $0.id == account.id } ?? 0) { [self] i in onMain { [self] in account = all[i]; shows() } } : nil
        let models = modelMenu(account, again: { [weak self] in if let self, d.showing, !busy, answer == nil, problem == nil { shows() } }) { [self] in account = account.with($0); shows() }
        let send = button("Send", .up, .primary) { [self] in run() }
        d.foot(hbox(8, pick, models), button("Cancel") { [self] in tryAgain() }, send)
        gtk_widget_grab_focus(send)
    }

    private func run(_ question: String? = nil) {
        guard !busy else { return }
        if question == nil { explain = AIExplain(report); (answer, more) = (nil, []) }
        let mine = AICancel(), before = explain, who = account, engine = AI.shared.engine
        (busy, problem, cancel) = (true, nil, mine)
        AI.shared.prefer(who)
        draw()
        AI.shared.work({ () -> (AIAccount, AIExplain, AIAnswer) in
            var e = before
            let who = try engine.ready(who)
            let a = try e.ask(engine, who, followUp: question, cancel: mine)
            return (who, e, a)
        }) { [weak self] r in
            guard let self, cancel === mine, d.showing else { return }
            busy = false
            switch r {
            case .success(let (who, e, a)):
                (account, explain) = (who, e)
                if question == nil { answer = a } else { more[more.count - 1].answer = a }
            case .failure(let p):
                if question != nil { more.removeLast() }
                problem = p
            }
            draw()
        }
    }

    private func again(_ a: AIAccount) {
        let first = AI.shared.settings.showsAgain(account, a)
        account = a
        if first { (answer, problem) = (nil, nil); shows() } else { run() }
    }

    private func steps(_ a: AIAnswer) -> [W] {
        a.steps.map { s in
            hbox(10, top(css("num", size(hbox(0, center(wide(css("b xs", tg_label("\(s.id)"))))), 20, 20))), wide(para(s.text, selectable: true)))
        }
    }

    private func draw() {
        var out: [W] = []
        if let a = answer {
            out = [head(a.title), para(a.cause, selectable: true)]
            if let e = a.evidence { out.append(codeBox(e)) }
            out += steps(a)
            for m in more {
                out.append(end(css("me", para(m.question, selectable: true))))
                if let x = m.answer { out.append(para(x.cause, selectable: true)); out += steps(x) }
            }
        } else if let p = problem { out = [head(Wording.AI.title(p))] } else { out = [head(Wording.AI.asking)] }
        if busy, answer != nil { out.append(text(Wording.AI.asking, "dim")) }
        if let p = problem { out.append(para(Wording.AI.problem(p, account), answer == nil ? "" : "warn")) }
        if asksMore, answer != nil {
            let send = iconButton(.up, "Send", .primary, small: true) { [self] in followUp() }
            let can = { [self] in enabled(send, !busy && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            let e = entry(draft, hint: Wording.AI.followUp) { [self] in draft = $0; can() }
            named(e, Wording.AI.followUp)
            on(e, "activate") { [self] in followUp() }
            can()
            out.append(css("askbox", hbox(6, wide(e), send)))
            onMain { gtk_widget_grab_focus(e) }
        }
        if answer != nil { out.append(line(Wording.AI.pairingNote)) }
        let a = account
        let menu = busy ? nil : modelMenu(a, others: AI.shared.settings.others(than: a), other: { [self] in again($0) }, again: { [weak self] in if let self, d.showing, !busy { draw() } }) { [self] m in AI.shared.use(m, for: a); again(a.with(m)) }
        out.append(hbox(6, css("dim", drawn(.spark, 13)), wide(text(menu != nil ? Wording.AI.usage(a) : Wording.AI.usageAndModel(a), "dim s")), menu.map(middle),
                        a.kind == .chatgpt ? button(Wording.AI.manageUsage, nil, .link) { openLink(ChatGPTSignIn.usage) } : nil))
        fill(place, out)
        let left = answer != nil && !asksMore ? button(Wording.AI.followUpLink, nil, .link) { [self] in asksMore = true; draw() } : nil
        // With no answer, the same question again; with one, the pairing.
        d.foot(left, button("Close") { [self] in d.close() },
               busy ? button("Stop") { [self] in cancel.cancel(); tryAgain() } : answer == nil ? button("Try again", .retry, .primary) { [self] in run() } : button("Try again", .retry, .primary) { [self] in tryAgain() })
    }

    private func followUp() {
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        draft = ""
        more.append((q, nil))
        run(q)
    }
}
