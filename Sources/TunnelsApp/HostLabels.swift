import AppKit
import SwiftUI
import TunnelsCore

// Groups and tags of the hosts on the Terminal page: the filter in the
// search field, the tags on each line, and setting them on several hosts.

/// The search field's Filter button and its menu.
struct HostFilterButton: View {
    /// Every host that isn't hidden, before filtering.
    let list: HostList
    let filter: HostFilter
    let matching: Int
    @ObservedObject private var hosts = HostsModel.shared
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { Tag(filter.isOn ? "Filter, \(filter.count)" : "Filter", .funnel) }
            .buttonStyle(FilterPill(on: filter.isOn || open))
            .help("Show only some groups or tags")
            .accessibilityLabel(filter.isOn ? "Filter, \(filter.count) on" : "Filter")
            .popover(isPresented: $open, arrowEdge: .bottom) { menu }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    column("Groups", list.groups, filter.has(group:)) { hosts.filter.toggle(group: $0) }
                    VStack(alignment: .leading, spacing: 0) {
                        column("Tags", list.tags, filter.has(tag:)) { hosts.filter.toggle(tag: $0) }
                        if list.tags.isEmpty {
                            Text("No tags yet. Right-click a host to add one.")
                                .font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.horizontal, 6)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: true)
            Rule().padding(.top, 10).padding(.bottom, 8)
            HStack(spacing: 8) {
                Text(filter.isOn ? "\(matching) host\(matching == 1 ? " matches" : "s match")" : "All hosts").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                    .padding(.leading, 6)
                Spacer()
                if filter.isOn { LinkButton("Clear") { hosts.filter = HostFilter() } }
                Button("Done") { open = false }.buttonStyle(.pill(.soft, 28)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(EdgeInsets(top: 14, leading: 12, bottom: 10, trailing: 12))
        .frame(width: 380)
    }

    private func column(_ title: String, _ labels: [HostList.Label], _ has: @escaping (String) -> Bool, _ toggle: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tint.dim)
                .padding(.horizontal, 6).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            ForEach(labels) { l in
                Toggle(isOn: Binding(get: { has(l.name) }, set: { _ in toggle(l.name) })) {
                    HStack(spacing: 4) {
                        Text(l.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text("\(l.count)").font(.system(size: 12)).foregroundStyle(Tint.dim)
                    }
                    .contentShape(Rectangle())
                }
                .toggleStyle(.checkbox)
                .tint(Tint.blue)
                .padding(.horizontal, 6)
                .frame(height: 28)
                .accessibilityLabel("\(l.name), \(l.count) host\(l.count == 1 ? "" : "s")")
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// Soft, and blue while a filter is on.
struct FilterPill: ButtonStyle {
    let on: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).lineLimit(1)
            .foregroundStyle(on ? Tint.blueText : Tint.dim)
            .padding(.horizontal, 11).frame(height: 28)
            .background(on ? Tint.blueBack : Tint.text.opacity(configuration.isPressed ? 0.1 : 0), in: Capsule())
            .contentShape(Capsule())
    }
}

/// What the filter is set to, in the search field; a click takes one off.
struct FilterTokens: View {
    let list: HostList
    let filter: HostFilter
    /// How many have room; the rest are counted.
    let limit: Int
    @ObservedObject private var hosts = HostsModel.shared

    private struct Token: Identifiable {
        let name: String, isGroup: Bool
        var id: String { (isGroup ? "group " : "tag ") + name.lowercased() }
    }

    var body: some View {
        let all = list.groups.filter { filter.has(group: $0.name) }.map { Token(name: $0.name, isGroup: true) }
            + list.tags.filter { filter.has(tag: $0.name) }.map { Token(name: $0.name, isGroup: false) }
        if limit > 0, !all.isEmpty {
            HStack(spacing: 6) {
                ForEach(all.prefix(limit)) { t in
                    RemovableLabel(name: t.name, help: "Stop filtering by \(t.name)") {
                        if t.isGroup { hosts.filter.toggle(group: t.name) } else { hosts.filter.toggle(tag: t.name) }
                    }
                }
                if all.count > limit { Text("+\(all.count - limit)").font(.system(size: 12)).foregroundStyle(Tint.dim) }
            }
            .fixedSize()
        }
    }
}

struct RemovableLabel: View {
    let name: String
    let help: String
    let remove: () -> Void
    var body: some View {
        Button(action: remove) {
            HStack(spacing: 6) {
                Text(name.count > 18 ? name.prefix(17) + "…" : name).font(.system(size: 12.5, weight: .semibold))
                Icon(.close, 12)
            }
            .foregroundStyle(Tint.blueText)
            .padding(.leading, 11).padding(.trailing, 8)
            .frame(height: 26)
            .background(Tint.blueBack, in: Capsule())
            .overlay(Capsule().strokeBorder(Tint.blue))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A tag on a host's line: click it to filter by it, again to stop.
struct HostTag: View {
    let name: String
    @ObservedObject private var hosts = HostsModel.shared

    var body: some View {
        let on = hosts.filter.has(tag: name)
        Button { hosts.filter.toggle(tag: name) } label: {
            Text(name).font(.system(size: 11)).lineLimit(1)
                .foregroundStyle(on ? Tint.blueText : Tint.dim)
                .padding(.horizontal, 7).frame(height: 17)
                .background(on ? Tint.blueBack : .clear, in: Capsule())
                .overlay(Capsule().strokeBorder(on ? Tint.blue : Tint.edge))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(on ? "Stop filtering by \(name)" : "Show only hosts with \(name)")
        .accessibilityLabel(on ? "Stop filtering by \(name)" : "Filter by \(name)")
    }
}

/// An address with as many of the host's tags as fit after it.
struct AddressAndTags: View {
    enum Part { case address, tags }
    let host: HostList.Host
    let width: CGFloat
    /// The line is a button and its tags are others on top of it: each layer
    /// draws one part and leaves the other's place empty.
    let part: Part

    var body: some View {
        let fits = TagFit.count(host.tags, address: host.address, width: width)
        HStack(spacing: 5) {
            Text(host.address).truncationMode(.middle).padding(.trailing, host.tags.isEmpty ? 0 : 5)
                .opacity(part == .address ? 1 : 0).allowsHitTesting(false).accessibilityHidden(true)
            // Also when none fits: "+2" says that it has some.
            if !host.tags.isEmpty {
                HStack(spacing: 5) {
                    ForEach(Array(host.tags.prefix(fits)), id: \.self) { HostTag(name: $0) }
                    if fits < host.tags.count {
                        Text("+\(host.tags.count - fits)").font(.system(size: 11)).help(host.tags.dropFirst(fits).joined(separator: ", "))
                    }
                }
                .fixedSize()
                .opacity(part == .tags ? 1 : 0).allowsHitTesting(part == .tags).accessibilityHidden(part == .address)
            }
        }
    }
}

// MARK: - Setting them

/// "Group" and "Tags", for one host or several.
struct HostLabelMenus: View {
    let list: [HostList.Host]
    var body: some View {
        Menu("Group") { HostGroupItems(list: list) }
        Menu("Tags") { HostTagItems(list: list) }
    }
}

struct HostGroupItems: View {
    let list: [HostList.Host]
    @ObservedObject private var hosts = HostsModel.shared

    var body: some View {
        let now = Set(list.map { hosts.group(of: $0)?.lowercased() ?? "" })
        ForEach(hosts.groups, id: \.self) { g in
            Toggle(g, isOn: Binding(get: { now == [g.lowercased()] }, set: { _ in hosts.setGroup(g, for: list) }))
        }
        Toggle(HostList.noGroup, isOn: Binding(get: { now == [""] }, set: { _ in hosts.setGroup(nil, for: list) }))
        Divider()
        Button("New group…") {
            if let g = askName("Name the new group", "For \(HostLabels.who(list)).", placeholder: "Work") { hosts.setGroup(g, for: list) }
        }
    }
}

struct HostTagItems: View {
    let list: [HostList.Host]
    /// Without the ones every host has already, for "Add…".
    var onlyNew = false
    @ObservedObject private var hosts = HostsModel.shared

    var body: some View {
        // On when every host has it; picking one that only some have gives
        // it to the others too.
        ForEach(hosts.tags, id: \.self) { t in
            let all = list.allSatisfy { $0.has(tag: t) }
            if !(onlyNew && all) {
                Toggle(t, isOn: Binding(get: { all }, set: { _ in hosts.setTag(t, !all, for: list) }))
            }
        }
        Divider()
        Button("New tag…") {
            if let t = askName("Name the new tag", "For \(HostLabels.who(list)).", placeholder: "staging") {
                for one in HostLabels.tags(t) { hosts.setTag(one, true, for: list) }
            }
        }
    }
}

enum HostLabels {
    static func who(_ list: [HostList.Host]) -> String { list.count == 1 ? list[0].name : "\(list.count) hosts" }
    /// "db, staging" is two tags.
    static func tags(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

@MainActor private func askName(_ title: String, _ text: String, placeholder: String) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
    field.placeholderString = placeholder
    alert.accessoryView = field
    alert.addButton(withTitle: "Add")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
}

/// The right-click menu of several picked hosts.
struct HostsActions: View {
    let list: [HostList.Host]
    @ObservedObject private var hosts = HostsModel.shared

    var body: some View {
        Button("Connect to \(list.count) hosts") {
            hosts.cancel()
            for h in list { TerminalModel.shared.open(h) }
            MainNav.shared.go(.session)
        }
        Divider()
        HostLabelMenus(list: list)
        MonitorButtons(list: list)
        Divider()
        if list.allSatisfy({ hosts.hidden.contains($0.id) }) {
            Button("Show in the list again") { for h in list { hosts.setHidden(false, h) } }
        } else {
            Button("Hide from this list") { for h in list { hosts.setHidden(true, h) } }
        }
        Button("Delete \(list.count) hosts…", role: .destructive) { hosts.askToDelete(list) }
    }
}

/// The details panel while several hosts are picked.
struct HostsDetails: View {
    let list: [HostList.Host]
    @ObservedObject private var hosts = HostsModel.shared

    var body: some View {
        let groups = Set(list.map { hosts.group(of: $0) ?? HostList.noGroup })
        let shared = list[0].tags.filter { t in list.allSatisfy { $0.has(tag: t) } }
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(list.count) hosts selected").font(.system(size: 17, weight: .bold))
                Text(list.map(\.name).joined(separator: ", ")).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(4)
            }
            Rule()
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Group").foregroundStyle(Tint.dim).frame(width: 52, alignment: .leading)
                    Text(groups.count == 1 ? groups.first! : "Different ones").fontWeight(.medium).lineLimit(1)
                    menu("Change") { HostGroupItems(list: list) }
                }
                HStack(alignment: .top, spacing: 8) {
                    Text("Tags").foregroundStyle(Tint.dim).frame(width: 52, alignment: .leading).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(shared, id: \.self) { t in
                            RemovableLabel(name: t, help: "Take \(t) off these hosts") { hosts.setTag(t, false, for: list) }
                        }
                        menu("Add") { HostTagItems(list: list, onlyNew: true) }
                    }
                }
            }
            .font(.system(size: 12.5))
            Rule()
            Text("What you change here goes to all \(list.count). Hosts from ~/.ssh/config are saved in Tunnels; that file stays as it is. Click one host to see its details.")
                .font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            Button { MonitorModel.shared.ask(list) } label: { Tag("Monitor in Servers…", .host) }.buttonStyle(.pill(.soft, 32, wide: true)).disabled(list.allSatisfy(MonitorModel.shared.has))
            Button { hosts.askToDelete(list) } label: { Tag("Delete \(list.count) hosts…", .trash) }.buttonStyle(.pill(.soft, 32, wide: true))
        }
        .detailsPanel()
    }

    private func menu<C: View>(_ title: String, @ViewBuilder _ items: () -> C) -> some View {
        Menu(content: items) { Tag(title, nil) }
            .menuStyle(.button).buttonStyle(.pill(.soft, 26)).fixedSize()
    }
}
