import Foundation

/// The Linux tray menu (GNOME with the AppIndicator extension, KDE, Xfce,
/// Cinnamon…), as in the LinuxTray mockup: a line with what needs you, one
/// row per tunnel with its own submenu, then Share a port…, Pause all, Open
/// Tunnels and Quit. Built from the same summaries as `tunnels list`.
public struct TrayMenu: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case pause(UUID), resume(UUID), reconnect(UUID), shell(UUID)
        case openURL(String)
        case pauseAll, resumeAll
        case share, startService, quit
        /// The window, or `tunnels ui` where it isn't installed; at a tunnel, or not.
        case openUI(UUID?)
    }

    public struct Item: Equatable, Sendable {
        public var id: Int32
        public var label: String
        public var enabled = true
        public var separator = false
        public var action: Action?
        public var children: [Item] = []
    }

    public var header: String
    /// Active, or NeedsAttention when a tunnel failed.
    public var status: String
    public var iconName: String
    public var look: IconLook
    public var items: [Item]

    public enum IconLook: String, Sendable { case up, paused, failed, waiting, empty, notRunning }

    public static func mark(_ state: String?) -> String {
        switch state {
        case "up": return "✓"
        case "paused": return "❙❙"
        case "failed": return "!"
        case "standby": return "◦"
        default: return "…"
        }
    }

    /// The header: "2 up · 1 needs you", "All paused", "No tunnels yet".
    public static func header(_ list: [TunnelSummary]) -> String {
        guard !list.isEmpty else { return "No tunnels yet" }
        let up = list.filter { $0.state == "up" }.count
        let failed = list.filter { $0.state == "failed" }.count
        let paused = list.filter { $0.paused }.count
        if paused == list.count { return "All paused" }
        var parts = ["\(up) up"]
        if failed > 0 { parts.append("\(failed) need\(failed == 1 ? "s" : "") you") }
        let waiting = list.count - up - failed - paused
        if waiting > 0 && failed == 0 { parts.append("\(waiting) waiting") }
        return parts.joined(separator: " · ")
    }

    /// `window`: the app's window is installed, so it opens instead of `tunnels ui`.
    public static func make(_ list: [TunnelSummary]?, window: Bool = false) -> TrayMenu {
        var next: Int32 = 1
        func item(_ label: String, _ action: Action?, enabled: Bool = true, children: [Item] = []) -> Item {
            defer { next += 1 }
            return Item(id: next, label: label, enabled: enabled, action: action, children: children)
        }
        func separator() -> Item {
            defer { next += 1 }
            return Item(id: next, label: "", separator: true)
        }

        guard let list else {
            return TrayMenu(header: "Tunnels isn't running", status: "NeedsAttention", iconName: "network-error",
                            look: .notRunning, items: [
                                item("Tunnels isn't running", nil, enabled: false),
                                separator(),
                                item("Start Tunnels", .startService),
                                item("Quit", .quit),
                            ])
        }

        let header = header(list)
        var items = [item(header, nil, enabled: false), separator()]
        for t in list {
            var sub: [Item] = []
            if t.state == "failed" {
                sub.append(item("Reconnect", .reconnect(t.id)))
                sub.append(item("Open Tunnels to fix it", .openUI(t.id)))
            } else if t.paused {
                sub.append(item("Resume", .resume(t.id)))
            } else {
                if t.state == "waiting" { sub.append(item("Reconnect now", .reconnect(t.id))) }
                sub.append(item("Pause", .pause(t.id)))
            }
            if t.state == "up", let u = t.url { sub.append(item("Open \(u)", .openURL(u))) }
            // Over the tunnel's own login, so no new one is counted.
            if t.state == "up" { sub.append(item("Open a shell on the server", .shell(t.id))) }
            let problem = t.state == "failed" ? (t.problem.map { ": " + Wording.shortFailure($0) } ?? "") : ""
            let status = t.state == "failed" ? "Failed" + problem : t.status
            items.append(item("\(mark(t.state))  \(t.name) — \(status)", nil, children: sub))
        }
        if !list.isEmpty { items.append(separator()) }
        items.append(item("Share a port…", .share))
        if !list.isEmpty {
            let allPaused = list.allSatisfy(\.paused)
            items.append(allPaused ? item("Resume all", .resumeAll) : item("Pause all", .pauseAll))
        }
        items.append(item(window ? "Open Tunnels" : "Open Tunnels (tunnels ui)", .openUI(nil)))
        items.append(item("Quit", .quit))

        let failed = list.contains { $0.state == "failed" }
        let look: IconLook
        let icon: String
        if failed { look = .failed; icon = "network-error" }
        else if list.isEmpty { look = .empty; icon = "network-vpn-disconnected" }
        else if list.allSatisfy(\.paused) { look = .paused; icon = "network-vpn-disconnected" }
        else if list.contains(where: { !$0.paused && $0.state != "up" && $0.state != "standby" }) { look = .waiting; icon = "network-vpn-acquiring" }
        else { look = .up; icon = "network-vpn" }
        return TrayMenu(header: header, status: failed ? "NeedsAttention" : "Active", iconName: icon, look: look, items: items)
    }

    public func item(_ id: Int32) -> Item? {
        func find(_ list: [Item]) -> Item? {
            for i in list {
                if i.id == id { return i }
                if let c = find(i.children) { return c }
            }
            return nil
        }
        return find(items)
    }

    /// A plain picture for hosts whose icon theme has none of our names: a
    /// ring (the tunnel), with a mark in the corner whose shape says the
    /// state (dot up, two bars paused, "!" failed, three dots waiting, an
    /// empty ring for nothing running). ARGB32, big-endian, as the spec asks.
    public static func pixmap(_ look: IconLook, size: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: size * size * 4)
        let s = Double(size)
        func set(_ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8)) {
            guard x >= 0, y >= 0, x < size, y < size else { return }
            let i = (y * size + x) * 4
            px[i] = 255; px[i + 1] = c.0; px[i + 2] = c.1; px[i + 3] = c.2
        }
        let fg: (UInt8, UInt8, UInt8) = (0xDD, 0xDD, 0xDD)
        let c = s * 0.42, r = s * 0.34, w = max(1.5, s * 0.09)
        for y in 0..<size { for x in 0..<size {
            let d = ((Double(x) + 0.5 - c) * (Double(x) + 0.5 - c) + (Double(y) + 0.5 - c) * (Double(y) + 0.5 - c)).squareRoot()
            if abs(d - r) <= w / 2 { set(x, y, fg) }
        } }
        let bx = s * 0.74, by = s * 0.74, br = s * 0.24
        let green: (UInt8, UInt8, UInt8) = (0x4C, 0xC2, 0x6E), yellow: (UInt8, UInt8, UInt8) = (0xF2, 0xC0, 0x3B)
        let red: (UInt8, UInt8, UInt8) = (0xF0, 0x5A, 0x52), grey: (UInt8, UInt8, UInt8) = (0xAA, 0xAA, 0xAA)
        for y in 0..<size { for x in 0..<size {
            let dx = Double(x) + 0.5 - bx, dy = Double(y) + 0.5 - by
            let inBadge = dx * dx + dy * dy <= br * br
            switch look {
            case .up: if inBadge { set(x, y, green) }
            case .paused:
                if abs(dy) <= br, (abs(dx + br * 0.45) <= br * 0.25 || abs(dx - br * 0.45) <= br * 0.25) { set(x, y, yellow) }
            case .failed:
                if abs(dx) <= br * 0.3, dy >= -br, dy <= br * 0.35 { set(x, y, red) }
                if abs(dx) <= br * 0.3, dy >= br * 0.65, dy <= br { set(x, y, red) }
            case .waiting:
                for k in [-1.0, 0, 1] where (dx - k * br * 0.75) * (dx - k * br * 0.75) + dy * dy <= br * br * 0.09 { set(x, y, grey) }
            case .empty, .notRunning: break
            }
        } }
        return px
    }
}

