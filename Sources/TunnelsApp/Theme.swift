import SwiftUI
import TunnelsCore

// The look of the small windows (`Design` has the main one's). Status is always shape + colour + words, never colour alone.

extension View {
    /// A card in a small window; tinted when it is the chosen one.
    func card(cornerRadius: CGFloat = 14, highlighted: Bool = false) -> some View {
        background(highlighted ? Tint.selected : Tint.card, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(highlighted ? Tint.blue : Tint.line))
    }

    /// The main action of a small window.
    func prominentButton() -> some View { buttonStyle(.pill(.primary)) }

    /// A secondary action.
    func softButton() -> some View { buttonStyle(.pill()) }
}

/// The last 24 hours as a bar: green up, red down, grey paused, faint where
/// the app was not running.
struct UptimeBar: View {
    let segments: [UptimeSegment]
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 1) {
                ForEach(segments.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(segments[i].color)
                        .frame(width: max(1, (geo.size.width - CGFloat(segments.count - 1)) / CGFloat(max(segments.count, 1))))
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

enum UptimeSegment: Equatable {
    case up, down, paused, unknown
    var color: Color {
        switch self {
        case .up: return Tint.green.opacity(0.7)
        case .down: return Tint.red.opacity(0.85)
        case .paused: return .gray.opacity(0.45)
        case .unknown: return .primary.opacity(0.08)
        }
    }
}

// MARK: - Bringing windows to the front

/// Tunnels is often without a Dock icon, and then macOS does not always bring
/// its windows in front of the app you were using. Every window uses this: when it appears
/// (or is opened again), the app activates and the window comes to the front
/// and takes the keyboard.
struct BringToFront: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FrontView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class FrontView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { Self.raise(window) }
        }

        static func raise(_ window: NSWindow) {
            if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
            window.collectionBehavior.insert(.moveToActiveSpace)
            // Lift it above other apps' windows for a moment, even if macOS
            // keeps another app active, then let it behave like any window.
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.level = .floating
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            // macOS may keep another app active, and then no window becomes key,
            // which is what the Dock icon otherwise follows.
            DockPresence.shared.update()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { window.level = .normal }
        }
    }
}

extension View {
    /// Opens this window in front of other apps, in the app's colours. See
    /// `BringToFront`.
    func opensInFront() -> some View {
        foregroundStyle(Tint.text)
            .tint(Tint.blue)
            .background(Tint.window)
            .background(BringToFront().frame(width: 0, height: 0))
    }
}

/// Brings every visible Tunnels window that has the given identifier, or the
/// last one, to the front; for windows that were already open.
@MainActor
enum WindowRaiser {
    static func raise(matching id: String? = nil) {
        let windows = NSApp.windows.filter { ($0.isVisible || $0.isMiniaturized) && !($0 is NSPanel) && $0.canBecomeKey }
        func fits(_ w: NSWindow) -> Bool { id.map { w.identifier?.rawValue.hasPrefix($0) == true } ?? true }
        // The one just opened is usually key already.
        let target = NSApp.keyWindow.flatMap { windows.contains($0) && fits($0) ? $0 : nil } ?? windows.last(where: fits)
        if let w = target { BringToFront.FrontView.raise(w) }
    }
}

// MARK: - Where Tunnels shows up

/// The choices under Settings › Appearance: the menu bar icon, the Dock icon
/// and what a click on the menu bar icon does. See `AppPresence`.
@MainActor
final class Presence: ObservableObject {
    static let shared = Presence()
    @AppStorage("menuBarIcon") var menuIcon = true { didSet { DockPresence.shared.update() } }
    @AppStorage("dockIcon") var dock: AppPresence.Dock = .whileOpen { didSet { DockPresence.shared.update() } }
    @AppStorage("menuBarClick") var click: AppPresence.MenuClick = .menu
}

/// Puts Tunnels in the Dock and Cmd-Tab, or takes it out, by the setting:
/// always, while one of its windows is open, or never.
@MainActor
final class DockPresence {
    static let shared = DockPresence()
    private var observers: [NSObjectProtocol] = []

    func start() {
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                // After the window has finished opening or closing.
                DispatchQueue.main.async { MainActor.assumeIsolated { DockPresence.shared.update() } }
            })
        }
    }

    /// A window of ours that a person would want to switch back to: titled,
    /// not the menu bar panel, and not closing.
    static func isAppWindow(_ w: NSWindow) -> Bool {
        (w.isVisible || w.isMiniaturized) && w.styleMask.contains(.titled) && !(w is NSPanel)
            && w.className != "NSStatusBarWindow" && !w.className.contains("MenuBarExtra")
    }

    func update() {
        let p = Presence.shared
        let open = NSApp.windows.contains(where: Self.isAppWindow)
        let wanted: NSApplication.ActivationPolicy =
            AppPresence.showsDockIcon(p.dock, menuIcon: p.menuIcon, windowOpen: open) ? .regular : .accessory
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        if wanted == .regular || open {
            // The Dock icon came or went; keep our window in front.
            if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        }
    }
}

// MARK: - A menu bar panel that fits its content

/// A `MenuBarExtra` window grows with its content but never shrinks: after
/// the first tunnel replaced the taller "Add your first tunnel" card, the
/// panel kept the old height and floated its content in the middle. This
/// measures the content and sets the window to that height, keeping its top
/// edge under the menu bar.
struct FitsPanelWindow: ViewModifier {
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { g in
                Color.clear.preference(key: PanelHeightKey.self, value: g.size.height)
            })
            .onPreferenceChange(PanelHeightKey.self) { height = $0 }
            .background(PanelWindowFitter(height: height).frame(width: 0, height: 0))
    }
}

private struct PanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct PanelWindowFitter: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> FitterView { FitterView() }
    func updateNSView(_ v: FitterView, context: Context) {
        v.height = height
        DispatchQueue.main.async { v.fit() }
    }

    final class FitterView: NSView {
        var height: CGFloat = 0
        private var observers: [NSObjectProtocol] = []
        /// Where the panel opened, under its menu bar icon. When SwiftUI
        /// resizes the window while it is open (a card grows or shrinks), it
        /// can also slide it sideways; the panel is put back here.
        private var anchorX: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            let nc = NotificationCenter.default
            // SwiftUI may set its own size and place again each time the panel opens.
            observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, let w = self.window else { return }
                    self.anchorX = w.frame.minX
                    self.fit()
                }
            })
            observers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.anchorX = nil
            })
            for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
                observers.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    DispatchQueue.main.async { self?.fit() }
                })
            }
            DispatchQueue.main.async { self.fit() }
        }

        func fit() {
            guard let window, height > 1 else { return }
            let content = window.contentRect(forFrameRect: window.frame)
            let x = anchorX ?? window.frame.minX
            guard abs(content.height - height) > 0.5 || abs(window.frame.minX - x) > 0.5 else { return }
            let target = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.minY, width: content.width, height: height))
            var f = window.frame
            f.origin.y = f.maxY - target.height   // keep the top edge in place
            f.size.height = target.height
            f.origin.x = x                        // and the left edge under the icon
            window.setFrame(f, display: true, animate: false)
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

extension View {
    /// Keeps the menu bar panel exactly as tall as its content.
    func fitsPanelWindow() -> some View { modifier(FitsPanelWindow()) }
}
