import Foundation

/// The name (SSID) of the Wi-Fi this computer is on, for network rules.
/// Linux: NetworkManager (`nmcli`), then `iwgetid`, then `iw`. The Mac app
/// reads it with CoreWLAN instead. Nil when wired, offline or unknown.
public enum WiFiName {
    public static func current() -> String? {
        #if os(Linux)
        if let nmcli = Spawn.which("nmcli"),
           let out = Spawn.run(nmcli, ["-t", "-f", "ACTIVE,SSID", "device", "wifi"]), out.status == 0,
           let name = fromNmcli(out.stdout) {
            return name
        }
        if let iwgetid = Spawn.which("iwgetid") ?? Spawn.which("/usr/sbin/iwgetid"),
           let out = Spawn.run(iwgetid, ["-r"]), out.status == 0 {
            let name = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        if let iw = Spawn.which("iw") ?? Spawn.which("/usr/sbin/iw"),
           let out = Spawn.run(iw, ["dev"]), out.status == 0,
           let name = fromIwDev(out.stdout) {
            return name
        }
        #endif
        return nil
    }

    /// `nmcli -t -f ACTIVE,SSID device wifi`: "yes:Home" for the one in use.
    /// A colon inside the name is written as "\:".
    static func fromNmcli(_ out: String) -> String? {
        for line in out.split(separator: "\n") where line.hasPrefix("yes:") {
            let name = line.dropFirst(4).replacingOccurrences(of: "\\:", with: ":")
            if !name.isEmpty { return name }
        }
        return nil
    }

    /// `iw dev`: the "ssid NAME" line of a connected interface.
    static func fromIwDev(_ out: String) -> String? {
        for line in out.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("ssid ") { return String(t.dropFirst(5)) }
        }
        return nil
    }
}
