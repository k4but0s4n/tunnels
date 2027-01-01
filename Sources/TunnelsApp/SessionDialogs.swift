import AppKit
import SwiftUI
import TunnelsCore

// Two questions asked before a server gets more than a terminal: opening one
// of its folders in VS Code or Cursor, and adding the small file that marks
// its commands. Both start only from something the person clicks.

/// What was decided for a host about its commands' marks.
@MainActor
enum HostMarks {
    private static func has(_ key: String, _ h: HostList.Host) -> Bool { (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(h.id) }
    private static func set(_ key: String, _ h: HostList.Host, _ on: Bool) {
        var all = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != h.id }
        if on { all.append(h.id) }
        // The menus and the arrows that show it are drawn again.
        Asking.shared.objectWillChange.send()
        UserDefaults.standard.set(all, forKey: key)
    }

    /// "Not on web-1".
    static func refused(_ h: HostList.Host) -> Bool { has("marksRefused", h) }
    static func setRefused(_ on: Bool, _ h: HostList.Host) { set("marksRefused", h, on) }
    /// Tunnels added them there.
    static func added(_ h: HostList.Host) -> Bool { has("marksAdded", h) }
    static func setAdded(_ on: Bool, _ h: HostList.Host) { set("marksAdded", h, on) }

    /// Over the open connection of one of the host's sessions.
    static func script(on h: HostList.Host) -> RemoteScript? {
        TerminalModel.shared.tabs.first { $0.host.id == h.id && $0.phase == .connected && $0.controlPath != nil }.flatMap { script(over: $0) }
    }

    static func script(over tab: TerminalTab) -> RemoteScript? {
        guard tab.phase == .connected, let cp = tab.controlPath else { return nil }
        let s = RemoteScript(tunnel: tab.host.server, controlPath: cp, builder: SSHCommandBuilder(controlDirectory: AppPaths.controlDirectory))
        return s.isReady ? s : nil
    }

    static func remove(from h: HostList.Host) {
        guard let s = script(on: h) else { return AppModel.shared.showToast("Open a session on \(h.name) first") }
        run(s, ShellMarks.removeCommand) { out in
            let ok = out.map(ShellMarks.removed) ?? false
            if ok {
                setAdded(false, h)
                // The shells that are open have read the file already.
                for t in TerminalModel.shared.tabs where t.host.id == h.id {
                    t.pane?.marks.stop()
                    t.watch.ended()
                }
            }
            AppModel.shared.showToast(ok ? "Removed. \(SafeText.line(h.name, limit: 60)) no longer marks commands." : "Couldn't remove it from \(h.name)")
        }
    }

    static func run(_ s: RemoteScript, _ text: String, then: @escaping @MainActor (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let out = s.run(text)
            DispatchQueue.main.async { MainActor.assumeIsolated { then(out) } }
        }
    }
}

@MainActor
final class Asking: ObservableObject {
    static let shared = Asking()

    enum Ask: Identifiable {
        case editor(RemoteEditor, HostList.Host, folder: String, shown: String, alias: String, address: String?)
        case lines(RemoteEditor, title: String, body: String, lines: [String])
        case marks(TerminalTab, RemoteScript)

        var id: String {
            switch self {
            case .editor(let e, let h, _, _, _, _): return "editor-\(e.rawValue)-\(h.id)"
            case .lines(let e, let t, _, _): return "lines-\(e.rawValue)-\(t)"
            case .marks(let t, _): return "marks-\(t.id)"
            }
        }
    }

    @Published var ask: Ask?

    /// About typing in several sessions, in the window that shows them.
    struct Together: Identifiable, Equatable {
        enum What: Equatable { case choose, paste(String, [UUID]) }
        let id = UUID()
        let layout: UUID
        let what: What
    }
    @Published var together: Together?

    /// The list of sessions to tick, for the split in front.
    func typeTogether() {
        let model = TerminalModel.shared
        guard let tab = model.active, let l = model.layout(with: tab), l.isSplit else {
            return AppModel.shared.showToast("Show two or more sessions in one view first: press Split, or drag one beside another")
        }
        together = Together(layout: l.id, what: .choose)
    }

