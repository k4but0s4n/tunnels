import CTunnelsGTK
import Foundation
import TunnelsCore

/// The ports of this computer that have a public address, the requests that
/// reached the picked one, and its link beside them.
final class SharedPage: Pane {
    static weak var current: SharedPage?

    private enum Over { case share, request }
    private var picked: UUID?
    /// With little room: what is shown over the list.
    private var over: Over?
    private var view: ShareInspector.View?
    private var viewOf: UUID?
    private var one: Int?
    private var exchange: ShareInspector.Exchange?
    private var answerSide = false
    private var filter = ""
    private var asking = false
    private var sending = false
    /// The explanations of requests, by request.
    private var asked: [Int: UUID] = [:]
    private var talk: AI.Talk? { exchange.flatMap { asked[$0.id] }.flatMap { AI.shared.talks[$0] } }
    // Filled again when requests come in, without the rest of the page.
    private var table = vbox(0), count: W?, detail = vbox(0)

    private var service: Service { Service.shared }
    private var slim: Bool { MainWindow.shared.room == .slim }
    private var shown: UUID? { picked.flatMap { service.summary($0)?.id } ?? (service.shares.first { $0.state == "up" } ?? service.shares.first)?.id }

    override init() {
        super.init()
        SharedPage.current = self
        every(1) { [weak self] in self?.look(); return self != nil }
    }

    override func content() -> String {
        let list = service.shares.map { s -> String in var s = s; s.status = ""; return "\(s)" }
        return "\(service.running) \(service.tried) \(list) \(service.tunnels.hashValue) \(String(describing: shown)) \(String(describing: over)) \(AI.shared.version)"
    }

    func pick(_ id: UUID, open: Bool = true) {
        if shown != id { forget() }
        picked = id
        over = open ? .share : nil
        update(force: true)
        look()
    }
    private func forget() {
        for id in asked.values where AI.shared.talks[id] != nil { onMain { AI.shared.close(id) } }
        asked = [:]
        (view, viewOf, one, exchange, filter) = (nil, nil, nil, nil, "")
    }

    override func key(_ k: UInt32, _ m: Mods) -> Bool {
        guard m.none, k == Key.escape, slim, over != nil else { return false }
        over = nil
        update(force: true)
        return true
    }

    // MARK: The requests

    /// The list, every second while someone looks.
    private func look() {
        guard MainWindow.shared.page == .shared, MainWindow.shared.isShown, service.running, !asking, let id = shown, service.summary(id)?.state == "up" else { return }
        asking = true
        service.ask(ControlRequest(command: "inspect", name: id.uuidString)) { [self] r in
            asking = false
            guard shown == id, let v = r?.inspector else { return }
            let new = viewOf != id || view != v
            (view, viewOf) = (v, id)
            if new { drawRequests() }
        }
    }

    private func open(_ n: Int) {
        guard let id = shown else { return }
        one = n
        if slim { over = .request; update(force: true) }
        service.ask(ControlRequest(command: "inspect", name: id.uuidString, port: n)) { [self] r in
            guard shown == id, one == n else { return }
            exchange = r?.inspector?.exchange
            // An explanation takes the place of the whole panel, or leaves it.
            if !asked.isEmpty { update(force: true) } else { drawRequests() }
        }
        drawRequests()
    }

    func send(_ q: ShareInspector.Request) {
        guard let id = shown, !sending else { return }
        if let p = q.problem { return MainWindow.shared.toast(p) }
        sending = true
        drawRequests()
        var r = ControlRequest(command: "replay", name: id.uuidString)
        r.request = q
        service.ask(r, wait: true) { [self] a in
            sending = false
            guard shown == id else { return }
            if let e = a?.inspector?.exchange {
                (one, exchange, answerSide) = (e.id, e, true)
                if !asked.isEmpty { update(force: true) }
                MainWindow.shared.toast("Sent again. The port answered \(e.status).")
            } else { MainWindow.shared.toast(a?.message ?? Service.notRunning) }
            drawRequests()
            look()
        }
    }

