import AppKit
import SwiftUI
import TunnelsCore
import UniformTypeIdentifiers

// Remote files of a terminal tab (Files mockup). Everything goes over the
// tab's own connection with sftp, so browsing never logs in again.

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
        let local = dir.appendingPathComponent(item.name)
        let f = files, remote = RemoteFiles.join(path, item.name)
        background("Opening \(item.name)…", { f.download(remote, to: local) }) { _ in
            let editor = Self.editor()
            if let e = editor {
                NSWorkspace.shared.open([local], withApplicationAt: e, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(local)
            }
            self.editing[remote] = editor.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? "your editor"
            self.watch(local, remote: remote, expected: item)
        }
    }

    static func editor() -> URL? {
        for id in ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.sublimetext.4"] {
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

struct FilesView: View {
    @StateObject var model: FilesModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String?
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Files · \(model.tab.host.name)").font(.headline)
                Spacer()
                Button("Upload…") { pickUpload() }
                Button("New folder") { newFolder = true }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 6) {
                Button { model.open(RemoteFiles.parent(model.path)) } label: { Image(systemName: "chevron.up") }
                    .disabled(model.path == "/" || model.path.isEmpty)
                    .help("Up one folder")
                Text(model.path).font(.callout.monospaced()).textSelection(.enabled)
            }
            Table(model.items, selection: $selection) {
                TableColumn("Name") { f in
                    Text((f.isDirectory ? "▸ " : "· ") + f.name + (f.isDirectory ? "/" : ""))
                }
                TableColumn("Size") { f in Text(f.isDirectory ? "" : Wording.fileSize(f.size)).monospacedDigit() }
                    .width(80)
                TableColumn("Modified") { f in Text(f.modified) }.width(110)
                TableColumn("") { f in
                    let remote = RemoteFiles.join(model.path, f.name)
                    if let app = model.editing[remote] {
                        Text("Editing in \(app)").font(.caption).foregroundStyle(.secondary)
                    } else if !f.isDirectory {
                        HStack {
                            if f.size < 5_000_000 { Button("Open in editor") { model.edit(f) }.buttonStyle(.link) }
                            Button("Download") { model.download(f) }.buttonStyle(.link)
                        }
                    }
                }
                .width(170)
            }
            .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
                guard let id = ids.first, let f = model.items.first(where: { $0.id == id }) else { return }
                if f.isDirectory { model.open(RemoteFiles.join(model.path, f.name)) } else if f.size < 5_000_000 { model.edit(f) }
            }
            .overlay {
                if dropping {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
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
            Group {
                if let b = model.busy {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(b) }
                } else if let p = model.problem {
                    Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if let e = model.editing.first {
                    Text("\((e.key as NSString).lastPathComponent) opened in \(e.value); saves upload back, with a warning if the server copy changed.")
                } else {
                    Text("Drop files from Finder to upload them here")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 640, height: 460)
        .onAppear { model.start() }
        .onDisappear { model.stopWatching() }
        .alert("New folder", isPresented: $newFolder) {
            TextField("Name", text: $folderName)
            Button("Create") { if !folderName.isEmpty { model.newFolder(folderName) }; folderName = "" }
            Button("Cancel", role: .cancel) { folderName = "" }
        }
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
