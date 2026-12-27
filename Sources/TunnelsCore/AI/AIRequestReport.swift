import Foundation

/// What an AI is told about one request to a shared link. What a visitor sent
/// is told by its shape: names stay, values go.
enum AIRequestReport {
    static func text(_ e: ShareInspector.Exchange) -> String {
        var out = [Wording.AI.needRequest, "",
                   "\(SafeText.line(e.method, limit: 12)) \(path(e.path))  →  " + (e.status == 0 ? "no answer" : String(e.status)) + ", after \(Int((e.duration * 1000).rounded())) ms"]
        if let t = type(e.requestHeaders) { out.append("content-type: \(t)") }
        if e.requestSize > 0 { out += ["", "Request body, values replaced:", shape(e.requestBody, type(e.requestHeaders), e.requestSize)] }
        if e.status != 0 {
            let r = response(e)
            out += ["", r.isEmpty ? "Response body: empty" : "Response body:"] + r
        }
        return out.joined(separator: "\n")
    }

    /// As it was sent, without what looks like a secret.
    static func response(_ e: ShareInspector.Exchange) -> [String] {
        guard e.responseSize > 0 else { return [] }
        return AIMask.withoutSecrets(ShareInspector.readable(e.responseBody, size: e.responseSize, limit: 4000)).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// Only the kind: a boundary or a parameter can hold anything.
    private static func type(_ h: [ShareInspector.Header]) -> String? {
        guard let v = h.first(where: { $0.name.lowercased() == "content-type" })?.value.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased(),
              v.range(of: #"^[a-z0-9.+-]+/[a-z0-9.+-]+$"#, options: .regularExpression) != nil else { return nil }
        return v
    }

    /// "/orders/8841?email=a@b.c" → "/orders/number?email=text"
    static func path(_ p: String) -> String {
        let parts = SafeText.line(p, limit: 600).split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let way = parts[0].split(separator: "/", omittingEmptySubsequences: false).map { s -> String in
            if s.isEmpty { return "" }
            if s.allSatisfy(\.isNumber) { return "number" }
            // A word of a route is short and plain. Anything else may name
            // somebody, or be a secret.
            let plain = s.count <= 32 && s.range(of: #"^\.?[A-Za-z][A-Za-z_-]*(\.[A-Za-z][A-Za-z0-9]{0,8}){0,2}$"#, options: .regularExpression) != nil || s.range(of: #"^v\d{1,2}$"#, options: .regularExpression) != nil
            return plain ? String(s) : "text"
        }.joined(separator: "/")
        return way + (parts.count > 1 ? "?" + form(String(parts[1])) : "")
    }

    private static func form(_ s: String) -> String {
        s.split(separator: "&").prefix(40).map { f in
            let kv = f.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2, let n = key(String(kv[0])) else { return "text" }
            return n + "=" + (Double(kv[1]) != nil ? "number" : kv[1].isEmpty ? "" : "text")
        }.joined(separator: "&")
    }

    /// A field's name, or nil when it looks like data itself.
    private static func key(_ k: String) -> String? {
        k.count <= 40 && k.range(of: #"^[A-Za-z_$@][A-Za-z0-9_$.\[\]-]*$"#, options: .regularExpression) != nil && k.filter(\.isNumber).count <= 4 ? k : nil
    }

    static func shape(_ body: Data, _ type: String?, _ size: Int) -> String {
        if let o = try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed) { return String(json(o, 0).prefix(4000)) }
        if type == "application/x-www-form-urlencoded", let s = String(data: body, encoding: .utf8) { return form(s) }
        return String(data: body, encoding: .utf8) != nil ? "text, \(size) bytes" : "\(size) bytes of binary data"
    }

    private static func json(_ v: Any, _ depth: Int) -> String {
        switch v {
        case is NSNull: return "null"
        case let n as NSNumber: return isBool(n) ? "true or false" : "number"
        case let l as [Any]:
            guard depth < 6, let first = l.first else { return l.isEmpty ? "[]" : "[ … ]" }
            // Usually all alike.
            return "[ " + json(first, depth + 1) + (l.count > 1 ? ", … \(l.count) in all" : "") + " ]"
        case let o as [String: Any]:
            guard depth < 6 else { return "{ … }" }
            let names = o.keys.sorted()
            var seen: [String] = []
            for k in names.prefix(60) { seen.append("\(key(k).map { "\"\($0)\"" } ?? "text"): " + json(o[k]!, depth + 1)) }
            return o.isEmpty ? "{}" : "{ " + seen.joined(separator: ", ") + (names.count > 60 ? ", …" : "") + " }"
        case let s as String: return s.isEmpty ? "empty text" : "text"
        default: return "text"
        }
    }
    private static func isBool(_ n: NSNumber) -> Bool {
        #if canImport(Darwin)
        return CFGetTypeID(n) == CFBooleanGetTypeID()
        #else
        return String(cString: n.objCType) == "c"
        #endif
    }
}

extension AIReport {
    /// One request that a shared link got. `share` is the link's tunnel.
    public init(_ e: ShareInspector.Exchange, share: Tunnel) {
        var f = Facts(tunnel: share, state: .up(since: e.time), log: AIRequestReport.response(e).map { SafeText.line($0, limit: 1000) })
        f.request = e
        self.init(f, text: AIRequestReport.text(e))
    }

    /// The app behind a link that this computer shares made an error, or
    /// didn't answer: something to explain.
    public static func hasProblem(_ status: Int, refused: Bool) -> Bool { !refused && (status == 0 || status >= 400) }
}
