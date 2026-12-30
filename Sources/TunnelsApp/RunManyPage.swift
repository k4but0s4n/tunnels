import AppKit
import SwiftUI
import TunnelsCore

/// One command on several servers, one after another (see `RunList`).
@MainActor
final class RunManyModel: ObservableObject {
    static let shared = RunManyModel()

    @Published var command = "" { didSet { if command != oldValue, !isRunning { list = nil; fromProject = nil } } }
    /// What was picked: whole groups, and hosts of their own.
    @Published var groups: Set<String> = []
    @Published var hosts: Set<String> = []
    @Published private(set) var list: RunList?
    /// The servers of `list`, as they were when it started.
    @Published private(set) var servers: [HostList.Host] = []
    /// Those that needed a login when it started, which the person saw.
    private var logins: Set<String> = []
    private var current: ServerRun?
    /// The project a snippet came from: not the person's own words.
    private var fromProject: String?
    /// The row whose whole answer shows.
    @Published var picked: String?

    private init() {}

    var isRunning: Bool { list?.isRunning == true }
    var risk: RunRisk { fromProject == nil ? RunRisk(command) : .couldChange }

    func show(_ s: Snippet? = nil) {
        if let s, !isRunning {
            command = s.command.trimmingCharacters(in: .whitespacesAndNewlines)
            list = nil
            fromProject = s.project
        }
        MainNav.shared.go(.runMany)
    }

    /// The picked servers in the list's order, each once.
    var chosen: [HostList.Host] {
        let hidden = HostsModel.shared.hidden
        var seen = Set<String>()
        return TerminalModel.shared.hostList().sections.flatMap { s in
            s.hosts.filter { h in (hosts.contains(h.id) || groups.contains(s.title) && !hidden.contains(h.id)) && seen.insert(h.server.connectionIdentity(saved: h.saved)).inserted }
        }
    }

    func choose(groups g: Set<String>, hosts h: Set<String>) {
        guard !isRunning else { return }
        groups = g
        // One that is in a picked group isn't picked twice.
        let inGroups = Set(TerminalModel.shared.hostList().sections.filter { g.contains($0.title) }.flatMap(\.hosts).map(\.id))
        hosts = h.subtracting(inGroups)
        list = nil
    }

    func needsLogin(_ h: HostList.Host) -> Bool { AppModel.shared.supervisor.openWay(for: h.server, saved: h.saved) == nil }

    /// Of the run that shows, or of the one to come.
    var cost: (servers: Int, logins: Int, done: Bool) {
        if list != nil { return (servers.count, logins.count, true) }
        let c = chosen
        return (c.count, c.filter(needsLogin).count, false)
    }

    func run() {
        guard !isRunning else { return }
        if let p = RunList.problem(command) { return AppModel.shared.showToast(p) }
        let now = chosen
        guard now.count <= RunList.most else { return AppModel.shared.showToast("Pick at most \(RunList.most) servers") }
        guard let l = RunList(command: command, count: now.count, risk: risk) else { return }
        servers = now
        logins = Set(now.filter(needsLogin).map(\.id))
        picked = nil
        list = l
        step()
    }

    private func step() {
        guard var l = list, let i = l.next() else { return }
        list = l
        start(i, mayLogIn: logins.contains(servers[i].id))
    }

    private func start(_ i: Int, mayLogIn: Bool) {
        guard let l = list else { return }
        let h = servers[i], run = ServerRun(), way: ServerRun.Way
        switch AppModel.shared.supervisor.scriptPlan(for: h.server, saved: h.saved, mayLogIn: mayLogIn) {
        case .reuse(let a, _, _): way = .over(arguments: a)
        case .login(let a, _):
            way = .login(arguments: a, environment: h.saved.map { SSHCommandBuilder.askpassEnvironment(for: $0, helper: Bundle.main.executablePath ?? "") } ?? [:])
        case .refused(let why): return got(RunAnswer(text: nil, code: -1, problem: why), i)
        }
        current = run
        let command = l.command, tunnel = h.server, limit: TimeInterval = l.risk == .onlyReads ? 60 : 1800
        Task.detached(priority: .userInitiated) {
            let a = run.run(command, way, tunnel: tunnel, limit: limit)
            await MainActor.run { RunManyModel.shared.got(a, i) }
        }
    }

