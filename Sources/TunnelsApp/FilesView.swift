import AppKit
import SwiftUI
import TunnelsCore
import UniformTypeIdentifiers

// Remote files of a session. Everything goes over the session's own
// connection with sftp, so browsing never logs in again.

@MainActor
final class FilesModel: ObservableObject {
    let tab: TerminalTab
    let files: RemoteFiles
    @Published var path = ""
    @Published var items: [RemoteFile] = []
    @Published var busy: String?
    @Published var problem: String?
    @Published var editing: [String: String] = [:]   // remote path → app name
    private var watchers: [String: DispatchSourceFileSystemObject] = [:]
    private let work = DispatchQueue(label: "files")

    init?(tab: TerminalTab) {
        guard let cp = tab.controlPath else { return nil }
        self.tab = tab
        files = RemoteFiles(tunnel: tab.host.server, controlPath: cp,
                            builder: SSHCommandBuilder(controlDirectory: AppPaths.controlDirectory))
    }

    private func background<T>(_ label: String?, _ job: @escaping @Sendable () -> Result<T, RemoteFiles.Failure>,
                               then: @escaping (T) -> Void) {
        busy = label
        problem = nil
        work.async {
            let r = job()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = nil
                    switch r {
                    case .success(let v): then(v)
                    case .failure(let e): self.problem = e.description
                    }
                }
            }
        }
    }

    func start() {
        let f = files
        background(nil, { f.home() }) { self.open($0) }
    }

    func open(_ dir: String) {
        let f = files
        background(nil, { f.list(dir) }) { list in
            self.path = dir
            self.items = list
        }
    }

    func upload(_ urls: [URL]) {
        let f = files, dir = path
        for u in urls {
            background("Uploading \(u.lastPathComponent)…", { f.upload(u, to: dir) }) { self.open(dir) }
        }
    }

    func newFolder(_ name: String) {
        let f = files, dir = path
        let target = RemoteFiles.join(dir, name)
        background(nil, { f.makeFolder(target) }) { self.open(dir) }
    }

    func download(_ item: RemoteFile) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.name
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let f = files, remote = RemoteFiles.join(path, item.name)
        background("Downloading \(item.name)…", { f.download(remote, to: dest) }) { _ in
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        }
    }

    /// Opens a copy in the person's editor; each save goes back to the
    /// server, unless the server's copy changed since (then it asks).
    func edit(_ item: RemoteFile) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-edit-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let local = RemoteFiles.localCopy(of: item.name, in: dir) else {
            problem = "Tunnels can't open a file with that name."
            return
        }
        // Always a text editor, never the Mac's default app for the file:
        // that would run a script the server calls "notes.command".
        guard let editor = Self.editor() else { problem = "No text editor was found on this Mac. Download the file instead."; return }
        let f = files, remote = RemoteFiles.join(path, item.name)
        background("Opening \(item.name)…", {
            f.download(remote, to: local).flatMap {
                EditCopy.makeEditable(local) ? .success(()) : .failure(.failed("The downloaded copy can't be opened safely."))
            }
        }) { _ in
            NSWorkspace.shared.open([local], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
            self.editing[remote] = FileManager.default.displayName(atPath: editor.path).replacingOccurrences(of: ".app", with: "")
            self.watch(local, remote: remote, expected: item)
        }
    }

    static func editor() -> URL? {
        for id in ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.sublimetext.4",
                   "com.apple.TextEdit"] {
            if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return u }
        }
        return nil
    }

    private func watch(_ local: URL, remote: String, expected: RemoteFile) {
        let fd = Darwin.open(local.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        var last = expected
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Editors often save by replacing the file: watch the new one.
                if src.data.contains(.rename) || src.data.contains(.delete) {
                    src.cancel()
                    self.watchers[remote] = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        MainActor.assumeIsolated { self.watch(local, remote: remote, expected: last) }
                    }
                }
                self.saveBack(local, remote: remote, expected: last) { updated in if let updated { last = updated } }
            }
        }
        src.setCancelHandler { close(fd) }
        watchers[remote]?.cancel()
        watchers[remote] = src
        src.resume()
    }

    private func saveBack(_ local: URL, remote: String, expected: RemoteFile, force: Bool = false,
                          done: @escaping (RemoteFile?) -> Void) {
        let f = files
        background("Saving \((remote as NSString).lastPathComponent) to the server…", {
            f.uploadEdited(local, to: remote, expected: expected, force: force).flatMap { wrote in
                wrote ? f.stat(remote).map { ($0, true) } : .success((nil, false))
            }
        }) { result in
            let (now, wrote) = result
            if wrote { done(now); return }
            let alert = NSAlert()
            alert.messageText = "\((remote as NSString).lastPathComponent) changed on the server"
            alert.informativeText = "Someone (or something) changed it since you opened it. Replace the server's copy with yours?"
            alert.addButton(withTitle: "Keep the server's copy")
            alert.addButton(withTitle: "Replace it")
            if alert.runModal() == .alertSecondButtonReturn {
                self.saveBack(local, remote: remote, expected: expected, force: true, done: done)
            }
        }
    }

    func stopWatching() {
        for w in watchers.values { w.cancel() }
        watchers = [:]
    }
}

