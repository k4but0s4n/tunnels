import AppKit
import SwiftUI
import TunnelsCore

// The design of Tunnels 3: colours, buttons, switches, badges and cards,
// each with a light and a dark version. Status is always a shape, a colour
// and words, never colour alone.

enum Tint {
    private static func pair(_ light: UInt32, _ dark: UInt32, _ alpha: (Double, Double) = (1, 1)) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let d = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let v = d ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255,
                           blue: CGFloat(v & 0xff) / 255, alpha: d ? alpha.1 : alpha.0)
        })
    }
    static let window = pair(0xffffff, 0x1e1f22)
    static let side = pair(0xf3f4f6, 0x27282c)
    static let panel = pair(0xfafafc, 0x28292e, (0.94, 0.95))
    static let card = pair(0xffffff, 0x2c2d32)
    static let well = pair(0xf3f4f6, 0x2c2d32)
    /// Rows inside a row of a card.
    static let inset = pair(0xf8f9fa, 0x25262a)
    /// The picked part of a segmented choice.
    static let segment = pair(0xffffff, 0x46474d)
    static let text = pair(0x1d1d1f, 0xf2f2f4)
    static let dim = pair(0x5f6068, 0xa9abb3)
    static let line = pair(0xe4e5e9, 0x36373c)
    static let edge = pair(0xd5d7dc, 0x46474d)
    static let blue = pair(0x0a62d6, 0x2f7cf0)
    static let blueBack = pair(0xe4eefc, 0x22385c)
    /// Beside the blue in a graph.
    static let violet = pair(0x7a5bd0, 0xa48bf0)
    static let blueText = pair(0x0a50b0, 0xa9ccff)
    /// A link or a group's action: the button blue in light, softer in dark.
    static let link = pair(0x0a62d6, 0xa9ccff)
    static let selected = pair(0xe1ebfb, 0x2b3f60)
    static let green = pair(0x1b7a3d, 0x86dba0)
    static let greenBack = pair(0xe3f4e8, 0x1f3a29)
    static let amber = pair(0x8a5200, 0xefc67a)
    static let amberBack = pair(0xfdf0d8, 0x42341b)
    static let red = pair(0xb3261e, 0xffa39c)
    static let redBack = pair(0xfce8e6, 0x4a2725)
    /// The red button: dark enough for white text in both looks.
    static let redFill = pair(0xb3261e, 0xb3261e)
    static let off = pair(0xc3c6cd, 0x5a5c63)
    static let switchOff = pair(0x8b8d96, 0x5a5c63)
}

// MARK: - Status

/// How a tunnel's state looks in the window and the menu.
struct Status {
    var glyph: Glyph
    var color: Color
    var back: Color
    var words: String

    static func of(_ s: TunnelState, now: Date) -> Status {
        switch s {
        case .up(let since):
            return Status(glyph: .check, color: Tint.green, back: Tint.greenBack, words: "Up \(Wording.duration(now.timeIntervalSince(since)))")
        case .connecting:
            return Status(glyph: .retry, color: Tint.amber, back: Tint.amberBack, words: "Connecting…")
        case .waiting(let until, let reason):
            let left = Wording.duration(max(0, until.timeIntervalSince(now)))
            return reason == .retry
                ? Status(glyph: .retry, color: Tint.amber, back: Tint.amberBack, words: "Reconnecting in \(left)")
                : Status(glyph: .clock, color: Tint.amber, back: Tint.amberBack, words: "Waiting \(left), login limit")
        case .offline:
            return Status(glyph: .offline, color: Tint.dim, back: Tint.well, words: "Waiting for the network")
        case .paused:
            return Status(glyph: .pause, color: Tint.dim, back: Tint.well, words: "Paused")
        case .standby(let reason):
            return Status(glyph: reason == .onDemand ? .bolt : .offline, color: Tint.dim, back: Tint.well,
                          words: Wording.statusLine(s, now: now))
        case .failed:
            return Status(glyph: .warning, color: Tint.red, back: Tint.redBack, words: "Stopped")
        }
    }
}

extension Status {
    /// The tunnel is up, and the service behind it isn't.
    static var noAnswer: Status { Status(glyph: .warning, color: Tint.amber, back: Tint.amberBack, words: Wording.upNoAnswer) }
}

