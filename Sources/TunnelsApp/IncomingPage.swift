import AppKit
import SwiftUI
import TunnelsCore

// Connect: the computers used from here, which connect to this Mac, with
// their services on this Mac's own ports. Those that use this Mac are in
// Outgoing. The questions both ask are in IncomingSheets.

private extension IncomingService.Look {
    var status: Status {
        let words = Wording.incomingLook(self)
        switch self {
        case .available: return Status(glyph: .check, color: Tint.green, back: Tint.greenBack, words: words)
        case .checking: return Status(glyph: .retry, color: Tint.amber, back: Tint.amberBack, words: words)
        case .noAnswer, .refused: return Status(glyph: .warning, color: Tint.red, back: Tint.redBack, words: words)
        case .notConnected: return Status(glyph: .offline, color: Tint.dim, back: Tint.well, words: words)
        case .asks: return Status(glyph: .bell, color: Tint.amber, back: Tint.amberBack, words: words)
        case .off: return Status(glyph: .pause, color: Tint.dim, back: Tint.well, words: words)
        }
    }
}

struct ConnectPage: View {
    @ObservedObject private var model = IncomingModel.shared
    @ObservedObject private var outgoing = OutgoingModel.shared
    @ObservedObject private var ai = AIModel.shared
    @ObservedObject private var setup = SetupModel.shared
    @ObservedObject private var networks = NetworksModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        half
            // Its questions, such as whether to approve a computer, are asked
            // over the other half.
            .onChange(of: model.sheet, initial: true) { _, s in if s != nil { networks.shown = false } }
    }

    @ViewBuilder private var half: some View {
        if networks.shown {
            VStack(spacing: 0) {
                PageBar("Connect", networks.list.isEmpty ? "" : networks.list.count == 1 ? "1 network" : "\(networks.list.count) networks") {
                    ConnectHalves()
                    if !networks.list.isEmpty {
                        Button { networks.ask(.add) } label: { Tag("Add a network…", .plus) }.buttonStyle(.pill(.primary, 32))
                    }
                }
                NetworksPage()
            }
        } else { computers }
    }

    private var computers: some View {
        let n = model.now
        let total = n.computers.count + outgoing.macs.count
        let used = n.on || !n.computers.isEmpty
        return VStack(spacing: 0) {
            PageBar("Connect", setup.shown || total == 0 ? "" : total == 1 ? "1 computer" : "\(total) computers") {
                ConnectHalves()
                if used && !setup.shown {
                    Button { model.sheet = .activity } label: { Tag("Activity", .log) }.buttonStyle(.pill(.soft, 32))
                }
                if used || total > 0 || setup.shown {
                    Button { model.problem = nil; model.sheet = .way } label: { Tag(setup.shown ? "Add a computer…" : "Pair a computer…", .plus) }.buttonStyle(.pill(.primary, 32))
                }
                if used && !setup.shown {
                    IconMenu(glyph: .more, label: "More", size: 32) {
                        Button("Who can reach this Mac…") { model.problem = nil; model.sheet = .reach }
                        Button("New key for this Mac…") { model.problem = nil; model.sheet = .newIdentity }
                    }
                }
            }
            notes
            waiting
            if setup.shown { SetupPage() } else if used || total > 0 { list } else { ConnectStart() }
        }
        .onAppear { outgoing.look() }
        .sheet(isPresented: Binding(get: { model.sheet != nil }, set: { if !$0 { model.sheet = nil } })) { IncomingSheet() }
        .sheet(item: ai.sheet { !$0.isRequest }) { SendSheet(draft: $0) }
    }

    @ViewBuilder private var notes: some View {
        let texts = [model.now.problem, outgoing.problem, model.sheet == nil ? model.problem : nil].compactMap { $0 }
        if !texts.isEmpty {
            VStack(spacing: 8) {
                ForEach(texts, id: \.self) { t in
                    NoteBar(text: t) { if t == model.problem { Button("OK") { model.problem = nil }.buttonStyle(.pill(.soft, 28)) } }
                }
            }
            .padding(EdgeInsets(top: 0, leading: 24, bottom: 8, trailing: 16))
        }
    }

    /// An invitation whose window was closed.
    @ViewBuilder private var waiting: some View {
        if model.sheet == nil, model.invitation != nil, model.now.asking == nil, let until = model.now.invitedUntil {
            let left = max(0, Int(until.timeIntervalSince(app.now)))
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Your invitation is waiting for the other computer, for \(left / 60) min \(left % 60) s more.")
                    .font(.system(size: 13)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Show it") { model.sheet = .pair }.buttonStyle(.pill(.soft, 28))
                Button("Cancel it") { model.cancelInvitation() }.buttonStyle(.pill(.soft, 28))
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .whiteCard()
            .padding(EdgeInsets(top: 0, leading: 24, bottom: 8, trailing: 16))
        }
    }

    @ViewBuilder private var list: some View {
        let n = model.now
        let all = n.computers.flatMap { c in n.list(c) }
        let out = outgoing.macs.first { $0.id == outgoing.picked } ?? (all.isEmpty ? outgoing.macs.first : nil)
        let shown = out == nil ? all.first { $0.id == model.picked } ?? all.first : nil
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if n.on || !n.computers.isEmpty {
                        head("Computers you use from here")
                        ListenStrip()
                        ForEach(n.computers) { c in ComputerGroup(computer: c, picked: shown?.id) }
                        if n.computers.isEmpty {
                            Text("No computer is paired yet, so nobody can log in.").font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.horizontal, 4)
                        }
                    }
                    if !outgoing.macs.isEmpty {
                        head("Computers that use this one").padding(.top, n.on || !n.computers.isEmpty ? 16 : 0)
                        ForEach(outgoing.macs, id: \.id) { m in OutgoingGroup(computer: m, picked: m.id == out?.id) }
                        Text("Turning a service off stops it at once. Nothing else here can be opened from there.")
                            .font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.horizontal, 4)
                    }
                }
                .padding(EdgeInsets(top: 8, leading: 24, bottom: 20, trailing: 20))
            }
            if let s = shown, let c = n.computers.first(where: { $0.id == s.id.computer }) {
                ServiceDetails(service: s, computer: c).id(s.id)
            } else if let m = out {
                if let k = ai.talks[m.id] { ExplainPanel(tunnel: k.explain.report.facts.tunnel, talk: k).id(m.id) } else { OutgoingDetails(computer: m).id(m.id) }
            }
        }
    }

    private func head(_ s: String) -> some View {
        Text(s).font(.system(size: 15, weight: .bold)).foregroundStyle(Tint.text).padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
    }
}