    private func put(_ a: Ask) {
        MainNav.shared.reveal()
        ask = a
    }

    // MARK: VS Code and Cursor

    static func app(_ e: RemoteEditor) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: e.bundleID) }
    static var installed: [RemoteEditor] { RemoteEditor.allCases.filter { app($0) != nil } }

    /// The folder a session on the host is in, or its home folder, found over
    /// a connection that is open already. It never logs in for this.
    func open(_ h: HostList.Host, in e: RemoteEditor) {
        let model = TerminalModel.shared
        let tabs = model.tabs.filter { $0.host.id == h.id && $0.phase == .connected && $0.controlPath != nil }
        guard let tab = tabs.first(where: { $0.id == model.selected }) ?? tabs.first, let files = model.remoteFiles(tab) else {
            return AppModel.shared.showToast("Open a session on \(h.name) first, so Tunnels knows its folders")
        }
        let said = tab.says.folder ?? "~"
        if said.hasPrefix("/") { return open(h, folder: said, in: e) }
        DispatchQueue.global(qos: .userInitiated).async {
            let home = try? files.home().get()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let home, home.hasPrefix("/") else { return AppModel.shared.showToast("Couldn't find the folder on \(h.name)") }
                    // What the shell shows may be shortened: then, the home folder.
                    let whole = said.hasPrefix("~/") && !said.contains("…") && !said.contains("...")
                    self.open(h, folder: whole ? RemoteFiles.join(home, String(said.dropFirst(2))) : home, shown: whole ? said : "~", in: e)
                }
            }
        }
    }

    func open(_ h: HostList.Host, folder: String, shown: String? = nil, in e: RemoteEditor) {
        switch RemoteEditor.check(h.server, name: h.name, password: h.saved?.auth == .password, config: SSHConfig.load()) {
        case .ready(let alias, let address):
            guard e.url(alias: alias, folder: folder) != nil else {
                return AppModel.shared.showToast("\(e.title) can't be given that folder's name")
            }
            if isTrusted(h, e) { launch(e, h, folder: folder) } else {
                put(.editor(e, h, folder: folder, shown: shown ?? folder, alias: alias, address: address))
            }
        case .unclear:
            AppModel.shared.showToast(Wording.editorUnclear(e))
        case .missing(_, let lines, let elsewhere):
            let w = Wording.editorMissing(e, host: h.name, elsewhere: elsewhere, lines: lines != nil, password: h.saved?.auth == .password)
            put(.lines(e, title: w.title, body: w.body, lines: lines ?? []))
        case .manyKeys(let alias, let add):
            let w = Wording.editorManyKeys(e, alias: alias, lines: !add.isEmpty)
            put(.lines(e, title: w.title, body: w.body, lines: add))
        }
    }

    /// Asks the file again: it may have changed while the question was open.
    func launch(_ e: RemoteEditor, _ h: HostList.Host, folder: String) {
        guard case .ready(let alias, _) = RemoteEditor.check(h.server, name: h.name, password: h.saved?.auth == .password, config: SSHConfig.load()),
              let url = e.url(alias: alias, folder: folder), let app = Self.app(e) else {
            return AppModel.shared.showToast("Couldn't open it in \(e.title)")
        }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// "Don't ask again" is for this host at this address: one that was
    /// edited to go somewhere else asks again.
    private func key(_ h: HostList.Host, _ e: RemoteEditor) -> String {
        let hops = h.server.jumpChain.map { "\($0.user)@\($0.host):\($0.port)" }.joined(separator: ",")
        return "\(e.rawValue) \(h.id) \(h.server.user)@\(h.server.host):\(h.server.port) \(hops)"
    }
    func isTrusted(_ h: HostList.Host, _ e: RemoteEditor) -> Bool { (UserDefaults.standard.stringArray(forKey: "editorTrusted") ?? []).contains(key(h, e)) }
    func trust(_ h: HostList.Host, _ e: RemoteEditor) {
        let all = UserDefaults.standard.stringArray(forKey: "editorTrusted") ?? []
        if !all.contains(key(h, e)) { UserDefaults.standard.set(all + [key(h, e)], forKey: "editorTrusted") }
    }

    // MARK: The commands' marks

    /// After "Not on web-1", from the host's menu. It never logs in for this.
    func marks(on h: HostList.Host) {
        let tabs = TerminalModel.shared.tabs.filter { $0.host.id == h.id }
        guard let tab = tabs.first(where: { HostMarks.script(over: $0) != nil }) else {
            return AppModel.shared.showToast("Open a session on \(SafeText.line(h.name, limit: 60)) first")
        }
        marks(tab)
    }

    func marks(_ tab: TerminalTab) {
        guard let s = HostMarks.script(over: tab) else {
            return AppModel.shared.showToast("Not possible now: this session's connection can't be shared")
        }
        put(.marks(tab, s))
    }
}

