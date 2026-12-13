import Foundation

/// Tunnels shown under their groups: grouped ones first, each group where
/// its first tunnel stands in the list, then those in no group. The order
/// inside a group is the list's order.
public struct GroupSection<Item> {
    /// Nil for the tunnels in no group.
    public var name: String?
    public var items: [Item]
    /// A stable id for lists: the group's name in lower case, or "" for none.
    public var key: String { name?.lowercased() ?? "" }
}

public enum GroupSections {
    public static func make<Item>(_ list: [Item], group: (Item) -> String?) -> [GroupSection<Item>] {
        var sections: [GroupSection<Item>] = []
        var index: [String: Int] = [:]
        var loose: [Item] = []
        for item in list {
            guard let g = Tunnel.cleanGroup(group(item)) else { loose.append(item); continue }
            if let i = index[g.lowercased()] {
                sections[i].items.append(item)
            } else {
                index[g.lowercased()] = sections.count
                sections.append(GroupSection(name: g, items: [item]))
            }
        }
        if !loose.isEmpty { sections.append(GroupSection(name: nil, items: loose)) }
        return sections
    }
}