// MARK: - The first time

private struct ConnectStart: View {
    @ObservedObject private var model = IncomingModel.shared

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 8) {
                Text("Use one computer from another").font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Between two Macs, two Linux computers, or one of each. The computer you want to use connects out to the other one, so nothing has to open on it.")
                    .font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Tint.dim).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560)
            }
            HStack(alignment: .top, spacing: 18) {
                way(.ports, "Use another computer from here", "Its SSH, databases and web apps appear on 127.0.0.1 here, as if they ran on this Mac.",
                    "You make an invitation here and paste it there.") {
                    Button("Make an invitation…") { model.startInviting() }.buttonStyle(.pill(.primary, 34, wide: true))
                }
                way(.laptop, "Let another computer use this one", "Choose what it may reach: SSH, a database, a web app. It gets nothing else, and no port opens here.",
                    "You paste an invitation made there.") {
                    Button("Paste an invitation…") { model.problem = nil; model.sheet = .paste }.buttonStyle(.pill(.primary, 34, wide: true))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 780)
            Text("Off until you use it. You approve every computer by its key. macOS Remote Login stays as it is.")
                .font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func way<B: View>(_ g: Glyph, _ title: String, _ text: String, _ who: String, @ViewBuilder _ button: () -> B) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Icon(g, 20).foregroundStyle(Tint.blueText).frame(width: 40, height: 40).background(Tint.blueBack, in: Circle()).accessibilityHidden(true)
            Text(title).font(.system(size: 15.5, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text(text).font(.system(size: 13)).lineSpacing(2).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 14)
            Text(who).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            button()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .whiteCard()
    }
}

// MARK: - The list

