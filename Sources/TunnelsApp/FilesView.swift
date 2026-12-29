import AppKit
import SwiftUI
import TunnelsCore
import UniformTypeIdentifiers

// The files of a session, in a panel beside its terminal. Everything goes over
// the session's own connection with sftp, so browsing never logs in again.
// What it does is FileSession's; this draws it.

@MainActor
final class FilesModel: ObservableObject {
    private(set) var tab: TerminalTab
    let session: FileSession

    init(tab: TerminalTab) {
        self.tab = tab
        session = FileSession(server: tab.title, user: tab.host.server.user, computer: "this Mac") { f in DispatchQueue.main.async(execute: f) }
        session.onChange = { [weak self] in MainActor.assumeIsolated { self?.objectWillChange.send() } }
        session.tell = { s in MainActor.assumeIsolated { AppModel.shared.showToast(s) } }
        session.terminalFolder = { [weak self] in MainActor.assumeIsolated { self?.tab.says.folder } }
    }

    /// Over the session's connection, once it has one.
    func connect() { if let f = TerminalModel.shared.remoteFiles(tab) { session.connected(f) } }

    /// The session was opened again, in the same place.
    func move(to fresh: TerminalTab) {
        session.ended()
        tab = fresh
    }

    // MARK: What needs the Mac

    /// Always a text editor, never the Mac's default app for the file: that
    /// would run a script the server calls "notes.command".
    func edit(_ f: RemoteFile) {
        guard let editor = Self.editor() else { return AppModel.shared.showToast("No text editor was found on this Mac. Download the file instead.") }
        let name = FileManager.default.displayName(atPath: editor.path).replacingOccurrences(of: ".app", with: "")
        session.edit(f, app: name) { copy in
            NSWorkspace.shared.open([copy], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    static func editor() -> URL? {
        for id in ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.sublimetext.4",
                   "com.apple.TextEdit"] {
            if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return u }
        }
        return nil
    }

    /// A folder opens; a file opens in the editor.
    func open(_ f: RemoteFile) {
        session.open(f) { [weak self] in
            MainActor.assumeIsolated { if let self, self.session.canEdit(f) { self.edit(f) } }
        }
    }

    func download(_ f: RemoteFile) {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        session.download(f, to: folder)
    }

    func downloadTo(_ f: RemoteFile) {
        if f.isDirectory {
            let p = NSOpenPanel()
            (p.canChooseFiles, p.canChooseDirectories, p.canCreateDirectories, p.prompt) = (false, true, true, "Download Here")
            if p.runModal() == .OK, let u = p.url { session.download(f, to: u) }
        } else {
            let p = NSSavePanel()
            p.nameFieldStringValue = f.name
            if p.runModal() == .OK, let u = p.url { session.download(f, as: u) }
        }
    }

    func pickUpload() {
        let p = NSOpenPanel()
        (p.allowsMultipleSelection, p.canChooseDirectories, p.prompt) = (true, true, "Upload")
        if p.runModal() == .OK { session.upload(p.urls) }
    }

    func copyPath(_ f: RemoteFile) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(session.whole(f), forType: .string)
        AppModel.shared.showToast("Copied \(session.whole(f))")
    }

    /// Only the path, as one word for the shell: nothing runs.
    func typePath(_ f: RemoteFile) {
        guard let v = tab.pane else { return }
        v.sendAlone(shellQuote(session.whole(f)) + " ")
        v.window?.makeFirstResponder(v)
    }
}

// MARK: - Beside the terminals

/// The sessions of a view, and the files of one of them beside them.
struct SessionWithFiles: View {
    let layout: PaneLayout
    @ObservedObject private var model = TerminalModel.shared

    var body: some View {
        if let tab = model.filesTab(in: layout) {
            GeometryReader { g in
                // Without room for both, Files is over the terminal.
                let covers = g.size.width < 760
                HStack(spacing: 0) {
                    if !covers { SessionPanes(layout: layout) }
                    FilesPanel(tab: tab, model: model.files(tab), covers: covers).id(ObjectIdentifier(model.files(tab)))
                        .frame(width: covers ? nil : 436)
                        .frame(maxHeight: .infinity)
                        .padding(EdgeInsets(top: 10, leading: covers ? 10 : 0, bottom: 10, trailing: 10))
                }
            }
        } else {
            SessionPanes(layout: layout)
        }
    }
}

