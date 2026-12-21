import SwiftUI
import TunnelsCore

/// The glass panel under the menu bar icon.
struct PanelView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var terminal = TerminalModel.shared
    @Environment(\.openSettings) private var openSettings

    private func openSettingsInFront() {
        NSApp.activate()
        openSettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            MainActor.assumeIsolated { WindowRaiser.raise(matching: "com_apple_SwiftUI_Settings") }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

            UpdateBanner()
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            if let n = model.notice {
                NoticeBanner(text: n) { model.notice = nil }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }

            if model.tunnels.isEmpty {
                EmptyPanel()
                    .padding(.horizontal, 12)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        let projects = model.projects
                        ForEach(projects) { p in
                            ProjectHeader(project: p, first: p.id == projects.first?.id)
                            ForEach(p.tunnels) { t in
                                TunnelCard(tunnel: t, envLine: p.envLine(t))
                            }
                            RunCommandRow(command: "tunnels run -- \(p.command)")
                        }
                        let sections = model.sections
                        if !projects.isEmpty && !sections.isEmpty {
                            HStack { SectionTitle("Personal"); Spacer() }
                                .padding(.horizontal, 4).padding(.top, 6)
                        }
                        let grouped = sections.contains { $0.name != nil }
                        ForEach(sections, id: \.key) { section in
                            if grouped {
                                GroupHeader(name: section.name, tunnels: section.items)
                                    .padding(.top, section.key == sections.first?.key ? 0 : 6)
                            }
                            if !(section.name.map(model.isCollapsed) ?? false) {
                                ForEach(section.items) { t in
                                    TunnelCard(tunnel: t)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 560)
                .fixedSize(horizontal: false, vertical: true)
            }

            if let t = model.justRemoved {
                UndoBanner(name: t.name, undo: { model.restore(t.id, asItWas: true) }, dismiss: { model.dismissUndo() })
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .transition(.opacity)
            }

            ShellsSection(rows: terminal.shellRows(limit: 6))
                .padding(.horizontal, 12)
                .padding(.top, 8)

            footer
                .padding(12)
        }
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        .fitsPanelWindow()
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                Text(toast)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassSurface(cornerRadius: 20)
                    .padding(.bottom, 58)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: model.toast)
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Tunnels").font(.title3.weight(.semibold))
                Text(model.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.show(.terminal(nil))
            } label: {
                Label("Terminal", systemImage: "terminal")
            }
            .prominentButton()
            .controlSize(.small)
            .help("Open the terminal: your servers, tabs and splits")
            if !model.tunnels.isEmpty {
                if model.anyRunning {
                    Button("Pause all") { model.pauseAll() }.softButton().controlSize(.small)
                } else {
                    Button("Resume all") { model.resumeAll() }.softButton().controlSize(.small)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button {
                model.show(.editor(EditorTarget()))
            } label: {
                Label("New tunnel", systemImage: "plus")
            }
            .prominentButton()
            .keyboardShortcut("n")

            Button {
                model.show(.quickConnect)
            } label: {
                HStack(spacing: 4) {
                    Text("Quick connect")
                    Text("⌘K").foregroundStyle(.secondary)
                }
            }
            .softButton()
            .keyboardShortcut("k")
            .help("Connect to any host by typing its name or user@host")

            Spacer()

            Menu {
                Button("Terminal…") { model.show(.terminal(nil)) }
                Button("New tunnel from an ssh command…") { model.show(.editor(EditorTarget(pasteCommand: true))) }
                Button("Quick share a dev server…  ⌃⌥S") { model.show(.quickShare) }
                Button("Share a port…") { model.show(.relayShare) }
                Button("Log and history") { model.show(.log(model.expanded)) }
                Button("Copy diagnostics") { model.copyDiagnostics() }
                Button("Add servers from ~/.ssh/config…") { model.show(.onboarding) }
                if !model.recentlyRemoved.isEmpty {
                    Menu("Recently removed") {
                        ForEach(model.recentlyRemoved, id: \.tunnel.id) { r in
                            Button("Put back \(r.tunnel.name) · removed \(RemovedWords.ago(r.removedAt, now: model.now))") {
                                model.restore(r.tunnel.id)
                            }
                        }
                    }
                }
                Divider()
                Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                if Updates.shared.isOn {
                    if let a = Updates.shared.available {
                        Button("Install update \(a.version)…") { Updates.shared.checkNow() }
                    } else {
                        Button("Check for Updates…") { Updates.shared.checkNow() }
                    }
                }
                Button("Settings…") { openSettingsInFront() }
                    .keyboardShortcut(",")
                Divider()
                Button("Quit Tunnels") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 22, height: 18)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
        }
    }
}