/// Where this Mac listens, who can reach it, and the switch.
private struct ListenStrip: View {
    @ObservedObject private var model = IncomingModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        let look = words(model.now)
        HStack(spacing: 12) {
            Badge(status: look.0)
            VStack(alignment: .leading, spacing: 1) {
                Text(look.0.words).font(.system(size: 13.5, weight: .semibold))
                Text(look.1).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button("Change…") { model.problem = nil; model.sheet = .reach }.buttonStyle(.pill())
            Toggle("Let approved computers connect", isOn: Binding(get: { model.now.on }, set: { $0 ? model.turnOn() : model.turnOff() }))
                .toggleStyle(Switch()).disabled(model.busy)
                .help("Turning it off ends every connection from the computers below")
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .whiteCard()
    }

    private func words(_ s: Incoming.Snapshot) -> (Status, String) {
        func bad(_ title: String, _ p: String) -> (Status, String) {
            (Status(glyph: .warning, color: Tint.red, back: Tint.redBack, words: title), p)
        }
        if !s.on {
            return (Status(glyph: .pause, color: Tint.dim, back: Tint.well, words: "Other computers can't connect"),
                    s.computers.isEmpty ? "It is off." : "It is off. Paired computers connect again when you turn it on.")
        }
        switch s.receiver {
        case .listening(let address, _):
            return (Status(glyph: .ports, color: Tint.blueText, back: Tint.blueBack, words: "Other computers can reach \(address)"),
                    Wording.reachLine(s.address, everyNetwork: s.everyNetwork) + ". Only a key you approved gets in.")
        case .starting, .off:
            return (Status(glyph: .retry, color: Tint.amber, back: Tint.amberBack, words: "Starting…"), "")
        case .waiting(let until, let p):
            let left = Int(until.timeIntervalSince(app.now).rounded(.up))
            return bad("Not listening", p + (left > 0 ? " Next try in \(left) s." : ""))
        case .failed(let p): return bad("Not listening", p)
        }
    }
}

private struct ComputerGroup: View {
    let computer: ConnectFile.PairedComputer
    let picked: IncomingService.ID?
    @ObservedObject private var model = IncomingModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        let list = model.now.list(computer)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(computer.name).font(.system(size: 13.5, weight: .semibold))
                Text(line).font(.system(size: 13)).foregroundStyle(Tint.dim)
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More for \(computer.name)", size: 26) { ComputerActions(computer: computer) }
            }
            .lineLimit(1).padding(.horizontal, 4)
            if model.now.twice.contains(computer.id) {
                Text(Wording.loggedInTwice(computer.name)).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 13).padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Tint.redBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if let t = model.now.encryptionNote(computer) {
                Text(t).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 13).padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Tint.amberBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            VStack(spacing: 0) {
                if list.isEmpty {
                    Text("It offers nothing yet. Add a service on \(computer.name), under Connect.")
                        .font(.system(size: 12.5)).foregroundStyle(Tint.dim).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                ForEach(list) { s in
                    ServiceRow(service: s, computer: computer, selected: s.id == picked)
                    if s.id != list.last?.id { Rule() }
                }
            }
            .whiteCard()
        }
        .padding(.top, 8)
    }

    private var line: String {
        if model.now.connected.contains(computer.id) { return "Connected" }
        guard let d = computer.lastSeen else { return "Not connected yet" }
        return "Last seen \(Wording.lastUsed(d, now: app.now).lowercased()), \(d.formatted(date: .omitted, time: .shortened))"
    }
}

private struct ComputerActions: View {
    let computer: ConnectFile.PairedComputer
    @ObservedObject private var model = IncomingModel.shared
    var body: some View {
        Button("Rename…") { model.problem = nil; model.sheet = .rename(computer) }
        Button("Copy its key's fingerprint") { AppModel.shared.copy(computer.fingerprint, toast: "Copied the fingerprint") }
        Toggle("Require post-quantum encryption", isOn: Binding(get: { computer.postQuantum == true }, set: { model.requirePostQuantum(computer, $0) }))
        Divider()
        Button("Revoke…", role: .destructive) { model.problem = nil; model.sheet = .revoke(computer) }
    }
}

private struct ServiceRow: View {
    let service: IncomingService
    let computer: ConnectFile.PairedComputer
    let selected: Bool
    @ObservedObject private var model = IncomingModel.shared