struct Badge: View {
    let status: Status
    var size: CGFloat = 30
    var back: Color?

    var body: some View {
        Icon(status.glyph, (size * 0.53).rounded(.down), weight: 2.4)
            .foregroundStyle(status.color)
            .frame(width: size, height: size)
            .background(back ?? status.back, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A session's dot: filled when connected, a ring when not.
struct Dot: View {
    var on = true
    var busy = false
    var body: some View {
        Circle()
            .fill(on ? Tint.green : busy ? Tint.amber : .clear)
            .overlay(Circle().strokeBorder(on ? Tint.green : busy ? Tint.amber : Tint.dim, lineWidth: 1.5))
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

// MARK: - Buttons

/// Capsule buttons: soft (white with an edge), primary (blue), danger (red),
/// ghost (no shape until the pointer is on it).
struct Pill: ButtonStyle {
    enum Kind { case soft, primary, danger, ghost }
    var kind: Kind = .soft
    var height: CGFloat = 30
    /// As wide as the space it is given.
    var wide = false
    /// Round, for an icon alone.
    var round = false
    var padding: CGFloat?
    /// Pale when it can't be pressed.
    var fades = true
    @Environment(\.isEnabled) private var enabled
    @Environment(\.aiScreen) private var ai

    func makeBody(configuration: Configuration) -> some View {
        Face(kind: kind, height: height, wide: wide, round: round, padding: padding ?? (ai ? 13 : 12), size: ai && height <= 26 ? 12.5 : 13, enabled: enabled || !fades, configuration: configuration)
    }

    private struct Face: View {
        let kind: Kind, height: CGFloat, wide: Bool, round: Bool, padding: CGFloat, size: CGFloat, enabled: Bool
        let configuration: Configuration
        @State private var over = false

        var body: some View {
            configuration.label
                .font(.system(size: size, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, round ? 0 : padding)
                .frame(maxWidth: wide ? .infinity : nil)
                .frame(width: round ? height : nil, height: height)
                .foregroundStyle(kind == .primary || kind == .danger ? Color.white : kind == .ghost ? Tint.dim : Tint.text)
                .background(back, in: Capsule())
                .overlay(RoundedRectangle(cornerRadius: height / 2, style: .circular).strokeBorder(kind == .soft ? Tint.edge : .clear))
                .overlay(Capsule().fill(Tint.text.opacity(configuration.isPressed ? 0.12 : over && enabled ? 0.05 : 0)))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Capsule())
                .onHover { over = $0 }
        }

        private var back: Color {
            switch kind {
            case .soft: return Tint.card
            case .primary: return Tint.blue
            case .danger: return Tint.redFill
            case .ghost: return .clear
            }
        }
    }
}

extension ButtonStyle where Self == Pill {
    static func pill(_ kind: Pill.Kind = .soft, _ height: CGFloat = 30, wide: Bool = false, padding: CGFloat? = nil) -> Pill {
        Pill(kind: kind, height: height, wide: wide, padding: padding)
    }
    static func round(_ kind: Pill.Kind = .ghost, _ size: CGFloat = 30) -> Pill { Pill(kind: kind, height: size, round: true) }
}

/// An icon and a word, as inside the mockup's buttons.
struct Tag: View {
    let glyph: Glyph?
    let text: String
    init(_ text: String, _ glyph: Glyph? = nil) { self.text = text; self.glyph = glyph }
    var body: some View {
        HStack(spacing: 7) {
            if let glyph { Icon(glyph, 15) }
            Text(text).fixedSize()
        }
    }
}

/// A plain blue word that acts: "Pause group".
struct LinkButton: View {
    let title: String
    let size: CGFloat
    let action: () -> Void
    init(_ title: String, size: CGFloat = 12.5, action: @escaping () -> Void) { self.title = title; self.size = size; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: size, weight: .medium)).foregroundStyle(Tint.link)
                .padding(4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The 38 × 22 switch.
struct Switch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? Tint.blue : Tint.switchOff)
                .frame(width: 38, height: 22)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 18, height: 18).padding(2).shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: configuration.isOn)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// A form's switch: its words on the left, the switch on the right.
struct SwitchRow: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .top, spacing: 16) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(Switch())
        }
    }
}

