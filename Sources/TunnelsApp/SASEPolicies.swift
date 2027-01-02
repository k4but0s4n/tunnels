import SwiftUI
import TunnelsCore

// What Check Point's API adds to a tenant: the firewall of each network, the
// Internet Access rules, the members with their groups and roles, the objects
// that rules name, and what was changed from this Mac. Where the tenant's
// owner allowed it, each of them can be changed here too.

/// Names of columns, and rows with a line between them.
struct SASETable<Row: Identifiable, Cells: View>: View {
    let titles: [(String, CGFloat?)]
    let rows: [Row]
    /// Its rows have buttons in them.
    var acts = false
    /// Its rows can be dragged: how one is told from everything else that can
    /// be dropped, and what to do with one that goes from here to there.
    var drag: (code: (Row) -> String, name: (Row) -> String, move: (Int, Int) -> Void)?
    /// So many show at first, and so many more with each press.
    var most = 100
    @State private var extra = 0
    @State private var held: Int?
    @State private var over: Int?
    @ViewBuilder let cells: (Row) -> Cells
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                ForEach(titles, id: \.0) { t in
                    if let w = t.1 { Text(t.0).frame(width: w, alignment: .leading) } else { Text(t.0).frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .accessibilityHidden(true)
            ForEach(Array(rows.prefix(most + extra).enumerated()), id: \.element.id) { i, r in
                Rule()
                if let drag {
                    row(r)
                        .contentShape(Rectangle())
                        .overlay(alignment: (held ?? 0) < i ? .bottom : .top) {
                            if over == i, let held, held != i { Rectangle().fill(Tint.blue).frame(height: 2).allowsHitTesting(false) }
                        }
                        .onDrag {
                            held = i
                            return NSItemProvider(object: drag.code(r) as NSString)
                        } preview: {
                            Text(verbatim: drag.name(r)).font(.system(size: 13.5, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 8)
                        }
                        .dropDestination(for: String.self) { codes, _ in
                            held = nil
                            over = nil
                            guard let from = rows.firstIndex(where: { drag.code($0) == codes.first }), from != i else { return false }
                            drag.move(from, i)
                            return true
                        } isTargeted: { on in
                            if on { over = i } else if over == i { over = nil }
                        }
                } else { row(r) }
            }
            if rows.count > most + extra {
                Rule()
                HStack(spacing: 8) {
                    LinkButton("Show \(min(most, rows.count - most - extra)) more", size: 13) { extra += most }
                    Text("\(most + extra) of \(rows.count)").font(.system(size: 12.5)).foregroundStyle(Tint.dim).monospacedDigit()
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).padding(.vertical, 5)
            }
        }
    }

    private func row(_ r: Row) -> some View {
        HStack(alignment: .top, spacing: 14) { cells(r) }
            .font(.system(size: 13)).foregroundStyle(Tint.text)
            .padding(.horizontal, 16).padding(.vertical, 7)
            .accessibilityElement(children: acts ? .contain : .combine)
    }
}

extension View {
    func cell(_ width: CGFloat? = nil) -> some View {
        Group { if let width { frame(width: width, alignment: .leading) } else { frame(maxWidth: .infinity, alignment: .leading) } }
    }
}

/// A card with a name, something beside it, and what belongs to it.
struct SASECard<C: View>: View {
    let glyph: Glyph, title: String, say: String
    var good: Bool?
    /// Folded until somebody opens it.
    var startsShut = false
    /// Open whatever was said, such as while something is looked for in it.
    var staysOpen = false
    @ViewBuilder let content: C
    @ObservedObject private var model = SASEModel.shared
    @Environment(\.saseTenant) private var tenant

    var body: some View {
        let key = tenant + " " + title, shut = !staysOpen && model.isShut(key, otherwise: startsShut)
        VStack(alignment: .leading, spacing: 0) {
            SASEFoldButton(shut: shut, name: title) { model.fold(key, !shut) } content: {
                Icon(glyph, 15, weight: 1.9).foregroundStyle(Tint.link).frame(width: 28, height: 28)
                    .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).accessibilityHidden(true)
                Text(verbatim: title).font(.system(size: 14, weight: .bold)).foregroundStyle(Tint.text)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    if let good { Circle().fill(good ? Tint.green : Tint.dim).frame(width: 7, height: 7) }
                    Text(verbatim: say).font(.system(size: 12.5, weight: good == nil ? .regular : .semibold)).foregroundStyle(good == true ? Tint.green : Tint.dim).monospacedDigit()
                }
            }
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Tint.side, in: Rectangle())
            if !shut {
                Rule()
                content
            }
        }
        .whiteCard()
    }
}

