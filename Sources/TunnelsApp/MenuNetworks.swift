import SwiftUI
import TunnelsCore

// The networks in the menu under the menu bar icon: what each does, its
// switch, and the whole network's under it. Whatever needs typing or an
// administrator goes on in the window.

extension NetworksModel {
    /// The page, with a question if there is one.
    func openWindow(_ s: Sheet? = nil) {
        shown = true
        SetupModel.shared.shown = false
        if let s { ask(s) }
        AppModel.shared.show(.main(.connect))
    }

    func turnFromMenu(_ n: VPNNetworks.Report, on: Bool) {
        if on, n.needsLogin { return openWindow(.logIn(n.id)) }
        if on, n.routing.byItself, !device.isInstalled { AppModel.shared.show(.main(.connect)); shown = true }
        turn(n, on: on)
    }

    func wholeFromMenu(_ n: VPNNetworks.Report, _ on: Bool) {
        if on, !device.isInstalled { return openWindow(.allow(n.id)) }
        whole(n.id, on)
    }
}

/// A network that could not connect: why, and what to do about it.
struct FailedNetworkBox: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = NetworksModel.shared
    let network: VPNNetworks.Report

    var body: some View {
        let n = network
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Badge(status: n.look(app.now), size: 28, back: Tint.card)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(n.name) is not connected").font(.system(size: 13.5, weight: .semibold))
                    Text(n.problem ?? "").font(.system(size: 12.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 7) {
                Button(n.needsLogin ? "Sign in again…" : "Try again") { model.turnFromMenu(n, on: true) }.buttonStyle(.pill(.primary, 28))
                Button { model.openWindow(.log(n.id)) } label: { Tag("Log", .log) }.buttonStyle(.pill(.soft, 28))
                Button("Turn off") { model.turnFromMenu(n, on: false) }.buttonStyle(.pill(.soft, 28))
            }
            .disabled(model.busy)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.redBack, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
}

struct MenuNetworks: View {
    @ObservedObject private var model = NetworksModel.shared
    @Binding var opened: UUID?

    var body: some View {
        // One that failed is already at the top.
        let shown = model.list.filter { $0.state != "failed" }
        if let p = model.problem, model.sheet == nil {
            NoteBar(text: p) { Button("OK") { model.problem = nil }.buttonStyle(.pill(.soft, 28)) }
        }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button { model.openWindow() } label: {
                    MenuHeading(glyph: .network, title: "Networks", text: "\(model.list.filter { $0.state == "up" }.count) of \(model.list.count) connected").contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Show them in the window")
                VStack(spacing: 0) {
                    ForEach(shown) { n in
                        MenuNetworkRow(network: n, opened: $opened)
                        if n.id != shown.last?.id { Rule() }
                    }
                }
                .whiteCard(15)
            }
        }
    }
}

private struct MenuNetworkRow: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var model = NetworksModel.shared
    let network: VPNNetworks.Report
    @Binding var opened: UUID?

    var body: some View {
        let n = network, look = n.look(app.now), quiet = n.state == "up" || n.state == "off", open = opened == n.id
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { opened = open ? nil : n.id }
                } label: {
                    HStack(spacing: 10) {
                        // Square, and the same drawing for each: not a tunnel's round badge.
                        Icon(.network, 16, weight: 1.9).foregroundStyle(look.color).frame(width: 28, height: 28)
                            .background(n.state == "off" ? Tint.line : look.back, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(n.name).font(.system(size: 13.5, weight: .semibold))
                            Text(Wording.vpnLine(n, now: app.now)).font(.system(size: 12)).monospacedDigit().foregroundStyle(quiet ? Tint.dim : look.color)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(open ? "Hides its whole network switch" : "Shows its whole network switch")
                Toggle("Connect to \(n.name)", isOn: Binding(get: { n.isOn }, set: { model.turnFromMenu(n, on: $0) }))
                    .toggleStyle(Switch()).disabled(model.busy)
            }
            if open {
                VStack(spacing: 9) {
                    Rule()
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Whole network").font(.system(size: 13, weight: .semibold))
                            Text(Wording.vpnWholeShort(n)).font(.system(size: 12)).foregroundStyle(Tint.dim)
                        }
                        .accessibilityElement(children: .combine)
                        Spacer(minLength: 0)
                        Toggle("Whole network of \(n.name)", isOn: Binding(get: { n.whole }, set: { model.wholeFromMenu(n, $0) }))
                            .toggleStyle(Switch()).disabled(model.busy || !n.isOn)
                    }
                }
                .padding(.leading, 38)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .contextMenu {
            Button("Show in the window") { model.openWindow() }
            Button("Routing and DNS…") { model.openWindow(.edit(n.id, .routing)) }
            Button("Log…") { model.openWindow(.log(n.id)) }
        }
    }
}