/// "Open in VS Code", for the editors that are on this Mac.
struct EditorButtons: View {
    let host: HostList.Host
    /// On the server; nil: where its session is.
    var folder: String?

    var body: some View {
        ForEach(Asking.installed, id: \.self) { e in
            Button("Open in \(e.title)…") {
                if let folder { Asking.shared.open(host, folder: folder, in: e) } else { Asking.shared.open(host, in: e) }
            }
        }
    }
}

/// Takes the command marks off a host, or offers them again after "Not on
/// web-1": in the host's menu and in its sessions' menus.
struct MarkButtons: View {
    let host: HostList.Host
    @ObservedObject private var asking = Asking.shared

    var body: some View {
        if HostMarks.added(host) {
            Button("Remove the command marks") { HostMarks.remove(from: host) }
        } else if HostMarks.refused(host) {
            Button("Mark commands on \(SafeText.line(host.name, limit: 60))…") { Asking.shared.marks(on: host) }
        }
    }
}

// MARK: - The dialogs

struct AskSheet: View {
    let ask: Asking.Ask

    var body: some View {
        Group {
            switch ask {
            case .editor(let e, let h, let folder, let shown, let alias, let address): EditorAsk(first: e, host: h, folder: folder, shown: shown, alias: alias, address: address)
            case .lines(let e, let title, let text, let lines): EditorLines(editor: e, title: title, text: text, lines: lines)
            case .marks(let tab, let s): MarksAsk(host: tab.host, script: s)
            }
        }
        .foregroundStyle(Tint.text)
        .background(Tint.card)
        .tint(Tint.blue)
    }
}

/// Shows those questions in the main window (`window` nil) or in the
/// session's own.
struct TogetherSheet: ViewModifier {
    let window: UUID?
    @ObservedObject private var asking = Asking.shared
    @ObservedObject private var model = TerminalModel.shared

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { asking.together.flatMap { a in (model.ownWindows.contains(a.layout) ? a.layout : nil) == window ? a : nil } },
            set: { if $0 == nil { asking.together = nil } })) { a in
                Group {
                    switch a.what {
                    case .choose: TypeInSeveral(layout: a.layout)
                    case .paste(let text, let sessions): PasteInSeveral(text: text, sessions: sessions)
                    }
                }
                .foregroundStyle(Tint.text)
                .background(Tint.card)
                .tint(Tint.blue)
            }
    }
}

