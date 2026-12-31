import AppKit
import SwiftUI
import TunnelsCore

/// The Tunnels page: every tunnel in its group, and the picked one's
/// details on the right.
struct TunnelsPage: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var nav = MainNav.shared
    @ObservedObject private var ai = AIModel.shared

    private var list: [Tunnel] { model.tunnels.filter { !$0.isShare } }
    /// The picked tunnel, else the one that needs you, else the first shown.
    private var picked: Tunnel? {
        list.first { $0.id == nav.tunnel } ?? list.first { model.state($0.id).isFailed }
            ?? model.projects.first?.tunnels.first ?? model.sections.flatMap(\.items).first { !$0.isShare } ?? list.first
    }

    var body: some View {
        VStack(spacing: 0) {
            PageBar("Tunnels", model.upLine) {
                FindButton()
                Button { model.show(.editor(EditorTarget())) } label: { Tag("New tunnel", .plus) }
                    .buttonStyle(.pill(.primary, 32))
                    .help("New tunnel (⌘N)")
            }
            if list.isEmpty {
                banners.padding(.horizontal, 24)
                empty
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            banners
                            groups
                        }
                        .padding(EdgeInsets(top: 8, leading: 24, bottom: 20, trailing: 20))
                    }
                    if let t = picked {
                        if let k = ai.talks[t.id] { ExplainPanel(tunnel: t, talk: k).id(t.id) } else { TunnelDetails(tunnel: t).id(t.id) }
                    }
                }
                .onMoveCommand(perform: move)
            }
        }
        .sheet(item: ai.sheet { !$0.isRequest }) { SendSheet(draft: $0) }
    }

    @ViewBuilder private var banners: some View {
        if let n = model.notice { NoteBar(text: n) { Button("OK") { model.notice = nil }.buttonStyle(.pill(.soft, 28)) } }
        if let t = model.justRemoved {
            NoteBar(text: "Removed \(t.name). It stays in Recently removed for 30 days.") {
                Button("Undo") { model.restore(t.id, asItWas: true) }.buttonStyle(.pill(.primary, 28))
                Button { model.dismissUndo() } label: { Icon(.close, 13) }.buttonStyle(.round(.ghost, 28)).accessibilityLabel("Dismiss")
            }
        }
    }

    @ViewBuilder private var groups: some View {
        let projects = model.projects
        ForEach(projects) { p in
            let mine = p.tunnels.filter { !$0.isShare }
            if !mine.isEmpty {
                TunnelGroup(title: p.name, badge: ProjectFile.fileName, help: p.directory, tunnels: mine, folds: nil,
                            pause: { on in for t in mine { on ? model.pause(t.id) : model.resume(t.id) } }) {
                    ForEach(mine) { t in
                        TunnelRow(tunnel: t, selected: t.id == picked?.id, env: p.envLine(t))
                        Rule()
                    }
                    RunLine(command: "tunnels run -- \(p.command)")
                }
            }
        }
        let sections = model.sections
        let named = sections.contains { $0.name != nil } || !projects.isEmpty
        ForEach(sections, id: \.key) { s in
            let mine = s.items.filter { !$0.isShare }
            if !mine.isEmpty {
                TunnelGroup(title: s.name ?? (named ? "Personal" : "All tunnels"), badge: nil, help: nil, tunnels: mine, folds: s.name,
                            pause: { on in
                                if let g = s.name { model.setGroupPaused(g, on) } else { for t in mine { on ? model.pause(t.id) : model.resume(t.id) } }
                            }) {
                    ForEach(mine) { t in
                        TunnelRow(tunnel: t, selected: t.id == picked?.id)
                        if t.id != mine.last?.id { Rule() }
                    }
                }
            }
        }
    }

    /// The arrow keys walk the list.
    private func move(_ d: MoveCommandDirection) {
        let order = model.projects.flatMap(\.tunnels) + model.sections.filter { !($0.name.map(model.isCollapsed) ?? false) }.flatMap(\.items)
        let ids = order.filter { !$0.isShare }.map(\.id)
        guard let now = picked?.id, let i = ids.firstIndex(of: now) else { return }
        if d == .down, i + 1 < ids.count { nav.tunnel = ids[i + 1] }
        if d == .up, i > 0 { nav.tunnel = ids[i - 1] }
    }

    private var empty: some View {
        let hosts = SSHConfig.load().hostAliases.count
        return EmptyNote(glyph: .tunnel, title: "Add your first tunnel",
                         text: "Reach a service on your server as if it ran on this Mac, or let your server reach this Mac. Tunnels keeps it up after sleep and network changes. It only offers the key you choose, and never more than 3 logins to a server in 10 minutes, so a server's ban rules never lock you out.") {
            Button { model.show(.editor(EditorTarget())) } label: { Tag("New tunnel", .plus) }.buttonStyle(.pill(.primary, 34))
            Button("Paste an ssh command") { model.show(.editor(EditorTarget(pasteCommand: true))) }.buttonStyle(.pill(.soft, 34))
            if hosts > 0 {
                Button("Add from ~/.ssh/config (\(hosts))") { model.show(.onboarding) }.buttonStyle(.pill(.soft, 34))
            }
        }
    }
}