private struct FilesPanel: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject var model: FilesModel
    let covers: Bool
    @State private var typed = ""
    @State private var naming: Naming?
    /// Where files dragged over the panel would go: a folder in the list, or
    /// "" for the open one.
    @State private var over: String?
    @State private var dragged = 0
    /// How often the list lost more files at once than a small window shows.
    @State private var shrinks = 0
    @FocusState private var listed: Bool

    private var files: FileSession { model.session }

    /// A new folder's name, or a file's next one.
    private struct Naming { var file: RemoteFile?; var name = "" }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: 0) {
            head
            pathRow
            Rule()
            content
            foot
        }
        .background(Tint.card, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Tint.line))
        .overlay {
            if over != nil {
                RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Tint.blue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(4).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], delegate: FilesDrop(folder: "", over: $over, count: $dragged, files: files))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Files on \(tab.title)")
        .onAppear { typed = files.path }
        .onChange(of: files.path) { _, p in typed = p }
        .sheet(isPresented: Binding(get: { files.ask != nil }, set: { if !$0 { files.cancel() } })) {
            if let a = files.ask { FilesAsk(ask: a, files: files).id("\(a)") }
        }
        .alert(naming?.file == nil ? "New folder" : "Rename \(naming?.file?.name ?? "")",
               isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: Binding(get: { naming?.name ?? "" }, set: { naming?.name = $0 }))
            Button(naming?.file == nil ? "Create" : "Rename") {
                guard let n = naming, !n.name.isEmpty, n.name != n.file?.name else { return }
                if let f = n.file { files.rename(f, to: n.name) } else { files.newFolder(n.name) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Its bar

    private var head: some View {
        HStack(spacing: 7) {
            if covers {
                Button { TerminalModel.shared.closeFiles(tab) } label: { Icon(.back, 15) }
                    .buttonStyle(.round(.ghost, 30)).help("Back to the terminal").accessibilityLabel("Back to the terminal")
            } else {
                Icon(.files, 17).foregroundStyle(Tint.blueText)
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("Files").font(.system(size: 14.5, weight: .bold)).foregroundStyle(Tint.text).fixedSize()
                Text("on \(tab.title)").font(.system(size: 13)).foregroundStyle(Tint.dim).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Button { naming = Naming() } label: { Icon(.newFolder, 15) }
                .buttonStyle(.round(.soft, 30)).help("New folder").accessibilityLabel("New folder").disabled(!ready)
            Button { model.pickUpload() } label: { Tag("Upload", .upload) }
                .buttonStyle(.pill(.primary, 30)).help("Upload files or folders to this folder").disabled(!ready)
            if !covers {
                Button { TerminalModel.shared.closeFiles(tab) } label: { Icon(.close, 15) }
                    .buttonStyle(.round(.ghost, 30)).help("Close Files (⌘4)").accessibilityLabel("Close Files")
            }
        }
        .padding(.leading, covers ? 8 : 14).padding(.trailing, 8)
        .frame(height: 46)
    }

    private var ready: Bool { files.isConnected && !files.path.isEmpty }

    private var pathRow: some View {
        HStack(spacing: 4) {
            Button { files.up() } label: { Icon(.up, 15) }
                .disabled(!ready || files.path == "/").help("Up one folder (⌘↑)").accessibilityLabel("Up one folder")
            TextField("", text: $typed)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: .monospaced))
                .padding(.horizontal, 10).frame(height: 28)
                .background(Tint.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onSubmit { let p = typed.trimmingCharacters(in: .whitespaces); if p.hasPrefix("/") { files.open(p) } else { typed = files.path } }
                .disabled(!ready)
                .accessibilityLabel("Folder")
            Button { files.goToTerminalFolder() } label: { Icon(.here, 15) }
                .disabled(!ready).help("Go to the terminal's folder").accessibilityLabel("Go to the terminal's folder")
            Button { files.reload() } label: {
                if files.isReading { ProgressView().controlSize(.small).scaleEffect(0.8) } else { Icon(.retry, 15) }
            }
            .disabled(!files.isConnected || files.isReading).help("Read the folder again").accessibilityLabel("Read the folder again")
        }
        .buttonStyle(.round(.ghost, 28))
        .padding(EdgeInsets(top: 0, leading: 8, bottom: 9, trailing: 10))
    }

    // MARK: The list

    @ViewBuilder private var content: some View {
        if files.path.isEmpty, files.problem == nil {
            nothing
        } else {
            if !files.isConnected, !files.path.isEmpty { note(Wording.filesOldList) } else if let p = files.problem { note(p) }
            listHead
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(files.items) { f in
                            FileRow(file: f, editing: files.editing[files.whole(f)] != nil, picked: files.selected == f.name || over == f.name, last: f.name == files.items.last?.name)
                                .contentShape(Rectangle())
                                .gesture(TapGesture(count: 2).onEnded { files.selected = f.name; model.open(f) })
                                .simultaneousGesture(TapGesture().onEnded { files.selected = f.name; listed = true })
                                .contextMenu { menu(f) }
                                .modifier(DropOnFolder(file: f, over: $over, count: $dragged, files: files))
                                .accessibilityAction { model.open(f) }
                        }
                        if files.items.isEmpty, !files.isReading, files.problem == nil {
                            Text(Wording.filesEmpty).font(.system(size: 13)).foregroundStyle(Tint.dim).padding(24)
                        }
                    }
                }
                // Each folder's list starts at its top. Kept from the end of a
                // long one in a tall window, a short one showed no rows at all.
                // The same goes for a folder that lost many files at once.
                .id("\(shrinks) \(files.path)")
                .onChange(of: files.items.count) { was, now in if was - now > 10 { shrinks += 1 } }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .contextMenu { Button("New folder…") { naming = Naming() }.disabled(!ready) }
                .focusable()
                .focusEffectDisabled()
                .focused($listed)
                .onKeyPress(phases: [.down, .repeat]) { key($0, reader) }
            }
        }
    }

    @ViewBuilder private var nothing: some View {
        switch tab.phase {
        case .connected where tab.controlPath == nil:
            EmptyNote(glyph: .files, title: "No files over this session", text: Wording.filesNoSharing) { EmptyView() }
        case .connecting, .connected:
            EmptyNote(glyph: .files, title: tab.phase == .connected ? "Reading the folder…" : "Connecting to \(tab.title)…", text: tab.phase == .connected ? "" : Wording.filesWaiting) {
                ProgressView().controlSize(.small)
            }
        case .ended, .refused:
            EmptyNote(glyph: .files, title: "Not connected", text: Wording.filesNoSession(tab.title)) {
                Button("Reconnect") { TerminalModel.shared.reconnect(tab, byHand: true) }.buttonStyle(.pill(.primary, 32))
            }
        }
    }

    private func note(_ s: String) -> some View {
        HStack(spacing: 10) {
            Icon(.warning, 18)
            Text(s).font(.system(size: 13)).foregroundStyle(Tint.text).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Tint.amber)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Tint.amberBack)
        .accessibilityElement(children: .combine)
    }

    private var listHead: some View {
        FileColumns { Text("Name") } size: { Text("Size") } date: { Text("Changed") }
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim)
            .frame(height: 30)
            .overlay(alignment: .bottom) { Rule() }
            .accessibilityHidden(true)
    }

    private func key(_ k: KeyPress, _ reader: ScrollViewProxy) -> KeyPress.Result {
        let all = files.items, at = all.firstIndex { $0.name == files.selected }
        func pick(_ i: Int) -> KeyPress.Result {
            guard all.indices.contains(i) else { return .handled }
            files.selected = all[i].name
            reader.scrollTo(all[i].id)
            return .handled
        }
        let command = k.modifiers.contains(.command)
        switch k.key {
        case .upArrow where command: files.up(); return .handled
        case .upArrow: return pick((at ?? 1) - 1)
        case .downArrow where !command: return pick((at ?? -1) + 1)
        case .home: return pick(0)
        case .end: return pick(all.count - 1)
        default: break
        }
        guard files.isConnected, let f = files.selectedFile else { return .ignored }
        switch k.key {
        case .return, .downArrow: model.open(f); return .handled
        case .delete, .deleteForward: files.delete(f); return .handled
        case "d" where command: model.download(f); return .handled
        case .escape: files.selected = nil; return .handled
        default: return .ignored
        }
    }

    @ViewBuilder private func menu(_ f: RemoteFile) -> some View {
        Group {
            if f.isDirectory {
                Button("Open") { model.open(f) }.keyboardShortcut(.return, modifiers: [])
                EditorButtons(host: tab.host, folder: files.whole(f))
            } else {
                Button("Open in editor") { model.edit(f) }.keyboardShortcut(.return, modifiers: []).disabled(!files.canEdit(f))
            }
            Button("Download") { model.download(f) }.keyboardShortcut("d")
            Button("Download to…") { model.downloadTo(f) }
            Divider()
            Button("Rename…") { naming = Naming(file: f, name: f.name) }
        }
        .disabled(!files.isConnected)
        Button("Copy path") { model.copyPath(f) }
        Button("Type path in the terminal") { model.typePath(f) }.disabled(tab.phase != .connected)
        Divider()
        Button("New folder…") { naming = Naming() }.disabled(!files.isConnected)
        Button("Delete…", role: .destructive) { files.delete(f) }.keyboardShortcut(.delete, modifiers: []).disabled(!files.isConnected)
    }

    // MARK: Under the list

    @ViewBuilder private var foot: some View {
        if let over {
            bar {
                Icon(.upload, 16).foregroundStyle(Tint.blueText)
                Text(Wording.filesLetGo(dragged, to: over.isEmpty ? (files.path as NSString).lastPathComponent : over)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
            }
        } else {
            if !files.transfers.isEmpty { TransferList(all: files.transfers, connected: files.isConnected, files: files) }
            if let f = files.selectedFile, files.isConnected {
                bar {
                    Text(f.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(f.name)
                    if !f.isDirectory { Text(Wording.fileSize(f.size)).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize() }
                    Spacer(minLength: 0)
                    if f.isDirectory {
                        Button { model.open(f) } label: { Tag("Open", .files) }.buttonStyle(.pill(.soft, 30))
                    } else {
                        Button { model.edit(f) } label: { Tag("Open in editor", .edit) }.buttonStyle(.pill(.soft, 30)).disabled(!files.canEdit(f))
                    }
                    Button { model.download(f) } label: { Tag("Download", .download) }.buttonStyle(.pill(.soft, 30)).help("Download to your Downloads folder (⌘D)")
                }
            } else if files.transfers.isEmpty, !files.path.isEmpty {
                bar {
                    if files.isChecking {
                        ProgressView().controlSize(.small)
                        Text(Wording.filesChecking)
                    } else {
                        Text(Wording.filesCount(files.items.count))
                    }
                    Spacer(minLength: 8)
                    if files.isConnected { Text(Wording.filesDropHere) }
                }
                .font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
        }
    }

    private func bar<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 6) { c() }
            .padding(.leading, 14).padding(.trailing, 12)
            .frame(minHeight: 50)
            .overlay(alignment: .top) { Rule() }
    }
}

