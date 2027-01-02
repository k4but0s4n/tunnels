import AppKit
import SwiftUI
import TunnelsCore

// What is filled in or confirmed before a SASE tenant is changed. Which
// fields there are, and what they become, is in TunnelsCore's SASEForms.

struct SASESmall: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true) }
}

struct SASETrouble: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(.warning, 16).foregroundStyle(Tint.red)
            Text(text).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13).padding(.vertical, 11)
        .background(Tint.redBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Which tenant is about to be changed, when there are several.
struct SASEIn: View {
    let tenant: UUID
    @ObservedObject private var model = SASEModel.shared
    var body: some View {
        if model.tenants.count > 1, let t = model.tenant(tenant) {
            HStack(spacing: 8) {
                SASETile(tenant: t.id, size: 20)
                (Text("In ") + Text(verbatim: t.name).fontWeight(.semibold)).font(.system(size: 13)).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct SASEWorkSheet: View {
    let work: SASEModel.Work
    @ObservedObject private var model = SASEModel.shared

    var body: some View {
        Group {
            switch work.kind {
            case .form(let what): SASEFormSheet(tenant: work.tenant, what: what)
            case .delete(let d): SASEDeleteSheet(tenant: work.tenant, what: d)
            case .review(let doc): SASEReviewSheet(tenant: work.tenant, doc: doc)
            case .routes(let n): SASERoutesSheet(tenant: work.tenant, network: n)
            case .putBack(let e): SASEPutBackSheet(entry: e)
            }
        }
        .foregroundStyle(Tint.text)
        .background(Tint.card)
        .tint(Tint.blue)
    }
}

// MARK: - A form

private struct SASEFormSheet: View {
    let tenant: UUID, what: SASEWhat
    @ObservedObject private var model = SASEModel.shared
    @State private var facts: SASEFacts?
    @State private var form: SASEForm?
    @State private var wrong: SASEForm.Wrong?
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        SheetFrame(title: form?.title ?? "Asking Check Point…", width: 580, saysProblem: false) {
            SASEIn(tenant: tenant)
            if let f = form {
                let shown = f.fields.filter(f.shows)
                if shown.count > 8 {
                    // Room for the line around the field that is typed in, which would be cut off at the edge.
                    ScrollView { fields(shown).padding(EdgeInsets(top: 5, leading: 5, bottom: 5, trailing: 12)) }.frame(height: 430).padding(.leading, -5)
                } else { fields(shown) }
                if !f.note.isEmpty { SASESmall(f.note) }
            } else if problem == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    SASESmall("Reading what this needs from Check Point.")
                }
            }
            if let p = problem { SASETrouble(p) }
        } foot: {
            if busy {
                ProgressView().controlSize(.small)
                SASESmall("Sending it to Check Point…")
            }
            Spacer(minLength: 0)
            Button("Cancel") { model.work = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button(form?.button ?? "Save", action: submit).buttonStyle(.pill(.primary, 32)).disabled(form == nil || busy).keyboardShortcut(.defaultAction)
        }
        .onAppear(perform: load)
        .onDisappear { form = nil }
    }

    private func load() {
        guard form == nil else { return }
        model.prepare(tenant, what) { r in
            switch r {
            case .success(let f): (facts, form) = (f, what.form(f))
            case .failure(let f): problem = Wording.sase(f)
            }
        }
    }

    private func submit() {
        guard let f = form, let facts else { return }
        (wrong, problem) = (nil, nil)
        let plan: SASEPlan
        do { plan = try what.plan(f, facts) } catch {
            let w = error as? SASEForm.Wrong ?? SASEForm.Wrong("", "This can\u{2019}t be sent as it is.")
            if w.field.isEmpty { problem = w.say } else { wrong = w }
            return
        }
        busy = true
        model.apply(tenant, plan) { p in
            busy = false
            if let p { problem = p } else { model.work = nil }
        }
    }

    private func fields(_ shown: [SASEForm.Field]) -> some View {
        SASEFields(shown: shown, form: Binding(get: { form ?? .empty }, set: { form = $0 }), wrong: $wrong).disabled(busy)
    }
}

/// The fields of a form, and under one what is wrong with it.
struct SASEFields: View {
    let shown: [SASEForm.Field]
    @Binding var form: SASEForm
    @Binding var wrong: SASEForm.Wrong?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(shown) { f in
                if !f.head.isEmpty { Text(f.head).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.dim).padding(.top, 4) }
                HStack(alignment: .top, spacing: 12) {
                    Text(f.name).font(.system(size: 13)).frame(width: 118, alignment: .leading).padding(.top, 3).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 5) {
                        control(f)
                        if wrong?.field == f.id, let w = wrong { Text(w.say).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.red).fixedSize(horizontal: false, vertical: true) }
                        else if !f.say.isEmpty { SASESmall(f.say) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .textFieldStyle(.roundedBorder).font(.system(size: 13))
    }

    private func value(_ id: String) -> Binding<String> {
        Binding(get: { form[id] }, set: { form[id] = $0; if wrong?.field == id { wrong = nil } })
    }
    private func values(_ id: String) -> Binding<[String]> {
        Binding(get: { form.list(id) }, set: { form.set(id, $0); if wrong?.field == id { wrong = nil } })
    }

    @ViewBuilder private func control(_ f: SASEForm.Field) -> some View {
        switch f.kind {
        case .text: TextField("", text: value(f.id), prompt: f.hint.isEmpty ? nil : Text(verbatim: f.hint)).accessibilityLabel(f.name)
        case .secret: SASESecretField(name: f.name, text: value(f.id))
        case .choice:
            if f.options.isEmpty { Text("Nothing to choose from.").foregroundStyle(Tint.dim).padding(.top, 3) } else {
                Picker(f.name, selection: value(f.id)) { ForEach(f.options) { Text(verbatim: $0.name).tag($0.id) } }.labelsHidden().fixedSize()
            }
        case .toggle:
            Toggle(f.name, isOn: Binding(get: { form.on(f.id) }, set: { form[f.id] = $0 ? "true" : "false" })).toggleStyle(Switch()).padding(.top, 1)
        case .tokens: SASETokensField(name: f.name, hint: f.hint, values: values(f.id))
        case .picks: SASEPicksField(name: f.name, options: f.options, values: values(f.id))
        }
    }
}

/// A key that is typed or made here, shown only when asked.
private struct SASESecretField: View {
    let name: String
    @Binding var text: String
    @State private var shown = false
    var body: some View {
        HStack(spacing: 6) {
            Group {
                if shown { TextField("", text: $text).font(.system(size: 12.5, design: .monospaced)) } else { SecureField("", text: $text) }
            }
            .accessibilityLabel(name)
            Button(shown ? "Hide" : "Show") { shown.toggle() }.buttonStyle(.pill(.soft, 26, padding: 10)).disabled(text.isEmpty)
            Button("Make one") { text = SASEForm.newKey(); shown = true }.buttonStyle(.pill(.soft, 26, padding: 10))
            Button("Copy") {
                // Marked so that clipboard managers don't keep it.
                let p = NSPasteboard.general
                p.prepareForNewContents(with: .currentHostOnly)
                p.setString(text, forType: .string)
                p.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            }
            .buttonStyle(.pill(.soft, 26, padding: 10)).disabled(text.isEmpty)
        }
    }
}

/// Several things typed in one line, with commas or spaces between them.
private struct SASETokensField: View {
    let name: String, hint: String
    @Binding var values: [String]
    @State private var text = ""
    @State private var loaded = false
    var body: some View {
        TextField("", text: $text, prompt: hint.isEmpty ? nil : Text(verbatim: hint)).accessibilityLabel(name)
            .help("Several are separated with a comma or a space")
            .onAppear {
                guard !loaded else { return }
                (loaded, text) = (true, values.joined(separator: ", "))
            }
            .onChange(of: text) { _, t in
                let l = t.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }).map(String.init)
                if l != values { values = l }
            }
    }
}

/// Some of many: what is chosen stands on top, the rest is found by typing.
private struct SASEPicksField: View {
    let name: String
    let options: [SASEForm.Option]
    @Binding var values: [String]
    @State private var find = ""

    var body: some View {
        let chosen = Set(values), f = find.trimmingCharacters(in: .whitespaces)
        let names = Dictionary(options.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let shown = Array((f.isEmpty ? options : options.filter { $0.name.localizedCaseInsensitiveContains(f) }).prefix(60))
        VStack(alignment: .leading, spacing: 6) {
            if options.isEmpty && values.isEmpty { Text("Nothing to choose from.").foregroundStyle(Tint.dim).padding(.top, 3) }
            if !values.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(values, id: \.self) { id in
                        Button { values.removeAll { $0 == id } } label: {
                            HStack(spacing: 5) {
                                Text(verbatim: names[id] ?? "Not known here").font(.system(size: 12.5, weight: .semibold))
                                Icon(.close, 11, weight: 2.2).foregroundStyle(Tint.dim)
                            }
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .background(Tint.blueBack, in: Capsule(style: .circular))
                        }
                        .buttonStyle(.plain).accessibilityLabel("Take away \(names[id] ?? "it")")
                    }
                }
            }
            if options.count > 6 { TextField("", text: $find, prompt: Text("Find in \(options.count)")).accessibilityLabel("Find in \(name)") }
            if !options.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(shown) { o in
                            Toggle(isOn: Binding(get: { chosen.contains(o.id) }, set: { on in
                                if on { if !chosen.contains(o.id) { values.append(o.id) } } else { values.removeAll { $0 == o.id } }
                            })) { Text(verbatim: o.name).lineLimit(1) }
                            .toggleStyle(.checkbox)
                        }
                        if shown.isEmpty { Text("Nothing matches.").foregroundStyle(Tint.dim) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: min(118, CGFloat(max(1, shown.count)) * 22 + 16))
                .background(Tint.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Tint.line))
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(name)
    }
}