/// "Connect or find anything  ⌘K"
struct FindButton: View {
    var body: some View {
        Button { MainNav.shared.finding = true } label: {
            HStack(spacing: 8) {
                Icon(.search, 15)
                Text("Connect or find anything").lineLimit(1)
                Spacer(minLength: 0)
                Key("⌘K")
            }
            .font(.system(size: 13))
            .foregroundStyle(Tint.dim)
            .padding(.leading, 11).padding(.trailing, 8)
            .frame(width: 250, height: 32)
            .background(Tint.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Tint.edge))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Connect or find anything")
    }
}

/// A blue strip with a message and its buttons.
struct NoteBar<Actions: View>: View {
    let text: String
    @ViewBuilder let actions: Actions
    var body: some View {
        HStack(spacing: 8) {
            Icon(.info, 17)
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 8)
            actions
        }
        .foregroundStyle(Tint.blueText)
        .padding(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 8))
        .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// A group's name, how many are up, Pause group, and its card of rows. The
/// name folds the group, here and in the menu.
struct TunnelGroup<Rows: View>: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let badge: String?
    let help: String?
    let tunnels: [Tunnel]
    /// The group's name when it can be folded.
    let folds: String?
    let pause: (Bool) -> Void
    @ViewBuilder let rows: Rows

    private var folded: Bool { folds.map(model.isCollapsed) ?? false }

    var body: some View {
        let up = tunnels.filter { model.state($0.id).isUp }.count
        let running = tunnels.contains { !$0.paused }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { if let g = folds { model.toggleCollapsed(g) } } label: {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text).lineLimit(1)
                        if let badge { Key(badge).help(help ?? "") }
                        Text("\(up) of \(tunnels.count) up").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                        if folded { Icon(.right, 13).foregroundStyle(Tint.dim) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(folds == nil)
                .help(folds == nil ? "" : folded ? "Show the group" : "Fold the group")
                .accessibilityLabel("\(title), \(up) of \(tunnels.count) up")
                Spacer()
                LinkButton(running ? "Pause group" : "Resume group") { pause(running) }
            }
            .padding(.horizontal, 4)
            if !folded { VStack(spacing: 0) { rows }.whiteCard() }
        }
    }
}