    private func got(_ a: RunAnswer, _ i: Int) {
        current = nil
        list?.got(a, from: i)
        step()
    }

    func goOn() { list?.goOn(); step() }

    func stop() {
        list?.stop()
        current?.stop()
    }

    /// Only when the person presses it: one more try, with a login if needed.
    func again(_ i: Int) {
        guard list?.again(i) == true else { return }
        start(i, mayLogIn: true)
    }

    func openSession(_ h: HostList.Host) {
        TerminalModel.shared.open(h)
        MainNav.shared.go(.session)
    }

    func saveAsSnippet() {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines), t = TerminalModel.shared
        if t.snippets.contains(where: { $0.command == c }) { return AppModel.shared.showToast("It is in your snippets already") }
        t.snippets.append(Snippet(name: String(c.split(whereSeparator: \.isNewline).first?.prefix(40) ?? ""), command: c, asksFirst: risk == .couldChange))
        t.saveSnippets()
        AppModel.shared.showToast("Saved in Snippets")
    }
}

struct RunManyPage: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = RunManyModel.shared
    @ObservedObject private var terminal = TerminalModel.shared
    @State private var choosing = false
    @FocusState private var typing: Bool

    private static let columns: [(name: String, share: CGFloat)] = [("Server", 24), ("Answer", 50), ("Took", 11), ("", 15)]

    var body: some View {
        let servers = model.list == nil ? model.chosen : model.servers
        VStack(spacing: 0) {
            PageBar("Run on several", model.command.split(whereSeparator: \.isNewline).first.map(String.init) ?? "One command, one server after another")
            PageBody(note: "") {
                bar(servers)
                runsOn(servers)
                if servers.isEmpty {
                    Note("Pick the servers it runs on. Nothing runs until you press Run.").padding(.horizontal, 4)
                } else {
                    TableCard(columns: Self.columns) {
                        ForEach(model.list?.order ?? Array(servers.indices), id: \.self) { i in if servers.indices.contains(i) { row(i, servers[i]) } }
                    }
                }
            } details: {
                RunDetails()
            }
        }
        .sheet(isPresented: $choosing) { ServersSheet().foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) }
        .onAppear { if model.command.isEmpty { typing = true } }
    }

    private func bar(_ servers: [HostList.Host]) -> some View {
        HStack(spacing: 10) {
            Icon(.snippets, 17).foregroundStyle(Tint.dim)
            TextField("", text: $model.command, prompt: Text("For example: uptime").foregroundColor(Tint.dim), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14, weight: .semibold, design: .monospaced)).lineLimit(1...5)
                .focused($typing).disabled(model.isRunning).accessibilityLabel("The command")
            if !model.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                WordTag(model.risk == .onlyReads ? "Only reads" : "Could change something", model.risk == .onlyReads ? .ok : .warn)
            }
            if model.isRunning {
                Button { model.stop() } label: { Tag("Stop", .pause) }.buttonStyle(.pill())
            } else {
                Button { model.run() } label: { model.list == nil ? Tag("Run", .enter) : Tag("Run again", .retry) }
                    .buttonStyle(.pill(model.list == nil ? .primary : .soft)).disabled(servers.isEmpty || RunList.problem(model.command) != nil)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Tint.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func runsOn(_ servers: [HostList.Host]) -> some View {
        let all = terminal.hostList().all, alone = all.filter { model.hosts.contains($0.id) }
        return HStack(spacing: 8) {
            Text("Runs on").font(.system(size: 12.5, weight: .semibold))
            ForEach(model.groups.sorted().prefix(3), id: \.self) { WordTag("Group: \($0)") }
            ForEach(alone.prefix(3)) { WordTag((model.groups.isEmpty ? "" : "+ ") + $0.name) }
            if model.groups.count > 3 || alone.count > 3 { Text("and more").font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
            LinkButton(servers.isEmpty ? "Pick servers…" : "Change…", size: 13) { choosing = true }.disabled(model.isRunning)
            Spacer(minLength: 8)
            if !servers.isEmpty {
                Text(Wording.count(servers.count, "server") + (servers.count > 1 ? ", one after another" : "")).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 4).padding(.vertical, 2)
    }

    private func row(_ i: Int, _ h: HostList.Host) -> some View {
        let state = model.list?.states[i] ?? .waiting
        let odd = model.list.map { ($0.isDone || $0.pause != nil) && $0.compared.different.contains(i) } ?? false
        return TableRow(shares: Self.columns.map(\.share), selected: model.picked == nil ? odd : model.picked == h.id, action: answer(state) == nil ? nil : { model.picked = model.picked == h.id ? nil : h.id }) {
            TwoLines(h.name, HostsModel.shared.group(of: h) ?? "No group", size: 13.5)
            Group {
                switch state {
                case .waiting:
                    Text(model.list == nil ? (model.needsLogin(h) ? "1 login" : "Over the connection that is open") : "Not run yet").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                case .running: Text("Running…").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                case .answered(let a): Text(a.line).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Tint.text)
                case .failed(let a): Text(a.line).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Tint.red)
                }
            }
            .lineLimit(1).help(answer(state).map { $0.problem ?? $0.line } ?? "")
            Text(answer(state).map { Wording.runTook($0.took) } ?? "").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Tint.dim)
            Group {
                switch state {
                case .answered: LinkButton("Open", size: 13) { model.openSession(h) }.accessibilityLabel("Open a session on \(h.name)")
                case .failed: LinkButton("Try again", size: 13) { model.again(i) }.disabled(model.isRunning)
                default: EmptyView()
                }
            }
        }
    }

    private func answer(_ s: RunList.State) -> RunAnswer? {
        switch s {
        case .answered(let a), .failed(let a): return a
        default: return nil
        }
    }
}