    private func drawRequests() {
        guard gtk_widget_get_parent(table) != nil || gtk_widget_get_parent(detail) != nil else { return }
        let rows = found
        if let count { setText(count, countWords) }
        let none = view == nil ? "" : view!.rows.isEmpty ? (view!.recording ? "No requests yet. Open the link, or point a webhook at it." : "Recording is paused. Requests still go through.") : "No request matches."
        keepingFocus(table) {
            fill(table, rows.isEmpty ? [none.isEmpty ? nil : card([css("row", para(none, "dim"))])] : [card([head] + rows.map(row))])
        }
        keepingFocus(detail) { fill(detail, [exchange.map(request)]) }
    }

    /// Those the filter leaves: a path, a method, or a status (500, 4xx).
    private var found: [ShareInspector.Row] { ShareInspector.filter(view?.rows ?? [], filter) }
    private var countWords: String {
        guard let l = view?.rows, let first = l.last else { return "" }
        return l.count >= ShareInspector.capacity ? "The last \(l.count)" : "\(l.count) since \(clock(first.time))"
    }

    private var head: W { css("row tight", pad(hbox(10, wide(text("Request", "headcell")), size(text("Status", "headcell"), 56), slim ? nil : size(text("Took", "headcell"), 66), size(text("At", "headcell"), 70)), 0, 0, 0, 2)) }

    private func row(_ e: ShareInspector.Row) -> W {
        let words = ShareInspector.statusWords(e.status), took = "\(Int((e.duration * 1000).rounded())) ms"
        let name = hbox(6, e.replayed ? help(drawn(.retry, 13), "Sent again from here") : nil, wide(text("\(e.method) \(e.path)", "sb s", middle: true)))
        let b = pressable(hbox(10, wide(name), help(size(text(e.status == 0 ? "None" : "\(e.status)", "sb s \(tone(e.status))"), 56), words), slim ? nil : size(text(took, "s"), 66), size(text(Self.time.string(from: e.time), "s"), 70)),
                          "row tight", name: "\(e.method) \(e.path), \(words), \(took)" + (e.replayed ? ", sent again" : "")) { [self] in open(e.id) }
        gtk_widget_set_name(b, "request:\(e.id)")
        css(b, "sel", e.id == one && !slim)
        return b
    }
    private func tone(_ s: Int) -> String { (200..<400).contains(s) ? "ok" : (400..<500).contains(s) ? "warn" : "bad" }
    private static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    /// One request: what came, what the port answered, and sending it again.
    private func request(_ e: ShareInspector.Exchange) -> W {
        let q = ShareInspector.Request(e), port = view?.port ?? 0, up = service.summary(shown)?.state == "up" && !sending
        let headers = answerSide ? e.responseHeaders : e.requestHeaders, body = answerSide ? e.responseBody : e.requestBody, size = answerSide ? e.responseSize : e.requestSize
        let lines = headers.map { SafeText.line("\($0.name): \($0.masked)", limit: 400) }.joined(separator: "\n")
        // Only its start was kept, so it can't be sent as it came.
        let whole = e.requestSize == e.requestBody.count
        let again = button(sending ? "Sending…" : "Replay", .retry) { [self] in send(q) }, edit = button("Edit and resend") { [self] in resend(q) }, curl = iconButton(.copy, "Copy as curl", .soft) { copy(q.curl(port: port), toast: "Copied. It holds the request's own keys and cookies.") }
        for b in [again, edit] { enabled(b, up && whole) }
        enabled(curl, whole)
        let part = segments(["Request", "Answer"], at: answerSide ? 1 : 0) { [self] i in answerSide = i == 1; onMain { [self] in drawRequests() } }
        return vbox(10, slim ? nil : rule(),
                    hbox(8, wide(para(SafeText.line("\(e.method) \(e.path)", limit: 300), "b", selectable: true)), top(text(ShareInspector.statusWords(e.status), "sb s \(tone(e.status))"))),
                    e.refused ? note("Turned away for a missing or wrong password. It never reached your port.", .warn) : nil,
                    AIReport.hasProblem(e.status, refused: e.refused) && AI.shared.settings.canExplainRequests && talk == nil ? wide(button(Wording.AI.explain, .spark, .primary) { [self] in explain(e) }) : nil,
                    hbox(6, wide(again), wide(edit), curl),
                    whole ? nil : para("Only the first \(ShareInspector.bodyLimit / 1024) KB were kept, so it can't be sent again.", "dim s"),
                    part,
                    size > 0 ? css("card row", para(ShareInspector.readable(body, size: size), "mono xs", selectable: true)) : text(answerSide && e.status == 0 ? "Nothing answered on port \(port)." : "No body", "dim s"),
                    lines.isEmpty ? nil : css("well", para(lines, "mono xs", selectable: true)))
    }