    var body: some View {
        let look = service.look.status
        HStack(spacing: 12) {
            Button { model.picked = service.id; OutgoingModel.shared.picked = nil } label: {
                HStack(spacing: 12) {
                    Badge(status: look)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(service.service.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text)
                        Text(route).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                    }
                    Spacer(minLength: 8)
                    Text(look.words).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(look.color).fixedSize()
                }
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Toggle(service.service.name, isOn: Binding(get: { service.localPort != nil }, set: { model.set(service, on: $0) }))
                .toggleStyle(Switch())
                .disabled(model.busy || !service.canAllow)
                .help(service.canAllow ? "" : "It can be turned on while \(computer.name) is connected")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(selected ? Tint.selected : .clear, in: Rectangle())
    }

    private var route: String {
        let there = service.service.isLocal ? "port \(service.service.port) on \(computer.name)"
            : "\(service.service.host):\(service.service.port), through \(computer.name)"
        return service.localPort.map { "127.0.0.1:\($0) → " + there } ?? there.prefix(1).uppercased() + there.dropFirst()
    }
}

// MARK: - Details

private struct ServiceDetails: View {
    let service: IncomingService
    let computer: ConnectFile.PairedComputer
    @ObservedObject private var model = IncomingModel.shared

    var body: some View {
        let look = service.look.status
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Badge(status: look, size: 40, back: look.back == Tint.well ? Tint.card : nil)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(service.service.name) on \(computer.name)").font(.system(size: 16, weight: .bold)).lineLimit(1)
                    Text(look.words).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(look.color)
                }
                Spacer(minLength: 0)
            }
            if let p = service.localPort { buttons(p) }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let help = Wording.incomingHelp(service, on: computer.name) {
                        Text(help).font(.system(size: 13)).lineSpacing(2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 13).padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(look.back == Tint.well ? Tint.card : look.back, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    Rule()
                    VStack(alignment: .leading, spacing: 4) {
                        if let p = service.localPort {
                            HStack(spacing: 0) {
                                Fact("On this Mac", "127.0.0.1:\(p)")
                                Button("Change…") { model.problem = nil; model.sheet = .port(computer, service) }.buttonStyle(.pill(.soft, 24, padding: 9))
                            }
                        }
                        Fact("Goes to", "\(SSHCommandBuilder.bracket(service.service.host)):\(service.service.port), as \(computer.name) reports", lines: 2)
                        Fact("Paired", computer.pairedAt.formatted(date: .abbreviated, time: .shortened))
                        if let e = model.now.encryptionLine(computer) { Fact("Encryption", e, lines: 2) }
                        Fact("Its key", computer.fingerprint, lines: 3)
                    }
                    if service.isSSH {
                        Rule()
                        Text("SSH stays encrypted from this Mac to \(computer.name). Tunnels passes it on and can't read it.")
                            .font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .scrollIndicators(.never)
            HStack {
                Spacer()
                Button { model.problem = nil; model.sheet = .revoke(computer) } label: { Text("Revoke \(computer.name)…").foregroundStyle(Tint.red) }
                    .buttonStyle(.pill())
            }
        }
        .detailsPanel()
    }

    @ViewBuilder private func buttons(_ port: Int) -> some View {
        let up = service.look == .available
        if service.isSSH {
            Button { model.openTerminal(service, on: computer) } label: { Tag("Open Terminal", .terminal) }
                .buttonStyle(.pill(.primary, 34, wide: true)).disabled(!up)
            HStack(spacing: 6) {
                if let h = model.host(service) {
                    Button { TerminalModel.shared.showFiles(h) } label: { Tag("Files", .files) }.disabled(!up)
                }
                Button { AppModel.shared.copy(model.sshCommand(service), toast: "Copied the ssh command") } label: { Tag("Copy ssh command", .copy) }
            }
            .buttonStyle(.pill(.soft, 32, wide: true, padding: 6))
        } else {
            Button { AppModel.shared.copy("127.0.0.1:\(port)", toast: "Copied 127.0.0.1:\(port)") } label: { Tag("Copy address", .copy) }
                .buttonStyle(.pill(.primary, 34, wide: true))
            Button { if let u = URL(string: "http://127.0.0.1:\(port)") { NSWorkspace.shared.open(u) } } label: { Tag("Open in the browser", .open) }
                .buttonStyle(.pill(.soft, 32, wide: true, padding: 6)).disabled(!up)
        }
    }
}