struct FilesView<Servers: View>: View {
    @ObservedObject var model: FilesModel
    /// Picks another server, in the page's title bar.
    @ViewBuilder let servers: Servers
    @State private var selection: String?
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            PageBar("Files", model.tab.host.name) {
                servers
                Button("New folder") { newFolder = true }.buttonStyle(.pill(.soft, 32))
                Button { pickUpload() } label: { Tag("Upload", .plus) }.buttonStyle(.pill(.primary, 32))
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Button { model.open(RemoteFiles.parent(model.path)) } label: { Icon(.back, 15) }
                        .buttonStyle(.round(.soft, 28))
                        .disabled(model.path == "/" || model.path.isEmpty)
                        .help("Up one folder")
                        .accessibilityLabel("Up one folder")
                    Text(model.path).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.head)
                    Spacer()
                    Button { model.open(model.path) } label: { Icon(.retry, 15) }
                        .buttonStyle(.round(.ghost, 28)).disabled(model.path.isEmpty).help("Read the folder again").accessibilityLabel("Read the folder again")
                }
                table
                status
            }
            .padding(EdgeInsets(top: 8, leading: 24, bottom: 14, trailing: 24))
        }
        .onAppear { if model.path.isEmpty { model.start() } }
        .alert("New folder", isPresented: $newFolder) {
            TextField("Name", text: $folderName)
            Button("Create") { if !folderName.isEmpty { model.newFolder(folderName) }; folderName = "" }
            Button("Cancel", role: .cancel) { folderName = "" }
        }
    }

    private var table: some View {
        Table(model.items, selection: $selection) {
            TableColumn("Name") { f in
                HStack(spacing: 8) {
                    Icon(f.isDirectory ? .files : .log, 15).foregroundStyle(f.isDirectory ? Tint.blue : Tint.dim)
                    Text(f.name).fontWeight(f.isDirectory ? .medium : .regular)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(f.name + (f.isDirectory ? ", folder" : ""))
            }
            TableColumn("Size") { f in Text(f.isDirectory ? "" : Wording.fileSize(f.size)).monospacedDigit().foregroundStyle(Tint.dim) }
                .width(90)
            TableColumn("Modified") { f in Text(f.modified).foregroundStyle(Tint.dim) }.width(130)
            TableColumn("") { f in
                if let app = model.editing[RemoteFiles.join(model.path, f.name)] {
                    Text("Editing in \(app)").foregroundStyle(Tint.dim)
                } else if !f.isDirectory {
                    HStack(spacing: 4) {
                        if f.size < 5_000_000 { LinkButton("Edit") { model.edit(f) } }
                        LinkButton("Download") { model.download(f) }
                    }
                }
            }
            .width(150)
        }
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: String.self) { ids in
            if let f = model.items.first(where: { $0.id == ids.first }) {
                if f.isDirectory {
                    Button("Open") { model.open(RemoteFiles.join(model.path, f.name)) }
                    EditorButtons(host: model.tab.host, folder: RemoteFiles.join(model.path, f.name))
                } else {
                    if f.size < 5_000_000 { Button("Open in editor") { model.edit(f) } }
                    Button("Download…") { model.download(f) }
                }
            }
        } primaryAction: { ids in
            guard let id = ids.first, let f = model.items.first(where: { $0.id == id }) else { return }
            if f.isDirectory { model.open(RemoteFiles.join(model.path, f.name)) } else if f.size < 5_000_000 { model.edit(f) }
        }
        .whiteCard()
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Tint.blue, style: StrokeStyle(lineWidth: 2, dash: [6]))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { MainActor.assumeIsolated { model.upload([url]) } } }
                }
            }
            return true
        }
    }

    private var status: some View {
        Group {
            if let b = model.busy {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text(b) }
            } else if let p = model.problem {
                HStack(spacing: 6) { Icon(.warning, 14); Text(p) }.foregroundStyle(Tint.amber)
            } else if let e = model.editing.first {
                Text("\((e.key as NSString).lastPathComponent) opened in \(e.value). Each save goes back to the server, with a warning if the copy there changed.")
            } else {
                Text("Drop files from Finder to upload them here")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Tint.dim)
        .frame(minHeight: 20)
    }

    private func pickUpload() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        model.upload(panel.urls)
    }
}

extension RemoteFile: Identifiable {
    public var id: String { name }
}
