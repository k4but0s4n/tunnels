import AppKit
import SwiftUI
import TunnelsCore
import UniformTypeIdentifiers

// Up to four sessions in one view: each in its pane, the edges between them,
// and dragging a session onto another one. What is where is PaneLayout's.

// MARK: - Dragging a session

/// The session being dragged, and the half of the pane it is over.
@MainActor
final class PaneDrag: ObservableObject {
    static let shared = PaneDrag()
    static let type = UTType(exportedAs: "io.github.k4but0s4n.tunnels.session", conformingTo: .data)

    struct Target: Equatable { var session: UUID; var edge: PaneLayout.Edge }

    @Published private(set) var session: UUID?
    @Published private(set) var target: Target?

    var tab: TerminalTab? { TerminalModel.shared.tab(session) }

    func begin(_ id: UUID) { session = id; target = nil }

    /// Dropped, dropped nowhere, or cancelled.
    func end() {
        session = nil
        target = nil
    }

    func over(_ t: Target?) { if target != t { target = t } }

    /// It would fit there: not onto itself, and not as a fifth.
    func fits(on pane: UUID) -> Bool {
        guard let s = session, s != pane, let to = TerminalModel.shared.tab(pane),
              let l = TerminalModel.shared.layout(with: to) else { return false }
        return l.contains(s) || !l.isFull
    }

    func drop(on pane: UUID, _ edge: PaneLayout.Edge) -> Bool {
        let m = TerminalModel.shared
        guard let tab, let to = m.tab(pane), tab !== to else { return false }
        end()
        return m.show(tab, beside: to, edge: edge)
    }
}

/// Lies over a sidebar row or a pane's bar: a click acts, a drag takes the
/// session along. Keyboard and VoiceOver use the button under it.
struct DragSource: NSViewRepresentable {
    let tab: TerminalTab
    var grab = false
    let click: () -> Void

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ v: Area, context: Context) {
        v.tab = tab
        v.click = click
        v.grab = grab
    }

    final class Area: NSView, NSDraggingSource {
        weak var tab: TerminalTab?
        var click: () -> Void = {}
        var grab = false { didSet { if grab != oldValue { window?.invalidateCursorRects(for: self) } } }
        private var down: NSPoint?

        override var mouseDownCanMoveWindow: Bool { false }
        override func isAccessibilityElement() -> Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { if grab { addCursorRect(bounds, cursor: .openHand) } }

        /// The right-click menu belongs to what is under this.
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let e = NSApp.currentEvent, e.type == .rightMouseDown || (e.type == .leftMouseDown && e.modifierFlags.contains(.control)) { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with e: NSEvent) { down = e.locationInWindow }

        override func mouseUp(with e: NSEvent) {
            if down != nil, bounds.contains(convert(e.locationInWindow, from: nil)) { click() }
            down = nil
        }

        override func mouseDragged(with e: NSEvent) {
            guard let d = down, let tab, hypot(e.locationInWindow.x - d.x, e.locationInWindow.y - d.y) > 4 else { return }
            down = nil
            let item = NSPasteboardItem()
            item.setString(tab.id.uuidString, forType: NSPasteboard.PasteboardType(PaneDrag.type.identifier))
            let drag = NSDraggingItem(pasteboardWriter: item)
            let chip = ImageRenderer(content: DragChip(name: tab.title, hostname: tab.hostname, on: tab.phase == .connected)
                .environment(\.colorScheme, effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light))
            chip.scale = window?.backingScaleFactor ?? 2
            let image = chip.nsImage ?? NSImage(size: NSSize(width: 200, height: 48))
            let p = convert(e.locationInWindow, from: nil)
            drag.setDraggingFrame(NSRect(x: p.x - image.size.width / 2, y: p.y - image.size.height / 2, width: image.size.width, height: image.size.height),
                                  contents: image)
            PaneDrag.shared.begin(tab.id)
            beginDraggingSession(with: [drag], event: e, source: self).animatesToStartingPositionsOnCancelOrFail = true
        }

        func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
            c == .withinApplication ? .move : []
        }

        func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { PaneDrag.shared.end() }
    }
}

/// What follows the pointer.
private struct DragChip: View {
    let name: String, hostname: String, on: Bool
    var body: some View {
        HStack(spacing: 9) {
            Dot(on: on)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text)
                Text(hostname).font(.system(size: 11.5)).foregroundStyle(Tint.dim)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(width: 200)
        .background(Tint.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Tint.edge, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 10, y: 6)
        .padding(EdgeInsets(top: 8, leading: 14, bottom: 20, trailing: 14))
    }
}

