import XCTest
@testable import TunnelsCore

final class DBusWireTests: XCTestCase {
    func testKnownBytes() {
        var w = DBusWriter()
        w.write(.byte(1))
        w.write(.uint32(0x01020304))
        w.write(.string("hi"))
        // y at 0, pad to 4, u32 LE, then string: len 2, "hi", NUL.
        XCTAssertEqual(w.bytes, [1, 0, 0, 0, 4, 3, 2, 1, 2, 0, 0, 0, 0x68, 0x69, 0])
        var a = DBusWriter()
        a.write(.array("x", [.int64(1)]))
        // Length 8, then padding to 8 that isn't counted in the length.
        XCTAssertEqual(a.bytes, [8, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0])
    }

    func testRoundTripOfEveryType() throws {
        let values: [DBusValue] = [
            .byte(7), .bool(true), .int32(-5), .uint32(9), .int64(-1 << 40), .uint64(1 << 50), .double(2.5),
            .string("héllo"), .objectPath("/a/b"), .signature("a{sv}"),
            .array("s", []), .strings(["a", "bb"]),
            .properties([("label", .string("x")), ("enabled", .bool(false)), ("n", .array("(iiay)", [.structure([.int32(1), .int32(1), .array("y", [.byte(255)])])]))]),
            .structure([.int32(0), .properties([]), .array("v", [.variant(.structure([.int32(1), .properties([]), .array("v", [])]))])]),
        ]
        var w = DBusWriter()
        for v in values { w.write(v) }
        var r = DBusReader(w.bytes)
        XCTAssertEqual(try r.read(values.map(\.signature).joined()), values)
        XCTAssertEqual(r.pos, w.bytes.count)
    }

    func testMessageRoundTripAndPartialInput() throws {
        var m = DBusMessage.call("org.x", "/p", "org.x.I", "Do", [.string("a"), .int32(3)])
        m.sender = ":1.4"
        let bytes = m.encoded(serial: 42)
        XCTAssertNil(try DBusMessage.decode(Array(bytes.prefix(bytes.count - 1))))
        let (back, used) = try XCTUnwrap(DBusMessage.decode(bytes + [0x6C]))
        XCTAssertEqual(used, bytes.count)
        XCTAssertEqual(back.serial, 42)
        XCTAssertEqual(back.member, "Do")
        XCTAssertEqual(back.body, m.body)
        XCTAssertEqual(back.sender, ":1.4")
        let reply = back.reply([.bool(true)])
        XCTAssertEqual(reply.replySerial, 42)
        XCTAssertEqual(reply.destination, ":1.4")
    }

    func testBadInputThrowsInsteadOfCrashing() {
        XCTAssertThrowsError(try DBusMessage.decode([UInt8](repeating: 0x42, count: 32)))
        var r = DBusReader([5, 0, 0, 0, 0x61])
        XCTAssertThrowsError(try r.read("s"))
        var r2 = DBusReader([1, 0, 0, 0])
        XCTAssertThrowsError(try r2.read("a{s"))
    }
}

final class TrayMenuTests: XCTestCase {
    private func s(_ name: String, _ state: String, paused: Bool = false, url: String? = nil, problem: String? = nil) -> TunnelSummary {
        var t = TunnelSummary(id: UUID(), name: name, paused: paused, status: state == "up" ? "Up for 12 min" : state.capitalized,
                              description: "", state: state, url: url)
        t.problem = problem
        return t
    }

    func testMatchesTheMockup() {
        let list = [s("Staging DB", "up", url: "http://localhost:8080/"), s("Home lab Grafana", "up"),
                    s("Cloud web", "failed", problem: "The server's identity changed. Check it before trusting it.")]
        let m = TrayMenu.make(list)
        XCTAssertEqual(m.header, "2 up · 1 needs you")
        XCTAssertEqual(m.status, "NeedsAttention")
        XCTAssertEqual(m.look, .failed)
        let labels = m.items.map(\.label)
        XCTAssertEqual(labels[0], "2 up · 1 needs you")
        XCTAssertFalse(m.items[0].enabled)
        XCTAssertTrue(m.items[1].separator)
        XCTAssertEqual(labels[2], "✓  Staging DB — Up for 12 min")
        XCTAssertEqual(labels[4], "!  Cloud web — Failed: the server's identity changed")
        XCTAssertEqual(Array(labels.suffix(4)), ["Share a port…", "Pause all", "Open Tunnels (tunnels ui)", "Quit"])
        XCTAssertEqual(m.items[2].children.map(\.label), ["Pause", "Open http://localhost:8080/", "Open a shell on the server"])
        XCTAssertEqual(m.items[4].children.map(\.label), ["Reconnect", "Open Tunnels to fix it"])
        XCTAssertEqual(m.items[4].children[0].action, .reconnect(list[2].id))
        // With the window installed, the menu opens it, at the tunnel that failed.
        XCTAssertEqual(m.items[4].children[1].action, .openUI(list[2].id))
        XCTAssertEqual(Array(TrayMenu.make(list, window: true).items.map(\.label).suffix(2)), ["Open Tunnels", "Quit"])
        // Every id is different, so a click finds the right item.
        func ids(_ i: [TrayMenu.Item]) -> [Int32] { i.flatMap { [$0.id] + ids($0.children) } }
        XCTAssertEqual(Set(ids(m.items)).count, ids(m.items).count)
        XCTAssertEqual(m.item(m.items[2].children[0].id)?.action, .pause(list[0].id))
    }