/// The tray icon on the session bus: a StatusNotifierItem with a dbusmenu.
/// `onAction` runs on the D-Bus thread; hand slow work to another queue.
public final class TrayIcon: @unchecked Sendable {
    public static let itemPath = "/StatusNotifierItem"
    public static let menuPath = "/MenuBar"
    static let watcher = "org.kde.StatusNotifierWatcher"

    private let bus: DBusConnection
    private let onAction: (TrayMenu.Action) -> Void
    private let lock = NSLock()
    private var menu = TrayMenu.make([])
    private var revision: UInt32 = 1
    public let serviceName: String

    public init(bus: DBusConnection, onAction: @escaping (TrayMenu.Action) -> Void) {
        self.bus = bus
        self.onAction = onAction
        serviceName = "org.kde.StatusNotifierItem-\(getpid())-1"
        bus.onCall = { [weak self] m in self?.answer(m) }
        bus.onSignal = { [weak self] m in
            // The panel (or GNOME Shell) restarted: say we're here again.
            guard m.member == "NameOwnerChanged", m.body.first?.string == Self.watcher,
                  m.body.count == 3, m.body[2].string?.isEmpty == false else { return }
            DispatchQueue.global().async { try? self?.register() }
        }
    }

    /// Takes the item's name and tells the tray host about it. Throws when
    /// there is no tray host (GNOME without the AppIndicator extension).
    public func start() throws {
        _ = try bus.requestName(serviceName)
        try? bus.addMatch("type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='\(Self.watcher)'")
        try register()
    }