/// "Update available": a quiet row at the top of the panel, instead of a
/// window popping up. Install… opens Sparkle's usual update window.
struct UpdateBanner: View {
    @ObservedObject private var updates = Updates.shared

    var body: some View {
        if let a = updates.notice {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update available").font(.callout.weight(.semibold))
                    Text("Tunnels \(a.version)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Button("What's new") { updates.openNotes() }
                    .buttonStyle(.link)
                    .font(.caption)
                Button("Install…") { updates.checkNow() }
                    .prominentButton()
                    .controlSize(.small)
            }
            .padding(10)
            .card()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Update available: Tunnels \(a.version)")
        }
    }
}

/// "Removed Cloud web · Undo", for a few seconds after Remove.
struct UndoBanner: View {
    let name: String
    let undo: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "trash").foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Removed \(name)").font(.callout).lineLimit(1)
            Spacer(minLength: 6)
            Button("Undo", action: undo)
                .prominentButton()
                .controlSize(.small)
                .keyboardShortcut("z")
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
        }
        .padding(10)
        .card()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Removed \(name). It stays in Recently removed for 30 days.")
    }
}

enum RemovedWords {
    /// "just now", "5 min ago", "3 d ago".
    static func ago(_ date: Date, now: Date) -> String { Wording.ago(date, now: now) }
}

/// A group's name, how many of it are up, a Pause/Resume for the whole
/// group, and a chevron that folds it.
struct GroupHeader: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Nil for the tunnels in no group.
    let name: String?
    let tunnels: [Tunnel]

    var body: some View {
        let up = tunnels.filter { model.state($0.id).isUp }.count
        HStack(spacing: 6) {
            if let name {
                Button {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.3)) { model.toggleCollapsed(name) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .rotationEffect(.degrees(model.isCollapsed(name) ? 0 : 90))
                            .foregroundStyle(.secondary)
                        SectionTitle(name)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(name), \(up) of \(tunnels.count) up")
                .accessibilityHint(model.isCollapsed(name) ? "Shows the group's tunnels" : "Hides the group's tunnels")
            } else {
                SectionTitle("No group")
            }
            Text("\(up) of \(tunnels.count) up")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let name {
                let running = model.groupIsRunning(name)
                Button(running ? "Pause group" : "Resume group") { model.setGroupPaused(name, running) }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help(running ? "Pauses every tunnel in \(name)" : "Resumes every tunnel in \(name)")
            }
        }
        .padding(.horizontal, 4)
    }
}

struct NoticeBanner: View {
    let text: String
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill").foregroundStyle(.blue)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("OK", action: onClose).controlSize(.small)
        }
        .padding(10)
        .card()
    }
}

/// The panel before the first tunnel.
struct EmptyPanel: View {
    @EnvironmentObject private var model: AppModel
    private let hosts = SSHConfig.load().hostAliases

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.12)).frame(width: 72, height: 72)
                Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.top, 8)
            Text("Add your first tunnel").font(.headline)
            Text("Reach a service on your server as if it ran on this Mac, or let your server reach this Mac. Tunnels keeps it up after sleep and network changes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                model.show(.editor(EditorTarget(pasteCommand: true)))
            } label: {
                Label("Paste an ssh command you already use", systemImage: "doc.on.clipboard")
            }
            .softButton()
            if !hosts.isEmpty {
                Button("Import from ~/.ssh/config (\(hosts.count) host\(hosts.count == 1 ? "" : "s"))") {
                    model.show(.onboarding)
                }
                .softButton()
            }
            Label {
                Text("Tunnels only offers the key you choose, and never more than 3 logins to a server in 10 minutes, so a server's ban rules never lock you out.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.shield")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(10)
            .card()
        }
        .padding(16)
        .card(cornerRadius: 16)
    }
}