/// Name, Size and Changed, in 54, 18 and 28 parts of the width.
private struct FileColumns<A: View, B: View, C: View>: View {
    @ViewBuilder let name: A
    @ViewBuilder let size: B
    @ViewBuilder let date: C

    var body: some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                name.padding(.horizontal, 12).frame(width: g.size.width * 0.54, alignment: .leading)
                size.padding(.horizontal, 12).frame(width: g.size.width * 0.18, alignment: .leading)
                date.padding(.leading, 12).frame(width: g.size.width * 0.28, alignment: .leading)
            }
            .lineLimit(1)
            .frame(maxHeight: .infinity)
        }
    }
}

private struct FileRow: View {
    let file: RemoteFile
    let editing: Bool
    let picked: Bool
    let last: Bool

    var body: some View {
        FileColumns {
            HStack(spacing: 8) {
                Icon(file.isDirectory ? .files : .file, 15).foregroundStyle(file.isDirectory ? Tint.blueText : Tint.dim)
                Text(file.name).font(.system(size: 13, weight: file.isDirectory ? .semibold : .medium)).foregroundStyle(Tint.text)
                    .truncationMode(.middle).help(file.name)
                if editing {
                    Text("Editing").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tint.green)
                        .padding(.horizontal, 7).padding(.vertical, 1).background(Tint.greenBack, in: Capsule()).fixedSize()
                }
            }
        } size: {
            Text(file.isDirectory ? "" : Wording.fileSize(file.size)).monospacedDigit()
        } date: {
            Text(Wording.fileDate(file.date)).monospacedDigit()
        }
        .font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        .frame(height: 33)
        .background(picked ? Tint.selected : .clear, in: Rectangle())
        .overlay(alignment: .bottom) { if !last { Rule() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(file.name + (file.isDirectory ? ", folder" : ", " + Wording.fileSize(file.size)) + (editing ? ", being edited" : ""))
        .accessibilityValue(Wording.fileDate(file.date))
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Dropping files

private struct FilesDrop: DropDelegate {
    /// A folder in the list, or "" for the one that is open.
    let folder: String
    @Binding var over: String?
    @Binding var count: Int
    let files: FileSession

    func validateDrop(info: DropInfo) -> Bool { files.isConnected && !files.path.isEmpty && info.hasItemsConforming(to: [.fileURL]) }
    func dropEntered(info: DropInfo) {
        count = info.itemProviders(for: [.fileURL]).count
        over = folder
    }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        if over != folder { dropEntered(info: info) }
        return DropProposal(operation: .copy)
    }
    func dropExited(info: DropInfo) { if over == folder { over = nil } }

    func performDrop(info: DropInfo) -> Bool {
        over = nil
        let dir = folder.isEmpty ? files.path : RemoteFiles.join(files.path, folder), files = files
        let providers = info.itemProviders(for: [.fileURL])
        let got = Got(providers.count)
        let all = DispatchGroup()
        for (i, p) in providers.enumerated() {
            all.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                got.set(i, url)
                all.leave()
            }
        }
        all.notify(queue: .main) { files.upload(got.urls, to: dir) }
        return true
    }

    /// The files in the order they were dropped, whichever loads first.
    private final class Got: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [URL?]
        init(_ n: Int) { all = Array(repeating: nil, count: n) }
        func set(_ i: Int, _ u: URL?) { lock.lock(); all[i] = u; lock.unlock() }
        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return all.compactMap { $0 } }
    }
}

