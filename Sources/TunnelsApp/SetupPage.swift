import AppKit
import SwiftUI
import TunnelsCore

/// Behind the chosen half of such a switch, and lighter than the rest in both looks.
struct ChosenHalf: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .circular)
        shape.fill(Tint.segment).overlay(shape.strokeBorder(Tint.line))
    }
}

/// "Computers | Networks | Same setup", at the top of Connect.
struct ConnectHalves: View {
    @ObservedObject private var model = SetupModel.shared
    @ObservedObject private var networks = NetworksModel.shared
    var body: some View {
        HStack(spacing: 2) {
            half("Networks", true, false)
            half("Computers", false, false)
            half("Same setup", false, true)
        }
        .padding(3)
        .background(Tint.side, in: Capsule())
        .fixedSize()
    }

    private func half(_ title: String, _ network: Bool, _ setup: Bool) -> some View {
        let on = networks.shown == network && model.shown == setup
        return Button { networks.shown = network; model.shown = setup } label: {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Tint.text)
                .padding(.horizontal, 13).frame(height: 26)
                .background { if on { ChosenHalf() } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The computers that keep the same setup, what they share, and what changed.
struct SetupPage: View {
    @ObservedObject private var model = SetupModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        PageBody(note: "Changes go straight from one of your computers to the other, over the connection you paired. No account, and no server in between.") {
            if let p = model.problem { NoteBar(text: p) { EmptyView() } }
            head("Your computers")
            VStack(spacing: 0) {
                thisMac
                ForEach(model.computers) { c in
                    Rule()
                    row(c)
                }
            }
            .whiteCard()
            if model.computers.isEmpty {
                Text("Add another of your computers to keep the same setup on both.").font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.horizontal, 4)
            }
            head("What they share").padding(.top, 16)
            VStack(spacing: 0) {
                share(.tunnels, "Tunnels", Wording.count(model.counts[.tunnels] ?? 0, "tunnel") + " with their groups. Each computer keeps its own on and off.")
                Rule()
                share(.hosts, "Terminal hosts", Wording.count(app.savedHosts, "host") + " with tags, themes and identities")
                Rule()
                share(.snippets, "Snippets", Wording.count(model.counts[.snippets] ?? 0, "snippet"))
                Rule()
                share(.settings, "Settings", "Shortcuts, Open with rules, text size")
                Rule()
                HStack(spacing: 12) {
                    Icon(.lock, 17).foregroundStyle(Tint.dim).accessibilityHidden(true)
                    TwoLines("Keys and passwords", "They never leave the computer they are on. Each computer uses its own.")
                    Text("Never shared").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.dim).fixedSize()
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .accessibilityElement(children: .combine)
            }
            .whiteCard()
        } details: { SetupChanges() }
    }

    private func head(_ s: String) -> some View {
        Text(s).font(.system(size: 15, weight: .bold)).foregroundStyle(Tint.text).accessibilityAddTraits(.isHeader)
    }

    private var thisMac: some View {
        let on = model.computers.filter { $0.status != .off && $0.status != .asks }
        // Changes that wait for a computer that is away are all here already.
        let good = on.allSatisfy { c in
            switch c.status {
            case .inStep, .waiting, .notConnected: return c.new == 0
            default: return false
            }
        }
        return line(kind: on.isEmpty ? .off : good ? .ok : .warn, glyph: on.isEmpty || good ? .laptop : .retry, name: SetupModel.name, text: "This Mac",
                    status: on.isEmpty ? "" : good ? "In step" : "Not everywhere yet") { EmptyView() } menu: {
            Button("Save a copy to a file…") { model.saveCopy() }
            Button("Add from a file…") { model.openCopy() }
        }
    }

    private func row(_ c: SetupModel.Computer) -> some View {
        // One with an older Tunnels says nothing about a setup.
        let old = c.connected && !c.can
        var kind: InfoDot.Kind, glyph = Glyph.laptop
        switch c.status {
        case .inStep: kind = c.new > 0 ? .warn : .ok
        case .off, .notConnected: kind = .off
        case .asks, .waitsForYes, .toChoose, .waiting: kind = .warn
        }
        if kind == .warn { glyph = .retry }
        let no = c.status == .asks && c.declined
        if old || no { kind = .off; glyph = .laptop }
        return line(kind: kind, glyph: glyph, name: c.name, text: where_(c),
                    status: old ? "Needs Tunnels 5.0 there" : c.status == .off ? "" : no ? "On there, off here" : Wording.setupStatus(c.status, new: c.new, last: c.last, now: app.now)) {
            if !old {
                if c.status == .off { Button("Use the same setup…") { model.turnOn(c) }.buttonStyle(.pill(.soft, 28)) }
                else if c.status == .asks || c.new > 0 { Button("Look…") { model.look(at: c) }.buttonStyle(.pill(.soft, 28)) }
            }
        } menu: {
            if c.status == .off || c.status == .asks { Button("Use the same setup…") { c.status == .asks ? model.look(at: c) : model.turnOn(c) } }
            else {
                if c.new > 0 { Button("Look at what is new…") { model.look(at: c) } }
                Button("Stop sharing with \(c.name)") { model.turnOff(c) }
            }
        }
    }

    private func where_(_ c: SetupModel.Computer) -> String {
        let system = c.system.isEmpty ? "" : c.system + ", "
        var s = "not connected"
        if c.connected { s = "connected through Connect" }
        else if let d = c.seen ?? c.last {
            let day = Wording.lastUsed(d, now: app.now)
            s = "last seen \(["Today", "Yesterday"].contains(day) ? day.lowercased() : day) at \(d.formatted(date: .omitted, time: .shortened))"
        }
        return system.isEmpty ? s.prefix(1).uppercased() + s.dropFirst() : system + s
    }

    private func line<A: View, M: View>(kind: InfoDot.Kind, glyph: Glyph, name: String, text: String, status: String,
                                        @ViewBuilder action: () -> A, @ViewBuilder menu: () -> M) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                InfoDot(glyph: glyph, kind: kind)
                TwoLines(name, text)
                Text(status).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(InfoDot.colours(kind).front).fixedSize()
            }
            .accessibilityElement(children: .combine)
            action()
            IconMenu(glyph: .more, label: "More for \(name)", size: 28, content: menu)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func share(_ k: SetupKind, _ title: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            TwoLines(title, text)
            Toggle(title, isOn: Binding(get: { model.kinds.contains(k) }, set: { model.share(k, $0) })).toggleStyle(Switch())
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }
}

