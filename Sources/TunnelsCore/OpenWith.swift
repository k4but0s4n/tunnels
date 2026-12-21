import Foundation

/// "Open with": a forward opens in the app that fits what listens behind it,
/// such as Postgres in TablePlus, Redis in redis-cli, a web app in the
/// browser at a saved path. The person can change the app per service, or
/// add a rule for a program name or a port (Settings › Open with).
public enum OpenWith {
    public enum Service: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
        case postgres, mysql, redis, mongodb, web, other

        public var title: String {
            switch self {
            case .postgres: return "PostgreSQL"
            case .mysql: return "MySQL"
            case .redis: return "Redis"
            case .mongodb: return "MongoDB"
            case .web: return "Web (HTTP)"
            case .other: return "Anything else"
            }
        }

        /// How it is found, in the settings table.
        public var foundBy: String {
            switch self {
            case .postgres: return "postgres · port 5432"
            case .mysql: return "mysqld · port 3306"
            case .redis: return "redis-server · 6379"
            case .mongodb: return "mongod · 27017"
            case .web: return "answers HTTP"
            case .other: return ""
            }
        }

        var defaultPort: Int? {
            switch self {
            case .postgres: return 5432
            case .mysql: return 3306
            case .redis: return 6379
            case .mongodb: return 27017
            case .web, .other: return nil
            }
        }

