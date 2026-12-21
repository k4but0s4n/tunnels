import Foundation

extension WidgetSnapshot {
    /// Rows in the order a person cares about: problems, shares, up, the rest.
    public static func make(_ tunnels: [Tunnel], state: (UUID) -> TunnelState,
                            shareURL: (Tunnel) -> String?, now: Date = Date()) -> WidgetSnapshot {
        var rows: [Row] = []
        var up = 0, paused = 0, shared = 0, failed = 0
        for t in tunnels {
            let s = state(t.id)
            let isShare = t.shareRelay != nil || t.publicURL != nil
            let row: Row
            switch s {
            case .up(let since):
                let url = isShare ? shareURL(t) : nil
                if isShare {
                    shared += 1
                    let status = t.stopsAt.map { Wording.duration($0.timeIntervalSince(now)) + " left" }
                        ?? "Shared · " + Wording.duration(now.timeIntervalSince(since))
                    row = Row(id: t.id, name: t.name, mark: .shared, status: status,
                              action: url == nil ? "Pause" : "Copy link",
                              link: link(url == nil ? "pause" : "copy-link", t.name))
                } else {
                    up += 1
                    row = Row(id: t.id, name: t.name, mark: .up, status: "Up · " + Wording.duration(now.timeIntervalSince(since)),
                              action: "Pause", link: link("pause", t.name))
                }
            case .paused:
                paused += 1
                row = Row(id: t.id, name: t.name, mark: .paused, status: "Paused", action: "Resume", link: link("resume", t.name))
            case .failed:
                failed += 1
                row = Row(id: t.id, name: t.name, mark: .failed, status: "Failed", action: "Reconnect", link: link("reconnect", t.name))
            default:
                row = Row(id: t.id, name: t.name, mark: .waiting, status: Wording.statusLine(s, now: now), action: nil, link: nil)
            }
            rows.append(row)
        }
        let order: [Mark: Int] = [.failed: 0, .shared: 1, .up: 2, .waiting: 3, .paused: 4]
        rows = rows.enumerated().sorted { a, b in
            let (x, y) = (order[a.element.mark]!, order[b.element.mark]!)
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
        return WidgetSnapshot(rows: rows, up: up, paused: paused, shared: shared, failed: failed, at: now)
    }

    /// `tunnels://ACTION/NAME`, the name percent-encoded.
    public static func link(_ action: String, _ name: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return "tunnels://\(action)/" + (name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name)
    }
}