// MARK: - Taking away

private struct SASEDeleteSheet: View {
    let tenant: UUID, what: SASEDelete
    @ObservedObject private var model = SASEModel.shared
    @State private var typed = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        let ask = model.facts(tenant).map { what.ask($0) }
        SheetFrame(title: ask?.title ?? "Delete it?", width: 500, saysProblem: false) {
            SASEIn(tenant: tenant)
            if let a = ask {
                Text(a.say).font(.system(size: 13)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                if let t = a.type, !t.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        (Text("Type ") + Text(verbatim: t).fontWeight(.semibold) + Text(" to go on.")).font(.system(size: 13))
                        TextField("", text: $typed).textFieldStyle(.roundedBorder).font(.system(size: 13)).accessibilityLabel("Its name")
                    }
                }
                if model.tenant(tenant)?.guarded != false { SASESmall("Your Mac asks for Touch ID or your password first.") }
            }
            if let p = problem { SASETrouble(p) }
        } foot: {
            if busy { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            Button("Cancel") { model.work = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button(ask?.button ?? "Delete") { go(ask) }.buttonStyle(.pill(.danger, 32))
                .disabled(busy || ask == nil || (ask?.type).map { !$0.isEmpty && $0 != typed.trimmingCharacters(in: .whitespaces) } ?? false)
        }
    }

    private func go(_ ask: SASEDelete.Ask?) {
        guard let f = model.facts(tenant), let ask else { return }
        let plan: SASEPlan
        do { plan = try what.plan(f) } catch { problem = (error as? SASEForm.Wrong)?.say ?? "This can\u{2019}t be deleted from here."; return }
        problem = nil
        busy = true
        model.confirm(tenant, ask.button.prefix(1).lowercased() + ask.button.dropFirst() + " at Check Point") { ok in
            guard ok else { busy = false; return }
            model.apply(tenant, plan) { p in
                busy = false
                if let p { problem = p } else { model.work = nil }
            }
        }
    }
}