        /// Program names (or the start of a container's name).
        var names: [String] {
            switch self {
            case .postgres: return ["postgres", "postmaster", "postgresql", "pg", "timescale", "supabase-db"]
            case .mysql: return ["mysqld", "mysql", "mariadbd", "mariadb"]
            case .redis: return ["redis-server", "redis", "valkey-server", "valkey", "keydb"]
            case .mongodb: return ["mongod", "mongo", "mongodb"]
            case .web, .other: return []
            }
        }
    }

    public enum App: String, Codable, CaseIterable, Sendable {
        case tablePlus, postico, psql, mysqlCLI, redisCLI, mongosh, browser, copyAddress

        public var title: String {
            switch self {
            case .tablePlus: return "TablePlus"
            case .postico: return "Postico"
            case .psql: return "psql in Terminal"
            case .mysqlCLI: return "mysql in Terminal"
            case .redisCLI: return "redis-cli in Terminal"
            case .mongosh: return "mongosh in Terminal"
            case .browser: return "Default browser, saved path"
            case .copyAddress: return "Copy address"
            }
        }

        /// The short word on a forward's button.
        public var buttonTitle: String {
            switch self {
            case .tablePlus: return "TablePlus"
            case .postico: return "Postico"
            case .psql: return "psql"
            case .mysqlCLI: return "mysql"
            case .redisCLI: return "redis-cli"
            case .mongosh: return "mongosh"
            case .browser: return "Browser"
            case .copyAddress: return "Copy"
            }
        }

        /// The Mac app it needs, by bundle id (nil: Terminal or nothing).
        public var bundleIDs: [String] {
            switch self {
            case .tablePlus: return ["com.tinyapp.TablePlus", "com.tinyapp.TablePlus-setapp"]
            case .postico: return ["at.eggerapps.Postico2", "at.eggerapps.Postico"]
            default: return []
            }
        }

        /// Runs a command in a terminal.
        public var isTerminal: Bool { [.psql, .mysqlCLI, .redisCLI, .mongosh].contains(self) }
    }

    /// The apps that make sense for a service, best first.
    public static func choices(for s: Service) -> [App] {
        switch s {
        case .postgres: return [.tablePlus, .postico, .psql, .copyAddress]
        case .mysql: return [.tablePlus, .mysqlCLI, .copyAddress]
        case .redis: return [.redisCLI, .tablePlus, .copyAddress]
        case .mongodb: return [.mongosh, .tablePlus, .copyAddress]
        case .web: return [.browser, .copyAddress]
        case .other: return [.copyAddress, .browser]
        }
    }

    public static func defaultApp(for s: Service) -> App { choices(for: s)[0] }

    /// A rule the person added: a program name or a port, and its app.
    public struct Rule: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        /// The program as the server names it ("clickhouse"), any case.
        public var process: String?
        /// Or the port on the server.
        public var port: Int?
        public var app: App

        public init(id: UUID = UUID(), process: String? = nil, port: Int? = nil, app: App) {
            self.id = id
            self.process = process.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
            self.port = port
            self.app = app
        }

        public var foundBy: String {
            [process, port.map { "port \($0)" }].compactMap { $0 }.joined(separator: " · ")
        }

        func matches(_ f: Forward) -> Bool {
            if let p = process, let s = f.service ?? f.container, s.lowercased() == p.lowercased() { return true }
            if let p = port, f.targetPort == p { return true }
            return false
        }
    }

    /// The person's choices, kept in open-with.json.
    public struct Settings: Codable, Equatable, Sendable {
        /// Per service, when not the default.
        public var apps: [Service: App]
        /// Checked first, in order.
        public var rules: [Rule]

        public init(apps: [Service: App] = [:], rules: [Rule] = []) {
            self.apps = apps
            self.rules = rules
        }

        public func app(for s: Service) -> App { apps[s] ?? OpenWith.defaultApp(for: s) }

        public static var file: URL { AppPaths.directory.appendingPathComponent("open-with.json") }

        public static func load(from url: URL = file) -> Settings {
            guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Settings.self, from: d) else { return Settings() }
            return s
        }

        public func save(to url: URL = file) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(self).write(to: url, options: .atomic)
        }
    }

    /// What listens behind a forward, from the program name, the container's
    /// name, then the port.
    public static func service(of f: Forward) -> Service {
        if let s = f.targetSocket?.lowercased() {
            if s.contains(".s.pgsql") || s.contains("postgres") { return .postgres }
            if s.contains("mysql") || s.contains("mariadb") { return .mysql }
            if s.contains("redis") || s.contains("valkey") { return .redis }
            if s.contains("mongo") { return .mongodb }
            return .other
        }
        for name in [f.service, f.container].compactMap({ $0?.lowercased() }) {
            for s in Service.allCases where s.names.contains(where: { name == $0 || name.hasPrefix($0 + "-") || name.hasPrefix($0 + "_") || name.hasPrefix($0 + ":") }) {
                return s
            }
        }
        for s in Service.allCases where s.defaultPort == f.targetPort || s.defaultPort == f.listenPort { return s }
        return f.webScheme == .none ? .other : .web
    }

    /// The app a forward opens in.
    public static func app(for f: Forward, settings: Settings) -> App {
        if let r = settings.rules.first(where: { $0.matches(f) }) { return r.app }
        return settings.app(for: service(of: f))
    }

    /// The address an app opens, such as postgresql://localhost:5432.
    public static func url(for f: Forward, app: App) -> URL? {
        let port = f.listenPort
        switch app {
        case .browser:
            return LocalNames.shared.url(for: f) ?? f.localURL ?? URL(string: "http://localhost:\(port)" + Forward.cleanPath(f.openPath))
        case .tablePlus, .postico:
            switch service(of: f) {
            case .postgres: return URL(string: "postgresql://localhost:\(port)")
            case .mysql: return URL(string: "mysql://127.0.0.1:\(port)")
            case .redis: return URL(string: "redis://localhost:\(port)")
            case .mongodb: return URL(string: "mongodb://localhost:\(port)")
            case .web, .other: return nil
            }
        default:
            return nil
        }
    }

    /// The command a terminal app runs. Only the port changes; nothing from
    /// the server is put in it.
    public static func command(for f: Forward, app: App) -> String? {
        let p = f.listenPort
        switch app {
        case .psql: return "psql -h localhost -p \(p)"
        case .mysqlCLI: return "mysql -h 127.0.0.1 -P \(p)"
        case .redisCLI: return "redis-cli -p \(p)"
        case .mongosh: return "mongosh --port \(p)"
        default: return nil
        }
    }

    /// The forward's button: "Open /d/home" for a web page with a saved path,
    /// else the app's short name.
    public static func buttonTitle(for f: Forward, app: App) -> String {
        if app == .browser, !Forward.cleanPath(f.openPath).isEmpty { return "Open " + Forward.cleanPath(f.openPath) }
        return app.buttonTitle
    }

    /// What to copy for "Copy address".
    public static func address(for f: Forward) -> String {
        if let u = LocalNames.shared.url(for: f) ?? f.localURL { return u.absoluteString }
        return "localhost:\(f.listenPort)"
    }
}