private struct RunDetails: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = RunManyModel.shared

    var body: some View {
        let names = model.servers.map(\.name)
        VStack(alignment: .leading, spacing: 12) {
            if let l = model.list {
                let t = Wording.runTitle(l), calm = l.compared.different.isEmpty && l.compared.failed.isEmpty
                HStack(spacing: 10) {
                    InfoDot(glyph: calm ? .check : .alert, kind: calm ? .ok : .warn, size: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(.system(size: 16, weight: .bold))
                        if !t.text.isEmpty { Text(t.text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true) }
                    }
                    .lineLimit(2)
                }
            } else {
                Text("Nothing has run yet").font(.system(size: 16, weight: .bold))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let l = model.list { boxes(l, names) }
                    if let l = model.list, let id = model.picked, let i = model.servers.firstIndex(where: { $0.id == id }) { whole(l.states[i], names[i]) }
                    if model.list != nil { Rule() }
                    let c = model.cost
                    part("Before it runs", Text("You see the command, the servers and how many logins it takes. " + (c.servers == 0 ? "" : Wording.runCost(servers: c.servers, logins: c.logins, done: c.done))))
                    part("When it could change something", Text("A command with sudo, rm or reboot runs on the first server only. You look at the result, then press ") + Text("Go on with the rest").bold().foregroundColor(Tint.text) + Text("."))
                    part("When one fails", Text("It stops there and asks. It never retries by itself."))
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 8) {
                Button("Copy as text") { if let l = model.list { app.copy(Wording.runText(l, names: names), toast: "Copied all answers") } }.disabled(model.list == nil)
                Button("Save as a snippet") { model.saveAsSnippet() }.disabled(RunList.problem(model.command) != nil)
            }
            .buttonStyle(.pill())
        }
        .detailsPanel()
    }

    @ViewBuilder private func boxes(_ l: RunList, _ names: [String]) -> some View {
        let left = l.states.filter { $0 == .waiting }.count
        switch l.pause {
        case .first?:
            InfoBox(kind: .blue) {
                bold(names[l.states.firstIndex { $0 != .waiting } ?? 0], " is done. Look at its answer, and at the server if you like.")
                goOn(left)
            }
        case .failed(let i)?:
            InfoBox {
                if case .failed = l.states[i] { bold(names[i], " didn\u{2019}t work, so it stopped there.") } else { bold(names[i], " worked now.") }
                goOn(left)
            }
        case .stopped?:
            InfoBox {
                Note("You stopped it. What was running may still run on that server.", color: Tint.text)
                if left > 0, !l.isRunning { goOn(left) }
            }
        case nil: EmptyView()
        }
        if l.isDone || l.pause != nil, let d = Wording.runDifference(l, names: names) {
            InfoBox {
                bold(d.name, d.text)
                if let i = l.compared.different.first {
                    Button { model.openSession(model.servers[i]) } label: { Tag("Open a session there", .terminal) }.buttonStyle(.pill(.primary, 28))
                }
            }
        }
    }

    private func bold(_ name: String, _ text: String) -> some View {
        (Text(name).bold() + Text(text)).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Tint.text).fixedSize(horizontal: false, vertical: true)
    }

    private func goOn(_ left: Int) -> some View {
        Button("Go on with the rest (\(left))") { model.goOn() }.buttonStyle(.pill(.primary, 28))
    }

    @ViewBuilder private func whole(_ s: RunList.State, _ name: String) -> some View {
        if case .answered(let a) = s { text(a, name) } else if case .failed(let a) = s { text(a, name) }
    }

    private func text(_ a: RunAnswer, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name + (a.code > 0 && a.code != 255 ? ", ended with code \(a.code)" : "")).font(.system(size: 12.5, weight: .semibold))
            if let p = a.problem { Note(p, color: Tint.red) }
            if let t = a.text, !t.isEmpty {
                ScrollView([.horizontal, .vertical]) {
                    Text(t).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220).padding(8)
                .background(Tint.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if a.cut { Note("There was more. Open a session to see all of it.", size: 12) }
        }
    }

    private func part(_ title: String, _ text: Text) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12.5, weight: .semibold))
            text.font(.system(size: 12.5)).lineSpacing(3).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Which servers: whole groups, or one by one.