    func register() throws {
        _ = try bus.call(.call(Self.watcher, "/StatusNotifierWatcher", Self.watcher, "RegisterStatusNotifierItem",
                               [.string(serviceName)]))
    }

    public var current: TrayMenu { lock.lock(); defer { lock.unlock() }; return menu }

    /// Shows a new menu; nothing is sent when it didn't change.
    public func update(_ new: TrayMenu) {
        lock.lock()
        guard new != menu else { lock.unlock(); return }
        let old = menu
        menu = new
        revision &+= 1
        let rev = revision
        lock.unlock()
        let item = "org.kde.StatusNotifierItem"
        var signals: [DBusMessage] = [.signal(Self.menuPath, "com.canonical.dbusmenu", "LayoutUpdated", [.uint32(rev), .int32(0)])]
        if old.status != new.status { signals.append(.signal(Self.itemPath, item, "NewStatus", [.string(new.status)])) }
        if old.iconName != new.iconName || old.look != new.look { signals.append(.signal(Self.itemPath, item, "NewIcon")) }
        if old.header != new.header {
            signals.append(.signal(Self.itemPath, item, "NewTitle"))
            signals.append(.signal(Self.itemPath, item, "NewToolTip"))
        }
        for s in signals { _ = try? bus.send(s) }
    }

    // MARK: Answers

    private func itemProperties(_ m: TrayMenu) -> [(String, DBusValue)] {
        let pix: (Int) -> DBusValue = { n in .structure([.int32(Int32(n)), .int32(Int32(n)), .array("y", TrayMenu.pixmap(m.look, size: n).map(DBusValue.byte))]) }
        let pixmaps = DBusValue.array("(iiay)", [pix(22), pix(44)])
        return [
            ("Category", .string("ApplicationStatus")),
            ("Id", .string("tunnels")),
            ("Title", .string("Tunnels · " + m.header)),
            ("Status", .string(m.status)),
            ("WindowId", .int32(0)),
            ("IconName", .string(m.iconName)),
            ("IconPixmap", pixmaps),
            ("AttentionIconName", .string("network-error")),
            ("AttentionIconPixmap", pixmaps),
            ("OverlayIconName", .string("")),
            ("IconThemePath", .string("")),
            ("ToolTip", .structure([.string(m.iconName), .array("(iiay)", []), .string("Tunnels"), .string(m.header)])),
            ("ItemIsMenu", .bool(true)),
            ("Menu", .objectPath(Self.menuPath)),
        ]
    }

    private static func escape(_ label: String) -> String { label.replacingOccurrences(of: "_", with: "__") }

    private static func props(_ i: TrayMenu.Item) -> [(String, DBusValue)] {
        if i.separator { return [("type", .string("separator"))] }
        var p: [(String, DBusValue)] = [("label", .string(escape(i.label))), ("enabled", .bool(i.enabled)), ("visible", .bool(true))]
        if !i.children.isEmpty { p.append(("children-display", .string("submenu"))) }
        return p
    }