    private func explain(_ e: ShareInspector.Exchange) {
        guard let t = shown.flatMap({ service.tunnel($0) }) else { return }
        let id = UUID()
        asked[e.id] = id
        AI.shared.explain(e, share: t, as: id)
    }

    func resend(_ q: ShareInspector.Request) {
        let d = Dialog("Edit and resend", width: 620)
        var method = q.method.uppercased(), path = q.path
        let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"], known = methods.contains(method) ? methods : [method] + methods
        let p = entry(path, mono: true) { path = $0 }
        named(p, "Path")
        let hs = textArea(q.headers.map { "\($0.name): \($0.value)" }.joined(separator: "\n"), height: 110), text0 = String(data: q.body, encoding: .utf8)
        named(hs.view, "Headers, one per line")
        let b = textArea(text0 ?? "", height: 170)
        named(b.view, "Body")
        let why = vbox(0)
        d.add(hbox(8, named(choice(known, at: known.firstIndex(of: method) ?? 0) { method = known[$0] }, "Method"), p),
              text("Headers, one per line", "dim s"), hs.box, text("Body", "dim s"),
              text0 == nil ? note("The body isn't text, so it is sent as it came.") : b.box,
              para("Sent straight to the port on this computer, not through the public address.", "dim s"), why)
        d.foot(button("Cancel") { d.close() }, button("Send", nil, .primary) { [self] in
            let r = ShareInspector.Request(method: method, path: path.hasPrefix("/") ? path : "/" + path, headers: ShareInspector.headers(from: areaText(hs.view)),
                                           body: text0 == nil ? q.body : Data(areaText(b.view).utf8))
            if let m = r.problem { return fill(why, [note(m, .bad)]) }
            d.close()
            send(r)
        })
        d.open(focus: p)
    }

    // MARK: The page

    override func build() {
        let win = MainWindow.shared, all = service.shares, live = service.liveLine
        table = vbox(0); detail = vbox(0); count = nil
        if viewOf != shown { forget() }
        let s = service.summary(shown)
        if slim, let over, let s {
            let back = { [self] in self.over = nil; update(force: true) }
            let inner = over == .share ? vbox(13, list: link(s)) : talk.map { AI.shared.panel($0.explain.report.facts.tunnel, $0, bare: true) } ?? detail
            fill(root, [win.bar(over == .share ? s.name : "Request", back: back, find: false), keptScroll(pad(inner, 4, 16, 16, 16))])
            return drawRequests()
        }
        let quick = win.room == .slim ? nil : button("Quick share") { quickShare() }
        let new = win.room == .slim ? iconButton(.plus, "Share a port", .primary) { sharePort() } : button("Share a port", .plus, .primary) { sharePort() }
        for b in [quick, new] { if let b { enabled(b, service.running) } }
        let bar = win.bar("Shared links", slim ? "" : live, quick, new)
        guard service.running else { return fill(root, [bar, service.tried ? serviceStopped() : vspacer()]) }
        guard let s else {
            return fill(root, [bar, blank(.globe, "acc", "Give a port a public address",
                                          "Show a dev server to someone, receive webhooks, or try a site on your phone. It goes through your own server, or a free relay when you have none. Anyone with the link can open it while it is shared.",
                                          button("Share a port", .plus, .primary) { sharePort() }, button("Quick share") { quickShare() })])
        }
        let up = s.state == "up", recording = service.tunnel(s.id)?.shareInspect != false
        count = text(countWords, "dim s")
        let find = entry(filter, hint: "Path, method or 4xx") { [self] in filter = $0; drawRequests() }
        if !slim { size(find, 170) }
        named(find, "Filter the requests")
        gtk_widget_set_name(find, "filter")
        let stop = button(recording ? "Pause" : "Record", recording ? .pause : .play) { [self] in service.run(recording ? "inspect-pause" : "inspect-resume", s.id.uuidString, quiet: true) }
        help(stop, recording ? "Stop recording. Requests still go through." : "Record the requests again")
        let clear = button("Clear") { [self] in
            service.ask(ControlRequest(command: "inspect-clear", name: s.id.uuidString)) { [self] _ in forget(); update(force: true); look() }
        }
        let requests = !up ? [heading("Requests"), card([css("row", para("Requests show here while \(s.name) is shared.", "dim"))])]
            : [hbox(8, text("Requests", "b"), wide(count!), slim ? nil : find, stop, clear), slim ? find : nil, table].compactMap { $0 }
        let left = wide(keptScroll(pad(vbox(14, list: [card(all.map(share))] + requests
            + [para("The last \(ShareInspector.capacity) are kept, in memory only. Strangers can write what is in them.", "dim s")]), 6, slim ? 14 : 18, 18, slim ? 14 : 20)))
        guard !slim else { fill(root, [bar, left]); return drawRequests() }
        let panel = css("panel", vbox(12, tall(tg_scroll(vbox(12, vbox(12, list: link(s)), detail), 0)), s.paused ? nil : button("Stop sharing", nil, .danger) { [self] in service.run("pause", s.id.uuidString, quiet: true) }))
        let answer = talk.map { css("panel", AI.shared.panel($0.explain.report.facts.tunnel, $0, bare: false)) }
        fill(root, [bar, tall(hbox(0, left, pad(size(answer ?? panel, answer == nil ? 312 : 372), 4, 18, 18, 0)))])
        drawRequests()
    }