struct SASENote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Before the API was asked, or when it can't be.
private struct Waiting: View {
    let more: SASEMore?
    var body: some View {
        SASENote(more?.problem.map { "Check Point’s API can’t be read: " + Wording.sase($0) } ?? "Reading it from Check Point…").whiteCard()
    }
}

private extension SASEMore {
    /// Signed in at least once.
    var isRead: Bool { problem == nil || !members.isEmpty || !groups.isEmpty || !networks.isEmpty }
}

/// Who or what a rule names, one on a line. A long list opens on a click.
private struct RuleEnds: View {
    let ends: [SASEMore.End]
    @State private var all = false
    private static let few = 4

    private func glyph(_ kind: String) -> Glyph {
        switch kind {
        case "users": return .laptop
        case "groups": return .workspace
        case "addresses": return .host
        case "applications", "applicationControlApplications", "updatableObjects": return .box
        case "categories": return .stack
        default: return .share
        }
    }

    var body: some View {
        if ends.isEmpty { Text("Any").foregroundStyle(Tint.dim) } else {
            // One more line is no longer than the button.
            let long = ends.count > Self.few + 1
            VStack(alignment: .leading, spacing: 4) {
                ForEach(long && !all ? Array(ends.prefix(Self.few)) : ends, id: \.self) { e in
                    HStack(spacing: 7) {
                        Icon(glyph(e.kind), 13).foregroundStyle(Tint.dim).accessibilityHidden(true)
                        Text(verbatim: e.name).lineLimit(1).truncationMode(.middle).help(e.name)
                    }
                }
                if long { LinkButton(all ? "Show fewer" : "Show \(ends.count - Self.few) more", size: 12.5) { all.toggle() }.padding(.leading, 16) }
            }
        }
    }
}