    private static func layout(_ i: TrayMenu.Item, depth: Int) -> DBusValue {
        let kids = depth == 0 ? [] : i.children.map { DBusValue.variant(layout($0, depth: depth - 1)) }
        return .structure([.int32(i.id), .properties(props(i)), .array("v", kids)])
    }

    private func answer(_ m: DBusMessage) -> DBusMessage? {
        let current = self.current
        lock.lock(); let rev = revision; lock.unlock()
        switch (m.path, m.interface, m.member) {
        case (_, "org.freedesktop.DBus.Introspectable", "Introspect"):
            return m.reply([.string(Self.introspection(m.path ?? "/"))])
        case (Self.itemPath, "org.freedesktop.DBus.Properties", "GetAll"):
            return m.reply([.properties(itemProperties(current))])
        case (Self.itemPath, "org.freedesktop.DBus.Properties", "Get"):
            let name = m.body.count > 1 ? m.body[1].string ?? "" : ""
            guard let v = itemProperties(current).first(where: { $0.0 == name })?.1 else {
                return m.error("org.freedesktop.DBus.Error.UnknownProperty", "No property \(name)")
            }
            return m.reply([.variant(v)])
        case (Self.itemPath, "org.kde.StatusNotifierItem", "Activate"),
             (Self.itemPath, "org.kde.StatusNotifierItem", "SecondaryActivate"):
            onAction(.openUI(nil))
            return m.reply()
        case (Self.itemPath, "org.kde.StatusNotifierItem", _):
            return m.reply()

        case (Self.menuPath, "org.freedesktop.DBus.Properties", "GetAll"):
            return m.reply([.properties(Self.menuProperties)])
        case (Self.menuPath, "org.freedesktop.DBus.Properties", "Get"):
            let name = m.body.count > 1 ? m.body[1].string ?? "" : ""
            guard let v = Self.menuProperties.first(where: { $0.0 == name })?.1 else {
                return m.error("org.freedesktop.DBus.Error.UnknownProperty", "No property \(name)")
            }
            return m.reply([.variant(v)])
        case (Self.menuPath, "com.canonical.dbusmenu", "GetLayout"):
            let parent = Int32(m.body.first?.int ?? 0)
            let depth = m.body.count > 1 ? m.body[1].int ?? -1 : -1
            let root = TrayMenu.Item(id: 0, label: "", children: current.items)
            guard let start = parent == 0 ? root : current.item(parent) else {
                return m.error("org.freedesktop.DBus.Error.InvalidArgs", "No menu item \(parent)")
            }
            return m.reply([.uint32(rev), Self.layout(start, depth: depth < 0 ? 64 : depth)])
        case (Self.menuPath, "com.canonical.dbusmenu", "GetGroupProperties"):
            var ids: [Int32] = []
            if case .array(_, let list)? = m.body.first { ids = list.compactMap { $0.int.map(Int32.init) } }
            let root = TrayMenu.Item(id: 0, label: "", children: current.items)
            let found = ids.compactMap { $0 == 0 ? root : current.item($0) }
            return m.reply([.array("(ia{sv})", found.map { .structure([.int32($0.id), .properties(Self.props($0))]) })])
        case (Self.menuPath, "com.canonical.dbusmenu", "GetProperty"):
            let id = Int32(m.body.first?.int ?? -1)
            let name = m.body.count > 1 ? m.body[1].string ?? "" : ""
            guard let i = current.item(id), let v = Self.props(i).first(where: { $0.0 == name })?.1 else {
                return m.error("org.freedesktop.DBus.Error.InvalidArgs", "No property \(name) on \(id)")
            }
            return m.reply([.variant(v)])
        case (Self.menuPath, "com.canonical.dbusmenu", "Event"):
            let id = Int32(m.body.first?.int ?? -1)
            if m.body.count > 1, m.body[1].string == "clicked", let a = current.item(id)?.action { onAction(a) }
            return m.reply()
        case (Self.menuPath, "com.canonical.dbusmenu", "EventGroup"):
            var missing: [DBusValue] = []
            if case .array(_, let events)? = m.body.first {
                for case .structure(let f) in events where f.count >= 2 {
                    let id = Int32(f[0].int ?? -1)
                    if let i = current.item(id) {
                        if f[1].string == "clicked", let a = i.action { onAction(a) }
                    } else {
                        missing.append(.int32(id))
                    }
                }
            }
            return m.reply([.array("i", missing)])
        case (Self.menuPath, "com.canonical.dbusmenu", "AboutToShow"):
            return m.reply([.bool(false)])
        case (Self.menuPath, "com.canonical.dbusmenu", "AboutToShowGroup"):
            return m.reply([.array("i", []), .array("i", [])])
        default:
            return nil
        }
    }