private struct DropOnFolder: ViewModifier {
    let file: RemoteFile
    @Binding var over: String?
    @Binding var count: Int
    let files: FileSession

    func body(content: Content) -> some View {
        if file.isDirectory {
            content.onDrop(of: [.fileURL], delegate: FilesDrop(folder: file.name, over: $over, count: $count, files: files))
        } else { content }
    }
}

// MARK: - Uploads and downloads

/// `files` is only for what the buttons do. What shows comes as values: a
/// view whose only input is the same object isn't drawn again.
private struct TransferList: View {
    let all: [Transfer]
    let connected: Bool
    let files: FileSession

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(Wording.transfersTitle(all)).font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if all.contains(where: \.isOver) {
                    Button("Clear finished") { files.clearFinished() }.buttonStyle(.pill(.ghost, 26, padding: 10))
                }
            }
            .frame(minHeight: 26)
            let rows = VStack(spacing: 9) { ForEach(all) { TransferRow(t: $0, connected: connected, files: files) } }
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
            .frame(maxHeight: 216)
            .fixedSize(horizontal: false, vertical: all.count < 5)
        }
        .padding(EdgeInsets(top: 11, leading: 14, bottom: 13, trailing: 14))
        .background(Tint.window)
        .overlay(alignment: .top) { Rule() }
        // Nothing leaves the list from under the pointer.
        .onHover { over in files.isAtTransfers = { over } }
        .onDisappear { files.isAtTransfers = { false } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Wording.transfersTitle(all))
    }
}