struct TunnelRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ways = WaysModel.shared
    let tunnel: Tunnel
    let selected: Bool
    var env: String?

    var body: some View {
        let state = model.state(tunnel.id)
        let down = model.serviceDown(tunnel.id), look = down ? .noAnswer : Status.of(state, now: model.now)
        HStack(spacing: 12) {
            Button { MainNav.shared.tunnel = tunnel.id } label: {
                HStack(spacing: 12) {
                    Badge(status: look)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tunnel.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text)
                        Text(Wording.plainRoute(tunnel)).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                        if let env { Text(env).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tint.dim) }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 8)
                    if !model.newPorts(tunnel.id).isEmpty, state.isUp {
                        Text("New port").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Tint.blueText)
                            .padding(.horizontal, 8).padding(.vertical, 2).background(Tint.blueBack, in: Capsule())
                    }
                    if state.isUp, let w = ways.tag(tunnel, model.info[tunnel.id]?.way) { WordTag(w) }
                    Text(look.words).font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(look.color).fixedSize()
                }
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.openFirst(tunnel) })
            .accessibilityAddTraits(selected ? .isSelected : [])
            RunSwitch(tunnel: tunnel)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(selected ? Tint.selected : .clear, in: Rectangle())
        .contextMenu { TunnelActions(tunnel: tunnel) }
    }
}

/// On: Tunnels keeps it up. Off: paused.
struct RunSwitch: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    var body: some View {
        Toggle(tunnel.name, isOn: Binding(get: { !tunnel.paused }, set: { $0 ? model.resume(tunnel.id) : model.pause(tunnel.id) }))
            .toggleStyle(Switch())
            .help(tunnel.paused ? "Resume \(tunnel.name)" : "Pause \(tunnel.name)")
    }
}

/// "tunnels run -- npm run dev   Copy", under a project's tunnels.
struct RunLine: View {
    @EnvironmentObject private var model: AppModel
    let command: String
    var body: some View {
        HStack(spacing: 8) {
            Icon(.terminal, 15).foregroundStyle(Tint.dim)
            Text(command).font(.system(size: 12, design: .monospaced)).foregroundStyle(Tint.dim).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            LinkButton("Copy") { model.copy(command, toast: "Copied \(command)") }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .help("Starts this project's tunnels, sets their variables for the command, and pauses them again after")
    }
}

// MARK: - Details

struct TunnelDetails: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ways = WaysModel.shared
    let tunnel: Tunnel

    private var state: TunnelState { model.state(tunnel.id) }
    private var locals: [Forward] { tunnel.forwards.filter { $0.kind == .local } }
    /// The way it goes, when its server has more than one.
    private var way: ServerWay? { model.info[tunnel.id]?.way }

