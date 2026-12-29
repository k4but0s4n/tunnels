import AppKit
import SwiftUI
import TunnelsCore

/// The saved workspaces, and the picked one's details.
struct WorkspacesPage: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = WorkspacesModel.shared
    @ObservedObject private var terminal = TerminalModel.shared
    @ObservedObject private var nav = MainNav.shared

    var body: some View {
        let list = model.book.ordered
        let picked = list.first { $0.id == nav.workspace } ?? list.first
        VStack(spacing: 0) {
            PageBar("Workspaces", list.isEmpty ? "" : "\(list.count) saved") {
                Button { model.newEmpty() } label: { Tag("New workspace", .plus) }.buttonStyle(.pill(.primary))
            }
            if list.isEmpty {
                EmptyNote(glyph: .workspace, title: "A whole job in one click",
                          text: "A workspace opens its tunnels, its sessions side by side, and its folder together. It keeps names, folders and layout, never what a session printed.") {
                    Button("Save what is open now") { model.newFromOpen() }.buttonStyle(.pill(.primary, 34)).disabled(nothingOpen)
                    Button("New workspace") { model.newEmpty() }.buttonStyle(.pill(.soft, 34))
                }
            } else {
                PageBody(note: "A workspace keeps names, folders and layout. It never keeps what a session printed.") {
                    VStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, w in
                            if i > 0 { Rule() }
                            row(w, on: w.id == picked?.id)
                        }
                    }
                    .whiteCard()
                    HStack(spacing: 12) {
                        InfoDot(glyph: .workspace, kind: .blue)
                        TwoLines("Save what is open now", Wording.openNow(views: terminal.openViews(), tunnels: model.tunnelsOn.count))
                        Button("Save as a workspace…") { model.newFromOpen() }.buttonStyle(.pill()).disabled(nothingOpen)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .whiteCard()
                } details: {
                    if let w = picked { WorkspaceDetails(workspace: w).id(w.id) }
                }
            }
        }
    }

    private var nothingOpen: Bool { model.tunnelsOn.isEmpty && terminal.openViews().isEmpty }

    private func row(_ w: Workspace, on: Bool) -> some View {
        let hosts = terminal.hostList()
        let groups = w.sessions.map { s in s.find(in: hosts.all).flatMap { HostsModel.shared.group(of: $0) } }
        return HStack(spacing: 12) {
            Button { nav.workspace = w.id } label: {
                HStack(spacing: 12) {
                    MiniLayout(view: w.widest)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(w.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Tint.text)
                        Text(Wording.workspaceLine(w, groups: groups, home: NSHomeDirectory())).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                        Text(Wording.workspaceUsed(w.used, now: app.now)).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
            let open = !model.openSessions(w).isEmpty
            Button(open ? "Go to it" : "Open") { model.open(w) }.buttonStyle(.pill(on ? .primary : .soft)).accessibilityLabel(open ? "Go to \(w.name)" : "Open \(w.name)")
        }
        .padding(14)
        .background(on ? Tint.selected : .clear, in: Rectangle())
        .contextMenu { WorkspaceActions(workspace: w) }
    }
}

private struct WorkspaceActions: View {
    @ObservedObject private var model = WorkspacesModel.shared
    let workspace: Workspace
    var body: some View {
        Button(model.openSessions(workspace).isEmpty ? "Open" : "Go to it") { model.open(workspace) }
        Button("Edit…") { model.draft = workspace }
        Button("Close all of it…") { model.close(workspace) }.disabled(!model.canClose(workspace))
        Divider()
        Button("Delete…", role: .destructive) { model.delete(workspace) }
    }
}

/// How the sessions are placed.
struct MiniLayout: View {
    let view: Workspace.View?
    var body: some View {
        let ids = (view?.sessions ?? []).map(\.id)
        let at = view.flatMap { PaneLayout($0.shape, sessions: ids) }?.frames(width: 98, height: 58, gap: 4) ?? [:]
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Tint.miniEdge)
            ForEach(ids, id: \.self) { id in
                if let r = at[id] {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Tint.miniPane)
                        .frame(width: max(r.width, 0), height: max(r.height, 0))
                        .offset(x: 5 + r.x, y: 5 + r.y)
                }
            }
            if ids.isEmpty { Icon(.tunnel, 22).foregroundStyle(Tint.dim).frame(width: 108, height: 68) }
        }
        .frame(width: 108, height: 68)
        .accessibilityHidden(true)
    }
}