/// One tunnel. Click to open it; failed tunnels show what to do at once.
struct TunnelCard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tunnel: Tunnel
    /// A project tunnel: the variables `tunnels run` sets.
    var envLine: String? = nil
    @State private var hovering = false

    private var isOpen: Bool { model.expanded == tunnel.id }

    var body: some View {
        let state = model.state(tunnel.id)
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.2)) {
                    model.expanded = isOpen ? nil : tunnel.id
                }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tunnel.name)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(Route.line(tunnel))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let envLine {
                            Text(envLine)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    VStack(alignment: .trailing, spacing: 4) {
                        StatusPill(state: state, now: model.now, retryStart: model.waitStart(tunnel.id))
                        KindBadge(text: Route.kind(tunnel))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Closes the details" : "Shows the details")

            if state.isUp, tunnel.healthCheck != nil {
                serviceLine
            }
            if tunnel.shareRelay == nil {
                quickRow(up: state.isUp)
            } else if state.isUp, model.webForward(tunnel) != nil {
                quickRow(up: true, shell: false)
            }
            if let relay = ShareRelay.named(tunnel.shareRelay) {
                if let u = model.relayURL(tunnel.id) {
                    ShareRow(url: u, password: tunnel.sharePassword, stopsAt: tunnel.stopsAt, live: state.isUp, now: model.now,
                         onRequests: { model.show(.inspector(tunnel.id)) })
                } else if state.isUp || state == .connecting {
                    Label("Waiting for the address from \(relay.name)…", systemImage: "globe")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if let u = tunnel.publicURL {
                ShareRow(url: u, password: tunnel.sharePassword, stopsAt: tunnel.stopsAt, live: state.isUp, now: model.now,
                         onRequests: { model.show(.inspector(tunnel.id)) })
            }

            if state.isUp, let r = model.traffic[tunnel.id] {
                TrafficRow(reading: r)
            }

            if state.isUp {
                ForEach(model.newPorts(tunnel.id), id: \.port) { p in
                    NewPortRow(tunnel: tunnel, port: p)
                }
            }

            if case .failed(let message) = state {
                failure(message)
            }
            if isOpen {
                details
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .card(highlighted: hovering || isOpen)
        .onHover { hovering = $0 }
        .contextMenu { actionsMenu(state) }
    }

    /// A shell and Files on the tunnel's server, and Open in the browser,
    /// right on the card (Terminal mockup: one click away).
    private func quickRow(up: Bool, shell: Bool = true) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if shell {
                Button {
                    model.show(.terminal(tunnel.id))
                } label: {
                    Label(up ? "Shell · no new login" : "Shell", systemImage: "terminal")
                }
                .softButton()
                .controlSize(.small)
                .help(up ? "A shell on \(tunnel.host) over this tunnel's connection: no new login"
                         : "A shell on \(tunnel.host): one login, within the limit of 3 in 10 minutes")
                Button("Files") { model.show(.terminalFiles(tunnel.id)) }
                    .softButton()
                    .controlSize(.small)
                    .help("Browse, upload and edit files on \(tunnel.host)")
            }
            Spacer(minLength: 4)
            if up, let f = model.webForward(tunnel), let url = f.localURL {
                Button {
                    model.open(f)
                } label: {
                    Label("Open", systemImage: "arrow.up.right.square")
                }
                .softButton()
                .controlSize(.small)
                .help("Opens \(url.absoluteString) in your browser")
            }
        }
    }

    @ViewBuilder
    private var serviceLine: some View {
        switch model.health[tunnel.id] {
        case .ok?:
            Label("Service answers", systemImage: "checkmark.seal.fill")
                .font(.caption)
                .foregroundStyle(.green)
                .help(tunnel.healthCheck.map { "Checked every minute: \($0.summary)" } ?? "")
        case .down(let message, let since)?:
            Label {
                Text("Service not answering · \(Wording.duration(model.now.timeIntervalSince(since)))")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.caption)
            .foregroundStyle(.orange)
            .help(message)
        case .checking?, nil:
            Label("Checking the service…", systemImage: "ellipsis.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                if let kind = model.hostKeyProblem(tunnel.id) {
                    Button(kind == .unknown ? "Check its identity…" : "What changed…") {
                        model.show(.trust(TrustTarget(kind: kind, host: tunnel.host, port: tunnel.port, tunnelID: tunnel.id)))
                    }
                    .prominentButton()
                } else {
                    Button("Reconnect") { model.reconnect(tunnel.id) }.prominentButton()
                }
                Button("Edit…") { model.show(.editor(EditorTarget(id: tunnel.id))) }.softButton()
                Button("Show log") { model.show(.log(tunnel.id)) }.softButton()
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.red.opacity(0.08)))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("Forwards")
                ForEach(tunnel.forwards) { f in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            if let l = f.label {
                                Text(l).font(.callout.weight(.medium))
                            }
                            Text(f.label == nil ? Wording.describe(f) : Wording.forwardRoute(f))
                                .font(f.label == nil ? .callout : .caption)
                                .foregroundStyle(f.label == nil ? .primary : .secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        if f.kind != .remote, model.state(tunnel.id).isUp, let r = model.traffic[tunnel.id] {
                            Text(Wording.forwardConnections(r.perPort[f.listenPort] ?? 0))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Button {
                            model.show(.forwardEditor(ForwardTarget(tunnelID: tunnel.id, forwardID: f.id)))
                        } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless)
                            .help("Edit this forward: what it reaches, its name, the jump hosts")
                            .accessibilityLabel("Edit forward")
                        if model.state(tunnel.id).isUp, f.kind == .local {
                            let app = model.openApp(f)
                            Button(OpenWith.buttonTitle(for: f, app: app) + " ↗") { model.openInApp(f) }
                                .buttonStyle(.link)
                                .help(app == .copyAddress ? "Copies \(OpenWith.address(for: f))"
                                      : "Opens localhost:\(f.listenPort) in \(app.title) (Settings › Open with)")
                        }
                    }
                }
                if model.watchPorts, model.state(tunnel.id).isUp {
                    Text(Wording.portWatchNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !tunnel.jumpChain.isEmpty {
                    Text("Through " + tunnel.jumpChain.map(\.host).joined(separator: " → "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let c = tunnel.healthCheck {
                VStack(alignment: .leading, spacing: 4) {
                    SectionTitle("Service check")
                    HStack(alignment: .firstTextBaseline) {
                        Text("Every minute: \(c.summary).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        if model.state(tunnel.id).isUp {
                            Button("Check now") { model.checkServiceNow(tunnel.id) }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                    if case .down(let message, _)? = model.health[tunnel.id] {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            let events = Array((model.info[tunnel.id]?.events ?? []).suffix(3).reversed())
            if !events.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionTitle("Recently")
                    ForEach(events.indices, id: \.self) { i in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(events[i].date.formatted(date: .omitted, time: .shortened))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .leading)
                            Text(EventWords.sentence(events[i]))
                                .font(.caption)
                                .lineLimit(2)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                UptimeBar(segments: model.history.segments(tunnel.id, now: model.now))
                HStack {
                    Text("24 h ago")
                    Spacer()
                    if let p = model.history.summary(tunnel.id, now: model.now).percentUp {
                        Text("\(p)% up").fontWeight(.medium)
                    }
                    Spacer()
                    Text("now")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                if tunnel.paused {
                    Button("Resume") { model.resume(tunnel.id) }
                } else {
                    Button("Reconnect now") { model.reconnect(tunnel.id) }
                }
                Button("Copy command") { model.copyCommand(tunnel.id) }
                Button("Log") { model.show(.log(tunnel.id)) }
                Button("Edit…") { model.show(.editor(EditorTarget(id: tunnel.id))) }
                Spacer(minLength: 0)
                Menu {
                    actionsMenu(model.state(tunnel.id))
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More actions")
            }
            .softButton()
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func actionsMenu(_ state: TunnelState) -> some View {
        if tunnel.paused {
            Button("Resume") { model.resume(tunnel.id) }
        } else {
            Button("Pause") { model.pause(tunnel.id) }
        }
        Button("Reconnect now") { model.reconnect(tunnel.id) }
        Button("Open a terminal on this server") { model.show(.terminal(tunnel.id)) }
        Button("Test connection…") { model.show(.test(tunnel.id)) }
        Button("What's on this server…") { model.show(.ports(tunnel.id)) }
        Button("Forward a Docker container…") {
            model.show(.forwardEditor(ForwardTarget(tunnelID: tunnel.id, forwardID: UUID(), newContainer: true)))
        }
        Button("Share a port from this Mac…") { model.show(.share(tunnel.id)) }
        if tunnel.isShare {
            Button("Requests to this share…") { model.show(.inspector(tunnel.id)) }
        }
        if let f = model.webForward(tunnel), let url = f.localURL {
            Divider()
            Button("Open \(url.absoluteString)") { model.open(f) }
                .disabled(!state.isUp)
        }
        let locals = tunnel.forwards.filter { $0.kind != .remote }
        if !locals.isEmpty {
            if model.webForward(tunnel) == nil { Divider() }
            ForEach(locals) { f in
                Button("Copy \(f.localURL?.absoluteString ?? "localhost:\(f.listenPort)")") { model.copyAddress(f) }
            }
        }
        Divider()
        Button("Edit…") { model.show(.editor(EditorTarget(id: tunnel.id))) }
        Button("Copy the command") { model.copyCommand(tunnel.id) }
        Button("Show log") { model.show(.log(tunnel.id)) }
        Menu("Group") {
            ForEach(model.groups, id: \.self) { g in
                Button {
                    model.manager.setGroup(tunnel.id, g)
                } label: {
                    if tunnel.isIn(group: g) { Label(g, systemImage: "checkmark") } else { Text(g) }
                }
            }
            if !model.groups.isEmpty { Divider() }
            Button("New group…") { model.show(.editor(EditorTarget(id: tunnel.id))) }
            if tunnel.group != nil {
                Button("No group") { model.manager.setGroup(tunnel.id, nil) }
            }
        }
        Divider()
        Button("Remove", role: .destructive) { model.remove(tunnel.id) }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .tracking(0.6)
    }
}

/// Events in plain words.
enum EventWords {
    static func label(_ k: EventKind) -> String {
        switch k {
        case .started: return "Started"
        case .connected: return "Connected"
        case .reconnected: return "Back up"
        case .dropped: return "Dropped"
        case .refused: return "The server refused the key"
        case .failed: return "Stopped"
        case .paused: return "Paused"
        case .resumed: return "Resumed"
        case .waiting: return "Waiting"
        }
    }

    static func symbol(_ k: EventKind) -> (String, Color) {
        switch k {
        case .started, .resumed: return ("play.circle", .secondary)
        case .connected, .reconnected: return ("checkmark.circle.fill", .green)
        case .dropped: return ("bolt.horizontal.circle", .orange)
        case .refused, .failed: return ("exclamationmark.triangle.fill", .red)
        case .paused: return ("pause.circle", .secondary)
        case .waiting: return ("hourglass", .orange)
        }
    }

    /// "Dropped: The connection dropped."
    static func sentence(_ e: TunnelEvent) -> String {
        guard let d = e.detail, !d.isEmpty else { return label(e.kind) }
        return "\(label(e.kind)): \(d)"
    }
}

/// "This project · acme-web  .tunnels.toml" above a project's tunnels.
struct ProjectHeader: View {
    @EnvironmentObject private var model: AppModel
    let project: AppModel.ProjectSection
    let first: Bool

    var body: some View {
        let up = project.tunnels.filter { model.state($0.id).isUp }.count
        HStack(spacing: 6) {
            Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(first ? "This project · \(project.name)" : project.name)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
            Text(ProjectFile.fileName)
                .font(.caption2.monospaced())
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.07)))
                .help(project.directory)
            Text("\(up) of \(project.tunnels.count) up").font(.caption2).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            let running = project.tunnels.contains { !$0.paused }
            Button(running ? "Pause" : "Resume") {
                for t in project.tunnels { running ? model.pause(t.id) : model.resume(t.id) }
            }
            .buttonStyle(.link).font(.caption)
        }
        .padding(.horizontal, 4)
        .padding(.top, first ? 0 : 6)
        .accessibilityElement(children: .combine)
    }
}

/// "tunnels run -- npm run dev   Copy"
struct RunCommandRow: View {
    @EnvironmentObject private var model: AppModel
    let command: String

    var body: some View {
        HStack(spacing: 8) {
            Text(command).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            Button("Copy") { model.copy(command, toast: "Copied \(command)") }
                .buttonStyle(.link).font(.caption)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        .help("Starts this project's tunnels, sets their variables for the command, and pauses them again after")
    }
}


/// "4 connections · ↓ 1.2 MB/s · ↑ 40 KB/s" with a sparkline of the last minute.
struct TrafficRow: View {
    let reading: TrafficMeter.Reading

    var body: some View {
        HStack(spacing: 10) {
            if reading.hasBytes, reading.history.count > 1 {
                Sparkline(values: reading.history)
                    .frame(width: 150, height: 32)
                    .accessibilityLabel("Traffic over the last minute")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(Wording.connections(reading.connections))
                if reading.hasBytes {
                    Text(Wording.traffic(down: reading.down, up: reading.up))
                        .monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { g in
            let top = max(values.max() ?? 0, 1)
            let step = values.count > 1 ? g.size.width / CGFloat(values.count - 1) : 0
            let points = values.enumerated().map { i, v in
                CGPoint(x: CGFloat(i) * step, y: g.size.height - 2 - CGFloat(v / top) * (g.size.height - 4))
            }
            ZStack {
                Path { p in
                    guard let first = points.first, let last = points.last else { return }
                    p.move(to: CGPoint(x: first.x, y: g.size.height))
                    points.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: last.x, y: g.size.height))
                    p.closeSubpath()
                }
                .fill(Color.accentColor.opacity(0.1))
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: first)
                    points.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(Color.accentColor, lineWidth: 1.6)
            }
        }
    }
}

/// One host under Open shells: "Connected" turns into Disconnect when
/// the pointer is on it.
private struct ShellRow: View {
    @EnvironmentObject private var model: AppModel
    let row: ShellList.Row
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button { model.show(.shell(row.host)) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "terminal").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.host.name).fontWeight(.semibold).lineLimit(1)
                        Text(row.host.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if row.openTabs == 0 {
                        Text(row.note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(row.openTabs > 0 ? "Go to its tab" : "Open a tab on \(row.host.name)")
            if row.openTabs > 0 {
                Button { TerminalModel.shared.disconnect(hostID: row.host.id) } label: {
                    Label(hovering ? "Disconnect" : row.note,
                          systemImage: hovering ? "xmark.circle.fill" : "circle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.semibold))
                        .imageScale(.small)
                        .foregroundStyle(hovering ? Color.red : Color.green)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(hovering ? Color.red.opacity(0.12) : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("Disconnect: close \(row.openTabs == 1 ? "its tab" : "its \(row.openTabs) tabs")")
                .accessibilityLabel("Disconnect \(row.host.name)")
                .accessibilityValue(row.note)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }
}

/// Under the tunnels: hosts with terminal tabs open, then recent ones.
struct ShellsSection: View {
    @EnvironmentObject private var model: AppModel
    let rows: [ShellList.Row]

    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SectionTitle("Open shells")
                    Spacer()
                    Text("⌃⌥K from any app").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                        if i > 0 { Divider() }
                        ShellRow(row: r)
                    }
                }
                .card(highlighted: false)
            }
        }
    }
}