    private static let menuProperties: [(String, DBusValue)] = [
        ("Version", .uint32(3)),
        ("TextDirection", .string("ltr")),
        ("Status", .string("normal")),
        ("IconThemePath", .strings([])),
    ]

    static func introspection(_ path: String) -> String {
        let head = "<!DOCTYPE node PUBLIC \"-//freedesktop//DTD D-BUS Object Introspection 1.0//EN\" \"http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd\">\n<node>"
        switch path {
        case itemPath:
            return head + """
            <interface name="org.kde.StatusNotifierItem">
            <property name="Category" type="s" access="read"/><property name="Id" type="s" access="read"/>
            <property name="Title" type="s" access="read"/><property name="Status" type="s" access="read"/>
            <property name="WindowId" type="i" access="read"/><property name="IconName" type="s" access="read"/>
            <property name="IconPixmap" type="a(iiay)" access="read"/><property name="AttentionIconName" type="s" access="read"/>
            <property name="AttentionIconPixmap" type="a(iiay)" access="read"/><property name="OverlayIconName" type="s" access="read"/>
            <property name="IconThemePath" type="s" access="read"/>
            <property name="ToolTip" type="(sa(iiay)ss)" access="read"/><property name="ItemIsMenu" type="b" access="read"/>
            <property name="Menu" type="o" access="read"/>
            <method name="Activate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
            <method name="SecondaryActivate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
            <method name="ContextMenu"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
            <method name="Scroll"><arg type="i" direction="in"/><arg type="s" direction="in"/></method>
            <signal name="NewTitle"/><signal name="NewIcon"/><signal name="NewAttentionIcon"/><signal name="NewToolTip"/>
            <signal name="NewStatus"><arg type="s"/></signal>
            </interface></node>
            """
        case menuPath:
            return head + """
            <interface name="com.canonical.dbusmenu">
            <property name="Version" type="u" access="read"/><property name="TextDirection" type="s" access="read"/>
            <property name="Status" type="s" access="read"/><property name="IconThemePath" type="as" access="read"/>
            <method name="GetLayout"><arg type="i" direction="in"/><arg type="i" direction="in"/><arg type="as" direction="in"/>
            <arg type="u" direction="out"/><arg type="(ia{sv}av)" direction="out"/></method>
            <method name="GetGroupProperties"><arg type="ai" direction="in"/><arg type="as" direction="in"/><arg type="a(ia{sv})" direction="out"/></method>
            <method name="GetProperty"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
            <method name="Event"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="in"/><arg type="u" direction="in"/></method>
            <method name="EventGroup"><arg type="a(isvu)" direction="in"/><arg type="ai" direction="out"/></method>
            <method name="AboutToShow"><arg type="i" direction="in"/><arg type="b" direction="out"/></method>
            <method name="AboutToShowGroup"><arg type="ai" direction="in"/><arg type="ai" direction="out"/><arg type="ai" direction="out"/></method>
            <signal name="ItemsPropertiesUpdated"><arg type="a(ia{sv})"/><arg type="a(ias)"/></signal>
            <signal name="LayoutUpdated"><arg type="u"/><arg type="i"/></signal>
            </interface></node>
            """
        default:
            return head + "<node name=\"StatusNotifierItem\"/><node name=\"MenuBar\"/></node>"
        }
    }
}