private struct WorkspaceDetails: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = WorkspacesModel.shared
    @ObservedObject private var terminal = TerminalModel.shared
    @ObservedObject private var hotkey = PanelHotkey.shared
    let workspace: Workspace

    var body: some View {
        let w = workspace, plan = model.plan(w), cost = Wording.openCost(plan)
        let open = !model.openSessions(w).isEmpty
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(w.name).font(.system(size: 16, weight: .bold))
                    Text(shortcut).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More for \(w.name)", size: 30) { WorkspaceActions(workspace: w) }
            }
            Button { model.open(w, seen: true) } label: { Tag(open ? "Go to it" : "Open workspace", .workspace) }.buttonStyle(.pill(.primary, 30, wide: true))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !w.tunnels.isEmpty {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("Tunnels").font(.system(size: 12.5, weight: .semibold))
                            ForEach(w.tunnels) { tunnel($0) }
                        }
                        Rule()
                    }
                    if !w.sessions.isEmpty {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("Sessions").font(.system(size: 12.5, weight: .semibold))
                            ForEach(w.sessions) { session($0) }
                            if w.sessions.contains(where: { $0.command != nil }) {
                                Note("Each command waits at its prompt. It runs when you press Return.", size: 12)
                            }
                        }
                        Rule()
                    }
                    InfoBox(kind: cost.good ? .ok : .warn) {
                        HStack(spacing: 8) {
                            Icon(cost.good ? .shield : .key, 16).foregroundStyle(cost.good ? Tint.green : Tint.amber)
                            Text(cost.title).font(.system(size: 13, weight: .semibold))
                        }
                        Note(cost.body, color: Tint.text)
                    }
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 8) {
                Button("Edit") { model.draft = w }
                Spacer(minLength: 0)
                Button("Close all of it") { model.close(w) }.disabled(!model.canClose(w))
            }
            .buttonStyle(.pill())
        }
        .detailsPanel()
    }

    private var shortcut: String {
        guard let k = workspace.key else { return "No shortcut" }
        return hotkey.workspacesTaken.contains(k) ? "⌃⌥\(k) is taken by another app" : "⌃⌥\(k) from any app"
    }

    private func tunnel(_ m: Workspace.Member) -> some View {
        let t = app.tunnels.first { $0.id == m.id }
        let state = app.state(m.id)
        let word: (String, Color) = t == nil ? ("Deleted", Tint.amber) : state.isUp ? ("Already up", Tint.green) : t?.paused == true ? ("Starts", Tint.dim) : state.isFailed ? ("Stopped", Tint.red) : ("Connecting", Tint.amber)
        let place = t?.forwards.first.map { $0.kind == .remote ? "On the server, port \($0.listenPort)" : "localhost:\($0.listenPort)" } ?? ""
        return line(.tunnel, t?.name ?? m.name, place, word.0, word.1, strong: word.1 != Tint.dim)
    }

    private func session(_ s: Workspace.Session) -> some View {
        let h = s.find(in: terminal.hostList().all)
        let kept = h.map { terminal.reattach(for: $0) } ?? .off
        let right = h == nil ? "Deleted" : kept != .off ? "Kept in \(kept.rawValue)" : s.command ?? ""
        return line(.terminal, h?.name ?? s.name, s.folder ?? "~", right, h == nil ? Tint.amber : Tint.dim, strong: h == nil)
    }

    private func line(_ g: Glyph, _ title: String, _ under: String, _ right: String, _ color: Color, strong: Bool) -> some View {
        HStack(spacing: 10) {
            Icon(g, 16).foregroundStyle(Tint.dim)
            TwoLines(title, under, size: 13, sub: 12)
            Text(right).font(.system(size: 12, weight: strong ? .semibold : .regular)).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: 130, alignment: .trailing).fixedSize(horizontal: true, vertical: false).help(right)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - The sheets

struct WorkspaceSheets: ViewModifier {
    @ObservedObject private var model = WorkspacesModel.shared
    func body(content: Content) -> some View {
        content
            .sheet(item: $model.draft) { w in WorkspaceSheet(draft: w).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) }
            // Only an answer closes it: a click beside it is none.
            .sheet(isPresented: Binding(get: { model.pickUp != nil }, set: { if !$0 { model.pickUp = nil } })) {
                if let l = model.pickUp { PickUpSheet(last: l).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue).interactiveDismissDisabled() }
            }
            .onAppear { DispatchQueue.main.async { MainActor.assumeIsolated { WorkspacesModel.shared.windowOpened() } } }
    }
}