    private func share(_ s: TunnelSummary) -> W {
        guard let t = service.tunnel(s.id) else { return vbox(0) }
        let look = ShareLook(s), to = shareAddress(s, t) ?? (t.shareRelay != nil ? "Free relay" : t.host)
        let route = slim ? to.replacingOccurrences(of: "https://", with: "") : to + " → " + sharedPort(t)
        let words = live("sb s \(look.ink)") { [self] in service.summary(s.id).map { ShareLook($0).words } ?? "" }
        gtk_widget_set_hexpand(words, 0)
        tg_label_ellipsis_off(words)
        let b = wide(pressable(hbox(12, badge(look.glyph, look.tone), wide(middle(vbox(1, text(s.name, "sb"), text(route, "dim s", middle: true)))), middle(words)), "row", name: "\(s.name), \(look.words), \(route)") { [self] in pick(s.id) })
        gtk_widget_set_name(b, "row:" + s.id.uuidString)
        let sw = pad(toggle(!s.paused, "Share \(s.name)") { on in if on { shareAgain(t) } else { Service.shared.run("pause", s.id.uuidString, quiet: true) } }, 0, 14, 0, 0)
        gtk_widget_set_name(sw, "switch:" + s.id.uuidString)
        let r = hbox(0, b, sw)
        for w in [r, b] { css(w, "sel", s.id == shown && !slim) }
        onPress(r, button: 3) { _, x, y in openMenu(r, tunnelMenu(s), at: (x, y)) }
        return r
    }

