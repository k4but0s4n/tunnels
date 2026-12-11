import SwiftUI
import TunnelsCore

/// The menu under the menu bar icon.
struct MenuContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let notice = model.notice {
            Text(notice)
            Button("OK") { model.notice = nil }
            Divider()
        }

        if model.tunnels.isEmpty {
            Text("No tunnels yet")
        }

        ForEach(model.tunnels) { t in
            let state = model.state(t.id)
            Menu("\(state.dot) \(t.name) · \(model.statusLine(t.id))") {
                ForEach(t.forwards) { f in
                    Text(Wording.describe(f))
                }
                if let problem = model.info[t.id]?.lastProblem, !state.isUp {
                    Divider()
                    Text(problem)
                }
                Divider()
                if t.paused {
                    Button("Resume") { model.resume(t.id) }
                } else {
                    Button("Pause") { model.pause(t.id) }
                }
                Button("Reconnect now") { model.reconnect(t.id) }
                Button("Edit…") { open(.init(id: t.id)) }
                Button("Copy the command") { model.copyCommand(t.id) }
                Button("Show log") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "log", value: t.id)
                }
                Divider()
                Button("Remove…") { model.remove(t.id) }
            }
        }

        Divider()
        Button("New tunnel…") { open(.init(id: nil)) }
            .keyboardShortcut("n")
        if model.anyRunning {
            Button("Pause all") { model.pauseAll() }
        }
        if model.anyPaused {
            Button("Resume all") { model.resumeAll() }
        }
        Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
        Divider()
        Button("Quit Tunnels") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func open(_ target: EditorTarget) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "editor", value: target)
    }
}