/// A menu that looks like the mockup's pickers: a capsule with a chevron.
struct PickMenu<Content: View>: View {
    let title: String
    /// Cuts a long title in the middle when there is no room for it.
    let shrinks: Bool
    @ViewBuilder let content: Content
    init(_ title: String, shrinks: Bool = false, @ViewBuilder content: () -> Content) { self.title = title; self.shrinks = shrinks; self.content = content() }

    var body: some View {
        Menu { content } label: {
            HStack(spacing: 7) { Text(title).lineLimit(1).truncationMode(.middle); Icon(.down, 15) }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.pill())
        .fixedSize(horizontal: !shrinks, vertical: true)
    }
}

/// A menu behind a round icon button.
struct IconMenu<Content: View>: View {
    let glyph: Glyph
    let label: String
    var kind: Pill.Kind = .ghost
    var size: CGFloat = 30
    @ViewBuilder let content: Content

    var body: some View {
        Menu { content } label: { Icon(glyph, 15) }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.round(kind, size))
            .fixedSize()
            .help(label)
            .accessibilityLabel(label)
    }
}

// MARK: - Text and boxes

struct Key: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(Tint.dim)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Tint.edge))
            .fixedSize()
    }
}

extension View {
    /// A white card with a thin line: lists, settings.
    func whiteCard(_ radius: CGFloat = 14) -> some View {
        background(Tint.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Tint.line))
    }

    /// The details panel on the right of a page.
    func detailsPanel(width: CGFloat = 316) -> some View {
        padding(18)
            .frame(width: width)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(EdgeInsets(top: 8, leading: 0, bottom: 12, trailing: 12))
    }
}

struct Rule: View {
    var body: some View { Rectangle().fill(Tint.line).frame(height: 1) }
}

/// "Server   db-staging.example.com"
struct Fact: View {
    let name: String
    let value: String
    var lines = 1
    init(_ name: String, _ value: String, lines: Int = 1) { self.name = name; self.value = value; self.lines = lines }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).foregroundStyle(Tint.dim).frame(width: 96, alignment: .leading)
            Text(value).fontWeight(.medium).foregroundStyle(Tint.text).lineLimit(lines).truncationMode(.middle)
                .textSelection(.enabled).help(value)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12.5))
        .padding(.vertical, lines > 1 ? 4 : 0)
        .frame(minHeight: 24)
        .accessibilityElement(children: .combine)
    }
}

extension EnvironmentValues {
    /// A page bar at the window's left edge, beside its three buttons.
    @Entry var holdsWindowButtons = false
    /// The AI screens have sizes of their own, from their mockups.
    @Entry var aiScreen = false
}

/// A page's title bar: the title, a dim line next to it, and its actions.
struct PageBar<Actions: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let actions: Actions
    /// Right of the title: what the page is about.
    var beside: AnyView?
    init(_ title: String, _ subtitle: String = "", @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.subtitle = subtitle
        self.actions = actions()
    }

    @ObservedObject private var nav = MainNav.shared
    @Environment(\.holdsWindowButtons) private var holdsButtons

    var body: some View {
        HStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.system(size: 18, weight: .bold)).foregroundStyle(Tint.text).lineLimit(1)
                Text(subtitle).font(.system(size: 13)).foregroundStyle(Tint.dim).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            beside
            Spacer(minLength: 8)
            actions
        }
        // With the sidebar hidden, the window's three buttons are here.
        .padding(.leading, holdsButtons ? 96 : nav.sidebarHidden && !nav.inSettings ? 118 : 24)
        .padding(.trailing, 16)
        .frame(height: 56)
        .background(WindowDrag())
    }

    func beside<V: View>(_ v: V?) -> Self {
        var p = self
        p.beside = v.map { AnyView($0.padding(.leading, 6)) }
        return p
    }
}

extension PageBar where Actions == EmptyView {
    init(_ title: String, _ subtitle: String = "") { self.init(title, subtitle) { EmptyView() } }
}