private struct TransferRow: View {
    let t: Transfer
    let connected: Bool
    let files: FileSession

    private var look: (glyph: Glyph, color: Color, words: String, share: Double?) {
        let go: Glyph = t.direction == .up ? .upload : .download
        switch t.state {
        case .waiting: return (go, Tint.dim, "Waiting", nil)
        case .running(let x): return (go, Tint.blueText, x.map { "\(Int($0 * 100))%" } ?? "", x ?? 0)
        case .done(let s): return (.check, Tint.green, s, nil)
        case .stopped: return (.pause, Tint.dim, "Stopped", nil)
        case .failed(let s, _): return (.warning, Tint.red, s, nil)
        }
    }

    var body: some View {
        let l = look
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Icon(l.glyph, 16).foregroundStyle(l.color)
                VStack(spacing: 5) {
                    HStack(spacing: 8) {
                        Text(t.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle).help(t.name)
                        Spacer(minLength: 0)
                        Text(l.words).font(.system(size: 12)).monospacedDigit().foregroundStyle(t.hasFailed ? Tint.red : Tint.dim).fixedSize()
                    }
                    if let x = l.share {
                        GeometryReader { g in
                            Capsule().fill(Tint.edge).overlay(alignment: .leading) { Capsule().fill(Tint.blue).frame(width: g.size.width * x) }
                        }
                        .frame(height: 5)
                    }
                }
                .accessibilityElement(children: .combine)
                if !t.isOver {
                    Button { files.stop(t.id) } label: { Icon(.close, 13) }.buttonStyle(.round(.ghost, 26))
                        .help("Stop \(t.name)").accessibilityLabel("Stop \(t.name)")
                } else if t.canRetry {
                    Button("Try again") { files.retry(t.id) }.buttonStyle(.pill(.soft, 26, padding: 10)).disabled(!connected)
                } else if let u = t.local {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) }.buttonStyle(.pill(.soft, 26, padding: 10))
                }
            }
            .frame(minHeight: 30)
            if case .failed(_, let why?) = t.state {
                Text(why).font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.leading, 26)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - The questions

