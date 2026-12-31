import AppKit
import SwiftUI
import TunnelsCore

/// "What's on this server?": one login that lists the ports listening on the
/// tunnel's server (and Docker containers by name), each with a Forward
/// button that adds it to the tunnel.
struct ServerPortsWindow: View {
    let tunnelID: UUID
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let t = model.tunnels.first(where: { $0.id == tunnelID }) {
            ServerPortsView(tunnel: t)
        } else {
            Text("This tunnel was removed.").padding(40)
        }
    }
}

struct ServerPortsView: View {
    let tunnel: Tunnel
    @EnvironmentObject private var model: AppModel
    @State private var loading = false
    @State private var listing: ServerPorts.Listing?
    @State private var problem: String?
    @State private var note: String?
    @State private var showAll = false
    @State private var reused = false
    /// Forwards stopped here, by the server's port: Forward brings one back
    /// as it was.
    @State private var stopped: [Int: Forward] = [:]

    /// Port 22 is ssh itself; hide it unless asked.
    private var shown: [ServerPorts.Port] {
        (listing?.ports ?? []).filter { showAll || $0.port != tunnel.port }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("What's on \(tunnel.host)").font(.title3.weight(.semibold))
                Text(model.state(tunnel.id).isUp
                     ? "\(tunnel.name) is connected, so Tunnels asks over that connection: no new login."
                     : "Tunnels logs in once with \(tunnel.name)'s key and lists what listens there. It counts as one of the 3 logins allowed in 10 minutes.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if loading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking the server…").foregroundStyle(.secondary) }
                    .padding(.vertical, 20)
            } else if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Tint.amber)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let listing {
                Text(Wording.serverPortsSummary(listing, host: tunnel.host)).font(.callout)
                if reused {
                    Label(Wording.overOpenConnection(tunnel), systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !shown.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(shown, id: \.port) { p in
                            row(p)
                            if p.port != shown.last?.port { Divider() }
                        }
                    }
                    .padding(.horizontal, 12)
                    .card()
                }
                HStack {
                    Toggle("Show the ssh port too", isOn: $showAll).toggleStyle(.checkbox).font(.caption)
                    Spacer()
                    if !listing.docker {
                        Text("No Docker containers (or Docker isn't available to this user).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if let note {
                Label(note, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Tint.green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button(listing == nil && problem == nil ? "List ports" : "List again") { load() }
                    .disabled(loading)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear { if listing == nil && !loading { load() } }
    }

    @ViewBuilder
    private func row(_ p: ServerPorts.Port) -> some View {
        let existing = ServerPorts.existingForward(in: tunnel, to: p.port)
        HStack(spacing: 12) {
            Text(String(p.port)).font(.body.monospacedDigit().weight(.semibold)).frame(width: 60, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.label ?? "Unknown program").foregroundStyle(p.label == nil ? .secondary : .primary)
                Text(existing != nil ? "Forwarded to this Mac" : p.localOnly ? "Only reachable on the server: a tunnel is the way in" : "Open on the server's network")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let f = existing {
                Label("localhost:\(String(f.listenPort))", systemImage: "checkmark")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Stop") { stop(p, f) }
                    .disabled(tunnel.forwards.count < 2)
                    .help(tunnel.forwards.count < 2 ? Wording.onlyForward(tunnel) : "Stop forwarding localhost:\(String(f.listenPort)). The tunnel stays.")
            } else {
                Button("Forward") { forward(p) }
                    .help("Add a forward from this Mac to port \(String(p.port)) on the server")
            }
        }
        .padding(.vertical, 8)
    }

    private func load() {
        loading = true
        problem = nil
        note = nil
        model.supervisor.serverPorts(tunnel) { outcome, l in
            DispatchQueue.main.async {
                loading = false
                reused = outcome.reused
                if let l { listing = l } else { problem = outcome.message }
            }
        }
    }

    private func forward(_ p: ServerPorts.Port) {
        let r = model.addForward(tunnel, remote: p.port, service: p.process, container: p.container, as: stopped[p.port])
        if r.ok { stopped[p.port] = nil }
        say(r)
    }

    private func stop(_ p: ServerPorts.Port, _ f: Forward) {
        let r = model.stopForward(tunnel, remote: p.port)
        if r.ok { stopped[p.port] = f }
        say(r)
    }

    private func say(_ r: ControlResponse) {
        if r.ok { note = r.message; problem = nil } else { problem = r.message; note = nil }
    }
}