private struct RuleTable: View {
    let rules: [SASEMore.Rule], also: String
    /// Where they can be changed: the tenant and their list.
    var edit: (tenant: UUID, doc: SASEDoc)?
    /// The template that a rule came from.
    var template: (SASEMore.Rule) -> String? = { _ in nil }
    /// These are all rules of the list, so their order can be changed.
    var moves = true
    @ObservedObject private var model = SASEModel.shared
    private func color(_ a: String) -> Color { a == "allow" ? Tint.green : a == "block" ? Tint.red : a == "warning" ? Tint.amber : Tint.dim }
    var body: some View {
        let grips = moves && edit != nil && rules.count > 1
        SASETable(titles: (grips ? [(" ", 16)] : []) + [("Rule", nil), ("From", nil), ("To", nil), (also, 116), ("Action", 104)] + (edit == nil ? [] : [("", 74)]), rows: rules, acts: edit != nil, drag: grips ? drag : nil) { r in
            if grips { Icon(.grip, 16, weight: 2.4).foregroundStyle(Tint.dim).frame(width: 16).help("Drag to change the order").accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: r.name.isEmpty ? "No name" : r.name).font(.system(size: 13.5, weight: .semibold))
                if let t = template(r) { Text(verbatim: "Template: " + t).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(2).help("Change it in the template \(t), or the template writes it again when it is sent") }
                if !r.on { Text("Turned off").font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
            }
            .cell()
            RuleEnds(ends: r.sources).cell()
            RuleEnds(ends: r.destinations).cell()
            long(r.also).cell(116)
            HStack(spacing: 6) {
                Circle().fill(r.on ? color(r.action) : Tint.dim).frame(width: 7, height: 7)
                Text(Wording.saseAction(r.action)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(r.on ? color(r.action) : Tint.dim)
            }
            .cell(104)
            if let e = edit {
                HStack(spacing: 6) {
                    Toggle("\(r.name) is on", isOn: Binding(get: { r.on }, set: { model.step(e.tenant, e.doc, .turn(r.key, $0)) })).toggleStyle(Switch())
                    IconMenu(glyph: .more, label: "More for the rule \(r.name)", size: 24) {
                        Button("Change…") { model.open(e.tenant, .form(.rule(e.doc, r.key))) }
                        Button("Move up") { model.step(e.tenant, e.doc, .move(r.key, -1)) }.disabled(!moves || r.id == rules.first?.id)
                        Button("Move down") { model.step(e.tenant, e.doc, .move(r.key, 1)) }.disabled(!moves || r.id == rules.last?.id)
                        Divider()
                        Button("Delete", role: .destructive) { model.step(e.tenant, e.doc, .remove(r.key)) }
                    }
                }
                .cell(74)
            }
        }
    }
    private func long(_ s: String) -> some View { Text(verbatim: s).lineLimit(3).help(s) }
    /// The same step as Move up and Move down, so it is reviewed before it is saved.
    private var drag: (code: (SASEMore.Rule) -> String, name: (SASEMore.Rule) -> String, move: (Int, Int) -> Void)? {
        guard let e = edit else { return nil }
        return ({ "tunnels-rule \(e.tenant) \(e.doc.path) \($0.key)" }, { $0.name.isEmpty ? "No name" : $0.name }, { from, to in
            if rules.indices.contains(from) { model.step(e.tenant, e.doc, .move(rules[from].key, to - from)) }
        })
    }
}

/// A line inside a card with something to do at its end.
private struct SASEAct<A: View>: View {
    let text: String
    @ViewBuilder let actions: A
    var body: some View {
        HStack(spacing: 8) {
            Text(text).font(.system(size: 13)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

/// A list of rules: as Check Point has it, or as it was changed here and not saved yet.
private struct RulesCard: View {
    let tenant: UUID, doc: SASEDoc, title: String, also: String, none: String
    let more: SASEMore
    var startsShut = false
    @ObservedObject private var model = SASEModel.shared

    private func template(_ r: SASEMore.Rule) -> String? { model.templates?.all.first { $0.owns(r.name, doc, tenant) }?.name }

    var body: some View {
        let data = model.document(tenant, doc), every = data.map { SASEMore.rules(doc, $0, more.known) } ?? []
        // A rule's place is among all of them, so what is found can't be moved.
        let finds = model.find.isOn, rules = finds ? model.find.rules(every) : every
        let locked = more.locked.contains(doc), can = model.mayChange(tenant) && !locked && data != nil
        let pending = model.pending(tenant, doc)
        let firewall: (on: Bool, allows: Bool)? = doc == .web || doc == .inspection || doc == .files ? nil : data.map { ($0["enabled"].isOn ?? false, $0["allowed"].isOn ?? true) }
        SASECard(glyph: firewall == nil ? .share : .shield, title: title, say: firewall.map { ($0.on ? "On" : "Off") + (every.isEmpty ? "" : ", " + say(rules.count, every.count)) } ?? (every.isEmpty ? "" : say(rules.count, every.count)), good: firewall?.on,
                 startsShut: startsShut && pending.isEmpty, staysOpen: finds && !rules.isEmpty) {
            if !pending.isEmpty {
                HStack(spacing: 8) {
                    Icon(.edit, 15)
                    Text(pending.count == 1 ? "1 change here is not saved yet. Check Point still has the rules as they were." : "\(pending.count) changes here are not saved yet. Check Point still has the rules as they were.")
                        .font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Discard") { model.discard(tenant, doc) }.buttonStyle(.pill(.soft, 26, padding: 10))
                    Button("Review and save…") { model.open(tenant, .review(doc)) }.buttonStyle(.pill(.primary, 26, padding: 10))
                }
                .foregroundStyle(Tint.amber)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Tint.amberBack, in: Rectangle())
                Rule()
            }
            if data == nil { SASENote("Check Point has nothing to read here for this tenant.") } else if finds {
                if rules.isEmpty { SASENote("Nothing fits here.") } else { RuleTable(rules: rules, also: also, edit: can ? (tenant, doc) : nil, template: template, moves: false) }
            } else {
                if let f = firewall {
                    if can {
                        SASEAct(text: f.on ? "The firewall of this network is on." : "The firewall of this network is off: nothing is filtered.") {
                            Toggle("Firewall of this network", isOn: Binding(get: { f.on }, set: { model.step(tenant, doc, .set("enabled", .bool($0))) })).toggleStyle(Switch())
                        }
                        Rule()
                    } else if !f.on {
                        SASENote("The firewall of this network is off: nothing is filtered." + (rules.isEmpty ? "" : " These rules are kept and don’t apply now."))
                        if !rules.isEmpty { Rule() }
                    }
                }
                if rules.isEmpty { if firewall == nil || can { SASENote(none) } } else { RuleTable(rules: rules, also: also, edit: can ? (tenant, doc) : nil, template: template) }
                if let f = firewall, f.on || can {
                    Rule()
                    if can {
                        SASEAct(text: "Everything else") {
                            Picker("Everything else", selection: Binding(get: { f.allows }, set: { model.step(tenant, doc, .set("allowed", .bool($0))) })) {
                                Text("Is allowed").tag(true)
                                Text("Is blocked").tag(false)
                            }
                            .labelsHidden().fixedSize()
                        }
                    } else { SASENote(f.allows ? "Everything else is allowed." : "Everything else is blocked.") }
                }
                if doc == .inspection, let d = data, !d["cleanupBypassRuleDefaultAction"].text.isEmpty {
                    Rule()
                    if can {
                        SASEAct(text: "Everything else") {
                            Picker("Everything else", selection: Binding(get: { d["cleanupBypassRuleDefaultAction"].text }, set: { model.step(tenant, doc, .set("cleanupBypassRuleDefaultAction", .string($0))) })) {
                                ForEach(["inspect", "bypass", "inspectNoDecrypt"], id: \.self) { Text(Wording.saseAction($0)).tag($0) }
                            }
                            .labelsHidden().fixedSize()
                        }
                    } else { SASENote("Everything else: " + Wording.saseAction(d["cleanupBypassRuleDefaultAction"].text)) }
                }
                if can {
                    Rule()
                    HStack {
                        LinkButton("New rule…", size: 13) { model.open(tenant, .form(.rule(doc, nil))) }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 5)
                }
                if locked {
                    Rule()
                    SASENote("These rules are managed in Check Point’s Infinity Portal, so they are only read here.")
                }
            }
        }
    }
}

private func say(_ shown: Int, _ all: Int) -> String { shown == all ? Wording.count(all, "rule") : "\(shown) of \(Wording.count(all, "rule"))" }

private struct PolicyTabs: View {
    @ObservedObject private var model = SASEModel.shared
    var body: some View {
        SASEChoice(label: "Which policy", chosen: $model.policy, all: SASEModel.Policy.allCases.map { ($0, $0.rawValue) })
    }
}

struct PoliciesPart: View {
    let tenant: SASETenant, reading: SASEReading, more: SASEMore?
    @ObservedObject private var model = SASEModel.shared
    @State private var asksOff = false

    var body: some View {
        if let m = more, m.isRead {
            PolicyTabs()
            switch model.policy {
            case .firewall:
                if let g = m.gaps[.firewall] {
                    SASECard(glyph: .shield, title: "Firewall", say: "") { SASENote(Wording.sase(g, .firewall)) }
                } else {
                    let l = reading.byNetwork
                    ForEach(l) { n in
                        RulesCard(tenant: tenant.id, doc: .firewall(n.regions.first?.networkID ?? ""), title: "Firewall of \(n.name)", also: "Services", none: "No rules yet.", more: m, startsShut: l.count > 1)
                    }
                }
            case .web:
                if let g = m.gaps[.internet] { gap(g) } else {
                    protection(m)
                    RulesCard(tenant: tenant.id, doc: .web, title: "Internet Access", also: "Applies to", none: "No rules yet.", more: m)
                    if m.pages != nil, model.mayChange(tenant.id), m.locked.isEmpty { link("Blocked and warning pages…", .pages) }
                }
            case .inspection:
                if let g = m.gaps[.internet] { gap(g) } else {
                    RulesCard(tenant: tenant.id, doc: .inspection, title: "HTTPS inspection", also: "Applies to", none: "No exceptions.", more: m)
                    if m.settings != nil, model.mayChange(tenant.id), m.locked.isEmpty { link("Ports and certificates…", .inspection) }
                }
            case .files:
                if let g = m.gaps[.internet] { gap(g) } else {
                    RulesCard(tenant: tenant.id, doc: .files, title: "File access", also: "For", none: "No rules yet: every file may be downloaded and uploaded.", more: m)
                }
            }
            if m.gaps[.objects] == .permission { Text("Some names in the rules are missing. " + Wording.sase(.permission, .objects)).font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.horizontal, 4) }
        } else { Waiting(more: more) }
    }

    private func gap(_ g: SASEMore.Gap) -> some View { SASECard(glyph: .share, title: model.policy.rawValue, say: "") { SASENote(Wording.sase(g, .internet)) } }

    private func link(_ title: String, _ what: SASEWhat) -> some View {
        HStack {
            LinkButton(title, size: 13) { model.open(tenant.id, .form(what)) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder private func protection(_ m: SASEMore) -> some View {
        if let on = m.protection {
            SASECard(glyph: .shield, title: "Internet protection", say: on ? "On" : "Off", good: on) {
                if model.mayChange(tenant.id), m.locked.isEmpty {
                    SASEAct(text: on ? "The rules below apply to everyone who connects." : "It is off: the rules below don’t apply, and nothing on the internet is filtered.") {
                        Toggle("Internet protection", isOn: Binding(get: { on }, set: { new in if new { protect(true) } else { asksOff = true } })).toggleStyle(Switch())
                            .disabled(model.sending.contains(tenant.id))
                    }
                    .confirmationDialog("Turn internet protection off for everyone?", isPresented: $asksOff) {
                        Button("Turn off", role: .destructive) { protect(false) }
                        Button("Cancel", role: .cancel) {}
                    } message: { Text("Until it is on again, no Internet Access rule applies to anybody in this tenant.") }
                } else if !on { SASENote("It is off: the rules below don’t apply.") }
            }
        }
    }

    private func protect(_ on: Bool) {
        func call(_ on: Bool) -> SASECall { SASECall("POST", "/ia/status", ["iaStatus": on ? "active" : "inactive"]) }
        model.apply(tenant.id, .calls(title: "Internet protection", say: on ? "Turned on" : "Turned off", [call(on)], undo: [call(!on)])) { p in if let p { model.problem = p } }
    }
}

struct UsersPart: View {
    let tenant: SASETenant, reading: SASEReading, more: SASEMore?
    @ObservedObject private var model = SASEModel.shared
    /// The groups whose members show.
    @State private var opened: Set<String> = []

    private func names(_ ids: [String], _ known: [String: String], _ one: String) -> String {
        let l = ids.compactMap { known[$0] }
        return l.isEmpty ? (ids.isEmpty ? "–" : ids.count == 1 ? "1 \(one)" : "\(ids.count) \(one)s") : l.joined(separator: ", ")
    }

    private func add(_ title: String, _ what: SASEWhat) -> some View {
        Group {
            Rule()
            HStack {
                LinkButton(title, size: 13) { model.open(tenant.id, .form(what)) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
        }
    }

    var body: some View {
        if let m = more, m.isRead {
            let can = model.mayChange(tenant.id)
            let networks = Dictionary(reading.byNetwork.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            let apps = Dictionary(reading.applications.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            let people = model.find.members(m, networks), all = m.members.count
            let count = m.gaps[.members] != nil ? "" : people.count == all ? Wording.count(all, "member") : "\(people.count) of \(Wording.count(all, "member"))"
            SASECard(glyph: .laptop, title: "Members", say: count + (m.groups.isEmpty ? "" : (count.isEmpty ? "" : ", ") + Wording.count(m.groups.count, "group"))) {
                if let g = m.gaps[.members] { SASENote(Wording.sase(g, .members)) }
                if let g = m.gaps[.groups] { SASENote(Wording.sase(g, .groups)) }
                // A name is looked for among people, and each of them shows once.
                let typed = !model.find.typed.trimmingCharacters(in: .whitespaces).isEmpty, groups = model.find.groups(m, networks)
                if model.byGroup, m.gaps[.groups] == nil, !m.groups.isEmpty {
                    if !groups.isEmpty, model.find.group != SASEFind.nobody, model.find.role == nil { grouped(groups, m, networks, apps, can) }
                    if typed || groups.isEmpty || model.find.group == SASEFind.nobody || model.find.role != nil {
                        if !groups.isEmpty, !people.isEmpty, typed { Rule() }
                        list(people, m, can, none: groups.isEmpty)
                    }
                } else if m.gaps[.members] == nil { list(people, m, can, none: true) }
                if can {
                    Rule()
                    HStack(spacing: 10) {
                        if m.gaps[.members] == nil { LinkButton("Add a member…", size: 13) { model.open(tenant.id, .form(.member)) } }
                        if m.gaps[.groups] == nil { LinkButton("New group…", size: 13) { model.open(tenant.id, .form(.group)) } }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 5)
                }
            }
            if m.gaps[.roles] == .permission || !m.roles.isEmpty || can && m.gaps[.roles] == nil {
                SASECard(glyph: .key, title: "Your own roles", say: m.roles.isEmpty ? "" : m.roles.count == 1 ? "1 role" : "\(m.roles.count) roles") {
                    if let g = m.gaps[.roles] { SASENote(Wording.sase(g, .roles)) } else {
                        if m.roles.isEmpty { SASENote("No roles of your own yet. Check Point’s own roles are in the portal.") } else {
                            SASETable(titles: [("Role", nil), ("What it is for", nil)] + (can ? [("", 26)] : []), rows: m.roles, acts: can) { r in
                                Text(verbatim: r.name).font(.system(size: 13.5, weight: .semibold)).cell()
                                Text(verbatim: r.say.isEmpty ? "–" : r.say).cell()
                                if can {
                                    IconMenu(glyph: .more, label: "More for \(r.name)", size: 24) {
                                        Button("Change…") { model.open(tenant.id, .form(.role(r.id))) }
                                        Divider()
                                        Button("Delete…", role: .destructive) { model.open(tenant.id, .delete(.role(r.id))) }
                                    }
                                    .cell(26)
                                }
                            }
                        }
                        if can { add("New role…", .role(nil)) }
                    }
                }
            }
        } else { Waiting(more: more) }
    }

    // MARK: Members

    /// A group on a line, and its members under it once it is opened.
    private func grouped(_ groups: [SASEMore.Group], _ m: SASEMore, _ networks: [String: String], _ apps: [String: String], _ can: Bool) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(groups) { g in
                let key = tenant.id.uuidString + " " + g.id, open = opened.contains(key)
                if g.id != groups.first?.id { Rule() }
                HStack(spacing: 10) {
                    SASEFoldButton(shut: !open, name: g.name) { opened.formSymmetricDifference([key]) } content: {
                        Text(verbatim: g.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text).truncationMode(.middle)
                        if g.isDefault { WordTag("Everyone", .off) }
                        Text(Wording.count(g.users.count, "member")).font(.system(size: 12.5)).foregroundStyle(Tint.dim).monospacedDigit().fixedSize()
                        Spacer(minLength: 12)
                        Text(verbatim: reach(g, networks, apps)).font(.system(size: 12.5)).foregroundStyle(Tint.dim).truncationMode(.tail)
                            .help(names(g.networks, networks, "network") + "\n" + names(g.applications, apps, "application"))
                    }
                    if can {
                        IconMenu(glyph: .more, label: "More for \(g.name)", size: 24) {
                            Button("Members…") { model.open(tenant.id, .form(.groupMembers(g.id))) }
                            Divider()
                            Button("Delete…", role: .destructive) { model.open(tenant.id, .delete(.group(g.id))) }.disabled(g.isDefault)
                        }
                    }
                }
                .lineLimit(1).padding(.leading, 14).padding(.trailing, can ? 12 : 16).padding(.vertical, 7)
                if open {
                    // By their ids: two groups may have one name.
                    let inIt = Set(g.users), here = m.members.filter { inIt.contains($0.id) }
                    VStack(alignment: .leading, spacing: 0) {
                        if here.isEmpty { SASENote(g.users.isEmpty ? "Nobody is in it yet." : "Its members can’t be read.") } else { table(here, can) }
                    }
                    .background(Tint.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tint.line))
                    .padding(EdgeInsets(top: 0, leading: 34, bottom: 10, trailing: 14))
                }
            }
        }
    }

    /// "2 networks, 5 applications", or their names when there are few.
    private func reach(_ g: SASEMore.Group, _ networks: [String: String], _ apps: [String: String]) -> String {
        func few(_ ids: [String], _ known: [String: String], _ one: String) -> String { ids.isEmpty ? "" : ids.count > 2 ? Wording.count(ids.count, one) : names(ids, known, one) }
        let l = [few(g.networks, networks, "network"), few(g.applications, apps, "application")].filter { !$0.isEmpty }
        return l.isEmpty ? "No network or application" : l.joined(separator: ", ")
    }

    @ViewBuilder private func list(_ people: [SASEMore.Member], _ m: SASEMore, _ can: Bool, none: Bool) -> some View {
        if people.isEmpty { if none { SASENote(m.members.isEmpty ? "No members yet." : "Nobody fits here.") } } else { table(people, can) }
    }

    private func table(_ people: [SASEMore.Member], _ can: Bool) -> some View {
        // Many tenants give nobody a role of their own.
        let roles = people.contains { !$0.role.isEmpty }
        return SASETable(titles: [("Name", nil), ("Email", nil)] + (roles ? [("Role", 130)] : []) + [("Groups", nil)] + (can ? [("", 24)] : []), rows: people, acts: can, most: 50) { p in
            Text(verbatim: p.name).fontWeight(.semibold).lineLimit(1).help(p.name).cell()
            Text(verbatim: p.email.isEmpty || p.email == p.name ? "–" : p.email).foregroundStyle(Tint.dim).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(p.email).cell()
            if roles { Text(verbatim: p.role.isEmpty ? "–" : p.role).lineLimit(1).help(p.role).cell(130) }
            Text(verbatim: p.groups.isEmpty ? "–" : p.groups.joined(separator: ", ")).foregroundStyle(Tint.dim).lineLimit(1).help(p.groups.joined(separator: "\n")).cell()
            if can {
                IconMenu(glyph: .more, label: "More for \(p.name)", size: 22) {
                    Button("Remove…", role: .destructive) { model.open(tenant.id, .delete(.member(p.id))) }
                }
                .padding(.vertical, -3).cell(24)
            }
        }
    }
}

/// What rules name: addresses, services and lists of web addresses.
struct ObjectsPart: View {
    let tenant: SASETenant, more: SASEMore?
    @ObservedObject private var model = SASEModel.shared

    var body: some View {
        if let m = more, m.isRead {
            if let g = m.gaps[.objects] { SASECard(glyph: .stack, title: "Objects", say: "") { SASENote(Wording.sase(g, .objects)) } } else {
                let uses = m.uses
                things("Addresses", "address", .host, m.addresses, uses, "No addresses yet. An address names a server or a network, to use it in rules.") { .address($0) } delete: { .address($0) }
                things("Services", "service", .ports, m.services, uses, "No services yet. A service names ports, to use them in firewall rules.") { .service($0) } delete: { .service($0) }
                things("Web addresses", "list", .open, m.urls, uses, "No lists yet. A list names web addresses, to use them in Internet Access rules.") { .urls($0) } delete: { .urls($0) }
            }
        } else { Waiting(more: more) }
    }

    private func things(_ title: String, _ one: String, _ glyph: Glyph, _ every: [SASEMore.Thing], _ uses: [String: String], _ none: String, what: @escaping (String?) -> SASEWhat, delete: @escaping (String) -> SASEDelete) -> some View {
        let can = model.mayChange(tenant.id)
        let l = model.find.things(every, uses)
        return SASECard(glyph: glyph, title: title, say: every.isEmpty ? "" : l.count == every.count ? "\(every.count)" : "\(l.count) of \(every.count)", staysOpen: model.find.isOn && !l.isEmpty) {
            if l.isEmpty { SASENote(every.isEmpty ? none : "Nothing fits here.") } else {
                SASETable(titles: [("Name", nil), ("What it is", nil), ("Used in", 170)] + (can ? [("", 26)] : []), rows: l, acts: can) { t in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: t.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                        if !t.say.isEmpty { Text(verbatim: t.say).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1) }
                    }
                    .cell()
                    Text(verbatim: t.value.isEmpty ? "–" : t.value).monospacedDigit().lineLimit(2).help(t.value).textSelection(.enabled).cell()
                    Text(verbatim: uses[t.id] ?? "Not used").foregroundStyle(Tint.dim).lineLimit(2).cell(170)
                    if can {
                        IconMenu(glyph: .more, label: "More for \(t.name)", size: 24) {
                            if t.locked { Text("Managed in Check Point’s Infinity Portal") } else {
                                Button("Change…") { model.open(tenant.id, .form(what(t.id))) }
                                Divider()
                                Button("Delete…", role: .destructive) { model.open(tenant.id, .delete(delete(t.id))) }
                            }
                        }
                        .cell(26)
                    }
                }
            }
            if can {
                Rule()
                HStack {
                    LinkButton("New \(one)…", size: 13) { model.open(tenant.id, .form(what(nil))) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).padding(.vertical, 5)
            }
        }
    }
}

/// Whether this Mac may change the tenant, and what it changed.
struct SASESettingsPart: View {
    let tenant: SASETenant, more: SASEMore?
    @ObservedObject private var model = SASEModel.shared
    @State private var asksAllow = false

    var body: some View {
        let can = model.mayChange(tenant.id)
        if model.tenants.count > 1 {
            let o = model.book.organization(of: tenant.id)
            SASECard(glyph: .stack, title: "Managed", say: o == nil ? "On its own" : "Together", good: o == nil ? nil : true) {
                SASEAct(text: o.map { "In \($0), with " + Wording.and((model.book.organizations.first { $0.tenants.contains { $0.id == tenant.id } }?.tenants ?? []).filter { $0.id != tenant.id }.map(\.name)) + ". Tunnels compares their networks. Each keeps its own rules." }
                            ?? "What you change here never touches your other tenants.") {
                    Button("Change…") { model.ask(.group(tenant.id)) }.buttonStyle(.pill(.soft, 26, padding: 10)).disabled(model.unreadable)
                }
            }
        }
        SASECard(glyph: .lock, title: "Changes from this Mac", say: can ? "Read and change" : "Only read", good: can ? true : nil) {
            SASEAct(text: can ? "Tunnels can add, change and delete things in this tenant, when you ask it to. What your API key may do is set in the SASE portal."
                        : "Tunnels only reads this tenant. Allow changes to add networks, tunnels, rules, members and more from here.") {
                Picker("Changes from this Mac", selection: Binding(get: { can }, set: { new in if new { asksAllow = true } else { model.allow(tenant.id, changes: false) } })) {
                    Text("Only read").tag(false)
                    Text("Read and change").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(model.unreadable)
            }
            .confirmationDialog("Let Tunnels change \(tenant.name)?", isPresented: $asksAllow) {
                Button("Allow changes") { model.allow(tenant.id, changes: true) }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Nothing is changed until you ask for it. Rules are saved only after you looked at them, and deleting asks you first.") }
            if can {
                Rule()
                SASEAct(text: "Ask for Touch ID or your password before something is deleted") {
                    Toggle("Ask before deleting", isOn: Binding(get: { tenant.guarded != false }, set: { model.guardDeletes(tenant.id, $0) })).toggleStyle(Switch())
                }
            }
        }
        let changes = model.changes(tenant.id)
        SASECard(glyph: .clock, title: "Recent changes", say: changes.isEmpty ? "" : "\(changes.count)") {
            if changes.isEmpty { SASENote("Nothing was changed from this Mac in the last 30 days.") } else {
                SASETable(titles: [("What", nil), ("When", 150), ("", 150)], rows: changes, acts: true) { e in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: e.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                        Text(verbatim: e.state == .failed ? e.why ?? "It failed." : e.state == .waiting ? e.say + ". Check Point is still at it." : e.say)
                            .font(.system(size: 12.5)).foregroundStyle(e.state == .failed ? Tint.red : e.state == .waiting ? Tint.amber : Tint.dim).lineLimit(3)
                    }
                    .cell()
                    Text(e.at.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Tint.dim).monospacedDigit().cell(150)
                    HStack {
                        Spacer(minLength: 0)
                        if e.undo != nil, e.state == .done, can { Button("Put back…") { model.open(tenant.id, .putBack(e.id)) }.buttonStyle(.pill(.soft, 26, padding: 10)) }
                    }
                    .cell(150)
                }
                Rule()
                SASENote("Kept on this Mac for 30 days, with the names you typed or chose and never a key. What is added or deleted can’t be put back from here.")
            }
        }
        if let s = more?.support {
            SASECard(glyph: .info, title: "Support for your members", say: "") {
                let phone = ["harmonySaseDefault": "Check Point’s number", "custom": "Your own number", "hidden": "No phone number"][s["phoneSupportType"].text] ?? "Phone not set"
                let chat = ["harmonySaseDefault": "Check Point’s chat", "custom": "Your own chat", "hidden": "no chat"][s["liveChatType"].text] ?? "chat not set"
                SASEAct(text: "\(phone), \(chat), guides \(s["userGuidesEnabled"].isOn == false ? "hidden" : "shown").") {
                    if can { Button("Change…") { model.open(tenant.id, .form(.support)) }.buttonStyle(.pill(.soft, 26, padding: 10)) }
                }
            }
        } else if more?.gaps[.settings] == .permission {
            SASECard(glyph: .info, title: "Support for your members", say: "") { SASENote(Wording.sase(.permission, .settings)) }
        }
    }
}