    var body: some View {
        let down = model.serviceDown(tunnel.id), look = down ? .noAnswer : Status.of(state, now: model.now)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Badge(status: look, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tunnel.name).font(.system(size: 16, weight: .bold)).lineLimit(1).help(tunnel.name)
                    Text(look.words + (state.isUp ? way.map { ", " + Wording.byWay($0) } ?? "" : "")).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(look.color).lineLimit(1)
                }
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More actions", size: 28) { TunnelActions(tunnel: tunnel) }
            }
            VStack(spacing: 8) {
                // Opening it would only show the same.
                if !down { primary }
                HStack(spacing: 6) {
                    Button { model.show(.terminal(tunnel.id)) } label: { Tag("Terminal", .terminal) }
                        .help(state.isUp ? "A shell on \(tunnel.host) over this tunnel's connection: no new login"
                                         : "A shell on \(tunnel.host): one login" + (Wording.showsLogins(tunnel) ? ", \(Wording.countsToward(model.supervisor.loginLimit(for: tunnel)))" : ""))
                    Button { model.show(.terminalFiles(tunnel.id)) } label: { Tag("Files", .files) }
                        .help("Browse, upload and edit files on \(tunnel.host)")
                    Button { model.show(.share(tunnel.id)) } label: { Tag("Share", .share) }
                        .help("Share a port from this Mac through \(tunnel.host)")
                }
                .buttonStyle(.pill(.soft, 32, wide: true, padding: 6))
            }
            Rule()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if case .failed(let m) = state { FailureBox(tunnel: tunnel, message: m) }
                    if down { ServiceBox(tunnel: tunnel) }
                    if state.isUp { ForEach(model.newPorts(tunnel.id), id: \.port) { NewPortBox(tunnel: tunnel, port: $0) } }
                    if let w = ways.book.ways(for: tunnel) {
                        WaysList(tunnel: tunnel, ways: w, now: state.isUp ? way : nil, offline: state == .offline)
                        Rule()
                        recent
                        Rule()
                    }
                    facts
                    Rule()
                    DayBar(id: tunnel.id)
                    more
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 6) {
                Button { model.show(.editor(EditorTarget(id: tunnel.id))) } label: { Tag("Edit", .edit) }
                Button { model.show(.log(tunnel.id)) } label: { Tag("Log", .log) }
                Spacer(minLength: 0)
                if tunnel.paused {
                    Button { model.resume(tunnel.id) } label: { Tag("Resume", .play) }
                } else {
                    Button { model.pause(tunnel.id) } label: { Tag("Pause", .pause) }
                }
            }
            .buttonStyle(.pill())
        }
        .detailsPanel()
    }

    /// "Open in TablePlus" and other apps; Resume or Reconnect when it's down.
    @ViewBuilder private var primary: some View {
        if tunnel.paused {
            Button { model.resume(tunnel.id) } label: { Tag("Resume", .play) }.buttonStyle(.pill(.primary, 34, wide: true))
        } else if !state.isUp, !isReady {
            Button { model.reconnect(tunnel.id) } label: { Tag("Reconnect now", .retry) }.buttonStyle(.pill(.primary, 34, wide: true))
                .disabled(state == .offline)
        } else if let f = locals.first {
            let app = model.openApp(f)
            HStack(spacing: 6) {
                Button { model.openInApp(f) } label: { Tag(Self.openTitle(f, app), app == .copyAddress ? .copy : .open) }
                    .buttonStyle(.pill(.primary, 34, wide: true))
                IconMenu(glyph: .down, label: "Open with another app", kind: .soft, size: 34) {
                    ForEach(locals) { l in
                        if locals.count > 1 {
                            Section(l.label ?? "localhost:\(String(l.listenPort))") { OpenWithItems(forward: l) }
                        } else {
                            OpenWithItems(forward: l)
                        }
                    }
                    Divider()
                    Button("Choose for every tunnel…") { MainNav.shared.go(.settings(.openWith)) }
                }
            }
        } else if let f = tunnel.forwards.first {
            Button { model.copyAddress(f) } label: { Tag("Copy address", .copy) }.buttonStyle(.pill(.primary, 34, wide: true))
        }
    }

    /// On demand: not connected, but it answers as soon as it is used.
    private var isReady: Bool { state == .standby(.onDemand) }

    static func openTitle(_ f: Forward, _ app: OpenWith.App) -> String {
        switch app {
        case .copyAddress: return "Copy address"
        case .browser: return Forward.cleanPath(f.openPath).isEmpty ? "Open in browser" : "Open " + Forward.cleanPath(f.openPath)
        default: return "Open in " + app.buttonTitle
        }
    }

    @ViewBuilder private var facts: some View {
        let budget = model.supervisor.loginBudget(for: ServerKey(host: tunnel.host, port: tunnel.port))
        VStack(alignment: .leading, spacing: 4) {
            ForEach(tunnel.forwards) { f in ForwardFact(tunnel: tunnel, forward: f, only: tunnel.forwards.count == 1) }
            Fact("Server", tunnel.host + (tunnel.port == 22 ? "" : ":\(String(tunnel.port))"))
            Fact("Login", "\(tunnel.user), with \(tunnel.keyDescription)")
            if !tunnel.jumpChain.isEmpty { Fact("Through", tunnel.jumpChain.map(\.host).joined(separator: " → ")) }
            if Wording.showsLogins(tunnel) { Fact("Logins left", Wording.loginsLeft(used: budget.used, limit: budget.limit, freesAt: budget.freesAt, now: model.now)) }
        }
    }

    @ViewBuilder private var more: some View {
        if state.isUp, let r = model.traffic[tunnel.id] { TrafficRow(reading: r) }
        if let c = tunnel.healthCheck {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Service check").font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if state.isUp { LinkButton("Check now") { model.checkServiceNow(tunnel.id) } }
                }
                switch model.health[tunnel.id] {
                case .ok? where state.isUp: note("Answers. Every minute: \(c.summary).", Tint.green)
                case .down(let m, let since)? where state.isUp:
                    note("Not answering for \(Wording.duration(model.now.timeIntervalSince(since))). \(m)", Tint.amber)
                default: note("Every minute while it's up: \(c.summary).", Tint.dim)
                }
            }
        }
        if ways.book.ways(for: tunnel) == nil { recent }
        if model.watchPorts, state.isUp, !model.newPorts(tunnel.id).isEmpty { note(Wording.portWatchNote, Tint.dim) }
    }

    @ViewBuilder private var recent: some View {
        let mine = model.info[tunnel.id]?.events ?? []
        let last = (way == nil ? mine : mine.filter { $0.kind != .started }).suffix(3)
        // The newest first; what happened within one minute reads in its order.
        let events = last.enumerated().sorted { a, b in
            let x = Int(a.element.date.timeIntervalSince1970 / 60), y = Int(b.element.date.timeIntervalSince1970 / 60)
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
        if !events.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(way != nil && events.allSatisfy { Calendar.current.isDateInToday($0.date) } ? "Today" : "Recently").font(.system(size: 12.5, weight: .semibold))
                ForEach(events.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(events[i].date.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                            .foregroundStyle(Tint.dim).frame(width: 58, alignment: .leading)
                        Text(EventWords.sentence(events[i])).lineLimit(2)
                    }
                    .font(.system(size: 12))
                }
            }
        }
    }

    private func note(_ t: String, _ c: Color) -> some View {
        Text(t).font(.system(size: 12)).foregroundStyle(c).fixedSize(horizontal: false, vertical: true)
    }
}