/// The empty parts of the window's top drag the window, and a double-click
/// does what System Settings says (zoom or minimize).
struct WindowDrag: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Area() }
    func updateNSView(_ v: NSView, context: Context) {}

    final class Area: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with e: NSEvent) {
            guard e.clickCount == 2 else { window?.performDrag(with: e); return }
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            if action == "Minimize" { window?.performMiniaturize(nil) } else if action != "None" { window?.performZoom(nil) }
        }
    }
}

/// Nothing here yet, with what to do about it.
struct EmptyNote<Actions: View>: View {
    let glyph: Glyph
    let title: String
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            Icon(glyph, 30).foregroundStyle(Tint.blueText).frame(width: 68, height: 68)
                .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(Tint.text)
            Text(text).font(.system(size: 13)).foregroundStyle(Tint.dim).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420)
            HStack(spacing: 8) { actions }.padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Parts of the 5.0 pages

extension Tint {
    static let okBar = pair(0x4f9a6b, 0x6fbf8c)
    static let warnBar = pair(0xc27a12, 0xe0a54a)
    /// The little picture of a workspace: its edge, and the terminals.
    static let miniEdge = pair(0xdfe3ea, 0x46474d)
    static let miniPane = pair(0x2a2d3a, 0x17181d)
}

/// An icon in a round, coloured field: how something is, or what it is.
struct InfoDot: View {
    enum Kind { case ok, warn, bad, blue, off }
    let glyph: Glyph
    let kind: Kind
    var size: CGFloat = 30

    static func colours(_ k: Kind) -> (front: Color, back: Color) {
        switch k {
        case .ok: return (Tint.green, Tint.greenBack)
        case .warn: return (Tint.amber, Tint.amberBack)
        case .bad: return (Tint.red, Tint.redBack)
        case .blue: return (Tint.blueText, Tint.blueBack)
        case .off: return (Tint.dim, Tint.line)
        }
    }

    var body: some View {
        let c = Self.colours(kind)
        Icon(glyph, (size / 2).rounded(.down), weight: 2.2).foregroundStyle(c.front)
            .frame(width: size, height: size).background(c.back, in: Circle())
            .accessibilityHidden(true)
    }
}

/// "Only reads", "VPN": a word in a coloured capsule.
struct WordTag: View {
    let text: String
    var kind: InfoDot.Kind = .blue
    init(_ text: String, _ kind: InfoDot.Kind = .blue) { self.text = text; self.kind = kind }
    var body: some View {
        let c = InfoDot.colours(kind)
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(kind == .off ? Tint.text : c.front).lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 3).background(c.back, in: Capsule())
            .fixedSize()
    }
}

/// A coloured box in the details: what is wrong, or a promise.
struct InfoBox<Content: View>: View {
    var kind: InfoDot.Kind = .warn
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 9) { content }
            .padding(.vertical, 12).padding(.horizontal, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(InfoDot.colours(kind).back, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityElement(children: .contain)
    }
}