private struct TypeInSeveral: View {
    let layout: UUID
    @ObservedObject private var model = TerminalModel.shared
    @State private var picked: Set<UUID> = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let tabs = model.layout(layout)?.inReadingOrder.compactMap { model.tab($0) } ?? []
        let count = tabs.filter { picked.contains($0.id) && $0.phase == .connected }.count
        VStack(alignment: .leading, spacing: 14) {
            Text("Type in several sessions").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("Every key you press goes to all the sessions you tick, until you stop. Only sessions in this view can be ticked, so you always see what happens in each.")
                .font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(tabs) { t in
                    let on = t.phase == .connected, asks = on && model.asksForPassword(t)
                    Toggle(isOn: Binding(get: { on && picked.contains(t.id) }, set: { if $0 { picked.insert(t.id) } else { picked.remove(t.id) } })) {
                        HStack(spacing: 8) {
                            Text(t.title).font(.system(size: 13, weight: .semibold))
                            Text(on ? "\(t.host.server.user)@\(t.hostname)" : "Not connected").font(.system(size: 12)).foregroundStyle(Tint.dim)
                            if asks { Text("Asks for a password").font(.system(size: 12, weight: .medium)).foregroundStyle(Tint.amber) }
                        }
                        .lineLimit(1)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(!on)
                }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                // No key starts it: a stray Return must not.
                Button(count > 1 ? "Type in \(count) sessions" : "Tick two or more") {
                    dismiss()
                    model.typeTogether(in: layout, picked)
                }
                .buttonStyle(.pill(.primary, 32)).disabled(count < 2)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            if let t = model.together, t.layout == layout { picked = Set(t.receiving) } else if let f = model.layout(layout)?.focus { picked = [f] }
        }
    }
}

private struct PasteInSeveral: View {
    let text: String
    let sessions: [UUID]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let lines = PasteTogether.lines(text)
        VStack(alignment: .leading, spacing: 14) {
            Text(Wording.pasteAsk(lines: lines, sessions: sessions.count)).font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("Each line can run as soon as it is pasted, on \(Wording.sessionNames(sessions.compactMap { TerminalModel.shared.tab($0)?.title })).")
                .font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            if lines > 12 {
                ScrollView { CodeLines(text: PasteTogether.shown(text)) }.frame(height: 240).codeBox()
            } else {
                CodeLines(text: PasteTogether.shown(text)).codeBox()
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                Button("Paste in \(sessions.count) sessions") {
                    dismiss()
                    TerminalModel.shared.pasteConfirmed(text, into: sessions)
                }
                .buttonStyle(.pill(.primary, 32))
            }
        }
        .padding(22)
        .frame(width: 470)
    }
}

/// Lines of a file, as they are.
private struct CodeLines: View {
    let text: String
    var body: some View {
        Text(verbatim: text).font(.system(size: 12, design: .monospaced)).lineSpacing(3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
    }
}

private extension View {
    func codeBox() -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return background(Tint.window, in: shape).overlay(shape.strokeBorder(Tint.line))
    }
}

private struct EditorAsk: View {
    @State var editor: RemoteEditor
    let host: HostList.Host
    let folder: String, shown: String, alias: String, address: String?
    @State private var remember = false
    @Environment(\.dismiss) private var dismiss

    init(first: RemoteEditor, host: HostList.Host, folder: String, shown: String, alias: String, address: String?) {
        _editor = State(initialValue: first)
        self.host = host
        self.folder = folder
        self.shown = shown
        self.alias = alias
        self.address = address
    }

