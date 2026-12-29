import AppKit
import SwiftUI
import TunnelsCore

// Connect's questions: which way, invite, approve, paste an invitation, who
// can reach this Mac, a port, a name, a service, revoke, forget, a new key,
// the log and the activity.

/// The one sheet, whatever it asks now: an invitation turns into the
/// question whether to approve the computer that used it.
struct IncomingSheet: View {
    @ObservedObject private var model = IncomingModel.shared
    /// What it showed last, while it closes.
    @State private var last: IncomingModel.Sheet?

    var body: some View {
        Group {
            switch model.sheet ?? last {
            case .way?: WaySheet()
            case .pair?: PairSheet()
            case .paste?: PasteSheet()
            case .addService(let m)?: AddServiceSheet(computer: m)
            case .outgoingLog(let m)?: LogSheet(computer: m)
            case .forget(let m)?:
                Question(title: "Forget \(m.name)?",
                         text: "The connection ends and this Mac's key for it is deleted. To connect again, pair with a new invitation. Also revoke this Mac on \(m.name), under Connect.",
                         action: "Forget \(m.name)") { OutgoingModel.shared.forget(m.id); IncomingModel.shared.sheet = nil }
            case .approve(let r)?: ApproveSheet(request: r).id(r.key)
            case .reach?: ReachSheet()
            case .activity?: ActivitySheet()
            case .newIdentity?:
                Question(title: "Make a new key for this Mac?",
                         text: "Every paired computer is removed, because each one trusts the old key only. Pair them again afterwards. Do this if someone else may have got hold of this Mac's key.",
                         action: "Make a new key") { model.newIdentity() }
            case .revoke(let c)?:
                Question(title: "Revoke \(c.name)?",
                         text: "Its connection closes at once, and what you have open through it ends. It can't log in to this Mac again until you pair it with a new invitation. Nothing on \(c.name) itself is changed or deleted.",
                         action: "Revoke \(c.name)") { model.revoke(c) }
            case .rename(let c)?: RenameSheet(computer: c)
            case .port(let c, let s)?: PortSheet(computer: c, service: s)
            case .logIn(let c, let s)?: LogInSheet(computer: c, service: s)
            case nil: EmptyView()
            }
        }
        .foregroundStyle(Tint.text)
        .background(Tint.card)
        .tint(Tint.blue)
        .onAppear { last = model.sheet }
        .onChange(of: model.sheet) { _, s in if let s { last = s } }
    }
}

// MARK: - Parts

struct SheetFrame<Content: View, Foot: View>: View {
    let title: String
    var width: CGFloat = 560
    /// False when the content says itself what went wrong.
    var saysProblem = true
    @ViewBuilder let content: Content
    @ViewBuilder let foot: Foot
    @ObservedObject private var model = IncomingModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(title).font(.system(size: 17, weight: .bold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            content
            if saysProblem, let p = model.problem { Warning(text: p, bad: true) }
            HStack(spacing: 8) { foot }.padding(.top, 3)
        }
        .padding(22)
        .frame(width: width)
    }
}

private struct Warning: View {
    let text: String
    var bad = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(.warning, 16).foregroundStyle(bad ? Tint.red : Tint.amber)
            Text(text).font(.system(size: 13)).lineSpacing(2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13).padding(.vertical, 11)
        .background(bad ? Tint.redBack : Tint.amberBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct Small: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
    }
}

