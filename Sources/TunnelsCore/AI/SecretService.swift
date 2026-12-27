#if os(Linux)
import Foundation

/// The desktop's keyring (GNOME Keyring, KWallet, KeePassXC), over the bus it
/// answers on. The window and the `tunnels` command share this one, so a
/// sign-in made in one works in the other. Never a file.
public final class DesktopKeyring: AISecrets, @unchecked Sendable {
    static let service = "org.freedesktop.secrets", root = "/org/freedesktop/secrets"
    static let schema = "io.github.k4but0s4n.Tunnels.AI"
    /// Someone types the keyring's password.
    static let patience: TimeInterval = 120

    public init() {}

    public func load(_ account: String) throws -> String? {
        try with { bus, session in
            guard let item = try self.find(account, bus) else { return nil }
            let r = try self.call(bus, item, "Item", "GetSecret", [.objectPath(session)])
            guard case .structure(let f)? = r.first, f.count == 4, case .array(_, let bytes) = f[2] else { return nil }
            return String(decoding: bytes.compactMap { v -> UInt8? in if case .byte(let b) = v { return b }; return nil }, as: UTF8.self)
        }
    }

    public func save(_ secret: String, _ account: String) throws {
        _ = try with { bus, session -> String? in
            let place = Self.root + "/aliases/default"
            try self.unlock([place], bus)
            let r = try self.call(bus, place, "Collection", "CreateItem", [
                DBusValue.properties([("org.freedesktop.Secret.Item.Label", .string("Tunnels: AI")),
                                      ("org.freedesktop.Secret.Item.Attributes", self.attributes(account))]),
                .structure([.objectPath(session), .array("y", []), .array("y", secret.utf8.map { .byte($0) }), .string("text/plain")]),
                .bool(true)], timeout: Self.patience)
            if let prompt = r.last?.string, prompt != "/" { try self.answer(prompt, bus) }
            return nil
        }
    }

    public func forget(_ account: String) throws {
        _ = try with { bus, _ -> String? in
            if let item = try self.find(account, bus), let prompt = try self.call(bus, item, "Item", "Delete", []).first?.string, prompt != "/" { try self.answer(prompt, bus) }
            return nil
        }
    }

    // MARK: Talking to it

    private func attributes(_ account: String) -> DBusValue {
        .array("{ss}", [.dictEntry(.string("xdg:schema"), .string(Self.schema)), .dictEntry(.string("account"), .string(account))])
    }

    private func with<T>(_ f: (DBusConnection, String) throws -> T) throws -> T {
        do {
            let bus = try DBusConnection.session()
            defer { bus.shutdown() }
            // "plain": the bus is this person's own, and nobody else can listen.
            let r = try call(bus, Self.root, "Service", "OpenSession", [.string("plain"), .variant(.string(""))], timeout: 30)
            guard let session = r.last?.string else { throw AIProblem.keyring(Wording.AI.noKeyring) }
            return try f(bus, session)
        } catch let p as AIProblem { throw p } catch let DBusError.remote(name, message) {
            throw AIProblem.keyring(name.hasSuffix("ServiceUnknown") || name.hasSuffix("NotFound") ? Wording.AI.noKeyring : SafeText.line(message, limit: 200))
        } catch { throw AIProblem.keyring(Wording.AI.noKeyring) }
    }

    private func call(_ bus: DBusConnection, _ path: String, _ interface: String, _ member: String, _ body: [DBusValue], timeout: TimeInterval = 10) throws -> [DBusValue] {
        try bus.call(.call(Self.service, path, "org.freedesktop.Secret." + interface, member, body), timeout: timeout).body
    }

    private func find(_ account: String, _ bus: DBusConnection) throws -> String? {
        let r = try call(bus, Self.root, "Service", "SearchItems", [attributes(account)])
        func paths(_ v: DBusValue) -> [String] { if case .array(_, let l) = v { return l.compactMap(\.string) }; return [] }
        guard r.count == 2 else { return nil }
        if let open = paths(r[0]).first { return open }
        guard let locked = paths(r[1]).first else { return nil }
        try unlock([locked], bus)
        return locked
    }

    private func unlock(_ paths: [String], _ bus: DBusConnection) throws {
        let r = try call(bus, Self.root, "Service", "Unlock", [.array("o", paths.map { .objectPath($0) })])
        if let prompt = r.last?.string, prompt != "/" { try answer(prompt, bus) }
    }

    /// The desktop asks for the keyring's password, in its own window.
    private func answer(_ prompt: String, _ bus: DBusConnection) throws {
        let done = DispatchSemaphore(value: 0), dismissed = Locked(true)
        bus.onSignal = { m in
            guard m.path == prompt, m.member == "Completed" else { return }
            if case .bool(let d)? = m.body.first { dismissed.with { $0 = d } }
            done.signal()
        }
        _ = try bus.call(.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch",
                               [.string("type='signal',interface='org.freedesktop.Secret.Prompt',path='\(prompt)'")]))
        _ = try call(bus, prompt, "Prompt", "Prompt", [.string("")])
        guard done.wait(timeout: .now() + Self.patience) == .success, !dismissed.with({ $0 }) else { throw AIProblem.keyring(Wording.AI.keyringLocked) }
    }
}
#endif