/// "Pick up where you left off?"
private struct PickUpSheet: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = WorkspacesModel.shared
    let last: LastSessions
    @State private var always = false

    var body: some View {
        let sessions = last.views.flatMap(\.sessions), plan = model.plan(last)
        let back = plan.ways.filter { $0 != .gone }.count
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                MiniLayout(view: last.views.max { $0.sessions.count < $1.sessions.count })
                VStack(alignment: .leading, spacing: 3) {
                    Text("Pick up where you left off?").font(.system(size: 17, weight: .bold))
                    Note(Wording.closedWith(last, now: app.now), size: 13)
                }
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(zip(sessions, plan.ways).enumerated()), id: \.element.0.id) { i, x in
                        if i > 0 { Rule() }
                        HStack(spacing: 12) {
                            Icon(.terminal, 16).foregroundStyle(Tint.dim)
                            TwoLines(x.0.name, x.0.folder ?? "~")
                            Text(word(x.1)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(x.1 == .gone ? Tint.dim : x.1 == .login ? Tint.amber : Tint.green)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .accessibilityElement(children: .combine)
                    }
                }
                .whiteCard()
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(CGFloat(sessions.count) * 52.5, 315))
            Note("A session kept in tmux or zellij goes on where it was. The others start a new shell in the same folder.")
            HStack(spacing: 8) {
                Toggle("Always do this", isOn: $always).toggleStyle(.checkbox).font(.system(size: 13))
                Spacer(minLength: 8)
                Button("Start empty") {
                    if always { model.choice = .startEmpty }
                    model.startEmpty()
                }
                .buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button("Bring back \(back)") {
                    if always { model.choice = .bringBack }
                    model.bringBack(last)
                }
                .buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction).disabled(back == 0)
            }
        }
        .padding(26)
        .frame(width: 560)
    }

    private func word(_ w: OpenPlan.Way) -> String {
        switch w {
        case .tunnel: return "Over its tunnel"
        case .session: return "Over the same login"
        case .login: return "1 login"
        case .gone: return "Not in your hosts"
        }
    }
}

