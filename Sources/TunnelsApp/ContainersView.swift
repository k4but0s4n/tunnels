import SwiftUI
import TunnelsCore

/// A server's containers, under its row.
struct ContainerRows: View {
    @ObservedObject private var health = HealthModel.shared
    let server: HealthModel.Server
    let list: [ServerHealth.Container]
    /// Those that the search is about; empty when it isn't about containers.
    let found: [ServerHealth.Container]
    let pick: (ServerHealth.Container) -> Void

    static let columns: [(name: String, share: CGFloat)] = [("Container", 37), ("Type", 18), ("State", 21), ("CPU", 10), ("Memory", 14)]
    static let least: [CGFloat] = [0, 65, 82, 36, 51]
    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    /// The names need the room more than the indent does.
    @State private var narrow = false

    private var groups: [ContainerGroup] {
        let some = !found.isEmpty && !health.search.isWhole(server.key)
        // Kept apart, so that all are back as they were after a search.
        let of = "boxes \(server.key.host):\(server.key.port)" + (some ? " found" : "")
        return HeldRows.shared.keep((some ? ContainerGroup.of(list, found: found) : ContainerGroup.of(list)).map { g in
            var g = g
            g.list = HeldRows.shared.keep(g.list, "\(of) \(g.id)") { $0.id }
            return g
        }, of) { $0.id }
    }

    var body: some View {
        let uses = health.uses(server.key), picked = health.boxed(server)?.id
        VStack(spacing: 0) {
            Rule()
            VStack(spacing: 0) {
                Columns(shares: Self.columns.map(\.share), least: Self.least) {
                    ForEach(Self.columns.indices, id: \.self) { i in Text(Self.columns[i].name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim).lineLimit(1) }
                }
                .padding(.horizontal, 12).padding(.vertical, 6).accessibilityHidden(true)
                Rule()
                VStack(spacing: 12) {
                    ForEach(groups) { g in
                        VStack(spacing: 0) {
                            ContainerGroupTitle(group: g)
                            Rectangle().fill(Tint.edge).frame(height: 1)
                            ForEach(g.list, id: \.id) { c in
                                ContainerRow(container: c, cpu: Wording.containerCPU(uses?[c]), memory: Wording.containerMemory(uses?[c]), selected: picked == c.id, last: c.id == g.list.last?.id) { pick(c) }.equatable()
                            }
                        }
                        .background(Tint.card, in: Self.shape).overlay(Self.shape.strokeBorder(Tint.edge).allowsHitTesting(false))
                    }
                    if !found.isEmpty, found.count < list.count {
                        let whole = health.search.isWhole(server.key)
                        HStack { LinkButton(whole ? "Show only what fits" : "Show all \(list.count) containers") { health.search.whole(server.key, !whole) }; Spacer(minLength: 0) }
                    }
                }
                .padding(12)
            }
            .padding(EdgeInsets(top: 4, leading: narrow ? 0 : 28, bottom: 0, trailing: 0))
            .background(Tint.inset, in: Rectangle())
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 480 } action: { narrow = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel("Containers of \(server.name)")
    }
}

/// On top of a project's box. A long name is cut, never the count.
private struct ContainerGroupTitle: View {
    let group: ContainerGroup
    var body: some View {
        let l = group.look
        ViewThatFits(in: .horizontal) {
            line(group.text, l?.text)
            line(group.short, l?.text)
            line(group.short, l?.short)
        }
        .padding(.horizontal, 12).frame(height: 38)
        .help(group.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([group.title, group.text, l?.text].compactMap { $0 }.joined(separator: ", ")).accessibilityAddTraits(.isHeader)
    }

    private func line(_ count: String, _ look: String?) -> some View {
        HStack(spacing: 9) {
            Icon(group.kind == .own ? .box : .stack, 16).foregroundStyle(group.kind == .own ? Tint.dim : Tint.blueText)
            Text(group.title).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Tint.text).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if let look { Text(look).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.amber).fixedSize() }
            Text(count).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize()
        }
    }
}

