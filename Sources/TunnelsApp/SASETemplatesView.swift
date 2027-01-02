import SwiftUI
import TunnelsCore

// Templates: rules that are written once for several tenants. They stand over
// the tenants on Policies. What a template does to a tenant is worked out in
// TunnelsCore's SASETemplates, and sent like any other change to its rules.

extension SASEModel {
    /// Those that a template can be for.
    var together: [SASETenant] { book.organizations.flatMap(\.tenants) }

    /// Writes it down first: nothing changes when that fails.
    @discardableResult func changeTemplates(_ body: (inout SASETemplates) -> Void) -> Bool {
        guard var t = templates else { return false }
        let old = t
        body(&t)
        guard t != old else { return true }
        do { try t.save() } catch { problem = "The template could not be saved on this Mac."; return false }
        templates = t
        return true
    }
    func leaveTemplates(_ ids: [UUID]) { changeTemplates { t in ids.forEach { t.forget($0) } } }
    /// Not while Check Point still works on a change: what it shows is older.
    func settleTemplates(_ id: UUID) {
        guard let m = more[id], waiting(id).isEmpty, !sending.contains(id) else { return }
        changeTemplates { $0.settle(id, m) }
    }

    /// Why nothing can be sent to a tenant now, whatever the template says.
    func holds(_ tenant: UUID, _ l: SASETemplate.Look?) -> String? {
        if sending.contains(tenant) { return "Sending it to Check Point…" }
        if !waiting(tenant).isEmpty { return "Check Point is still working on a change here." }
        if state(tenant).needsKey { return "This tenant needs a new API key." }
        guard let l else { return "Not read yet." }
        if l.isDone { return nil }
        if !mayChange(tenant) { return "It is only read from this Mac. Choose Read and change for it under Settings first." }
        if l.steps.contains(where: { edits[tenant]?[$0.doc] != nil }) { return "Rules here have changes that are not saved yet. Save or discard them first." }
        return nil
    }

    func look(_ t: SASETemplate, _ tenant: UUID) -> SASETemplate.Look? { more[tenant].map { t.look(tenant, $0) } }

    /// One list of rules after the other, until one can't be saved. `then`
    /// gets what went wrong, or nil.
    func send(_ template: UUID, to tenant: UUID, then: @escaping @MainActor (String?) -> Void) {
        guard let t = templates?[template], let l = look(t, tenant), l.canSend, holds(tenant, l) == nil else { return then("It can\u{2019}t be sent now. Look at it again.") }
        next(l.steps[...], of: t, to: tenant, then: then)
    }
    private func next(_ steps: ArraySlice<SASETemplate.Step>, of t: SASETemplate, to tenant: UUID, then: @escaping @MainActor (String?) -> Void) {
        guard let s = steps.first else {
            settleTemplates(tenant)
            return then(nil)
        }
        let list = title(s.doc, tenant)
        save(tenant, s.doc, made: (s.edits, t.name, { SASEModel.shared.changeTemplates { $0[t.id]?.mark(s.rules, in: tenant) } })) { r in
            let m = SASEModel.shared
            switch r {
            case .done: m.next(steps.dropFirst(), of: t, to: tenant, then: then)
            case .failed(let p): then(list + ": " + p)
            case .changed(_, _, let now):
                m.more[tenant]?.docs[s.doc] = now
                then(list + ": somebody changed these rules meanwhile, so nothing was sent there. This is what the template does to them now.")
            }
        }
    }
}

private func actionColor(_ a: String) -> Color { a == "allow" ? Tint.green : a == "block" ? Tint.red : Tint.amber }

// MARK: - On the page

struct SASETemplatesCard: View {
    @ObservedObject private var model = SASEModel.shared
    @State private var drops: SASETemplate?