    func testHeaderAndIconForOtherStates() {
        XCTAssertEqual(TrayMenu.make([]).header, "No tunnels yet")
        let paused = TrayMenu.make([s("a", "paused", paused: true)])
        XCTAssertEqual(paused.header, "All paused")
        XCTAssertEqual(paused.look, .paused)
        XCTAssertTrue(paused.items.contains { $0.action == .resumeAll })
        XCTAssertEqual(paused.items[2].children.map(\.label), ["Resume"])
        let waiting = TrayMenu.make([s("a", "up"), s("b", "waiting")])
        XCTAssertEqual(waiting.header, "1 up · 1 waiting")
        XCTAssertEqual(waiting.look, .waiting)
        XCTAssertEqual(waiting.items[3].children.map(\.label), ["Reconnect now", "Pause"])
        let down = TrayMenu.make(nil)
        XCTAssertEqual(down.look, .notRunning)
        XCTAssertTrue(down.items.contains { $0.action == .startService })
    }

    func testPixmapsDifferByShapeNotJustColour() {
        func shape(_ l: TrayMenu.IconLook) -> [Bool] {
            let p = TrayMenu.pixmap(l, size: 22)
            return stride(from: 0, to: p.count, by: 4).map { p[$0] != 0 }
        }
        XCTAssertEqual(TrayMenu.pixmap(.up, size: 22).count, 22 * 22 * 4)
        let looks: [TrayMenu.IconLook] = [.up, .paused, .failed, .waiting, .empty]
        XCTAssertEqual(Set(looks.map(shape)).count, looks.count)
    }
}

#if os(Linux)
/// The tray on a real (private) session bus, seen by a fake panel.
final class TrayOnRealBusTests: XCTestCase {
    func testPanelSeesTheItemAndItsMenuAndClicksWork() throws {
        guard let daemon = Spawn.which("dbus-daemon") else { throw XCTSkip("dbus-daemon is not installed") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tray-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let address = "unix:path=\(dir.path)/bus"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: daemon)
        p.arguments = ["--session", "--nofork", "--nopidfile", "--address=\(address)"]
        try p.run()
        defer { p.terminate() }
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: dir.path + "/bus") { usleep(50_000) }

        // The panel: owns the watcher name and remembers who registered.
        let panel = try DBusConnection(address: address)
        defer { panel.shutdown() }
        let registered = DispatchSemaphore(value: 0)
        var registeredName: String?
        panel.onCall = { m in
            guard m.member == "RegisterStatusNotifierItem" else { return nil }
            registeredName = m.body.first?.string
            registered.signal()
            return m.reply()
        }
        XCTAssertTrue(try panel.requestName("org.kde.StatusNotifierWatcher"))

        let bus = try DBusConnection(address: address)
        defer { bus.shutdown() }
        let clicked = DispatchSemaphore(value: 0)
        var actions: [TrayMenu.Action] = []
        let tray = TrayIcon(bus: bus) { a in actions.append(a); clicked.signal() }
        let up = TunnelSummary(id: UUID(), name: "Staging DB", paused: false, status: "Up for 3 min", description: "", state: "up")
        tray.update(TrayMenu.make([up]))
        try tray.start()
        XCTAssertEqual(registered.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(registeredName, tray.serviceName)

        let all = try panel.call(.call(tray.serviceName, TrayIcon.itemPath, "org.freedesktop.DBus.Properties", "GetAll",
                                       [.string("org.kde.StatusNotifierItem")]))
        let props = try XCTUnwrap(all.body.first)
        XCTAssertEqual(props["Status"]?.string, "Active")
        XCTAssertEqual(props["Menu"]?.string, TrayIcon.menuPath)
        XCTAssertEqual(props["Title"]?.string, "Tunnels · 1 up")
        XCTAssertEqual(props["IconName"]?.string, "network-vpn")

        let layout = try panel.call(.call(tray.serviceName, TrayIcon.menuPath, "com.canonical.dbusmenu", "GetLayout",
                                          [.int32(0), .int32(-1), .strings([])]))
        guard case .structure(let root)? = layout.body.last, case .array(_, let kids) = root[2] else { return XCTFail("\(layout.body)") }
        let labels: [String] = kids.compactMap {
            guard case .variant(.structure(let f)) = $0 else { return nil }
            return f[1]["label"]?.string
        }
        XCTAssertEqual(labels.first, "1 up")
        XCTAssertTrue(labels.contains("✓  Staging DB — Up for 3 min"))
        XCTAssertTrue(labels.contains("Pause all"))

        let pauseAll = try XCTUnwrap(tray.current.items.first { $0.action == .pauseAll })
        _ = try panel.call(.call(tray.serviceName, TrayIcon.menuPath, "com.canonical.dbusmenu", "Event",
                                 [.int32(pauseAll.id), .string("clicked"), .variant(.int32(0)), .uint32(0)]))
        XCTAssertEqual(clicked.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(actions, [.pauseAll])

        // A change is announced, so the panel reads the menu again.
        try panel.addMatch("type='signal',interface='com.canonical.dbusmenu'")
        let updated = DispatchSemaphore(value: 0)
        panel.onSignal = { m in if m.member == "LayoutUpdated" { updated.signal() } }
        var paused = up
        paused.paused = true
        paused.state = "paused"
        tray.update(TrayMenu.make([paused]))
        XCTAssertEqual(updated.wait(timeout: .now() + 5), .success)
        let st = try panel.call(.call(tray.serviceName, TrayIcon.itemPath, "org.freedesktop.DBus.Properties", "Get",
                                      [.string("org.kde.StatusNotifierItem"), .string("Title")]))
        XCTAssertEqual(st.body.first?.string, "Tunnels · All paused")
        // Unknown methods get an error, not silence.
        XCTAssertThrowsError(try panel.call(.call(tray.serviceName, "/nope", "x.y", "Z")))
    }
}
#endif