/// Text that explains, in full.
struct Note: View {
    let text: String
    var size: CGFloat = 12.5
    var color = Tint.dim
    init(_ text: String, size: CGFloat = 12.5, color: Color = Tint.dim) { self.text = text; self.size = size; self.color = color }
    var body: some View {
        Text(text).font(.system(size: size)).lineSpacing(3).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Tell me when": a dim line with its switch.
struct SwitchLine: View {
    let title: String
    @Binding var on: Bool
    var body: some View {
        HStack {
            Text(title).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            Spacer(minLength: 8)
            Toggle(title, isOn: $on).toggleStyle(Switch())
        }
    }
}

/// How full something is.
struct FillBar: View {
    let percent: Int
    var warn = false
    var body: some View {
        GeometryReader { g in
            Capsule().fill(Tint.line)
                .overlay(alignment: .leading) { Capsule().fill(warn ? Tint.warnBar : Tint.okBar).frame(width: g.size.width * CGFloat(min(max(percent, 0), 100)) / 100) }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// Cells side by side, each with its share of the width.
struct Columns: Layout {
    let shares: [CGFloat]
    var pad: CGFloat = 12
    /// What each column but the first needs. When one would get less, they get
    /// this with less space between them, and the first column gets the rest.
    var least: [CGFloat]?

    private func widths(_ w: CGFloat) -> (gap: CGFloat, list: [CGFloat]) {
        let l = shares.map { w * $0 / total }
        guard let least, zip(l, least).dropFirst().contains(where: { $0 - 2 * pad < $1 }) else { return (pad, l) }
        let others = least.dropFirst().map { $0 + 10 }
        return (5, [max(0, w - others.reduce(0, +))] + others)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 600
        let c = widths(w)
        let h = subviews.indices.map { i in i < c.list.count ? subviews[i].sizeThatFits(.init(width: max(0, c.list[i] - c.gap - (i == 0 ? pad : c.gap)), height: nil)).height : 0 }.max() ?? 0
        return CGSize(width: w, height: h)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX
        let c = widths(b.width)
        for (i, v) in subviews.enumerated() where i < c.list.count {
            let w = c.list[i], left = i == 0 ? pad : c.gap
            v.place(at: CGPoint(x: x + left, y: b.midY), anchor: .leading, proposal: .init(width: max(0, w - left - c.gap), height: b.height))
            x += w
        }
    }

    private var total: CGFloat { max(shares.reduce(0, +), 1) }
}

/// A white card with a line of column names over its rows.
struct TableCard<Rows: View>: View {
    let columns: [(name: String, share: CGFloat)]
    @ViewBuilder let rows: Rows
    var body: some View {
        VStack(spacing: 0) {
            Columns(shares: columns.map(\.share)) {
                ForEach(columns.indices, id: \.self) { i in
                    Text(columns[i].name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim).lineLimit(1)
                }
            }
            .padding(.vertical, 9)
            .accessibilityHidden(true)
            rows
        }
        .whiteCard()
    }
}

/// A row of a table: a line above it, and blue when it is picked.
struct TableRow<Cells: View>: View {
    let shares: [CGFloat]
    var selected = false
    var action: (() -> Void)?
    @ViewBuilder let cells: Cells

    var body: some View {
        VStack(spacing: 0) {
            Rule()
            if let action {
                Button(action: action) { content.contentShape(Rectangle()) }.buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            } else { content }
        }
    }

    private var content: some View {
        Columns(shares: shares) { cells }.padding(.vertical, 11.5).background(selected ? Tint.selected : .clear, in: Rectangle())
    }
}

/// A name and a dim line under it.
struct TwoLines: View {
    let title: String
    let text: String
    var size: CGFloat = 14
    var sub: CGFloat = 12.5
    var weight: Font.Weight = .semibold
    init(_ title: String, _ text: String, size: CGFloat = 14, sub: CGFloat = 12.5, weight: Font.Weight = .semibold) { self.title = title; self.text = text; self.size = size; self.sub = sub; self.weight = weight }
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: size, weight: weight)).foregroundStyle(Tint.text)
            if !text.isEmpty { Text(text).font(.system(size: sub)).foregroundStyle(Tint.dim) }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A group's name over its table: "Work  5 servers".
struct GroupTitle: View {
    /// More room over a group than under its name.
    static let apart: CGFloat = 17
    let title: String
    let text: String
    /// Over boxes that have titles of their own.
    var large = false
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: large ? 15 : 13.5, weight: large ? .bold : .semibold)).foregroundStyle(Tint.text)
            Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        }
        .lineLimit(1).padding(.horizontal, 4)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// A page's list, which scrolls, with a dim note at the foot of the window.
struct PageBody<Main: View, Details: View>: View {
    let note: String
    var spacing: CGFloat = 10
    var onHover: (Bool) -> Void = { _ in }
    @ViewBuilder let main: Main
    @ViewBuilder let details: Details
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            GeometryReader { g in
                ScrollView {
                    VStack(alignment: .leading, spacing: spacing) {
                        main
                        Spacer(minLength: 12)
                        if !note.isEmpty { Note(note).padding(.horizontal, 4).padding(.bottom, 4) }
                    }
                    .padding(EdgeInsets(top: 8, leading: 24, bottom: 12, trailing: 18))
                    .frame(minHeight: g.size.height, alignment: .top)
                }
                .onHover(perform: onHover)
            }
            details
        }
    }
}