private struct FilesAsk: View {
    let ask: FileSession.Ask
    let files: FileSession

    var body: some View {
        Group {
            switch ask {
            case .files(let q): if q.isOne { OneTaken(q: q, files: files) } else { SeveralTaken(q: q, files: files) }
            case .folder(let q):
                Question(title: q.title, text: q.intro) {
                    if let n = q.next { InfoLine(text: n) }
                } buttons: {
                    Button("Cancel") { files.cancel() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(q.secondTitle) { files.answerFolder(merge: false) }.buttonStyle(.pill(q.canMerge ? .soft : .primary, 32))
                    if q.canMerge { Button(q.mergeTitle) { files.answerFolder(merge: true) }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction) }
                }
            case .delete(let q):
                Question(title: q.title, text: q.text) { EmptyView() } buttons: {
                    Spacer()
                    Button("Cancel") { files.cancel() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                    Button("Delete") { files.answerDelete() }.buttonStyle(.pill(.danger, 32))
                }
            case .edited(let q):
                Question(title: q.title, text: q.text) { EmptyView() } buttons: {
                    Spacer()
                    Button(q.keepTitle) { files.answerEdited(replace: false) }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                    Button(q.replaceTitle) { files.answerEdited(replace: true) }.buttonStyle(.pill(.danger, 32))
                }
            }
        }
        .foregroundStyle(Tint.text)
        .background(Tint.window)
        .tint(Tint.blue)
    }
}

private struct Question<Middle: View, Buttons: View>: View {
    let title: String
    let text: String
    var width: CGFloat = 520
    @ViewBuilder let middle: Middle
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 13) {
                Text(title).font(.system(size: 17, weight: .bold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text(text).font(.system(size: 13.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
                middle
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 22, leading: 24, bottom: 18, trailing: 24))
            Rule()
            HStack(spacing: 8) { buttons }.padding(.horizontal, 20).padding(.vertical, 13)
        }
        .frame(width: width)
    }
}

private struct InfoLine: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            Icon(.info, 16).foregroundStyle(Tint.dim)
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// One file: the two side by side, and the three answers as buttons.
private struct OneTaken: View {
    let q: TakenQuestion
    let files: FileSession

    var body: some View {
        let f = q.rows[0]
        Question(title: q.title, text: q.intro) {
            HStack(spacing: 10) {
                side(q.thereTitle, f.there ?? FileSide(size: 0, date: nil), q.when(f), f.isOlder)
                side(q.comingTitle, FileSide(size: f.size, date: f.date), Wording.fileDate(f.date), false)
            }
            Text(q.keepBothLine).font(.system(size: 13)).foregroundStyle(Tint.dim)
        } buttons: {
            Button("Skip") { say(.skip) }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Spacer()
            Button("Keep both") { say(.keepBoth) }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.defaultAction)
            Button("Replace") { say(.replace) }.buttonStyle(.pill(.danger, 32)).disabled(!f.canReplace)
        }
    }