/// Drawn again only when something in it changes: there can be 200.
private struct ContainerRow: View, Equatable {
    let container: ServerHealth.Container
    let cpu: String
    let memory: String
    let selected: Bool
    let last: Bool
    let action: () -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool { a.container == b.container && a.cpu == b.cpu && a.memory == b.memory && a.selected == b.selected && a.last == b.last }

    var body: some View {
        let c = container
        Button(action: action) {
            VStack(spacing: 0) {
                Columns(shares: ContainerRows.columns.map(\.share), least: ContainerRows.least) {
                    TwoLines(c.name, c.image ?? "", size: 13, sub: 12, weight: .medium)
                    ContainerType(engine: c.engine)
                    ContainerState(state: c.state)
                    number(c.isUp ? cpu : "–")
                    number(c.isUp ? memory : "–")
                }
                .padding(.vertical, 7)
                // The last one follows the round corners of its box.
                .background(selected ? Tint.selected : .clear, in: UnevenRoundedRectangle(bottomLeadingRadius: last ? 12 : 0, bottomTrailingRadius: last ? 12 : 0, style: .continuous))
                if !last { Rule() }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(c.image.map { "\(c.name)\n\($0)" } ?? c.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([c.name, "\(c.engine.title) container", Wording.containerState(c.state), c.isUp && cpu != "–" ? "CPU \(cpu)" : "", c.isUp && memory != "–" ? "Memory \(memory)" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, action)
    }

    private func number(_ s: String) -> some View { Text(s).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(s == "–" ? Tint.dim : Tint.text).lineLimit(1) }
}

private struct ContainerType: View {
    let engine: ServerHealth.Engine
    var body: some View {
        Text(engine.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Tint.text).lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 2)
            .background(Tint.card, in: Capsule()).overlay(Capsule().strokeBorder(Tint.edge)).fixedSize()
    }
}

private struct ContainerState: View {
    let state: ServerHealth.Container.State
    var body: some View {
        let bad = state == .restarting || state == .unhealthy, off = state == .stopped || state == .paused
        HStack(spacing: 7) {
            Circle().fill(bad ? Tint.warnBar : off ? .clear : Tint.okBar).overlay(Circle().strokeBorder(off ? Tint.switchOff : .clear, lineWidth: 2)).frame(width: 8, height: 8)
            Text(Wording.containerState(state)).font(.system(size: 12.5, weight: bad ? .semibold : .regular)).foregroundStyle(bad ? Tint.amber : off ? Tint.dim : Tint.text).lineLimit(1)
        }
    }
}

/// The small arrow left of a server's name.
struct ContainersArrow: View {
    let name: String
    let open: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) { Icon(open ? .down : .right, 14, weight: 2.2).frame(width: 24, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(Tint.dim)
            .help(open ? "Hide its containers" : "Show its containers")
            .accessibilityLabel("Containers of \(name)").accessibilityValue(open ? "shown" : "hidden")
    }
}

/// The panel for a server, or for the container of it that is picked.
struct ServerPanel: View {
    @ObservedObject private var health = HealthModel.shared
    let server: HealthModel.Server
    var place: (server: ProxmoxServer, item: ProxmoxReading.Item)?
    var body: some View {
        if let c = health.boxed(server) { ContainerDetails(server: server, name: place?.item.name ?? server.name, container: c).id("\(server.key.host):\(server.key.port) \(c.id)") }
        else { ServerDetails(server: server, place: place).id(server.key) }
    }
}

struct ContainerDetails: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var chats = ServerChats.shared
    let server: HealthModel.Server
    let name: String
    let container: ServerHealth.Container

    var body: some View {
        let c = container, use = health.uses(server.key)?[c], trouble = Wording.containerTrouble(c, use)
        let about = ServerChats.About(key: server.key, host: server.host, health: ServerHealth(), kind: nil, trend: nil, readAt: nil, name: c.name, server: name, box: (c, use))
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                InfoDot(glyph: .box, kind: c.needsLook ? .warn : c.isUp ? .ok : .off, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.name).font(.system(size: 16, weight: .bold)).truncationMode(.middle).help(c.name)
                    Text(Wording.containerState(c.state)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(c.needsLook ? Tint.amber : c.isUp ? Tint.green : Tint.dim)
                    ReadAge(at: use == nil ? health.book[server.key].readAt : health.uses(server.key)?.at)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More for \(c.name)", size: 30) {
                    if let r = c.restartCommand { Button(c.state == .stopped ? "Start…" : "Restart…") { type(r) }; Divider() }
                    Button("Copy its name") { model.copy(c.name, toast: "Copied the name") }
                    if let i = c.image { Button("Copy its image") { model.copy(i, toast: "Copied the image") } }
                }
            }
            LinkButton("On \(name)") { health.box = nil }.padding(.horizontal, -4).padding(.vertical, -4).help("Back to \(name)")
            if let chat = chats.chat(about.id) { ServerChatView(chat: chat, about: about) } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let trouble {
                            InfoBox {
                                Text(trouble).font(.system(size: 13)).lineSpacing(3.5).fixedSize(horizontal: false, vertical: true)
                                if let l = c.logCommand {
                                    Button { type(l, asking: Wording.AI.containerQuestion(c)) } label: { Tag("See its log", .log) }.buttonStyle(.pill(.primary, 28)).padding(.top, 2)
                                    Note("Opens Terminal with a command that only reads. You press Return.", size: 12, color: Tint.text)
                                }
                            }
                        }
                        Rule()
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Wording.containerFacts(c, use), id: \.name) { f in Fact(f.name, f.value, lines: f.name == "Image" ? 3 : f.value.contains("\n") ? 6 : 1) }
                        }
                        if c.plainName == nil { Note("Its name has letters that Docker and Podman don\u{2019}t use, so Tunnels writes no command for it.") }
                    }
                }
                .scrollIndicators(.never)
                VStack(alignment: .leading, spacing: 12) {
                    ports(c.tunnelPorts)
                    HStack(spacing: 8) {
                        if let l = c.logCommand { Button { type(l) } label: { Tag("Log", .log) }.help("Puts “\(l)” at the prompt. You press Return.") }
                        if let s = c.shellCommand, c.isUp { Button { model.openShell(in: c, on: server.host) } label: { Tag("Shell", .terminal) }.help("Puts “\(s)” at the prompt. You press Return.") }
                        AskAboutServer(about: about)
                    }
                }
                .buttonStyle(.pill(padding: 14))
            }
        }
        .detailsPanel()
    }

    @ViewBuilder private func ports(_ l: [ServerHealth.Port]) -> some View {
        if l.count == 1 {
            Button { tunnel(l[0]) } label: { Tag("New tunnel to port \(String(l[0].number))", .tunnel) }.help("Opens the tunnel\u{2019}s form, filled in")
        } else if l.count > 1 {
            Menu { ForEach(l, id: \.self) { p in Button("Port \(String(p.number))") { tunnel(p) } } } label: { Tag("New tunnel to a port…", .tunnel) }
                .menuStyle(.button).menuIndicator(.hidden).fixedSize().help("Opens the tunnel\u{2019}s form, filled in")
        }
    }

    /// Waits at the prompt: Tunnels never presses Return.
    private func type(_ command: String, asking question: String? = nil) { model.openTyping(command, on: server.host, asking: question) }

    /// Only the form: nothing is saved or started before the person does it.
    private func tunnel(_ p: ServerHealth.Port) {
        let s = server.host.server, taken = Set(model.tunnels.flatMap { $0.forwards.map(\.listenPort) })
        let local = ServerPorts.suggestedLocalPort(for: p.number, taken: taken)
        model.show(.editor(EditorTarget(filled: Tunnel(name: container.plainName ?? name, host: s.host, port: s.port, user: s.user, keyPath: s.keyPath,
                                                       forwards: [.local(local, to: p.target, p.number)], jump: s.jump, sshConfigHost: s.sshConfigHost, agent: s.agent))))
    }
}