/// A new workspace, or one to change.
private struct WorkspaceSheet: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = WorkspacesModel.shared
    @Environment(\.dismiss) private var dismiss
    @State var draft: Workspace
    @State private var problem: String?

    private var isNew: Bool { !model.book.list.contains { $0.id == draft.id } }

    var body: some View {
        let hosts = TerminalModel.shared.hostList().all
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isNew ? "New workspace" : "Edit \(model.book.list.first { $0.id == draft.id }?.name ?? "")").font(.system(size: 17, weight: .bold))
                Text("Its tunnels, sessions and folder open together.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            line("Name") { TextField("Acme web", text: $draft.name) }
            line("Shortcut") {
                PickMenu(draft.key.map { "⌃⌥\($0)" } ?? "None") {
                    Button("None") { draft.key = nil }
                    ForEach(1...9, id: \.self) { k in
                        let other = model.book.list.first { $0.key == k && $0.id != draft.id }
                        Button("⌃⌥\(k)" + (other.map { ", now \($0.name)" } ?? "")) { draft.key = k }
                    }
                }
            }
            line("Folder") {
                HStack(spacing: 8) {
                    Text(draft.folder.map { Wording.shortFolder($0, home: NSHomeDirectory()) } ?? "None").lineLimit(1).truncationMode(.middle)
                    Button("Choose…", action: chooseFolder).buttonStyle(.pill(.soft, 26))
                    if draft.folder != nil { LinkButton("Take it off", size: 13) { draft.folder = nil } }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    tunnels
                    sessions(hosts)
                }
            }
            .frame(height: 300)
            Note("A command waits at its prompt until you press Return. Don\u{2019}t put a password in one.")
            if let problem { Text(problem).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.red).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button("Save") { problem = model.save(draft); if problem == nil { dismiss() } }.buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .font(.system(size: 13))
        .padding(24)
        .frame(width: 720)
    }

    private var tunnels: some View {
        let all = app.tunnels.filter(WorkspacesModel.fits)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tunnels").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                PickMenu("Add a tunnel") {
                    ForEach(all.filter { t in !draft.tunnels.contains { $0.id == t.id } }) { t in Button(t.name) { draft.tunnels.append(.init(id: t.id, name: t.name)) } }
                }
            }
            if draft.tunnels.isEmpty { Text("None").foregroundStyle(Tint.dim) }
            ForEach(draft.tunnels) { m in
                HStack(spacing: 10) {
                    Icon(.tunnel, 16).foregroundStyle(Tint.dim)
                    Text(all.first { $0.id == m.id }?.name ?? m.name + ", deleted").lineLimit(1)
                    Spacer()
                    Button { draft.tunnels.removeAll { $0.id == m.id } } label: { Icon(.close, 13) }.buttonStyle(.round(.ghost, 24)).accessibilityLabel("Take \(m.name) out")
                }
            }
        }
    }

    private func sessions(_ hosts: [HostList.Host]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sessions").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                PickMenu("Add a session") { ForEach(hosts) { h in Button(h.name) { draft.add(.init(h)) } } }
                    .disabled(draft.sessions.count >= Workspace.mostSessions)
            }
            if draft.sessions.isEmpty { Text("None").foregroundStyle(Tint.dim) }
            ForEach(draft.sessions) { s in
                HStack(spacing: 8) {
                    Icon(.terminal, 16).foregroundStyle(Tint.dim)
                    Text(s.name).lineLimit(1).frame(width: 150, alignment: .leading)
                    TextField("Folder: ~", text: text(s.id, \.folder)).frame(width: 180).accessibilityLabel("Folder on \(s.name)")
                    TextField("Command that waits, if any", text: text(s.id, \.command)).font(.system(size: 12, design: .monospaced)).accessibilityLabel("Command on \(s.name)")
                    Button { draft.remove(session: s.id) } label: { Icon(.close, 13) }.buttonStyle(.round(.ghost, 24)).accessibilityLabel("Take \(s.name) out")
                }
            }
        }
    }

    private func text(_ id: UUID, _ key: WritableKeyPath<Workspace.Session, String?>) -> Binding<String> {
        Binding(get: { draft.sessions.first { $0.id == id }?[keyPath: key] ?? "" }, set: { new in
            for v in draft.views.indices {
                if let i = draft.views[v].sessions.firstIndex(where: { $0.id == id }) { draft.views[v].sessions[i][keyPath: key] = new.isEmpty ? nil : new }
            }
        })
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Choose"
        if p.runModal() == .OK, let u = p.url { draft.folder = u.path }
    }

    private func line<C: View>(_ name: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(name).foregroundStyle(Tint.dim).frame(width: 72, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }
}