private struct PaneDrop: DropDelegate {
    let pane: UUID
    let size: CGSize

    private func edge(_ i: DropInfo) -> PaneLayout.Edge {
        PaneLayout.edge(atX: i.location.x, y: i.location.y, width: size.width, height: size.height)
    }

    func validateDrop(info: DropInfo) -> Bool { PaneDrag.shared.tab != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let d = PaneDrag.shared
        guard d.session != pane else { d.over(nil); return DropProposal(operation: .cancel) }
        d.over(d.fits(on: pane) ? .init(session: pane, edge: edge(info)) : nil)
        // A fifth one can be let go too: then it says why it doesn't fit.
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { if PaneDrag.shared.target?.session == pane { PaneDrag.shared.over(nil) } }

    func performDrop(info: DropInfo) -> Bool { PaneDrag.shared.drop(on: pane, edge(info)) }
}

// MARK: - The panes

/// The sessions of one layout. Each keeps its view while others come, go and
/// move, so a terminal is never made again.
struct SessionPanes: View {
    let layout: PaneLayout
    @ObservedObject private var model = TerminalModel.shared

    private static let gap = 10.0

    var body: some View {
        GeometryReader { geo in
            let size = CGSize(width: max(geo.size.width, 1), height: max(geo.size.height, 1))
            let frames = layout.frames(width: size.width, height: size.height, gap: Self.gap)
            ZStack(alignment: .topLeading) {
                ForEach(layout.sessions, id: \.self) { id in
                    if let tab = model.tab(id), let r = frames[id] {
                        PaneView(tab: tab, split: layout.isSplit, focused: layout.focus == id,
                                 size: CGSize(width: r.width, height: r.height))
                            .frame(width: r.width, height: r.height)
                            .offset(x: r.x, y: r.y)
                    }
                }
                ForEach(layout.dividers(width: size.width, height: size.height, gap: Self.gap)) { d in
                    PaneDivider(divider: d, layout: layout.id, size: size)
                        .frame(width: d.rect.width, height: d.rect.height)
                        .offset(x: d.rect.x, y: d.rect.y)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .coordinateSpace(.named("panes"))
            .onAppear { model.shown(layout.id, at: size) }
            .onChange(of: size) { _, s in model.shown(layout.id, at: s) }
        }
        .padding(Self.gap)
        .background(Tint.window)
    }
}

/// A terminal with its commands' ticks and times. It gets room for them at the
/// left once its shell marks its commands.
private struct MarkedTerminal: View {
    let tab: TerminalTab
    @ObservedObject var marks: CommandMarks
    let focused: Bool

    var body: some View {
        let room: CGFloat = marks.heard ? 14 : 0
        TerminalPane(tab: tab, focused: focused)
            .overlay { if marks.heard { CommandOverlay(marks: marks, left: 13 + room, right: 10) } }
            .padding(.leading, room)
    }
}

/// One session: its bar when there are others, its terminal, and the ports
/// that opened in it.
private struct PaneView: View {
    @ObservedObject var tab: TerminalTab
    let split: Bool
    let focused: Bool
    let size: CGSize
    @ObservedObject private var model = TerminalModel.shared
    @ObservedObject private var drag = PaneDrag.shared
    @ObservedObject private var ai = AIModel.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let ring = split && focused || drag.target?.session == tab.id
        let gets = role == .here || role == .too
        let shell = ai.shells[tab.id], beside = size.width >= SessionAIBox.besideFrom
        VStack(spacing: 0) {
            if split { bar }
            HStack(spacing: 12) { VStack(spacing: 12) {
                if case .refused(let why) = tab.phase {
                    EmptyNote(glyph: .clock, title: "Not connected", text: why) {
                        Button("Try again") { model.reconnect(tab, byHand: true) }.buttonStyle(.pill(.primary, 32))
                        Button("Edit host") { HostActions.edit(tab.host) }.buttonStyle(.pill(.soft, 32))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.focus(tab) }
                } else if case .ended = tab.phase, let stop = tab.identity {
                    let t = tab.host.server
                    EmptyNote(glyph: stop.changed ? .warning : .shield,
                              title: stop.changed ? "\(tab.title)'s identity has changed" : "First time meeting \(tab.title)",
                              text: stop.server == nil ? (stop.changed ? Wording.hostKeyChanged(t) : Wording.hostKeyUnknown(t))
                                  : stop.changed ? "Tunnels didn't log in. The server may have been reinstalled, or someone may be intercepting the connection."
                                  : "This Mac doesn't know this server yet, so Tunnels didn't log in. Check its identity once, and it is remembered.") {
                        if let s = stop.server {
                            Button(stop.changed ? "Compare…" : "Check its identity…") {
                                AppModel.shared.show(.trust(TrustTarget(kind: stop.changed ? .changed : .unknown, host: s.host, port: s.port, tunnelID: nil)))
                            }
                            .buttonStyle(.pill(.primary, 32))
                        }
                        Button("Try again") { model.reconnect(tab, byHand: true) }.buttonStyle(.pill(.soft, 32))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.focus(tab) }
                } else if case .ended = tab.phase, let stop = tab.encryption {
                    EmptyNote(glyph: .shield, title: stop.title(tab.title), text: stop.text(required: EncryptionRules.load().requires(tab.host.server))) {
                        Button("Show it in Keys") { KeyServersModel.shared.show(tab.host.server) }.buttonStyle(.pill(.primary, 32))
                        Button("Try again") { model.reconnect(tab, byHand: true) }.buttonStyle(.pill(.soft, 32))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.focus(tab) }
                } else {
                    if let v = tab.pane {
                        MarkedTerminal(tab: tab, marks: v.marks, focused: focused)
                    } else {
                        TerminalPane(tab: tab, focused: focused)
                    }
                }
                ForEach(tab.offers, id: \.self) { PortOffer(tab: tab, port: $0) }
                if let shell, !beside { SessionAIBox(tab: tab, shell: shell, room: size.height * 0.65).id(shell.stage == .asks) }
            }
            if let shell, beside { SessionAIBox(tab: tab, shell: shell, room: nil).id(shell.stage == .asks) }
            }
            .padding(.leading, 14).padding(.trailing, shell != nil && beside ? 10 : 14).padding(.top, split ? 12 : 10).padding(.bottom, shell != nil ? (beside ? 10 : 14) : split ? 12 : 10)
        }
        .frame(width: size.width, height: size.height)
        .background(model.background(for: tab.host.saved))
        .clipShape(shape)
        .overlay {
            shape.inset(by: ring || gets ? -2 : -1)
                .strokeBorder(gets ? Tint.amber : ring ? Tint.blue : Tint.line, lineWidth: ring || gets ? 2 : 1).allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) { if let t = drag.target, t.session == tab.id { zone(t.edge) } }
        .contentShape(Rectangle())
        .onDrop(of: [PaneDrag.type], delegate: PaneDrop(pane: tab.id, size: size))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session on \(tab.title)")
    }

    /// What typing in several sessions means for this one.
    private enum Role: Equatable {
        case none, here, too, included, leftOut, no

        var words: String {
            switch self {
            case .none: return ""
            case .here: return "Typing here"
            case .too: return "Typing here too"
            case .included: return "Included"
            case .leftOut: return Wording.typingLeftOut
            case .no: return "Not included"
            }
        }
    }

    private var role: Role {
        guard let t = model.together, t.sessions.contains(tab.id) else { return .none }
        if t.leftOut.contains(tab.id) { return .leftOut }
        guard t.receiving.contains(tab.id) else { return .no }
        if focused { return .here }
        // Typed in one that isn't included, a key goes only there.
        return model.layout(t.layout).map { t.receiving.contains($0.focus) } == true ? .too : .included
    }

    private var bar: some View {
        HStack(spacing: 7) {
            Icon(.grip, 14, weight: 2.6).foregroundStyle(Tint.dim)
            Dot(on: tab.phase == .connected, busy: tab.phase == .connecting)
            Text(tab.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.text).layoutPriority(1)
            Text(tab.hostname).font(.system(size: 11.5)).foregroundStyle(Tint.dim)
            Spacer(minLength: 4)
            if role != .none {
                let gets = role == .here || role == .too
                HStack(spacing: 5) {
                    if gets { Icon(.keyboard, 14) }
                    Text(role.words).font(.system(size: 11.5, weight: gets ? .semibold : .medium))
                }
                .foregroundStyle(gets ? Tint.amber : Tint.dim)
                .layoutPriority(2)
            }
            Color.clear.frame(width: 83, height: 1)
        }
        .lineLimit(1)
        .padding(.leading, 8).padding(.trailing, 6)
        .frame(height: 32)
        .background(role == .here || role == .too ? Tint.amberBack : focused ? Tint.selected : Tint.side)
        .overlay(alignment: .bottom) { Rule() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(focused ? [.isHeader, .isSelected] : .isHeader)
        .accessibilityAction { model.focus(tab) }
        .overlay { DragSource(tab: tab, grab: true) { model.focus(tab) }.accessibilityHidden(true) }
        .overlay(alignment: .trailing) {
            let files = model.filesOpen.contains(tab.id)
            HStack(spacing: 7) {
                Button { model.toggleFiles(tab) } label: {
                    Icon(.files, 15).foregroundStyle(files ? Tint.blueText : Tint.dim)
                        .frame(width: 22, height: 22).background(files ? Tint.selected : .clear, in: Circle())
                        .overlay(Circle().strokeBorder(files ? Tint.blue : .clear))
                }
                .disabled(!files && (tab.phase != .connected || tab.controlPath == nil))
                .help(files ? "Close Files" : "Files on \(tab.title)").accessibilityLabel("Files on \(tab.title)")
                .accessibilityAddTraits(files ? .isSelected : [])
                Button { model.takeOut(tab) } label: { Icon(.window, 15) }
                    .help("Take out of the split").accessibilityLabel("Take \(tab.title) out of the split")
                Button { model.askToClose([tab]) } label: { Icon(.close, 15) }
                    .help("Disconnect and close").accessibilityLabel("Close \(tab.title)")
            }
            .buttonStyle(.round(.ghost, 22))
            .padding(.trailing, 6)
        }
        .contextMenu { SessionActions(tab: tab) }
    }

    /// The half the dragged session will take.
    private func zone(_ edge: PaneLayout.Edge) -> some View {
        let across = edge == .left || edge == .right
        let w = across ? size.width * 0.49 : size.width - 12, h = across ? size.height - 12 : size.height * 0.49
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(spacing: 6) {
            Icon(.split, 30).rotationEffect(across ? .zero : .degrees(90))
            Text("Open \(drag.tab?.title ?? "it") here").font(.system(size: 15, weight: .semibold))
            Text("Drop on the left, right, top or bottom half").font(.system(size: 12.5)).multilineTextAlignment(.center)
        }
        .foregroundStyle(Tint.blueText)
        .padding(8)
        .frame(width: max(w, 1), height: max(h, 1))
        .background(Tint.blueBack.opacity(0.94), in: shape)
        .overlay(shape.strokeBorder(Tint.blue, lineWidth: 2))
        .clipShape(shape)
        .offset(x: edge == .right ? size.width - w - 6 : 6, y: edge == .bottom ? size.height - h - 6 : 6)
        .allowsHitTesting(false)
    }
}

/// The space between two panes: drag to resize, double-click to even out.
private struct PaneDivider: View {
    let divider: PaneLayout.Divider
    let layout: UUID
    let size: CGSize
    @State private var start: Double?
    @State private var over = false

    var body: some View {
        let across = divider.axis == .across
        Capsule().fill(over || start != nil ? Tint.blue : Tint.edge)
            .frame(width: across ? 4 : 44, height: across ? 44 : 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onContinuousHover { p in
                if case .active = p {
                    over = true
                    (across ? NSCursor.resizeLeftRight : .resizeUpDown).set()
                } else {
                    over = false
                    NSCursor.arrow.set()
                }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("panes"))
                .onChanged { g in
                    let s = start ?? divider.fraction
                    if start == nil { start = s }
                    TerminalModel.shared.drag(divider.id, in: layout, from: s, by: across ? g.translation.width : g.translation.height, size: size)
                }
                .onEnded { _ in start = nil })
            .simultaneousGesture(TapGesture(count: 2).onEnded { TerminalModel.shared.evenOut(divider.id, in: layout) })
            .help("Drag to resize, double-click to even out")
            .accessibilityElement()
            .accessibilityLabel("Drag to resize")
            .accessibilityValue("\(Int((divider.fraction * 100).rounded())) percent")
            .accessibilityAdjustableAction { d in
                TerminalModel.shared.drag(divider.id, in: layout, from: divider.fraction, by: d == .increment ? 40 : -40, size: size)
            }
    }
}

/// The sidebar's small picture of a split, with one session's part filled.
struct SplitPicture: View {
    let layout: PaneLayout
    let session: UUID

    var body: some View {
        let parts = layout.miniature()
        ZStack(alignment: .topLeading) {
            ForEach(layout.sessions, id: \.self) { id in
                if let r = parts[id] {
                    let on = id == session
                    RoundedRectangle(cornerRadius: 1.5).fill(on ? Tint.blue : .clear)
                        .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(on ? Tint.blue : Tint.dim, lineWidth: 1.2))
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.x + 1, y: r.y + 1)
                }
            }
        }
        .frame(width: 18, height: 14, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}