/// A key's fingerprint in groups of four, as the other computer prints it.
private struct FingerprintBox: View {
    let title: String
    let fingerprint: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(HostKeys.grouped(fingerprint)).font(.system(size: 13, weight: .medium, design: .monospaced)).lineSpacing(4)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// One of several answers.
private struct Choice: View {
    let on: Bool
    let title: String
    let text: String
    let pick: () -> Void
    var body: some View {
        Button(action: pick) {
            HStack(alignment: .top, spacing: 11) {
                Circle().strokeBorder(on ? Tint.link : Tint.dim, lineWidth: on ? 5 : 1.5).frame(width: 16, height: 16).padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text)
                    Small(text).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(on ? Tint.selected : .clear, in: Rectangle())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct Question: View {
    let title: String, text: String, action: String
    let run: () -> Void
    @ObservedObject private var model = IncomingModel.shared
    var body: some View {
        SheetFrame(title: title, width: 460) {
            Text(text).font(.system(size: 13.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        } foot: {
            Spacer(minLength: 0)
            Button("Cancel") { model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button(action, action: run).buttonStyle(.pill(.danger, 32)).disabled(model.busy)
        }
    }
}

// MARK: - Pair

private struct PairSheet: View {
    private enum Place: Int { case vm, network, elsewhere }
    @ObservedObject private var model = IncomingModel.shared
    @EnvironmentObject private var app: AppModel
    @State private var place = Place.vm
    @State private var host = "10.0.2.2"
    @State private var port = ""
    @State private var shown = false
    @State private var asked = false

    private var address: String { model.now.address }
    private var onlyHere: Bool { address.hasPrefix("127.") }
    private var unreachable: Bool { place == .network && onlyHere }
    /// Why it isn't listening, when it tried and couldn't.
    private var notListening: String? {
        if let p = model.problem { return p }
        switch model.now.receiver {
        case .waiting(_, let p), .failed(let p): return p
        default: return nil
        }
    }
    /// The invitation with the address as typed; nil while that isn't one.
    private var ready: Invitation? {
        guard let i = model.invitation, let p = Int(port) else { return nil }
        return try? i.at(host: host.trimmingCharacters(in: .whitespaces), port: p)
    }

    private func begin() {
        guard !asked, model.isListening else { return }
        asked = true
        // One that still waits is shown again, not replaced.
        if model.invitation == nil || model.now.invitedUntil == nil { model.invite() }
    }

    private func pick(_ p: Place) {
        place = p
        host = p == .vm ? "10.0.2.2" : p == .network && !onlyHere && !model.now.everyNetwork ? address : ""
    }

    var body: some View {
        SheetFrame(title: "Use another computer from here") {
            Text("Where is the other computer?").font(.system(size: 13.5, weight: .semibold))
            VStack(spacing: 0) {
                Choice(on: place == .vm, title: "A virtual machine on this Mac", text: "It reaches this Mac at the address its network gives, often 10.0.2.2.") { pick(.vm) }
                Rule()
                Choice(on: place == .network, title: "Another computer on my network", text: "A home server or a laptop. This Mac has to listen on your network first.") { pick(.network) }
                Rule()
                Choice(on: place == .elsewhere, title: "Somewhere else", text: "A cloud server, over a VPN or an address you type.") { pick(.elsewhere) }
            }
            .whiteCard(10)
            if unreachable {
                HStack(spacing: 8) {
                    Warning(text: "This Mac listens for itself and its virtual machines only, so that computer can't reach it.")
                    Button("Choose who can reach it…") { let m = model; m.cancelInvitation(); m.reachingToInvite = true; m.sheet = .reach }.buttonStyle(.pill(.primary, 32))
                }
            }
            // Nothing to type or copy while that computer couldn't get here.
            if !unreachable {
                HStack(spacing: 8) {
                    Small("This Mac's address, as seen from there").frame(maxWidth: .infinity, alignment: .leading)
                    TextField("", text: $host, prompt: Text(verbatim: "192.168.1.20")).frame(width: 190).accessibilityLabel("Address")
                    Small("port")
                    TextField("", text: $port).frame(width: 66).accessibilityLabel("Port")
                }
                .textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
                Rule()
                invitation
            }
        } foot: {
            if !unreachable {
                Button { model.invite() } label: { Tag("New invitation", .retry) }.buttonStyle(.pill(.soft, 32)).disabled(model.busy || !model.isListening)
            }
            Spacer(minLength: 0)
            if unreachable || model.invitation == nil {
                Button("Cancel") { model.cancelInvitation() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            } else {
                Button("Cancel the invitation") { model.cancelInvitation() }.buttonStyle(.pill(.soft, 32))
                Button("Close, keep waiting") { model.sheet = nil }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.cancelAction)
                    .help("The invitation keeps working, and you are asked when the other computer uses it")
            }
        }
        .onAppear {
            port = String(model.now.port)
            if model.invitation != nil, model.now.invitedUntil != nil, let k = model.kept {
                (place, host, port) = (Place(rawValue: k.place) ?? .vm, k.host, k.port)
            } else if model.invitingOnNetwork {
                pick(.network)
            }
            begin()
        }
        // It was off: it needs a moment to start listening.
        .onChange(of: model.isListening) { _, _ in begin() }
        // It stays open when this closes, and the page says so.
        .onDisappear { model.kept = (place.rawValue, host, port) }
    }

    @ViewBuilder private var invitation: some View {
        let left = model.now.invitedUntil.map { max(0, Int($0.timeIntervalSince(app.now))) }
        HStack {
            Text("Invitation").font(.system(size: 13.5, weight: .semibold))
            Spacer()
            if model.invitation != nil, let left {
                HStack(spacing: 6) {
                    Icon(.clock, 14)
                    Text("Works once, for \(left / 60) min \(left % 60) s").font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                }
                .foregroundStyle(Tint.amber)
            }
        }
        if let p = notListening {
            // It can't start, so "Starting…" would stay for good.
            Warning(text: p, bad: true)
        } else if model.invitation == nil {
            Small(!asked ? "Starting…" : model.busy ? "Making an invitation…" : "This invitation has ended. Make a new one.")
        } else {
            HStack(spacing: 8) {
                Text(verbatim: shown ? ready?.text ?? "" : "tunnels1-" + String(repeating: "•", count: 26))
                    .font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(Tint.dim).lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .background(Tint.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel(shown ? "The invitation" : "The invitation, hidden")
                Button(shown ? "Hide" : "Show") { shown.toggle() }.buttonStyle(.pill(.soft, 32))
                Button { if let i = ready { model.copy(i) } } label: { Tag("Copy invitation", .copy) }.buttonStyle(.pill(.primary, 32)).disabled(ready == nil)
            }
            if ready == nil { Small("Type an address and a port first.") }
            Small("Treat it like a password. On the other computer, open Tunnels, then Connect, and paste it. If it has no window there, run this and paste it when asked:")
            CodeLine("tunnels connect pair")
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Small("Waiting for the other computer…")
            }
        }
    }
}

// MARK: - Approve

private struct ApproveSheet: View {
    let request: PairingRequest
    @ObservedObject private var model = IncomingModel.shared
    @State private var same = false
    @State private var on: [Bool] = []
    @State private var ports: [String] = []
    @State private var sent = false

    /// The port of each service, 0 for one left off; nil while one is wrong.
    private var chosen: [Int]? {
        guard on.count == request.services.count else { return nil }
        var out: [Int] = []
        for i in on.indices {
            guard on[i] else { out.append(0); continue }
            guard let p = Int(ports[i]), (1024...65535).contains(p) else { return nil }
            out.append(p)
        }
        return out
    }

    var body: some View {
        SheetFrame(title: "\(request.name) wants to connect to this Mac") {
            Small("It used your invitation just now. The name is what the computer calls itself.")
            FingerprintBox(title: "Its key", fingerprint: request.fingerprint)
            Toggle("The other computer shows the same key", isOn: $same).toggleStyle(.checkbox).font(.system(size: 13))
            Text("What you want to use from it").font(.system(size: 13.5, weight: .semibold))
            VStack(spacing: 0) {
                if request.services.isEmpty { Small("It offers nothing yet. You can allow services later.").padding(14) }
                ForEach(on.indices, id: \.self) { i in
                    row(i)
                    if i != on.indices.last { Rule() }
                }
            }
            .frame(maxWidth: .infinity)
            .whiteCard(10)
            Small("\(request.name) gets no other access: no shell, no files and no commands here. You can change this or revoke it at any time.")
            Small("Every program on this Mac can use these ports, also web pages open in a browser. Turn on a service that asks for no password only if that is fine.")
        } foot: {
            Button("Refuse") { model.refuse(request) }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Spacer(minLength: 0)
            // No key approves it: a stray Return must not.
            Button(sent && model.problem == nil ? "Approving…" : "Approve \(request.name)") {
                guard let p = chosen else { return }
                sent = true
                model.approve(request, name: request.name, ports: p)
            }
            .buttonStyle(.pill(.primary, 32))
            .disabled(!same || chosen == nil || (sent && model.problem == nil))
        }
        .interactiveDismissDisabled()
        .onAppear {
            guard on.isEmpty else { return }
            ports = model.proposedPorts(request.services).map(String.init)
            // SSH protects itself. Anything else is the person's choice.
            on = request.services.map { $0.port == 22 && $0.isLocal }
        }
    }

    private func row(_ i: Int) -> some View {
        let s = request.services[i]
        return HStack(spacing: 11) {
            Toggle(s.name, isOn: $on[i]).toggleStyle(Switch())
            VStack(alignment: .leading, spacing: 1) {
                Text(s.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                Small(s.isLocal ? "Port \(s.port) on \(request.name)" : "\(s.host):\(s.port), another machine, through \(request.name)")
            }
            Spacer(minLength: 8)
            Small("127.0.0.1:")
            TextField("", text: $ports[i]).textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced)).frame(width: 66)
                .disabled(!on[i]).accessibilityLabel("Port on this Mac for \(s.name)")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

// MARK: - Who can reach this Mac

private struct ReachSheet: View {
    private enum Reach { case here, network, every }
    @ObservedObject private var model = IncomingModel.shared
    @State private var reach = Reach.here
    @State private var networks: [LocalNetwork] = []
    @State private var names: [String: String] = [:]
    @State private var address = ""
    @State private var port = ""
    @State private var sure = false

    private func name(_ n: LocalNetwork) -> String { "\(names[n.interface] ?? n.interface), \(n.address)" }
    private var target: String { reach == .here ? "127.0.0.1" : reach == .every ? "0.0.0.0" : address }
    private var valid: Bool {
        guard let p = Int(port), (1024...65535).contains(p) else { return false }
        return !target.isEmpty && (reach != .every || sure)
    }

    var body: some View {
        SheetFrame(title: "Who can reach this Mac") {
            Text("Paired computers log in on this address. Anyone who can reach it still needs a key you approved.")
                .font(.system(size: 13)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                Choice(on: reach == .here, title: "Only this Mac and its virtual machines", text: "127.0.0.1. Recommended") { reach = .here }
                Rule()
                Choice(on: reach == .network, title: "One network",
                       text: networks.isEmpty ? "This Mac is on no network now." : "For computers at home or at work.") { if !networks.isEmpty { reach = .network } }
                Rule()
                Choice(on: reach == .every, title: "Every network", text: "0.0.0.0. Asks you to confirm again.") { reach = .every }
            }
            .whiteCard(10)
            if reach == .network {
                Picker("Network", selection: $address) {
                    ForEach(networks, id: \.self) { Text(verbatim: name($0)).tag($0.address) }
                    if !networks.contains(where: { $0.address == address }), !address.isEmpty { Text(verbatim: "\(address), not here now").tag(address) }
                }
                Warning(text: "Everyone on this network can reach port \(port) and try to log in. Without an approved key they are refused. If this Mac moves to another network, Tunnels stops listening. It never switches to a wider address by itself.")
            }
            if reach == .network, let w = Wording.virtualMachineOnly(address) { Warning(text: w, bad: true) }
            if reach == .every {
                Warning(text: "Everyone on every network this Mac joins, public Wi-Fi too, can reach port \(port) and try to log in. Without an approved key they are refused.")
                Toggle("I want this Mac to listen on every network", isOn: $sure).toggleStyle(.checkbox).font(.system(size: 13))
            }
            HStack(spacing: 10) {
                Small("Port")
                TextField("", text: $port).textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced)).frame(width: 80).accessibilityLabel("Port")
                Small("The ports you use, such as 127.0.0.1:2223, stay on this Mac only.")
            }
            if !model.now.computers.isEmpty {
                Small("Paired computers keep the address they were paired with. Pair them again if it changes for them.")
            }
        } foot: {
            Spacer(minLength: 0)
            Button("Cancel") { model.reachingToInvite = false; model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Listen on \(target)") { if let p = Int(port) { model.listen(on: target, port: p, everyNetwork: reach == .every) } }
                .buttonStyle(.pill(.primary, 32)).disabled(!valid || model.busy)
        }
        .onAppear {
            let s = model.now
            networks = LocalNetwork.list()
            names = IncomingModel.networkNames()
            port = String(s.port)
            reach = s.everyNetwork ? .every : s.address.hasPrefix("127.") ? .here : .network
            address = reach == .network ? s.address : networks.first?.address ?? ""
        }
    }
}

// MARK: - One computer, one service

private struct RenameSheet: View {
    let computer: ConnectFile.PairedComputer
    @ObservedObject private var model = IncomingModel.shared
    @State private var name = ""
    var body: some View {
        SheetFrame(title: "Rename \(computer.name)", width: 420) {
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
        } foot: {
            Spacer(minLength: 0)
            Button("Cancel") { model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Rename") { model.rename(computer, to: name.trimmingCharacters(in: .whitespaces)) }
                .buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction).disabled(name.isEmpty || model.busy)
        }
        .onAppear { name = computer.name }
    }
}

private struct PortSheet: View {
    let computer: ConnectFile.PairedComputer
    let service: IncomingService
    @ObservedObject private var model = IncomingModel.shared
    @State private var port = ""
    var body: some View {
        SheetFrame(title: "Port for \(service.service.name) on \(computer.name)", width: 440) {
            HStack(spacing: 8) {
                Small("127.0.0.1:")
                TextField("", text: $port).textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced)).frame(width: 90).accessibilityLabel("Port")
            }
            Small("What you have open through the old port ends. \(computer.name) hears of the new one by itself.")
        } foot: {
            Spacer(minLength: 0)
            Button("Cancel") { model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Use this port") { if let p = Int(port) { model.setPort(service, p) } }
                .buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
                .disabled(Int(port).map { !(1024...65535).contains($0) } ?? true || model.busy)
        }
        .onAppear { port = String(service.localPort ?? 0) }
    }
}

/// The first terminal on a paired computer: who to be there, and how.
private struct LogInSheet: View {
    let computer: ConnectFile.PairedComputer
    let service: IncomingService
    @ObservedObject private var model = IncomingModel.shared
    @State private var user = NSUserName()
    @State private var withPassword = true
    @State private var password = ""

    private var name: String { user.trimmingCharacters(in: .whitespaces) }
    private var ready: Bool { !name.isEmpty && (!withPassword || !password.isEmpty) }

    var body: some View {
        SheetFrame(title: "Log in to \(computer.name)", width: 440) {
            HStack(spacing: 8) {
                Small("User").frame(width: 70, alignment: .leading)
                TextField("", text: $user).accessibilityLabel("User on \(computer.name)")
            }
            .textFieldStyle(.roundedBorder)
            if !HostsModel.shared.firstKey.isEmpty {
                Picker("Log in with", selection: $withPassword) {
                    Text("Password").tag(true)
                    Text("Key").tag(false)
                }
                .pickerStyle(.segmented)
            }
            if withPassword {
                HStack(spacing: 8) {
                    Small("Password").frame(width: 70, alignment: .leading)
                    SecureField("", text: $password).accessibilityLabel("Password on \(computer.name)")
                }
                .textFieldStyle(.roundedBorder)
                Small("Kept in your Mac's Keychain, never in a file.")
            } else {
                Small("\(computer.name) has to know your key already.")
            }
        } foot: {
            Button("More settings…") { model.hostSettings(service, on: computer, user: name) }.buttonStyle(.pill(.soft, 32))
            Spacer(minLength: 0)
            Button("Cancel") { model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Connect") { model.logIn(service, on: computer, user: name, password: withPassword ? password : nil) }
                .buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction).disabled(!ready)
        }
        .onAppear { if HostsModel.shared.firstKey.isEmpty { withPassword = true } }
    }
}

// MARK: - Activity

private struct ActivitySheet: View {
    @ObservedObject private var model = IncomingModel.shared
    @State private var items: [ConnectActivity] = []

    private func look(_ k: ConnectActivity.Kind) -> Status {
        switch k {
        case .connected, .approved, .turnedOn, .serviceAllowed: return Status(glyph: .check, color: Tint.green, back: Tint.greenBack, words: "")
        case .loginRefused, .receiverProblem: return Status(glyph: .warning, color: Tint.red, back: Tint.redBack, words: "")
        case .portRefused: return Status(glyph: .warning, color: Tint.amber, back: Tint.amberBack, words: "")
        case .invited, .pairingAsked, .newIdentity: return Status(glyph: .key, color: Tint.blueText, back: Tint.blueBack, words: "")
        case .disconnected: return Status(glyph: .offline, color: Tint.dim, back: Tint.well, words: "")
        case .turnedOff, .invitationClosed, .pairingEnded, .refused, .revoked, .serviceRefused:
            return Status(glyph: .close, color: Tint.dim, back: Tint.well, words: "")
        }
    }

    private func when(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        SheetFrame(title: "Activity", width: 600) {
            if items.isEmpty { Small("Nothing has happened yet.") } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.offset) { i, a in
                            let w = Wording.activity(a)
                            HStack(spacing: 12) {
                                Badge(status: look(a.kind))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(w.title).font(.system(size: 13.5, weight: .semibold))
                                    if !w.detail.isEmpty { Small(w.detail) }
                                }
                                Spacer(minLength: 8)
                                Small(when(a.date))
                            }
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .accessibilityElement(children: .combine)
                            if i != items.count - 1 { Rule() }
                        }
                    }
                }
                .frame(height: 380)
                .whiteCard(10)
            }
            HStack(spacing: 8) {
                Icon(.lock, 15).foregroundStyle(Tint.dim)
                Small("Kept on this Mac only. It never holds keys, invitations or what you send.")
            }
        } foot: {
            Button {
                let lines = items.map { a -> String in
                    let w = Wording.activity(a)
                    return "\(a.date.formatted(.iso8601))  \(w.title). \(w.detail)"
                }
                AppModel.shared.copy(lines.joined(separator: "\n"), toast: "Copied the activity")
            } label: { Tag("Copy", .copy) }.buttonStyle(.pill(.soft, 32)).disabled(items.isEmpty)
            Spacer(minLength: 0)
            Button("Done") { model.sheet = nil }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
        .onAppear { items = model.incoming.activity.reversed() }
        .onChange(of: model.now) { _, _ in items = model.incoming.activity.reversed() }
    }
}

// MARK: - Which way

private struct WaySheet: View {
    @ObservedObject private var model = IncomingModel.shared
    @State private var here = true
    var body: some View {
        SheetFrame(title: "Pair a computer", width: 540) {
            Text("What do you want to do?").font(.system(size: 13.5, weight: .semibold))
            VStack(spacing: 0) {
                Choice(on: here, title: "Use another computer from here", text: "You make an invitation here and paste it there.") { here = true }
                Rule()
                Choice(on: !here, title: "Let another computer use this one", text: "You paste an invitation that was made there.") { here = false }
            }
            .whiteCard(10)
            Text("Who has to reach whom").font(.system(size: 13.5, weight: .semibold))
            Small("The computer that is used connects to the one that uses it. So it has to reach that one, over your network, a VPN or a public address. The other way round doesn't matter: its firewall and router stay as they are.")
            Small("If this Mac can already reach the one you want to use, you don't need Connect: add a tunnel or a terminal host for it.")
        } foot: {
            Button("Cancel") { model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Spacer(minLength: 0)
            Button("Continue") { if here { model.startInviting() } else { model.problem = nil; model.sheet = .paste } }
                .buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Paste an invitation

/// Lets another computer use this one: its invitation, what it may use, and
/// then the key to compare there.
private struct PasteSheet: View {
    @ObservedObject private var model = IncomingModel.shared
    @ObservedObject private var outgoing = OutgoingModel.shared
    /// As good as a password for ten minutes, so it is never shown.
    @State private var text = ""
    @State private var services: [ConnectService] = [.ssh]
    @State private var on: Set<ConnectService> = [.ssh]
    @State private var adding = false
    /// Nothing answers on this Mac's SSH port.
    @State private var noSSH = false
    @ObservedObject private var ai = AIModel.shared
    /// "Explain this" was pressed, for a pairing that failed.
    @State private var explaining: AIModel.Draft?
    private var invitation: Invitation? { try? Invitation(text: text) }

    var body: some View {
        Group {
            if let d = explaining {
                PairingExplained(draft: d, close: { model.sheet = nil }) { explaining = nil }
            } else { sheet }
        }
        // Nothing got there, so the invitation still works.
        .onChange(of: outgoing.failed) { _, f in if let f, case .unreachable = f.problem { text = f.invitation.text } }
        .onAppear {
            // What runs here is offered, and off: only the person turns it on.
            Task.detached {
                let found = LocalServer.filter(LocalServer.scan()).prefix(4).map {
                    ConnectService(name: $0.program.prefix(1).uppercased() + $0.program.dropFirst() + " \($0.port)", host: "127.0.0.1", port: $0.port)
                }
                let ssh = LocalServer.answers(22)
                await MainActor.run {
                    noSSH = !ssh
                    for s in found where s.isValid && model.now.leads(s) == nil && s.port != model.now.port && !services.contains(where: { $0.port == s.port || $0.name == s.name }) {
                        services.append(s)
                    }
                }
            }
        }
        .onDisappear { outgoing.cancelPairing() }
    }

    private var sheet: some View {
        SheetFrame(title: "Let another computer use this one", width: 540, saysProblem: outgoing.failed == nil || !ai.canExplain) {
            switch outgoing.pairing {
            case .idle: form
            case .connecting: Small("Connecting…")
            case .compare(let key):
                Text("Approve this Mac on the other computer").font(.system(size: 15, weight: .bold))
                Text("It shows a key. Approve only if it is this one:").font(.system(size: 13))
                FingerprintBox(title: "This Mac's key", fingerprint: key)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Small("Waiting for the other computer…")
                }
            }
        } foot: {
            Spacer(minLength: 0)
            Button("Cancel") { model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            if case .idle = outgoing.pairing {
                Button("Pair") {
                    guard let i = invitation else { return }
                    text = ""
                    outgoing.pair(i, services.filter(on.contains))
                }
                .buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
                .disabled(invitation == nil || on.isEmpty || adding)
            }
        }
    }

    private func explain(_ f: OutgoingModel.Failed) {
        guard let a = ai.settings.accounts.first else { return }
        let facts = AIReport.Facts(pairing: f.problem, host: f.invitation.host, port: f.invitation.port, said: f.said)
        let names = ai.settings.replaceNames, all = AppModel.shared.tunnels
        Task {
            let r = await Task.detached { AIReport(facts, tunnels: all, replaceNames: names, environment: .current(appVersion: AIModel.version)) }.value
            explaining = AIModel.Draft(tunnel: facts.tunnel, report: r, account: a)
        }
    }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Invitation").font(.system(size: 13.5, weight: .semibold))
            SecureField("", text: $text).textFieldStyle(.roundedBorder).accessibilityLabel("Invitation")
            Small("Made on the other computer: Tunnels, then Connect, then Pair a computer.")
        }
        if let f = outgoing.failed, ai.canExplain {
            VStack(alignment: .leading, spacing: 10) {
                Text(Wording.pairing(f.problem)).font(.system(size: 13)).lineSpacing(2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Button { explain(f) } label: { Tag(Wording.AI.explain, .spark) }.buttonStyle(.pill(.primary, 26, padding: 11)).environment(\.aiScreen, true)
            }
            .padding(.horizontal, 13).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
            .background(Tint.redBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        if let i = invitation {
            VStack(alignment: .leading, spacing: 5) {
                FingerprintBox(title: "Computer at \(i.host), port \(i.port)", fingerprint: Pairing.fingerprint(of: i.hostKey) ?? "")
                Small("Its key, from the invitation. Anything else that answers there is refused.")
            }
        } else if !text.isEmpty {
            Warning(text: Wording.notAnInvitation)
        }
        HStack {
            Text("What it may use").font(.system(size: 13.5, weight: .semibold))
            Spacer()
            LinkButton(adding ? "Cancel" : "Another service…") { adding.toggle() }
        }
        if adding {
            ServiceFields(taken: services.map(\.name)) { s in
                services.append(s)
                on.insert(s)
                adding = false
            }
        }
        VStack(spacing: 0) {
            ForEach(services, id: \.self) { s in
                HStack(spacing: 11) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                        Small(s.isLocal ? "Port \(s.port) on this Mac" : "\(s.host), port \(s.port): another machine, reached through this Mac")
                    }
                    Spacer(minLength: 8)
                    Toggle("Offer \(s.name)", isOn: Binding(get: { on.contains(s) }, set: { if $0 { on.insert(s) } else { on.remove(s) } })).toggleStyle(Switch())
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                if s != services.last { Rule() }
            }
        }
        .whiteCard(10)
        if noSSH, on.contains(.ssh) { Warning(text: Wording.remoteLoginOff) }
        Small("Next, approve this Mac on the other computer. Both screens then show the same key.")
    }
}

/// A name and a place. Another machine is allowed only on purpose.
private struct ServiceFields: View {
    let taken: [String]
    let add: (ConnectService) -> Void
    @State private var name = ""
    @State private var port = ""
    @State private var host = "127.0.0.1"
    @State private var sure = false

    private var service: ConnectService {
        ConnectService(name: name.trimmingCharacters(in: .whitespaces), host: host.trimmingCharacters(in: .whitespaces), port: Int(port) ?? 0)
    }
    private var wrong: String? {
        let s = service
        if taken.contains(where: { $0.lowercased() == s.name.lowercased() }) { return "There is a service with this name already." }
        if taken.count >= ConnectService.most { return "\(ConnectService.most) services at most." }
        if let c = IncomingModel.shared.now.leads(s) { return "That port leads to \(c). Only its owner can let others use it." }
        return nil
    }

    var body: some View {
        let s = service, far = s.isValid && !s.isLocal
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                TextField("", text: $name, prompt: Text("Database")).accessibilityLabel("Name")
                TextField("", text: $host).frame(width: 130).accessibilityLabel("On")
                TextField("", text: $port, prompt: Text(verbatim: "5432")).frame(width: 66).accessibilityLabel("Port")
                Button("Add") { add(s) }.buttonStyle(.pill(.soft, 28)).disabled(!s.isValid || wrong != nil || (far && !sure))
            }
            .textFieldStyle(.roundedBorder)
            Small("A name, where it runs, and its port. 127.0.0.1 is this Mac.")
            if let wrong { Warning(text: wrong) }
            if far {
                Warning(text: "\(s.host) is another machine. The other computer will reach it through this Mac.")
                Toggle("Let it be reached", isOn: $sure).toggleStyle(.checkbox).font(.system(size: 13))
            }
        }
        .onChange(of: host) { _, _ in sure = false }
    }
}

private struct AddServiceSheet: View {
    let computer: ConnectStatus
    @ObservedObject private var model = IncomingModel.shared
    var body: some View {
        SheetFrame(title: "What \(computer.name) may use", width: 480) {
            ServiceFields(taken: computer.services.map(\.service.name) + (computer.off ?? []).map(\.name)) { s in
                OutgoingModel.shared.set(s, on: true, for: computer.id)
                model.sheet = nil
            }
        } foot: {
            Spacer(minLength: 0)
            Button("Cancel") { model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
        }
    }
}

private struct LogSheet: View {
    let computer: ConnectStatus
    @ObservedObject private var model = IncomingModel.shared
    @State private var lines: [String] = []
    var body: some View {
        SheetFrame(title: "Log of \(computer.name)", width: 640) {
            ScrollView {
                Text(verbatim: lines.isEmpty ? "Nothing yet." : lines.joined(separator: "\n"))
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(height: 320)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } foot: {
            Button { AppModel.shared.copy(lines.joined(separator: "\n"), toast: "Copied the log") } label: { Tag("Copy", .copy) }.buttonStyle(.pill(.soft, 32)).disabled(lines.isEmpty)
            Spacer(minLength: 0)
            Button("Done") { model.sheet = nil }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
        .onAppear { lines = OutgoingModel.shared.log(computer.id) }
    }
}