// MARK: - Saving rules

private struct SASEReviewSheet: View {
    let tenant: UUID, doc: SASEDoc
    @ObservedObject private var model = SASEModel.shared
    @State private var busy = false
    @State private var problem: String?
    /// What somebody else did meanwhile.
    @State private var theirs: (lines: [SASEEdits.Line], lost: [String], now: JSON)?

    var body: some View {
        let mine = model.pending(tenant, doc)
        SheetFrame(title: theirs == nil ? "Save to \(model.title(doc, tenant))?" : "These rules changed at Check Point", width: 540, saysProblem: false) {
            if let t = theirs {
                SASESmall("Somebody changed them since you started, so nothing was sent. This is what they did:")
                SASELines(t.lines)
                if !t.lost.isEmpty { SASETrouble("No longer there, so your change to it is dropped: " + Wording.and(t.lost)) }
                SASESmall("Yours:")
                SASELines(mine)
            } else {
                SASESmall("Tunnels reads the rules again first. If nobody else changed them, it sends the whole list with these changes:")
                SASELines(mine)
                SASESmall("You can put the list back as it was for 30 days, under Settings.")
            }
            if let p = problem { SASETrouble(p) }
        } foot: {
            if busy {
                ProgressView().controlSize(.small)
                SASESmall("Sending it to Check Point…")
            }
            Spacer(minLength: 0)
            if let t = theirs {
                Button("Discard mine") { model.discard(tenant, doc); model.work = nil }.buttonStyle(.pill(.soft, 32)).disabled(busy)
                Button("Keep editing") { model.work = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                Button("Put mine on top of the new rules") { save(t.now) }.buttonStyle(.pill(.primary, 32)).disabled(busy)
            } else {
                Button("Cancel") { model.work = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                Button(mine.count == 1 ? "Save 1 change" : "Save \(mine.count) changes") { save(nil) }.buttonStyle(.pill(.primary, 32)).disabled(busy || mine.isEmpty)
            }
        }
    }

    private func save(_ onTop: JSON?) {
        busy = true
        problem = nil
        model.save(tenant, doc, onTop: onTop) { r in
            busy = false
            switch r {
            case .done: model.work = nil
            case .failed(let p): problem = p
            case .changed(let lines, let lost, let now): theirs = (lines, lost, now)
            }
        }
    }
}

/// What changed in a list of rules, a line for each.
struct SASELines: View {
    let l: [SASEEdits.Line]
    init(_ l: [SASEEdits.Line]) { self.l = l }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(l) { x in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(x.kind.rawValue).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(x.kind == .added ? Tint.green : x.kind == .removed ? Tint.red : Tint.amber).frame(width: 62, alignment: .leading)
                    Text(verbatim: x.name.isEmpty ? "No name" : x.name).font(.system(size: 13, weight: .semibold))
                    if !x.say.isEmpty { Text(x.say).font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
            if l.isEmpty { Text("Nothing.").font(.system(size: 13)).foregroundStyle(Tint.dim) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tint.line))
    }
}

private struct SASEPutBackSheet: View {
    let entry: UUID
    @ObservedObject private var model = SASEModel.shared
    @State private var busy = false
    @State private var problem: String?
    /// For a list of rules: how it is now, and what putting it back does.
    @State private var look: SASEPutBack?
    /// It changed while this was open.
    @State private var again = false

    var body: some View {
        let e = model.journal.entries.first { $0.id == entry }
        let rules = e.map(isRules) ?? false
        SheetFrame(title: "Put back \(e?.title ?? "it")?", width: rules ? 540 : 500, saysProblem: false) {
            if let e {
                let what = "\(e.say), \(e.at.formatted(date: .abbreviated, time: .shortened)). "
                Text(what + (rules ? "Tunnels sends the whole list as it was before that." : "Tunnels sends what was there before that. What was changed since, here or in the portal, is written over."))
                    .font(.system(size: 13)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            if let l = look {
                if again { SASETrouble("The rules changed while this was open, so nothing was sent. This is how it is now.") }
                if l.does.isEmpty { SASESmall("The rules are already as they were, so there is nothing to put back.") } else {
                    if let since = l.since {
                        if since.isEmpty { SASESmall("Nobody changed these rules since.") } else {
                            SASESmall("Changed since then, here or in the portal. Putting it back undoes this too:")
                            SASELines(since)
                        }
                    } else { SASESmall("Tunnels can\u{2019}t tell which of this was changed later, here or in the portal.") }
                    SASESmall("Putting it back does this to the rules as they are now:")
                    SASELines(l.does)
                }
            } else if rules, problem == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    SASESmall("Reading the rules as they are now.")
                }
            }
            if let p = problem { SASETrouble(p) }
        } foot: {
            if busy { ProgressView().controlSize(.small) }
            if rules, look == nil, problem != nil { Button("Try again", action: read).buttonStyle(.pill(.soft, 32)) }
            Spacer(minLength: 0)
            Button("Cancel") { model.work = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Put back") {
                busy = true
                problem = nil
                model.putBack(entry, seen: look?.now, changed: { l in
                    busy = false
                    (look, again) = (l, true)
                }) { p in
                    busy = false
                    if let p { problem = p } else { model.work = nil }
                }
            }
            .buttonStyle(.pill(.primary, 32)).disabled(busy || e?.undo == nil || rules && look?.does.isEmpty != false)
        }
        .onAppear { if rules { read() } }
    }

    private func isRules(_ e: SASEJournal.Entry) -> Bool { if case .doc? = e.undo { return true }; return false }

    private func read() {
        problem = nil
        model.look(entry) { r in
            switch r {
            case .success(let l): look = l
            case .failure(let f): problem = Wording.sase(f)
            }
        }
    }
}

// MARK: - Routes

private struct SASERoutesSheet: View {
    let tenant: UUID, network: String
    @ObservedObject private var model = SASEModel.shared
    @State private var routes: [SASEAPI.Route]?
    @State private var problem: String?

    var body: some View {
        let f = model.facts(tenant)
        let names = Dictionary((f?.net(network)?.regions ?? []).flatMap(\.tunnels).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        SheetFrame(title: "Routes of \(f?.net(network)?.name ?? "the network")", width: 560, saysProblem: false) {
            if let l = routes {
                if l.isEmpty { SASESmall("No routes yet. A route sends networks through one of its tunnels.") }
                VStack(spacing: 0) {
                    ForEach(l) { r in
                        if r.id != l.first?.id { Rule() }
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: r.subnets.joined(separator: ", ")).font(.system(size: 13.5, weight: .semibold)).monospacedDigit().lineLimit(2)
                                Text(verbatim: (r.learned ? "Learned from the other end, through " : "Through ") + (r.tunnels.compactMap { names[$0] }.joined(separator: ", ").isEmpty ? "its tunnel" : r.tunnels.compactMap { names[$0] }.joined(separator: ", ")))
                                    .font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if !r.learned {
                                Button("Change…") { model.open(tenant, .form(.route(network: network, id: r.id, subnets: r.subnets))) }.buttonStyle(.pill(.soft, 26, padding: 10))
                                Button("Delete…") { model.open(tenant, .delete(.route(network: network, id: r.id, say: r.subnets.joined(separator: ", ")))) }.buttonStyle(.pill(.soft, 26, padding: 10))
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            } else if problem == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    SASESmall("Reading them from Check Point.")
                }
            }
            if let p = problem { SASETrouble(p) }
        } foot: {
            Button("New route…") { model.open(tenant, .form(.route(network: network, id: nil, subnets: []))) }.buttonStyle(.pill(.soft, 32)).disabled(routes == nil)
            Spacer(minLength: 0)
            Button("Done") { model.work = nil }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
        .onAppear {
            model.routes(tenant, network) { r in
                switch r {
                case .success(let l): routes = l
                case .failure(let f): problem = Wording.sase(f)
                }
            }
        }
    }
}