    var body: some View {
        let all = model.templates?.all ?? []
        SASECard(glyph: .stack, title: "Templates", say: all.isEmpty ? "Rules for several tenants" : "\(all.count)") {
            if model.templates == nil {
                SASENote("The templates on this Mac can\u{2019}t be read, so they are left as they are.")
            } else if all.isEmpty, model.together.isEmpty {
                line("A template writes the same rules into several tenants. It is for tenants that you manage together.") {
                    Button("Manage them together…") { if let t = model.tenants.first { model.ask(.group(t.id)) } }.buttonStyle(.pill(.soft, 28))
                }
            } else {
                if all.isEmpty {
                    line("Write a rule once, choose the tenants that get it, and look at what changes in each before anything is sent.") { new(.primary) }
                }
                ForEach(all) { t in
                    if t.id != all.first?.id { Rule() }
                    row(t)
                }
                if !all.isEmpty {
                    Rule()
                    HStack {
                        LinkButton("New template…", size: 13) { model.ask(.template(nil)) }.disabled(model.together.isEmpty)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 5)
                }
            }
        }
        .confirmationDialog("Delete the template \(drops?.name ?? "")?", isPresented: Binding(get: { drops != nil }, set: { if !$0 { drops = nil } }), presenting: drops) { t in
            Button("Delete", role: .destructive) { model.changeTemplates { $0[t.id] = nil } }
            Button("Cancel", role: .cancel) {}
        } message: { t in
            Text(t.sent.values.allSatisfy(\.isEmpty) ? "It was not sent to a tenant." : "The rules it wrote stay in the tenants, as their own. To take them away too, cancel, take the tenants out of the template, and send that first.")
        }
    }

    private func new(_ kind: Pill.Kind) -> some View {
        Button { model.ask(.template(nil)) } label: { Tag("New template…", .plus) }.buttonStyle(.pill(kind, 28))
    }

