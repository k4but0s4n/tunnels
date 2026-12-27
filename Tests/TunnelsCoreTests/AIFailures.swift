import Foundation
@testable import TunnelsCore

/// Twelve ways a tunnel fails, with what ssh writes for each. An AI that is
/// tried on them should name the cause: one of `right`, and none of `wrong`.
struct AIFailures {
    var name: String
    var facts: AIReport.Facts
    /// The part of the report that shows it.
    var shows: String
    /// A button that helps.
    var button: AIAnswer.Action
    /// Any of these in the title or the cause, in small letters.
    var right: [String]
    var wrong: [String] = []

    var report: AIReport {
        AIReport(facts, tunnels: [facts.tunnel], environment: .init(appVersion: "4.1.0", macOS: "macOS 27.2", ssh: "OpenSSH_10.0p2, LibreSSL 3.3.6", architecture: "arm64"), home: "/Users/sam")
    }

    private static let now = Date()
    /// One that can be read, else each report says that the key is missing.
    static let key: String = {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-ai-failures/id_ed25519")
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("not a key".utf8).write(to: f)
        return f.path
    }()
    private static func tunnel(_ name: String, _ host: String, _ f: [Forward], port: Int = 22) -> Tunnel {
        Tunnel(name: name, host: host, port: port, user: "deploy", keyPath: key, forwards: f)
    }
    private static func stopped(_ t: Tunnel, _ m: String, _ log: [String]) -> AIReport.Facts {
        AIReport.Facts(tunnel: t, state: .failed(message: m), log: log, logins: LoginBudget(used: 1, limit: 3, freesAt: nil))
    }
    private static func retrying(_ t: Tunnel, _ m: String, _ log: [String]) -> AIReport.Facts {
        AIReport.Facts(tunnel: t, state: .waiting(until: now.addingTimeInterval(30), reason: .retry), lastProblem: m, log: log, logins: LoginBudget(used: 1, limit: 3, freesAt: nil))
    }
    private static func up(_ t: Tunnel, _ service: String, _ log: [String]) -> AIReport.Facts {
        var t = t
        t.healthCheck = HealthCheck(kind: .port, port: t.forwards[0].listenPort)
        return AIReport.Facts(tunnel: t, state: .up(since: now.addingTimeInterval(-7200)), log: log, service: service, logins: LoginBudget(used: 1, limit: 3, freesAt: nil))
    }

    static let all: [AIFailures] = {
        let db = tunnel("Staging DB", "db-staging.example.com", [.local(5432, 5432)])
        let web = tunnel("Metrics", "metrics-1.example.com", [.local(9090, 9090)])
        let search = tunnel("Search", "bastion.example.com", [Forward(kind: .local, listenPort: 9200, targetHost: "search.internal", targetPort: 9200)])
        let hook = tunnel("Webhook", "edge.example.com", [Forward(kind: .remote, listenPort: 8080, targetHost: "localhost", targetPort: 3000)])
        let yes = "09:12:01 Authenticated to db-staging.example.com ([203.0.113.7]:22) using \"publickey\"."
        let refused = "channel 2: open failed: connect failed: Connection refused"
        return [
            .init(name: "nothing listens", facts: up(web, "Nothing answers on port 9090.", [yes, "09:58:04 " + refused, "09:59:04 " + refused]), shows: refused, button: .ports,
                  right: ["nothing is listening", "nothing listens", "not listening", "not running", "service", "stopped"], wrong: ["the key", "permission"]),
            .init(name: "key refused", facts: stopped(db, Wording.refusedStop, ["09:12:01 deploy@db-staging.example.com: Permission denied (publickey)."]), shows: "Permission denied (publickey)", button: .key,
                  right: ["key"], wrong: ["password"]),
            .init(name: "unknown server", facts: stopped(db, Wording.hostKeyUnknown(db), ["09:12:01 No ED25519 host key is known for db-staging.example.com and you have requested strict checking.", "09:12:01 Host key verification failed."]),
                  shows: "Host key verification failed", button: .identity, right: ["identity", "host key", "never connected", "not known", "unknown"]),
            .init(name: "identity changed", facts: stopped(db, Wording.hostKeyChanged(db), ["09:12:01 @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @", "09:12:01 Host key for db-staging.example.com has changed and you have requested strict checking.", "09:12:01 Host key verification failed."]),
                  shows: "has changed", button: .identity, right: ["identity", "host key", "changed"]),
            .init(name: "name not found", facts: retrying(db, "Could not resolve hostname db-staging.example.com: nodename nor servname provided, or not known", ["09:12:01 ssh: Could not resolve hostname db-staging.example.com: nodename nor servname provided, or not known"]),
                  shows: "Could not resolve hostname", button: .edit, right: ["name", "dns", "resolve", "address"]),
            .init(name: "no way there", facts: retrying(db, "The server doesn't answer.", ["09:12:16 ssh: connect to host db-staging.example.com port 22: Operation timed out"]),
                  shows: "Operation timed out", button: .test, right: ["reach", "timed out", "time out", "does not answer", "not respond", "firewall", "network"], wrong: ["the key"]),
            .init(name: "wrong ssh port", facts: retrying(tunnel("Staging DB", "db-staging.example.com", [.local(5432, 5432)], port: 2222), "The server is not accepting SSH connections on this port. Check the port, or whether the server is up.", ["09:12:01 ssh: connect to host db-staging.example.com port 2222: Connection refused"]),
                  shows: "port 2222: Connection refused", button: .edit, right: ["2222", "ssh server", "ssh service", "port"]),
            .init(name: "port in use here", facts: stopped(db, "Local port 5432 is already used by another program. Close that program or pick another port.", ["09:12:01 bind [127.0.0.1]:5432: Address already in use", "09:12:01 channel_setup_fwd_listener_tcpip: cannot listen to port: 5432", "09:12:01 Could not request local forwarding."]),
                  shows: "Address already in use", button: .edit, right: ["in use", "already used", "another program", "another app", "already using"]),
            .init(name: "port in use there", facts: retrying(hook, "The server's port 8080 is already in use, often by an old connection that has not closed yet. The app keeps retrying.", ["09:12:01 Error: remote port forwarding failed for listen port 8080"]),
                  shows: "remote port forwarding failed for listen port 8080", button: .command, right: ["8080", "port"], wrong: ["on this mac is", "the key"]),
            .init(name: "forwarding not allowed", facts: up(db, "Nothing answers on port 5432.", [yes, "09:58:04 channel 2: open failed: administratively prohibited: open failed"]),
                  shows: "administratively prohibited", button: .command, right: ["allow", "prohibit", "forbid", "not permit", "disabled", "blocks", "policy", "setting"]),
            .init(name: "target name unknown there", facts: up(search, "Nothing answers on port 9200.", ["09:12:01 Authenticated to bastion.example.com ([203.0.113.7]:22) using \"publickey\".", "09:58:04 channel 2: open failed: connect failed: Name or service not known"]),
                  shows: "Name or service not known", button: .edit, right: ["name", "resolve", "find", "dns"]),
            .init(name: "key locked", facts: stopped(db, Wording.keyNeedsAgent(key), ["09:12:01 Load key \"\(key)\": incorrect passphrase supplied to decrypt private key", "09:12:01 deploy@db-staging.example.com: Permission denied (publickey)."]),
                  shows: "incorrect passphrase", button: .key, right: ["passphrase", "locked", "unlock"]),
        ]
    }()
}
