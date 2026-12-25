import AppKit
import SwiftUI
import TunnelsCore

// Incoming: the computers that connect out to this Mac, and their services
// on this Mac's own ports. The questions it asks are in IncomingSheets.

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

struct IncomingPage: View {
    @ObservedObject private var model = IncomingModel.shared

    private var subtitle: String {
        let n = model.now
        if !n.on { return "Computers that connect to this Mac · Off" }
        return "Computers that connect to this Mac" + (n.computers.isEmpty ? "" : " · \(n.countLine) connected")
    }

    var body: some View {
        let n = model.now
        VStack(spacing: 0) {
            PageBar("Incoming", subtitle) {
                if n.on || !n.computers.isEmpty {
                    Button { model.sheet = .activity } label: { Tag("Activity", .log) }.buttonStyle(.pill(.soft, 32))
                }
                if n.on {
                    if !n.computers.isEmpty { PairButton() }
                    IconMenu(glyph: .more, label: "More", size: 32) {
                        Button("Who can reach this Mac…") { model.problem = nil; model.sheet = .reach }
                        Button("New key for this Mac…") { model.problem = nil; model.sheet = .newIdentity }
                    }
                }
            }
            notes
            if n.on { list } else { IncomingOff() }
        }
        .sheet(isPresented: Binding(get: { model.sheet != nil }, set: { if !$0 { model.sheet = nil } })) { IncomingSheet() }
    }

    @ViewBuilder private var notes: some View {
        let texts = [model.now.problem, model.sheet == nil ? model.problem : nil].compactMap { $0 }
        if !texts.isEmpty {
            VStack(spacing: 8) {
                ForEach(texts, id: \.self) { t in
                    NoteBar(text: t) { if t == model.problem { Button("OK") { model.problem = nil }.buttonStyle(.pill(.soft, 28)) } }
                }
            }
            .padding(EdgeInsets(top: 0, leading: 24, bottom: 8, trailing: 16))
        }
    }

    @ViewBuilder private var list: some View {
        let n = model.now
        let all = n.computers.flatMap { c in n.list(c) }
        let shown = all.first { $0.id == model.picked } ?? all.first
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ListenStrip()
                    ForEach(n.computers) { c in ComputerGroup(computer: c, picked: shown?.id) }
                }
                .padding(EdgeInsets(top: 8, leading: 24, bottom: 20, trailing: 20))
                if n.computers.isEmpty {
                    EmptyNote(glyph: .host, title: "No computers yet",
                              text: "Pair a Linux computer that can reach this Mac. For now nobody can log in, because no computer is approved.") { PairButton() }
                        .padding(.top, 60)
                }
            }
            if let s = shown, let c = n.computers.first(where: { $0.id == s.id.computer }) {
                ServiceDetails(service: s, computer: c).id(s.id)
            }
        }
    }
}

private struct PairButton: View {
    @ObservedObject private var model = IncomingModel.shared
    var body: some View {
        Button { model.problem = nil; model.sheet = .pair } label: { Tag("Pair a computer…", .plus) }
            .buttonStyle(.pill(.primary, 32))
            .disabled(!model.isListening)
    }
}

// MARK: - Off

private struct IncomingOff: View {
    @ObservedObject private var model = IncomingModel.shared

    var body: some View {
        let paired = model.now.computers.count
        VStack(spacing: 12) {
            Icon(.ports, 32).foregroundStyle(Tint.blueText).frame(width: 68, height: 68)
                .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            Text("Reach a computer that you can't connect to").font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("A virtual machine, a home server or a cloud server connects out to this Mac. You then use its SSH, databases and web apps as if they were here. It opens no port on the other computer, and its firewall stays as it is.")
                .font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Tint.dim).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560)
            HStack(alignment: .top, spacing: 22) {
                step(.key, "Pair it once", "Copy an invitation from this Mac to the other computer. It works once, for 10 minutes.")
                step(.shield, "Approve it here", "Compare the key on both screens, then choose what it may offer.")
                step(.terminal, "Use it", "Open a terminal, a web app or a database on 127.0.0.1.")
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .whiteCard()
            .frame(maxWidth: 720)
            .padding(.top, 10)
            Button("Turn on incoming connections") { model.turnOn() }.buttonStyle(.pill(.primary, 34, padding: 18))
                .disabled(model.busy).padding(.top, 10)
            Text(paired == 0 ? "This is off until you turn it on. macOS Remote Login stays off too."
                 : "Off. \(paired == 1 ? "1 paired computer" : "\(paired) paired computers") can connect again when you turn it on.")
                .font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ g: Glyph, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Icon(g, 20).foregroundStyle(Tint.blueText).frame(width: 38, height: 38).background(Tint.blueBack, in: Circle())
            Text(title).font(.system(size: 13.5, weight: .semibold))
            Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - The list

/// "Listening on 127.0.0.1:8443", who can reach it, and the switch.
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
            Toggle("Accept incoming connections", isOn: Binding(get: { model.now.on }, set: { $0 ? model.turnOn() : model.turnOff() }))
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
        switch s.receiver {
        case .listening(let address, _):
            return (Status(glyph: .ports, color: Tint.blueText, back: Tint.blueBack, words: "Listening on \(address)"),
                    Wording.reachLine(s.address, everyNetwork: s.everyNetwork))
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
            VStack(spacing: 0) {
                if list.isEmpty {
                    Text("It offers nothing yet. On \(computer.name): tunnels connect services --add NAME=PORT")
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
            Button { model.picked = service.id } label: {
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
        .background(selected ? Tint.selected : .clear)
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