    private func line<A: View>(_ text: String, @ViewBuilder _ action: () -> A) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.system(size: 13)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
    }

    private func row(_ t: SASETemplate) -> some View {
        let ids = t.everywhere, left = ids.filter { model.look(t, $0)?.isDone != true }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: t.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Text(Wording.count(t.rules.count, "rule") + ", " + (t.tenants.isEmpty ? "no tenant has it" : Wording.count(t.tenants.count, "tenant"))).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                if !left.isEmpty { Button("Look at the changes…") { model.ask(.send(t.id)) }.buttonStyle(.pill(.primary, 28)).accessibilityLabel("Look at the changes of \(t.name)") }
                Button("Edit…") { model.ask(.template(t.id)) }.buttonStyle(.pill(.soft, 28)).accessibilityLabel("Edit \(t.name)")
                IconMenu(glyph: .more, label: "More for \(t.name)", size: 26) {
                    Button("Delete…", role: .destructive) { drops = t }
                }
            }
            if !ids.isEmpty {
                FlowRow(spacing: 8) { ForEach(ids, id: \.self) { chip(t, $0) } }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
    }

    private func chip(_ t: SASETemplate, _ id: UUID) -> some View {
        let l = model.look(t, id)
        let s: (text: String, done: Bool) = model.sending.contains(id) ? ("Sending…", false) : !model.waiting(id).isEmpty ? ("Check Point is working on it", false) : l.map(Wording.saseTemplate) ?? ("Not read yet", false)
        return HStack(spacing: 7) {
            SASETile(tenant: id, size: 20)
            Text(verbatim: model.tenant(id)?.name ?? "").font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            Icon(s.done ? .check : .warning, 13, weight: 2).foregroundStyle(s.done ? Tint.green : Tint.amber).accessibilityHidden(true)
            Text(s.text).font(.system(size: 12.5)).foregroundStyle(s.done ? Tint.green : Tint.amber).fixedSize()
        }
        .padding(EdgeInsets(top: 4, leading: 5, bottom: 4, trailing: 10))
        .background(Tint.inset, in: Capsule(style: .circular)).overlay(Capsule(style: .circular).strokeBorder(Tint.line))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Filling one in

/// A template's name, its rules and its tenants. Kept on this Mac only.
struct SASETemplateSheet: View {
    /// Nil for a new one.
    let old: UUID?
    @ObservedObject private var model = SASEModel.shared
    @State private var draft: SASETemplate?
    @State private var problem: String?
    /// The rule that is filled in, instead of the template.
    @State private var rule: (list: SASETemplate.List, old: SASETemplate.Rule?)?
    @State private var form = SASEForm.empty
    @State private var wrong: SASEForm.Wrong?

    var body: some View {
        Group {
            if let r = rule { ruleForm(r.list, r.old) } else if let d = draft { template(d) } else { Color.clear.frame(width: 620, height: 200) }
        }
        .onAppear {
            guard draft == nil else { return }
            let here = model.scope.flatMap { model.book.organization(of: $0) }
            let first = model.book.organizations.first { here == nil || $0.name == here }?.tenants.map(\.id) ?? []
            draft = old.flatMap { model.templates?[$0] } ?? SASETemplate("", tenants: first)
        }
    }

    private func template(_ d: SASETemplate) -> some View {
        SheetFrame(title: old == nil ? "New template" : "Edit the template", width: 620, saysProblem: false) {
            part("Name") {
                TextField("", text: Binding(get: { d.name }, set: { draft?.name = $0; problem = nil }), prompt: Text("Basic protection")).textFieldStyle(.roundedBorder).font(.system(size: 13)).accessibilityLabel("Name")
            }
            part("Rules") {
                VStack(alignment: .leading, spacing: 8) {
                    if !d.rules.isEmpty {
                        boxed(d.rules.count, 50) {
                            ForEach(d.rules) { r in
                                if r.id != d.rules.first?.id { Rule() }
                                row(r, d)
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        Button { edit(.web, nil) } label: { Tag("Internet Access rule…", .plus) }.buttonStyle(.pill(.soft, 28))
                        Button { edit(.firewall, nil) } label: { Tag("Firewall rule…", .plus) }.buttonStyle(.pill(.soft, 28))
                    }
                }
            }
            part("Tenants") {
                boxed(model.together.count, 34) {
                    ForEach(model.together) { t in
                        Toggle(isOn: Binding(get: { d.tenants.contains(t.id) }, set: { on in
                            draft?.tenants.removeAll { $0 == t.id }
                            if on { draft?.tenants.append(t.id) }
                        })) {
                            HStack(spacing: 8) {
                                SASETile(tenant: t.id, size: 20)
                                Text(verbatim: t.name).lineLimit(1)
                                if model.book.organizations.count > 1 { Text(verbatim: t.organization ?? "").foregroundStyle(Tint.dim).lineLimit(1) }
                            }
                        }
                        .toggleStyle(.checkbox).font(.system(size: 13)).padding(.horizontal, 12).padding(.vertical, 7)
                    }
                }
            }
            SASESmall("Each tenant keeps its own rules under these. Nothing is sent to Check Point yet: next you see what changes in each tenant.")
            if let p = problem ?? model.problem { SASETrouble(p) }
        } foot: {
            Spacer(minLength: 0)
            Button("Cancel") { close() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Save and look at the changes") { save(d) }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
    }

    private func part<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title).font(.system(size: 13)).frame(width: 66, alignment: .leading).padding(.top, 3)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A list with a line around it, that scrolls when it is long.
    private func boxed<C: View>(_ count: Int, _ height: CGFloat, @ViewBuilder _ rows: () -> C) -> some View {
        ScrollView { VStack(alignment: .leading, spacing: 0) { rows() }.frame(maxWidth: .infinity, alignment: .leading) }
            .frame(height: min(height * 5, CGFloat(count) * height))
            .background(Tint.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tint.line))
    }

    private func row(_ r: SASETemplate.Rule, _ d: SASETemplate) -> some View {
        // Only the order within its own list says something.
        let same = d.rules.indices.filter { d.rules[$0].list == r.list }, at = same.firstIndex { d.rules[$0].id == r.id } ?? 0
        let about = r.words(r.sources) + " to " + r.words(r.destinations) + (r.services.isEmpty ? "" : ", " + r.services.joined(separator: ", "))
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: r.name).font(.system(size: 13, weight: .semibold))
                Text(verbatim: r.list.rawValue + ": " + about).font(.system(size: 12.5)).foregroundStyle(Tint.dim).help(about)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            Text(Wording.saseAction(r.action)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(actionColor(r.action)).fixedSize()
            IconMenu(glyph: .more, label: "More for the rule \(r.name)", size: 24) {
                Button("Change…") { edit(r.list, r) }
                Button("Move up") { draft?.rules.swapAt(same[at], same[at - 1]) }.disabled(at == 0)
                Button("Move down") { draft?.rules.swapAt(same[at], same[at + 1]) }.disabled(at + 1 >= same.count)
                Divider()
                Button("Delete", role: .destructive) { draft?.drop(r.id) }
            }
        }
        .padding(.horizontal, 12).frame(height: 49)
    }

    // MARK: A rule

    private func edit(_ list: SASETemplate.List, _ r: SASETemplate.Rule?) {
        let of = draft?.tenants.isEmpty == false ? draft?.tenants ?? [] : model.together.map(\.id)
        form = SASETemplate.form(list, r, of.compactMap { model.more[$0]?.known.mapValues { Array($0.values) } })
        (wrong, problem) = (nil, nil)
        rule = (list, r)
    }

    private func ruleForm(_ list: SASETemplate.List, _ r: SASETemplate.Rule?) -> some View {
        SheetFrame(title: form.title, width: 620, saysProblem: false) {
            ScrollView { SASEFields(shown: form.fields, form: $form, wrong: $wrong).padding(EdgeInsets(top: 5, leading: 5, bottom: 5, trailing: 12)) }.frame(height: 430).padding(.leading, -5)
            SASESmall(form.note)
        } foot: {
            Spacer(minLength: 0)
            Button("Back") { rule = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button(form.button) {
                do {
                    guard let new = try draft?.rule(form, list, r) else { return }
                    draft?.put(new)
                    rule = nil
                } catch { wrong = error as? SASEForm.Wrong }
            }
            .buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Keeping it

    private func close() {
        model.problem = nil
        model.sheet = nil
    }

    private func save(_ d: SASETemplate) {
        var d = d
        guard let name = SASEBook.cleanName(d.name) else { return problem = "Give the template a name." }
        guard !(model.templates?.all.contains { $0.id != d.id && $0.name == name } ?? true) else { return problem = "There is a template with that name already." }
        guard old != nil || !d.rules.isEmpty else { return problem = "Add a rule first." }
        d.name = name
        model.problem = nil
        guard model.changeTemplates({ $0[d.id] = d }) else { return }
        model.sheet = d.everywhere.isEmpty ? nil : .send(d.id)
    }
}

// MARK: - What it does, and sending it

struct SASESendSheet: View {
    let template: UUID
    @ObservedObject private var model = SASEModel.shared
    @State private var skipped: Set<UUID> = []
    @State private var busy: Set<UUID> = []
    @State private var failed: [UUID: String] = [:]

    var body: some View {
        if let t = model.templates?[template] {
            let ids = t.everywhere, looks = Dictionary(ids.map { ($0, model.look(t, $0)) }, uniquingKeysWith: { a, _ in a })
            let ready = ids.filter { looks[$0]??.canSend == true && model.holds($0, looks[$0] ?? nil) == nil }
            let go = ready.filter { !skipped.contains($0) }
            let long = ids.count + looks.values.reduce(0) { $0 + Self.lines($1) } > 9
            SheetFrame(title: "What \(t.name) changes", width: 640, saysProblem: false) {
                if ids.isEmpty { SASESmall("No tenant has this template yet. Choose them under Edit.") }
                if long { ScrollView { parts(t, ids, looks, ready).padding(.trailing, 12) }.frame(height: 440) } else { parts(t, ids, looks, ready) }
                if !go.isEmpty { SASESmall("Tunnels reads the rules again first, and sends nothing to a list that somebody changed meanwhile. You can put each list back for 30 days, under Settings.") }
                if let p = model.problem { SASETrouble(p) }
            } foot: {
                if !busy.isEmpty {
                    ProgressView().controlSize(.small)
                    SASESmall("Sending it to Check Point…")
                }
                Spacer(minLength: 0)
                Button(ready.isEmpty ? "Done" : "Not now") { model.problem = nil; model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                if !ready.isEmpty {
                    Button(go.count == 1 ? "Send to \(model.tenant(go[0])?.name ?? "1 tenant")" : "Send to \(go.count) tenants") { send(go) }.buttonStyle(.pill(.primary, 32)).disabled(go.isEmpty || !busy.isEmpty)
                }
            }
        }
    }

    private static func lines(_ l: SASETemplate.Look?) -> Int {
        guard let l else { return 1 }
        return l.needs.count + l.clashes.count + l.steps.reduce(0) { $0 + 1 + $1.lines.count }
    }

    private func send(_ ids: [UUID]) {
        for id in ids {
            busy.insert(id)
            failed[id] = nil
            model.send(template, to: id) { p in
                busy.remove(id)
                failed[id] = p
            }
        }
    }

    private func parts(_ t: SASETemplate, _ ids: [UUID], _ looks: [UUID: SASETemplate.Look?], _ ready: [UUID]) -> some View {
        VStack(alignment: .leading, spacing: 16) { ForEach(ids, id: \.self) { part(t, $0, looks[$0] ?? nil, ready.contains($0)) } }
    }

    @ViewBuilder private func part(_ t: SASETemplate, _ id: UUID, _ l: SASETemplate.Look?, _ ready: Bool) -> some View {
        let name = model.tenant(id)?.name ?? "", holds = model.holds(id, l)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if ready {
                    Toggle("Send it to \(name)", isOn: Binding(get: { !skipped.contains(id) }, set: { if $0 { skipped.remove(id) } else { skipped.insert(id) } })).toggleStyle(.checkbox).labelsHidden().disabled(!busy.isEmpty)
                }
                SASETile(tenant: id, size: 22)
                Text(verbatim: name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let l {
                    let s = Wording.saseTemplate(l)
                    Icon(s.done ? .check : .warning, 14, weight: 2).foregroundStyle(s.done ? Tint.green : Tint.amber).accessibilityHidden(true)
                    Text(s.text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(s.done ? Tint.green : Tint.amber)
                }
            }
            if let p = failed[id] { SASETrouble(p) }
            if let holds { SASESmall(holds) }
            if let l {
                ForEach(l.needs) { n in need(t, id, n) }
                ForEach(model.more[id].map { t.stands(id, $0) } ?? [], id: \.need.id) { s in
                    HStack(spacing: 8) {
                        SASESmall("“\(s.name)” stands for the \(Wording.saseKind(s.need.kind)) “\(s.need.name)” here.")
                        LinkButton("Change") { model.changeTemplates { $0[t.id]?.stand(nil, for: s.need, in: id) } }.disabled(!busy.isEmpty)
                        Spacer(minLength: 0)
                    }
                }
                ForEach(l.clashes) { r in
                    HStack(spacing: 8) {
                        SASESmall("\(name) has its own rule named “\(r.name)”, which is different. Give the template\u{2019}s another name, or let the template write over it.")
                        Spacer(minLength: 8)
                        Button("Write over it") { model.changeTemplates { $0[t.id]?.mark([r.id], in: id) } }.buttonStyle(.pill(.soft, 26, padding: 10)).accessibilityLabel("Write over \(r.name) in \(name)")
                    }
                }
                ForEach(l.closed, id: \.self) { SASESmall("The \($0.rawValue) rules of this tenant can\u{2019}t be read, or are only changed in Check Point\u{2019}s portal.") }
                ForEach(l.steps) { s in
                    Text(verbatim: model.title(s.doc, id)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.dim)
                    SASELines(s.lines)
                }
                if l.off > 0 { SASESmall(l.off == 1 ? "The firewall of 1 network here is off, so its rules don\u{2019}t apply until you turn it on." : "The firewalls of \(l.off) networks here are off, so their rules don\u{2019}t apply until you turn them on.") }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(name)
    }

    /// A name that isn't there, and what stands for it in this tenant.
    private func need(_ t: SASETemplate, _ id: UUID, _ n: SASETemplate.Need) -> some View {
        let all = model.facts(id)?.options(n.kind) ?? [], kind = Wording.saseKind(n.kind)
        return HStack(spacing: 8) {
            SASESmall(all.contains { $0.name == n.name } ? "More than one \(kind) is named “\(n.name)” here. Which one is meant?" : "No \(kind) is named “\(n.name)” here. What stands for it?")
            Spacer(minLength: 8)
            if all.isEmpty { SASESmall("There is none yet.") } else {
                Picker("For \(n.name)", selection: Binding(get: { "" }, set: { v in if !v.isEmpty { model.changeTemplates { $0[t.id]?.stand(v, for: n, in: id) } } })) {
                    Text("Choose…").tag("")
                    ForEach(all) { Text(verbatim: $0.name).tag($0.id) }
                }
                .labelsHidden().frame(maxWidth: 220).fixedSize()
            }
        }
    }
}