private extension AppModel {
    var savedHosts: Int { HostsModel.shared.hosts.count }
}

/// Questions first, then what changed, which can be taken back.
private struct SetupChanges: View {
    @ObservedObject private var model = SetupModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Latest changes").font(.system(size: 16, weight: .bold)).accessibilityAddTraits(.isHeader)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(model.asked) { box($0) }
                    ForEach(model.changes) { row($0) }
                    if model.asked.isEmpty && model.changes.isEmpty { Note("Nothing changed yet.") }
                    Note("A removed tunnel or host can be put back for 30 days, on any of them.")
                }
            }
            .scrollIndicators(.never)
            Button { model.saveCopy() } label: { Tag("Save a copy to a file…", .files) }.buttonStyle(.pill(.soft, 30, wide: true))
        }
        .detailsPanel()
    }

    private func box(_ a: SetupModel.Asked) -> some View {
        let q = a.question, words = Wording.setupQuestion(q, from: a.from.name)
        let mine = Wording.setupSide(q.mine, other: q.theirs), theirs = Wording.setupSide(q.theirs, other: q.mine)
        let same = mine.button == theirs.button
        return InfoBox {
            Text(words.title).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                side("Here", mine.line)
                side(a.from.name, theirs.line)
            }
            HStack(spacing: 8) {
                Button(same ? "Keep the one here" : mine.button) { model.choose(a, mine: true) }
                Button(same ? "Use the other" : theirs.button) { model.choose(a, mine: false) }
            }
            .buttonStyle(.pill(.soft, 26))
            Note(words.text, size: 12, color: Tint.text)
        }
    }

    private func side(_ name: String, _ line: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).font(.system(size: 12.5)).lineLimit(1).frame(width: 96, alignment: .leading)
            Text(line).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ c: SetupModel.Change) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(c.change.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                if c.canUndo { LinkButton("Undo") { model.undo(c.change) }.accessibilityLabel("Undo: \(c.change.name)") }
            }
            .frame(minHeight: 30)
            Note("\(Wording.setupChange(c.change)), on \(c.change.by ?? "this Mac"), \(when(c.change.date))")
            Rule().padding(.top, 12)
        }
    }

    private func when(_ d: Date) -> String {
        let day = Wording.lastUsed(d, now: app.now)
        return day == "Today" ? d.formatted(date: .omitted, time: .shortened) : day == "Yesterday" ? "yesterday" : day
    }
}