    var body: some View {
        let trust = Wording.editorTrust(editor, host: host.name), logins = Wording.editorLogins(editor, alias: alias, address: address, postQuantum: EncryptionRules.load().requires(host.server))
        VStack(alignment: .leading, spacing: 14) {
            Text(Wording.editorAsk(editor, folder: shown, host: host.name)).font(.system(size: 17, weight: .bold))
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            point(.shield, trust.title, trust.body)
            point(.key, logins.title, logins.body)
            Toggle("Don't ask again for \(SafeText.line(host.name, limit: 60))", isOn: $remember).toggleStyle(.checkbox).font(.system(size: 13))
            HStack(spacing: 8) {
                if let other = Asking.installed.first(where: { $0 != editor }) {
                    Button("Use \(other.title) instead") { editor = other }.buttonStyle(.pill(.ghost, 32))
                }
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                // No key opens it: a stray Return must not.
                Button("Open in \(editor.title)") {
                    if remember { Asking.shared.trust(host, editor) }
                    dismiss()
                    Asking.shared.launch(editor, host, folder: folder)
                }
                .buttonStyle(.pill(.primary, 32))
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    private func point(_ g: Glyph, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(g, 17).foregroundStyle(Tint.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineSpacing(1.5)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct EditorLines: View {
    let editor: RemoteEditor
    let title: String, text: String
    let lines: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 15, weight: .bold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            if !lines.isEmpty { CodeLines(text: lines.joined(separator: "\n")).codeBox() }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Close") { dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                if !lines.isEmpty {
                    Button { AppModel.shared.copy(lines.joined(separator: "\n") + "\n", toast: "Copied the lines"); dismiss() } label: { Tag("Copy the lines", .copy) }
                        .buttonStyle(.pill(.primary))
                }
            }
        }
        .padding(22)
        .frame(width: 430)
    }
}

private struct MarksAsk: View {
    let host: HostList.Host
    let script: RemoteScript
    private enum Step: Equatable { case looking, ask(ShellMarks.Shell), other, noAnswer }
    @State private var step = Step.looking
    @State private var showsFile = false
    @State private var adding = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private var name: String { SafeText.line(host.name, limit: 60) }
    private var asks: Bool { if case .ask = step { return true }; return false }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Wording.marksAsk(host: host.name)).font(.system(size: 17, weight: .bold))
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            switch step {
            case .looking:
                HStack(spacing: 8) { ProgressView().controlSize(.small); words("Looking at which shell \(name) uses…") }
                HStack { Spacer(); close("Cancel") }
            case .other:
                words("Tunnels can add this to bash and zsh. The shell on \(name) is another one. fish 4 marks its commands by itself.")
                HStack { Spacer(); close("Close") }
            case .noAnswer:
                words("\(name) didn't answer over this session's connection. Nothing was changed there.")
                HStack { Spacer(); close("Close") }
            case .ask(let shell): question(shell)
            }
        }
        .padding(22)
        .frame(width: asks ? 540 : 440)
        .onAppear {
            HostMarks.run(script, ShellMarks.askCommand) { out in
                switch out.map(ShellMarks.answer) {
                case .done(let s): step = .ask(s)
                case .otherShell: step = .other
                case .failed, nil: step = .noAnswer
                }
            }
        }
    }

    @ViewBuilder private func question(_ shell: ShellMarks.Shell) -> some View {
        words(Wording.marksBody(host: host.name, shell))
        if showsFile {
            ScrollView { CodeLines(text: "# \(shell.file)\n" + ShellMarks.script(shell)) }.frame(height: 260).codeBox()
        } else {
            CodeLines(text: "# \(shell.rc), at the end\n\(shell.line)").codeBox()
        }
        HStack(alignment: .top, spacing: 10) {
            Icon(.info, 15)
            Text(Wording.marksNote(shell)).font(.system(size: 12.5)).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Tint.dim)
        if let problem { Text(problem).font(.system(size: 12.5)).foregroundStyle(Tint.red).fixedSize(horizontal: false, vertical: true) }
        HStack(spacing: 8) {
            Button(showsFile ? "See the line" : "See the file") { showsFile.toggle() }.buttonStyle(.pill(.ghost, 32))
            Spacer(minLength: 0)
            if adding { ProgressView().controlSize(.small) }
            Button("Not on \(name)") { HostMarks.setRefused(true, host); dismiss() }.buttonStyle(.pill(.soft, 32))
            Button("Add it") { add() }.buttonStyle(.pill(.primary, 32)).disabled(adding)
        }
        // esc closes it and decides nothing.
        .background { Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }

    private func add() {
        adding = true
        problem = nil
        HostMarks.run(script, ShellMarks.addCommand) { out in
            adding = false
            guard case .done = out.map(ShellMarks.answer) ?? .failed else {
                problem = "It couldn't be added. Check on \(name) that you can write to your home folder."
                return
            }
            HostMarks.setAdded(true, host)
            HostMarks.setRefused(false, host)
            dismiss()
            AppModel.shared.showToast("Added. It works from the next session on \(name).")
        }
    }

    private func words(_ s: String) -> some View {
        Text(s).font(.system(size: 13)).foregroundStyle(Tint.dim).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

    private func close(_ title: String) -> some View {
        Button(title) { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
    }
}
