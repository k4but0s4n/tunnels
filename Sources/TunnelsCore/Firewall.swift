import Foundation

/// A firewall on this computer that may keep others from the receiver. Whether
/// it does takes root to see, so Tunnels only says that one is on, with the
/// command that lets one network in. It never changes a firewall.
public enum Firewall: Equatable, Sendable {
    case ufw, firewalld

    public static func on(root: String = "") -> Firewall? {
        let conf = (try? String(contentsOfFile: root + "/etc/ufw/ufw.conf", encoding: .utf8)) ?? ""
        if conf.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "enabled=yes" }) { return .ufw }
        return FileManager.default.fileExists(atPath: root + "/run/firewalld.pid") || FileManager.default.fileExists(atPath: root + "/run/firewalld") ? .firewalld : nil
    }

    public var name: String { self == .ufw ? "ufw" : "firewalld" }

    /// `range` is a network, such as 192.168.1.0/24.
    public func command(from range: String, port: Int) -> String {
        switch self {
        case .ufw: return "sudo ufw allow proto tcp from \(range) to any port \(port)"
        case .firewalld:
            return "sudo firewall-cmd --permanent --add-rich-rule='rule family=ipv4 source address=\(range) port port=\(port) protocol=tcp accept' && sudo firewall-cmd --reload"
        }
    }
}