private struct ServersSheet: View {
    @ObservedObject private var model = RunManyModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var groups: Set<String> = []
    @State private var hosts: Set<String> = []

    var body: some View {
        let hidden = HostsModel.shared.hidden
        let sections = TerminalModel.shared.hostList().sections
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Which servers?").font(.system(size: 17, weight: .bold))
                Text("A group stays a group: a host you add to it later is in it too.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(sections, id: \.title) { s in
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: tick($groups, s.title)) { Text(s.title).font(.system(size: 13, weight: .semibold)) }
                            ForEach(s.hosts.filter { !hidden.contains($0.id) || hosts.contains($0.id) }) { h in
                                Toggle(isOn: groups.contains(s.title) ? .constant(true) : tick($hosts, h.id)) {
                                    HStack(spacing: 8) {
                                        Text(h.name)
                                        Text(h.address).foregroundStyle(Tint.dim)
                                    }
                                    .font(.system(size: 13)).lineLimit(1)
                                }
                                .disabled(groups.contains(s.title)).padding(.leading, 20)
                            }
                        }
                    }
                }
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 340)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button("Done") { model.choose(groups: groups, hosts: hosts); dismiss() }.buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onAppear { groups = model.groups; hosts = model.hosts }
    }

    private func tick(_ set: Binding<Set<String>>, _ id: String) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(id) }, set: { if $0 { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) } })
    }
}