private struct OpenWithItems: View {
    @EnvironmentObject private var model: AppModel
    let forward: Forward
    var body: some View {
        let chosen = model.openApp(forward)
        ForEach(OpenWith.choices(for: OpenWith.service(of: forward)).filter { AppModel.installed($0) }, id: \.self) { a in
            Button { model.openInApp(forward, with: a) } label: {
                if a == chosen { Label(TunnelDetails.openTitle(forward, a), systemImage: "checkmark") } else { Text(TunnelDetails.openTitle(forward, a)) }
            }
        }
    }
}

/// "On this Mac   localhost:5432  ⧉", with its own actions when a tunnel
/// has more than one forward.
private struct ForwardFact: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let forward: Forward
    let only: Bool

    private var name: String {
        if let l = forward.label, !only { return l }
        return forward.kind == .remote ? "On the server" : "On this Mac"
    }

    private var address: String {
        switch forward.kind {
        case .remote: return "\(Route.short(tunnel.host)):\(String(forward.listenPort))"
        case .local, .dynamic: return "localhost:\(String(forward.listenPort))"
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Its local address doesn't change with the way to the server.
            Fact(name, address + (only && forward.kind != .remote && WaysModel.shared.book.ways(for: tunnel) != nil ? ", the same whichever way" : ""), lines: 2)
                .help(Wording.describe(forward))
            if forward.kind != .remote, model.state(tunnel.id).isUp, let n = model.traffic[tunnel.id]?.perPort[forward.listenPort], n > 0 {
                Text(Wording.forwardConnections(n)).font(.system(size: 11.5)).foregroundStyle(Tint.dim).fixedSize()
            }
            if !only {
                IconMenu(glyph: .more, label: "Actions for \(address)", size: 26) {
                    if forward.kind == .local {
                        Button(TunnelDetails.openTitle(forward, model.openApp(forward))) { model.openInApp(forward) }.disabled(!model.state(tunnel.id).isUp)
                    }
                    Button("Edit this forward…") { model.show(.forwardEditor(ForwardTarget(tunnelID: tunnel.id, forwardID: forward.id))) }
                    Button("Stop this forward") { model.stopForward(tunnel, forward) }
                }
            }
            Button { model.copyAddress(forward) } label: { Icon(.copy, 15) }
                .buttonStyle(.round(.ghost, 26))
                .help("Copy \(address)")
                .accessibilityLabel("Copy \(address)")
        }
    }
}