// MARK: - What arrives

struct SetupSheets: ViewModifier {
    @ObservedObject private var model = SetupModel.shared
    func body(content: Content) -> some View {
        content.sheet(item: $model.offer) { o in
            // Only an answer closes it.
            SetupSheet(offer: o).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue).interactiveDismissDisabled()
        }
    }
}

/// "Setup from MacBook Air": looked at before anything is added.
private struct SetupSheet: View {
    @ObservedObject private var model = SetupModel.shared
    let offer: SetupModel.Offer
    /// Those the person gave another key or port here.
    @State private var settled: [String: SetupItem] = [:]
    /// Who uses a port, looked up away from the main thread.
    @State private var users: [Int: String] = [:]
    @State private var ports: [String: Port] = [:]
    @State private var missing: [String: String] = [:]
    @State private var looked: Set<String> = []

    private struct Port { let number: Int, by: String, free: Int? }
    private struct Line: Identifiable {
        let items: [SetupItem], tunnels: [Tunnel]
        var id: String { items[0].key }
    }

    private var items: [SetupItem] { offer.items.map { settled[$0.key] ?? $0 } }

    var body: some View {
        let lines = self.lines, tunnels = lines.flatMap(\.tunnels).count
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                InfoDot(glyph: .retry, kind: .blue, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Setup from \(offer.name)").font(.system(size: 17, weight: .bold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                    Text(Wording.setupCount(offer.items)).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                }
            }
            if !lines.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(lines) { l in
                            if l.id != lines.first?.id { Rule() }
                            row(l)
                        }
                    }
                    .whiteCard()
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(CGFloat(lines.count) * 54, 378))
            }
            Note(offer.peer == nil ? "They arrive paused, so nothing logs in until you turn one on. A server you have not met here still shows its identity first."
                 : "They arrive paused, so nothing logs in until you turn one on. Keys stay on \(offer.name). A server you have not met here still shows its identity first.")
            HStack(spacing: 8) {
                Button("Not now") { model.decline(offer) }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Spacer(minLength: 8)
                if !(missing.isEmpty && ports.isEmpty) { Button("Add as they are") { model.add(offer, offer.items) }.buttonStyle(.pill()) }
                Button(offer.items.isEmpty ? "Use the same setup" : tunnels > 0 ? "Add \(Wording.count(tunnels, "tunnel")), paused" : "Add \(Wording.setupCount(offer.items))") { model.add(offer, ready) }
                    .buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 640)
        .onAppear(perform: look)
    }

    /// With the ports that are offered here, for those still in use.
    private var ready: [SetupItem] {
        items.map { i in
            guard let p = ports[i.key], let free = p.free else { return i }
            return i.using(port: free, for: p.number)
        }
    }

    /// Ready ones that go the same way share a row.
    private var lines: [Line] {
        var out: [Line] = []
        for i in items {
            // Of the hosts, only those that use a password saved here.
            if case .host = i.value, looked.contains(i.key) { out.append(Line(items: [i], tunnels: [])); continue }
            guard case .tunnel(let t) = i.value else { continue }
            if missing[i.key] == nil, ports[i.key] == nil, let last = t.jump,
               let n = out.firstIndex(where: { l in l.tunnels.first?.jump == last && l.tunnels[0].viaJumps == t.viaJumps && !Self.opensHere(t) && !Self.opensHere(l.tunnels[0]) && l.items[0].logins == i.logins && missing[l.id] == nil && ports[l.id] == nil }) {
                out[n] = Line(items: out[n].items + [i], tunnels: out[n].tunnels + [t])
            } else { out.append(Line(items: [i], tunnels: [t])) }
        }
        return out
    }

    /// A forward from the server to something here.
    private static func opensHere(_ t: Tunnel) -> Bool { t.forwards.contains { $0.kind == .remote } }

    @ViewBuilder private func row(_ l: Line) -> some View {
        if case .host(let h) = l.items[0].value {
            HStack(spacing: 12) {
                InfoDot(glyph: .alert, kind: .warn)
                TwoLines(l.items[0].value.name, "Goes to \(SafeText.line(h.host, limit: 60)) with the password you saved here")
                Text("Look first").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.amber).fixedSize()
            }
            .padding(.horizontal, 14).frame(height: 53)
        } else { tunnelRow(l) }
    }

    private func tunnelRow(_ l: Line) -> some View {
        let i = l.items[0], key = missing[i.key], port = ports[i.key], names = l.tunnels.map { SafeText.line($0.name, limit: 60) }
        let title = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!
        return HStack(spacing: 12) {
            InfoDot(glyph: key == nil && port == nil ? .check : .alert, kind: key == nil && port == nil ? .ok : .warn)
            TwoLines(title, text(l, key: key, port: port))
            if let key {
                Menu("Choose a key…") {
                    ForEach(HostsModel.shared.keys.filter { !$0.isSecurityKey }, id: \.path) { k in Button((k.path as NSString).lastPathComponent) { choose(k.path, for: key) } }
                    Divider()
                    Button("Another file…") { chooseFile(for: key) }
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill()).fixedSize()
            } else if let port, let free = port.free {
                Button("Use \(String(free))") { settle(i, i.using(port: free, for: port.number)) }.buttonStyle(.pill())
            } else if port == nil {
                Text("Ready").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.green).fixedSize()
            }
        }
        .padding(.horizontal, 14).frame(height: 53)
        .help(l.tunnels.map { "\($0.user)@\($0.host):\($0.port)" }.joined(separator: "\n"))
    }

    private func text(_ l: Line, key: String?, port: Port?) -> String {
        let t = l.tunnels[0]
        if let key { return key.isEmpty ? "Needs a key of this computer" : "Uses \(SafeText.line(key, limit: 60)), which is not on this computer" }
        if let port {
            let by = port.by.isEmpty ? users[port.number] ?? "" : port.by
            return "Port \(port.number) is used here" + (by.isEmpty ? "" : " by \(SafeText.line(by, limit: 40))")
        }
        let name = l.items[0].logins.first.map { ($0.key as NSString).lastPathComponent } ?? "", with = name.isEmpty ? "" : ", with " + SafeText.line(name, limit: 60)
        if let f = t.forwards.first(where: { $0.kind == .remote }) {
            return "Lets \(SafeText.line(t.host, limit: 40)) reach \(SafeText.line(f.targetSocket ?? "\(f.targetHost):\(f.targetPort)", limit: 60)) here" + with
        }
        if let j = t.jumpChain.last { return "Through " + SafeText.line(j.host, limit: 60) + with }
        let p = t.forwards.first { $0.kind != .remote }?.listenPort
        return (p.map { "localhost:\($0) \u{2192} " } ?? "") + SafeText.line(t.host, limit: 60) + with
    }

    private func choose(_ path: String, for name: String) {
        for i in items where model.missingKeys(i).contains(name) { settled[i.key] = i.using(key: path, for: name) }
        look()
    }

    private func chooseFile(for name: String) {
        let panel = NSOpenPanel()
        panel.message = "Pick the private key (not the .pub file). Tunnels stores only its location."
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: SSHKeys.directory)
        guard panel.runModal() == .OK, let u = panel.url else { return }
        if let p = TunnelValidator.keyProblem(u.path) { AppModel.shared.showToast(p); return }
        choose(u.path, for: name)
    }

    private func settle(_ old: SetupItem, _ new: SetupItem) { settled[old.key] = new; look() }

    /// What still needs the person, once and after each answer.
    private func look() {
        var m: [String: String] = [:], p: [String: Port] = [:]
        looked = Set(items.filter { if case .host = $0.value { return model.needsLook($0) }; return false }.map(\.key))
        for i in items {
            guard case .tunnel = i.value else { continue }
            if let k = model.missingKeys(i).first { m[i.key] = k }
            if let u = model.portInUse(i) { p[i.key] = Port(number: u.port, by: u.by, free: u.free) }
        }
        (missing, ports) = (m, p)
        for n in Set(p.values.filter { $0.by.isEmpty }.map(\.number)) where users[n] == nil {
            DispatchQueue.global(qos: .userInitiated).async {
                let name = PortOwner.lookup(n)?.name ?? ""
                DispatchQueue.main.async { users[n] = name }
            }
        }
    }
}
