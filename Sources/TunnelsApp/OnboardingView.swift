import AppKit
import SwiftUI
import TunnelsCore

/// Which page of the introduction is shown.
@MainActor
final class IntroductionModel: ObservableObject {
    static let shared = IntroductionModel()
    @Published var step = Introduction.Step.welcome
}

/// First start: what each part is for, then the servers from ~/.ssh/config.
struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var intro = IntroductionModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var hosts: [HostRow]?
    @State private var picked: Set<String> = []
    @AccessibilityFocusState private var atTitle: Bool

    struct HostRow: Identifiable {
        enum Status { case ready, passphrase, noKey }
        var id: String { alias }
        var alias: String
        var detail: String
        var status: Status
        var jump: Bool
        var keyPath: String?
    }

    private var step: Introduction.Step { intro.step }

    var body: some View {
        HStack(spacing: 0) {
            steps
            VStack(alignment: .leading, spacing: 0) {
                if step == .yours { yours } else { part }
                Spacer(minLength: 12)
                buttons
            }
            .padding(.horizontal, 34).padding(.top, 32).padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 940, height: 640)
        // ~/.ssh/config is read when its page is reached, not before.
        .task(id: step == .yours) { if step == .yours { await load() } }
        .onChange(of: intro.step) { _, _ in atTitle = true }
        // Closed at any page: it doesn't come back by itself, and the app opens.
        .onDisappear {
            if !model.didOnboard { model.didOnboard = true; model.show(.main(nil)) }
        }
    }

    // MARK: The list of steps

    private var steps: some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                .padding(.leading, 6).padding(.bottom, 14)
            ForEach(Introduction.Step.allCases) { s in
                let on = s == step, done = s.rawValue < step.rawValue
                Button { intro.step = s } label: {
                    HStack(spacing: 10) {
                        Icon(done ? .check : s.glyph, 16, weight: done ? 2.2 : 1.8).foregroundStyle(on ? Tint.blueText : done ? Tint.green : Tint.dim)
                        Text(s.name).font(.system(size: 13.5, weight: on ? .semibold : .medium)).foregroundStyle(on ? Tint.blueText : Tint.dim)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).frame(height: 34)
                    .background(on ? Tint.selected : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.top, 40)
        .frame(width: 220)
        .frame(maxHeight: .infinity)
        .background(Tint.side)
        .overlay(alignment: .trailing) { Tint.line.frame(width: 1) }
    }

    // MARK: One part of the app

    private var title: some View {
        Text(step == .yours && hosts?.isEmpty == true ? "Where do you want to start?" : step.title)
            .font(.system(size: 24, weight: .bold)).foregroundStyle(Tint.text)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($atTitle)
    }

    @ViewBuilder private var part: some View {
        IntroductionPicture(step: step)
            .frame(maxWidth: .infinity).frame(height: 272)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityHidden(true)
            .padding(.bottom, 22)
        title
        Note(step.text, size: 14.5).padding(.top, 6).padding(.bottom, 8)
        ForEach(Array(zip(step.points, step.glyphs)), id: \.0) { point, glyph in
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                Icon(glyph, 16).foregroundStyle(Tint.blueText).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                Text(point).font(.system(size: 13.5)).foregroundStyle(Tint.text).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 10)
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if step != .yours {
                LinkButton("Skip the introduction", size: 13) { intro.step = .yours }
            } else if hosts?.isEmpty == false {
                LinkButton("Start with none of these", size: 13) { finish() }
            }
            Spacer()
            if let back = step.back {
                Button("Back") { intro.step = back }.buttonStyle(.pill(.soft, 34, padding: 18))
            }
            if let next = step.next {
                Button(step == .welcome ? "Show me" : "Next") { intro.step = next }.buttonStyle(.pill(.primary, 34, padding: 18))
                    .keyboardShortcut(.defaultAction)
            } else if hosts?.isEmpty == true {
                Button("Look around first") { finish() }.buttonStyle(.pill(.primary, 34, padding: 18)).keyboardShortcut(.defaultAction)
            } else {
                Button("Continue with \(picked.count) server\(picked.count == 1 ? "" : "s")") { proceed() }
                    .buttonStyle(.pill(.primary, 34, padding: 18))
                    .keyboardShortcut(.defaultAction)
                    .disabled(picked.isEmpty)
            }
        }
    }

    // MARK: The person's own servers

    @ViewBuilder private var yours: some View {
        title
        if let hosts, hosts.isEmpty {
            Note("No servers were found in ~/.ssh/config. Everything is in the sidebar, and ⌘K finds the rest.", size: 14.5).padding(.top, 6).padding(.bottom, 12)
            VStack(spacing: 10) {
                start(.tunnel, "Make a tunnel", "Reach a database or a web page on a server") { finish(); model.show(.editor(EditorTarget())) }
                start(.terminal, "Open a terminal", "Add a server and connect to it") { finish(at: .terminal); HostsModel.shared.newHost() }
            }
        } else {
            Note(step.text, size: 14.5).padding(.top, 6).padding(.bottom, 12)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(hosts ?? []) { h in row(h) }
                }
                .padding(1)
            }
            if let h = hosts?.first(where: { picked.contains($0.alias) && $0.status == .passphrase }), let key = h.keyPath {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(h.alias)'s key has a passphrase. Add it to the Keychain once, then Tunnels can use it without asking:")
                        .font(.callout)
                    CodeLine("ssh-add --apple-use-keychain \(shellQuote(key))")
                }
                .padding(12)
                .card()
                .padding(.top, 10)
            }
        }
    }

    private func start(_ g: Glyph, _ title: String, _ text: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 12) {
                InfoDot(glyph: g, kind: .blue, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text)
                    Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                }
                Spacer()
                Icon(.right, 15).foregroundStyle(Tint.dim)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card()
    }

    private func row(_ h: HostRow) -> some View {
        let on = picked.contains(h.alias)
        return Button {
            if h.status == .noKey { return }
            if on { picked.remove(h.alias) } else { picked.insert(h.alias) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(on ? Tint.blue : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(h.alias).font(.body.weight(.semibold))
                    Text(h.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if h.jump { badge("Jump host", "arrow.triangle.branch", .blue) }
                switch h.status {
                case .ready: badge("Ready", "checkmark.circle.fill", Tint.green)
                case .passphrase: badge("Key has a passphrase", "key.fill", Tint.amber)
                case .noKey: badge("Needs a key", "exclamationmark.triangle.fill", Tint.red)
                }
            }
            .padding(12)
            .contentShape(Rectangle())
            .opacity(h.status == .noKey ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .card(highlighted: on)
        .help(h.status == .noKey ? "No key file is set for this host. Tunnels needs a key; it never uses passwords." : "")
    }

    private func badge(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.12)))
    }

    private func load() async {
        let rows = await Task.detached { () -> [HostRow] in
            let config = SSHConfig.load()
            return config.hostAliases.map { alias in
                let r = config.resolve(alias)
                var parts = ["\(r.user)@\(r.hostName)"]
                if r.port != 22 { parts.append("port \(r.port)") }
                if let j = r.proxyJump { parts.append("through \(j)") }
                let status: HostRow.Status
                if let agent = r.identityAgent {
                    parts.append("key from " + AgentPreset.name(forSocket: agent))
                    status = .ready
                } else if let k = r.identityFile, TunnelValidator.keyProblem(k) == nil {
                    parts.append("key " + (k as NSString).abbreviatingWithTildeInPath)
                    status = KeyInspector.isEncrypted(path: k) ? .passphrase : .ready
                } else {
                    parts.append("No key file set. Tunnels needs a key; it never uses passwords.")
                    status = .noKey
                }
                return HostRow(alias: alias, detail: parts.joined(separator: " · "), status: status,
                               jump: r.proxyJump != nil, keyPath: r.identityFile)
            }
        }.value
        hosts = rows
        // Each pick opens an editor, so only pre-tick a short list.
        picked = rows.count <= 4 ? Set(rows.filter { $0.status != .noKey }.map(\.alias)) : []
    }

    private func proceed() {
        let chosen = (hosts ?? []).map(\.alias).filter(picked.contains)
        finish()
        for alias in chosen { model.show(.editor(EditorTarget(configHost: alias))) }
    }

    /// The app opens, and this window goes.
    private func finish(at place: MainNav.Place? = nil) {
        model.didOnboard = true
        model.show(.main(place))
        dismiss()
    }
}