/// The last 24 hours, in 32 bars and a sentence.
struct DayBar: View {
    @EnvironmentObject private var model: AppModel
    let id: UUID

    var body: some View {
        let sum = model.history.summary(id, now: model.now)
        let words = Wording.daySummary(drops: model.history.drops(id, now: model.now), percentUp: sum.percentUp, now: model.now) {
            $0.formatted(date: .omitted, time: .shortened)
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Last 24 hours").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text(words).font(.system(size: 12)).foregroundStyle(Tint.dim).lineLimit(1)
            }
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(model.history.segments(id, now: model.now, count: 32).enumerated()), id: \.offset) { _, s in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(s == .up ? Tint.green.opacity(0.75) : s == .down ? Tint.amber : Tint.off.opacity(s == .paused ? 0.9 : 0.4))
                        // Shorter too, so a gap isn't told by colour alone.
                        .frame(height: s == .up ? 26 : s == .down ? 12 : 5)
                }
            }
            .frame(height: 26, alignment: .bottom)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Last 24 hours: \(words)" + (sum.percentUp.map { ", \($0)% up" } ?? ""))
        .help(sum.percentUp.map { "\($0)% up" } ?? "No history yet")
    }
}

/// Why a tunnel stopped, and the one thing that fixes it.
struct FailureBox: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message).font(.system(size: 12.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let path = Wording.lockedKey(of: tunnel, said: message) {
                CodeLine(Wording.keyUnlockCommand(path))
            }
            FailureFix(tunnel: tunnel)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.redBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// "Choose a key", "Check its identity" or "Edit", by what went wrong, then
/// Try again and See the log.
struct FailureFix: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ai = AIModel.shared
    let tunnel: Tunnel

    var body: some View {
        let identity = model.hostKeyProblem(tunnel.id)
        FlowRow(spacing: 6) {
            if let kind = identity {
                Button(kind == .unknown ? "Check its identity" : "What changed") {
                    model.show(.trust(TrustTarget(kind: kind, host: tunnel.host, port: tunnel.port, tunnelID: tunnel.id)))
                }
                .buttonStyle(.pill(.danger, 28))
            } else if model.lockedKey(tunnel.id) != nil {
                Button("Unlock key…") { model.unlockKey(for: tunnel.id) }
                    .buttonStyle(.pill(.danger, 28))
                    .help("Opens Terminal: you type the passphrase there, never in Tunnels. The tunnel starts once the key is unlocked.")
                Button("Try again") { model.reconnect(tunnel.id) }
            } else {
                Button(model.keyRefused(tunnel.id) ? "Choose a key" : "Edit tunnel") { model.show(.editor(EditorTarget(id: tunnel.id))) }
                    .buttonStyle(.pill(.danger, 28))
                Button("Try again") { model.reconnect(tunnel.id) }
            }
            if ai.canExplain { Button { ai.explain(tunnel) } label: { Tag(Wording.AI.explain, .spark) } }
            Button("See the log") { model.show(.log(tunnel.id)) }
        }
        .buttonStyle(.pill(.soft, 28))
    }
}

/// "New on Cloud: 3000 · node", with Forward and Ignore.
struct NewPortBox: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let port: SeenPort

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Wording.newPortTitle(port, tunnel: tunnel)).font(.system(size: 13, weight: .semibold))
                Text(Wording.newPortDetail(port, now: model.now)).font(.system(size: 12)).lineLimit(1)
            }
            HStack(spacing: 6) {
                Button("Forward") { model.forwardNewPort(tunnel, port) }.buttonStyle(.pill(.primary, 28))
                    .help("Add a forward from this Mac to port \(String(port.port)) on \(tunnel.host)")
                Button("Ignore") { model.ignoreNewPort(tunnel, port) }.buttonStyle(.pill(.soft, 28))
                    .help("Don't offer port \(String(port.port)) again")
            }
        }
        .foregroundStyle(Tint.blueText)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Lays its views in a row and starts a new row when they don't fit.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(subviews, width: bounds.width).points) {
            v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func place(_ views: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            row = max(row, s.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + row))
    }
}