    /// The picked share: its code, its link, and what holds for it.
    private func link(_ s: TunnelSummary) -> [W?] {
        guard let t = service.tunnel(s.id) else { return [] }
        let id = s.id.uuidString, look = ShareLook(s), url = shareAddress(s, t), up = s.state == "up"
        let more = middle(menuButton(.dots, "More for \(s.name)") { [self] in service.summary(s.id).map(tunnelMenu) ?? [] })
        var out: [W?] = []
        if up, let url {
            let side = vbox(8, help(text(s.name, "b m"), s.name), para("Scan to open on your phone", "dim s"), button("Copy link", .copy, .primary) { copy(url, toast: "Copied \(url)") })
            out = [hbox(12, qrCode(url, 128), wide(side), top(more))]
        } else {
            let words = live("sb s \(look.ink)") { [self] in service.summary(s.id).map { ShareLook($0).words } ?? "" }
            out = [hbox(10, badge(look.glyph, look.tone, 40), wide(middle(vbox(1, help(text(s.name, "b m"), s.name), words))), more)]
            if s.state == "failed" { out.append(failureNote(s, t)) } else if s.paused { out.append(button("Share again", .play, .primary) { shareAgain(t) }) } else if s.state != "connecting", !up, s.waitReason != "loginLimit" {
                out.append(button("Reconnect now", .retry, .primary) { [self] in service.run("reconnect", id, quiet: true) })
            } else if up { out.append(para("Waiting for the address from \(ShareRelay.named(t.shareRelay)?.name ?? t.host)…", "dim s")) }
            if s.state == "waiting", let p = s.problem { out.append(para(p, "dim s", selectable: true)) }
        }
        out.append(vbox(5, url.map { fact("Address", SafeText.line($0.replacingOccurrences(of: "https://", with: ""))) },
                        fact("Opens", sharedPort(t)),
                        fact("Password", t.sharePassword ?? "None", hbox(2, t.sharePassword.map { p in iconButton(.copy, "Copy the password", .flat, small: true) { copy(p, toast: "Copied the password") } },
                                                                          iconButton(.edit, "Change the password", .flat, small: true) { changePassword(t) })),
                        fact("Through", ShareRelay.named(t.shareRelay).map { "\($0.name), a free relay" } ?? "\(Wording.shortHost(t.host)), your server"),
                        s.paused ? nil : fact("Stops", t.stopsAt.map { clock($0) + (Calendar.current.isDateInToday($0) ? "" : " tomorrow") } ?? "When you stop it", menuButton(.clock, "Change when it stops") { stopTimes(t) })))
        if slim, !s.paused { out.append(button("Stop sharing", nil, .danger) { [self] in service.run("pause", id, quiet: true) }) }
        return out
    }
}

/// How a share's state looks. Off is "Stopped": nobody can open it.
struct ShareLook {
    var glyph: Glyph, tone: String, words: String
    var ink: String { tone == "off" ? "dim" : tone }

    init(_ s: TunnelSummary, now: Date = Date()) {
        let l = StateLook(s, now: now)
        (glyph, tone, words) = (l.glyph, l.tone, l.words)
        switch s.state {
        case "up": (glyph, tone, words) = (.globe, "ok", "Live" + (s.stopsAt.map { ", stops in " + Wording.duration(max(0, $0 - now.timeIntervalSince1970)) } ?? ""))
        case "paused": words = "Stopped"
        case "failed": words = "Needs you"
        default: break
        }
    }
}

/// Its public address: one's own, or what the relay gave it this time.
func shareAddress(_ s: TunnelSummary, _ t: Tunnel) -> String? {
    guard let r = ShareRelay.named(t.shareRelay) else { return t.publicURL }
    return s.state == "up" ? s.url.flatMap { r.url(in: $0) } : nil
}
func sharedPort(_ t: Tunnel) -> String { t.forwards.first { $0.kind == .remote }.map { "\($0.targetHost):\($0.targetPort)" } ?? "" }

/// Black on white in every theme, with the white edge a phone needs.
func qrCode(_ s: String, _ side: Int) -> W {
    guard let q = QRSquares(s) else { return para("The address is too long for a code.", "dim s") }
    let c = size(canvas(side, side) { cr, w, h, _ in
        ink(cr, "#ffffff")
        cairo_rectangle(cr, 0, 0, w, h); cairo_fill(cr)
        // Whole pixels, so its edges stay sharp.
        let step = max(1, (min(w, h) / Double(q.size + 6)).rounded(.down)), x0 = ((w - step * Double(q.size)) / 2).rounded(), y0 = ((h - step * Double(q.size)) / 2).rounded()
        ink(cr, "#000000")
        for y in 0..<q.size { for x in 0..<q.size where q.isDark(x, y) { cairo_rectangle(cr, x0 + Double(x) * step, y0 + Double(y) * step, step, step) } }
        cairo_fill(cr)
    }, side, side)
    css(c, "qr")
    named(c, "QR code for \(s)")
    return top(start(c))
}