private extension Introduction.Step {
    var glyph: Glyph {
        switch self {
        case .welcome: return .home
        case .tunnels: return .tunnel
        case .servers: return .host
        case .workspaces: return .workspace
        case .terminal: return .terminal
        case .connect: return .laptop
        case .shares: return .share
        case .library: return .key
        case .yours: return .plus
        }
    }

    /// One for each of its points.
    var glyphs: [Glyph] {
        switch self {
        case .welcome: return [.shield, .info]
        case .tunnels: return [.tunnel, .bolt, .shield]
        case .servers: return [.host, .box, .search]
        case .workspaces: return [.workspace, .retry, .close]
        case .terminal: return [.split, .spark, .snippets]
        case .connect: return [.laptop, .hop, .shield]
        case .shares: return [.share, .key, .log]
        case .library: return [.key, .snippets, .shield]
        case .yours: return []
        }
    }
}

/// What a part looks like, with made-up servers.
private struct IntroductionPicture: View {
    let step: Introduction.Step

    var body: some View {
        Group {
            switch step {
            case .welcome: pair("Your Mac", "Your servers", .shield)
            case .tunnels:
                VStack(spacing: 10) {
                    line(InfoDot(glyph: .check, kind: .ok), "Staging database", "localhost:5432 to db.example.com") { WordTag("Up 2 h", .ok) }
                    line(InfoDot(glyph: .check, kind: .ok), "Grafana", "localhost:3000 to metrics.example.com") { WordTag("Up 2 h", .ok) }
                }
            case .servers:
                VStack(spacing: 10) {
                    line(InfoDot(glyph: .warning, kind: .warn), "web-01", "3 containers, 41 days up") { bars(24, 61, 91) }
                    line(InfoDot(glyph: .check, kind: .ok), "nas", "12 containers, 9 days up") { bars(8, 43, 52) }
                }
            case .workspaces:
                HStack(spacing: 6) {
                    pane("$ npm run dev").frame(width: 326)
                    VStack(spacing: 6) { pane("$ psql staging"); pane("$ tail -f app.log") }
                }
                .frame(height: 210)
            case .terminal:
                VStack(alignment: .leading, spacing: 9) {
                    prompt + Text("systemctl status nginx")
                    Text("● ").foregroundColor(Self.shellGreen) + Text("nginx.service, active (running)")
                    prompt + Text("▌")
                }
                .font(.system(size: 13, design: .monospaced)).foregroundStyle(Self.shellText)
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .background(Tint.miniPane, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            case .connect: pair("This Mac", "studio", .check)
            case .shares:
                line(InfoDot(glyph: .share, kind: .blue), "https://k3v9.example.com", "localhost:5173, ends in 2 h") { WordTag("Live", .ok) }
            case .library:
                VStack(spacing: 10) {
                    line(InfoDot(glyph: .key, kind: .blue), "id_ed25519", "On 6 servers") { EmptyView() }
                    line(InfoDot(glyph: .snippets, kind: .blue), "Disk space", "df -h") { EmptyView() }
                }
            case .yours: EmptyView()
            }
        }
        .frame(width: 560)
    }

    private static let shellText = Color(red: 0.84, green: 0.85, blue: 0.88)
    private static let shellGreen = Color(red: 0.53, green: 0.86, blue: 0.63)
    private var prompt: Text { Text("dev@web-01").foregroundColor(Self.shellGreen) + Text(":~$ ") }

    private func line(_ dot: InfoDot, _ title: String, _ text: String, @ViewBuilder _ end: () -> some View) -> some View {
        HStack(spacing: 12) {
            dot
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text)
                Text(text).font(.system(size: 12)).foregroundStyle(Tint.dim)
            }
            Spacer(minLength: 12)
            end()
        }
        .lineLimit(1)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .card(cornerRadius: 12)
    }

    private func bars(_ cpu: Int, _ memory: Int, _ disk: Int) -> some View {
        HStack(spacing: 16) {
            ForEach([("CPU", cpu), ("Memory", memory), ("Disk", disk)], id: \.0) { name, n in
                VStack(spacing: 4) {
                    HStack { Text(name); Spacer(minLength: 2); Text("\(n)%") }.font(.system(size: 11)).foregroundStyle(Tint.dim)
                    FillBar(percent: n, warn: n >= 90)
                }
                .frame(width: 88)
            }
        }
    }

    private func pane(_ text: String) -> some View {
        Text(text).font(.system(size: 12, design: .monospaced)).foregroundStyle(Self.shellText).padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Tint.miniPane, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func pair(_ left: String, _ right: String, _ between: Glyph) -> some View {
        HStack(spacing: 10) {
            computer(.laptop, left)
            Tint.okBar.frame(width: 90, height: 2)
            InfoDot(glyph: between, kind: .ok, size: 34)
            Tint.okBar.frame(width: 90, height: 2)
            computer(.host, right)
        }
    }

    private func computer(_ g: Glyph, _ name: String) -> some View {
        VStack(spacing: 9) {
            Icon(g, 32).foregroundStyle(Tint.blueText)
            Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text)
        }
        .frame(width: 124, height: 108)
        .card(cornerRadius: 18)
    }
}