    private func say(_ c: TakenChoice) {
        var r = q.rows
        r[0].choice = c
        files.answer(r)
    }

    private func side(_ title: String, _ s: FileSide, _ when: String, _ newer: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim)
            Text(s.sizeWords).font(.system(size: 14, weight: .semibold))
            Text(when).font(.system(size: 12.5, weight: newer ? .semibold : .regular)).foregroundStyle(newer ? Tint.amber : Tint.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Tint.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tint.line))
        .accessibilityElement(children: .combine)
    }
}

/// Several files, each with its own answer.
private struct SeveralTaken: View {
    @State private var q: TakenQuestion
    let files: FileSession

    init(q: TakenQuestion, files: FileSession) {
        _q = State(initialValue: q)
        self.files = files
    }

    private static let widths: [CGFloat] = [152, 156, 142, 262]

    var body: some View {
        Question(title: q.title, text: q.intro, width: 760) {
            VStack(spacing: 0) {
                row(Text("File"), Text(q.thereTitle), Text(q.comingTitle), Text("What to do"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim).frame(height: 32)
                    .overlay(alignment: .bottom) { Rule() }
                let rows = VStack(spacing: 0) {
                    ForEach($q.rows) { $f in
                        row(Text(f.path).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(f.path),
                            two(f.there?.sizeWords ?? "", q.when(f), f.isOlder),
                            two(Wording.fileSize(f.size), Wording.fileDate(f.date), false),
                            ChoicePicker(name: f.name, choice: $f.choice, canReplace: f.canReplace))
                            .frame(height: 58)
                            .overlay(alignment: .bottom) { if f.id != q.rows.last?.id { Rule() } }
                    }
                }
                if q.rows.count > 5 { ScrollView { rows }.frame(height: 58 * 5.4) } else { rows }
            }
            .whiteCard(10)
            if !q.allTitle.isEmpty {
                HStack(spacing: 8) {
                    Text(q.allTitle).font(.system(size: 13)).foregroundStyle(Tint.dim)
                    ForEach(TakenChoice.allCases, id: \.self) { c in LinkButton(c.title) { q.all(c) } }
                }
            }
            InfoLine(text: q.summary)
        } buttons: {
            Spacer()
            Button("Cancel") { files.cancel() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button(q.goTitle) { files.answer(q.rows) }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
    }

    private func row<A: View, B: View, C: View, D: View>(_ a: A, _ b: B, _ c: C, _ d: D) -> some View {
        HStack(spacing: 0) {
            a.padding(.horizontal, 14).frame(width: Self.widths[0], alignment: .leading)
            b.padding(.horizontal, 14).frame(width: Self.widths[1], alignment: .leading)
            c.padding(.horizontal, 14).frame(width: Self.widths[2], alignment: .leading)
            d.padding(.horizontal, 14).frame(width: Self.widths[3], alignment: .leading)
        }
    }

    private func two(_ a: String, _ b: String, _ hot: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(a).font(.system(size: 13))
            Text(b).font(.system(size: 12, weight: hot ? .semibold : .regular)).foregroundStyle(hot ? Tint.amber : Tint.dim).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Replace, Keep both or Skip.
private struct ChoicePicker: View {
    let name: String
    @Binding var choice: TakenChoice
    let canReplace: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(TakenChoice.allCases, id: \.self) { c in
                let on = choice == c, can = c != .replace || canReplace
                Button { choice = c } label: {
                    Text(c.title).font(.system(size: 12.5, weight: .semibold)).fixedSize()
                        .foregroundStyle(on ? .white : Tint.text)
                        .padding(.horizontal, 11).frame(height: 30)
                        .background(on ? Tint.blue : .clear, in: Capsule())
                        .contentShape(Capsule())
                        .opacity(can ? 1 : 0.4)
                }
                .buttonStyle(.plain)
                .disabled(!can)
                .accessibilityLabel("\(c.title), \(name)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Tint.well, in: Capsule())
    }
}

extension RemoteFile: Identifiable {
    public var id: String { name }
}