// MARK: - Everything a tunnel can do

/// The right-click menu of a tunnel, in the window and in the menu bar.
struct TunnelActions: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel

    var body: some View {
        let state = model.state(tunnel.id)
        if tunnel.paused {
            Button("Resume") { model.resume(tunnel.id) }
        } else {
            Button("Pause") { model.pause(tunnel.id) }
        }
        Button("Reconnect now") { model.reconnect(tunnel.id) }.disabled(state == .offline)
        if tunnel.shareRelay == nil {
            Button("Open a terminal on this server") { model.show(.terminal(tunnel.id)) }
            Button("Files on this server") { model.show(.terminalFiles(tunnel.id)) }
            Button("Test connection…") { model.show(.test(tunnel.id)) }
            Button("What's on this server…") { model.show(.ports(tunnel.id)) }
            Button("Forward a Docker container…") {
                model.show(.forwardEditor(ForwardTarget(tunnelID: tunnel.id, forwardID: UUID(), newContainer: true)))
            }
            Button("Share a port from this Mac…") { model.show(.share(tunnel.id)) }
        }
        if tunnel.isShare { Button("Requests to this share…") { model.show(.inspector(tunnel.id)) } }
        let locals = tunnel.forwards.filter { $0.kind != .remote }
        if !locals.isEmpty { Divider() }
        if let f = model.webForward(tunnel), let url = f.localURL {
            Button("Open \(url.absoluteString)") { model.open(f) }.disabled(!state.isUp)
        }
        ForEach(locals) { f in
            Button("Copy \(f.localURL?.absoluteString ?? "localhost:\(f.listenPort)")") { model.copyAddress(f) }
        }
        Divider()
        Button("Edit…") { model.show(.editor(EditorTarget(id: tunnel.id))) }
        if tunnel.shareRelay == nil { Button("Ways to reach \(Wording.shortHost(tunnel.host))…") { model.show(.main(nil)); WaysModel.shared.edit(tunnel) } }
        if tunnel.shareRelay == nil {
            if tunnel.forwards.count == 1, let f = tunnel.forwards.first {
                Button("Edit its forward…") { model.show(.forwardEditor(ForwardTarget(tunnelID: tunnel.id, forwardID: f.id))) }
            } else {
                Menu("Edit a forward") {
                    ForEach(tunnel.forwards) { f in
                        Button(f.label ?? Wording.forwardRoute(f)) { model.show(.forwardEditor(ForwardTarget(tunnelID: tunnel.id, forwardID: f.id))) }
                    }
                }
                Menu("Stop a forward") {
                    ForEach(tunnel.forwards) { f in
                        Button(f.label ?? Wording.forwardRoute(f)) { model.stopForward(tunnel, f) }
                    }
                }
            }
        }
        Button("Copy the command") { model.copyCommand(tunnel.id) }
        Button("Show log") { model.show(.log(tunnel.id)) }
        Menu("Group") {
            ForEach(model.groups, id: \.self) { g in
                Button { model.manager.setGroup(tunnel.id, g) } label: {
                    if tunnel.isIn(group: g) { Label(g, systemImage: "checkmark") } else { Text(g) }
                }
            }
            if !model.groups.isEmpty { Divider() }
            Button("New group…") { model.show(.editor(EditorTarget(id: tunnel.id))) }
            if tunnel.group != nil { Button("No group") { model.manager.setGroup(tunnel.id, nil) } }
        }
        Divider()
        Button("Remove", role: .destructive) { model.remove(tunnel.id) }
    }
}
