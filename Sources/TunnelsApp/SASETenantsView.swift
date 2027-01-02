import SwiftUI
import TunnelsCore

// Which tenant is looked at, and which of them are managed together. With one
// tenant, none of this shows.

/// A tenant's two letters in its colour: square when it is managed with
/// others, round when it is on its own.
struct SASETile: View {
    let tenant: UUID
    var size: CGFloat = 24
    @ObservedObject private var model = SASEModel.shared

    // Dark enough for white letters in both looks.
    private static let colours: [UInt32] = [0x1d5fd0, 0xb3400e, 0x2f7a2b, 0x7a3fb8, 0x0f6f78, 0xa8316b, 0x6b5a12, 0x4a5568, 0x8a2f2f, 0x35528f]

    var body: some View {
        let t = model.tile(tenant), v = Self.colours[t.colour % Self.colours.count]
        let colour = Color(.sRGB, red: Double(v >> 16 & 0xff) / 255, green: Double(v >> 8 & 0xff) / 255, blue: Double(v & 0xff) / 255)
        Text(verbatim: t.letters).font(.system(size: (size * 0.42).rounded(), weight: .bold)).foregroundStyle(.white).lineLimit(1).fixedSize()
            .frame(width: size, height: size)
            .background(colour, in: RoundedRectangle(cornerRadius: t.together ? (size * 0.29).rounded() : size / 2, style: .circular))
            .accessibilityHidden(true)
    }
}

/// "All tenants 10 ⌄", with every tenant behind it.
struct SASEPicker: View {
    @ObservedObject private var model = SASEModel.shared
    @State private var open = false
    @State private var typed = ""

    var body: some View {
        let one = model.scope.flatMap(model.tenant)
        Button { typed = ""; open.toggle() } label: {
            HStack(spacing: 8) {
                if let one { SASETile(tenant: one.id, size: 22) } else { Icon(.stack, 16).foregroundStyle(Tint.dim) }
                Text(verbatim: one?.name ?? "All tenants").font(.system(size: 13.5, weight: .semibold)).truncationMode(.middle).frame(maxWidth: 190).fixedSize()
                if one == nil { Text("\(model.tenants.count)").foregroundStyle(Tint.dim).monospacedDigit() }
                Icon(.down, 14).foregroundStyle(Tint.dim)
            }
        }
        .buttonStyle(.pill(.soft, 32, padding: 10))
        .accessibilityLabel("Tenant: \(one?.name ?? "all \(model.tenants.count)")")
        .popover(isPresented: $open, arrowEdge: .bottom) { list }
    }

    private func has(_ t: SASETenant) -> Bool {
        let q = typed.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || t.name.localizedCaseInsensitiveContains(q)
    }

    private func pick(_ id: UUID?) {
        model.choose(id)
        open = false
    }

    private var list: some View {
        let look = model.look, groups = model.book.organizations, alone = model.book.alone.filter(has)
        let none = alone.isEmpty && !groups.contains { $0.tenants.contains(where: has) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Icon(.search, 15).foregroundStyle(Tint.dim)
                TextField("", text: $typed, prompt: Text("Find a tenant").foregroundColor(Tint.dim)).textFieldStyle(.plain).font(.system(size: 13)).accessibilityLabel("Find a tenant")
                    .onSubmit { if let t = (groups.flatMap(\.tenants) + model.book.alone).first(where: has) { pick(t.id) } }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Tint.edge))
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if typed.isEmpty {
                        PickRow(on: model.scope == nil) { pick(nil) } content: {
                            Icon(.stack, 16).foregroundStyle(Tint.dim).frame(width: 24)
                            Text("All tenants").font(.system(size: 13.5, weight: .semibold))
                            Spacer(minLength: 8)
                            Text("\(model.tenants.count)").foregroundStyle(Tint.dim).monospacedDigit()
                        }
                    }
                    ForEach(groups, id: \.name) { g in
                        let here = g.tenants.filter(has)
                        if !here.isEmpty {
                            title("\(g.name), managed together")
                            ForEach(here) { row($0, look) }
                        }
                    }
                    if !alone.isEmpty {
                        title(groups.isEmpty ? "Tenants" : "Managed on their own")
                        ForEach(alone) { row($0, look) }
                    }
                    if none { Text("No tenant has this name.").foregroundStyle(Tint.dim).padding(10) }
                }
            }
            .frame(height: min(430, CGFloat(model.tenants.count) * 45 + CGFloat(model.book.organizations.count + (model.book.alone.isEmpty ? 0 : 1)) * 28 + 32))
            Rule()
            LinkButton("Add a tenant…", size: 13) {
                open = false
                // The popover goes first.
                DispatchQueue.main.async { model.ask(.add) }
            }
            .disabled(model.unreadable).padding(.leading, 6)
        }
        .font(.system(size: 13)).foregroundStyle(Tint.text)
        .padding(10).frame(width: 360)
    }

    private func title(_ s: String) -> some View {
        Text(verbatim: s).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim).lineLimit(1)
            .padding(EdgeInsets(top: 9, leading: 8, bottom: 3, trailing: 8)).accessibilityAddTraits(.isHeader)
    }

    private func row(_ t: SASETenant, _ look: SASELook) -> some View {
        let n = model.note(t, look)
        return PickRow(on: model.scope == t.id) { pick(t.id) } content: {
            SASETile(tenant: t.id)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: t.name).font(.system(size: 13.5, weight: .semibold))
                Text(verbatim: t.region == .other ? URL(string: t.portal)?.host ?? "" : t.workspace + ", " + t.region.name).font(.system(size: 12)).foregroundStyle(Tint.dim)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Circle().fill(n.colour).frame(width: 7, height: 7)
                Text(verbatim: n.text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(n.colour)
            }
            .fixedSize()
        }
    }
}

private struct PickRow<C: View>: View {
    let on: Bool
    let action: () -> Void
    @ViewBuilder let content: C
    @State private var over = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) { content }
                .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                .background(on ? Tint.selected : over ? Tint.well : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { over = $0 }
        .accessibilityElement(children: .combine).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// What can be done with a tenant as a whole.
struct SASETenantMenu: View {
    let tenant: SASETenant
    var size: CGFloat = 26
    @ObservedObject private var model = SASEModel.shared
    var body: some View {
        let t = tenant, busy = model.state(t.id).busy
        IconMenu(glyph: .more, label: "More for \(t.name)", size: size) {
            Button("Check now") { model.checkNow(t) }.disabled(busy)
            Button("Open the portal") { model.openPortal(t) }
            Divider()
            Button("Edit…") { model.ask(.edit(t.id)) }
            Button("New API key…") { model.ask(.key(t.id)) }
            if model.tenants.count > 1 { Button("Manage it with others…") { model.ask(.group(t.id)) } }
            Divider()
            Button("Remove…", role: .destructive) { model.ask(.remove(t.id)) }
        }
    }
}

// MARK: - Together, or each on its own

/// One of two answers, as a card.
struct SASEAnswer: View {
    let title: String, say: String, on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Circle().strokeBorder(on ? Tint.blue : Tint.edge, lineWidth: on ? 5 : 1.5).frame(width: 16, height: 16).padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text)
                    Text(say).font(.system(size: 12.5)).lineSpacing(1.5).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(13).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(on ? Tint.selected : Tint.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? Tint.blue : Tint.edge))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// Which organization, and who is in it.
struct SASEGroupPick: Equatable {
    /// One that is there already. Nil for a new one.
    var existing: String?
    var name = ""
    var with: Set<UUID> = []

    /// For a tenant that is added, or that was on its own.
    @MainActor init(for id: UUID) {
        let b = SASEModel.shared.book
        existing = b.organizations.first?.name
        with = Set(b.alone.map(\.id).filter { $0 != id })
    }
    /// To change one.
    @MainActor init(changing name: String) {
        self.name = name
        with = Set(SASEModel.shared.book.organizations.first { $0.name == name }?.tenants.map(\.id) ?? [])
    }
    var ready: Bool { existing != nil || SASEBook.cleanName(name) != nil && !with.isEmpty }
}

/// The organization's name, and the tenants in it.
struct SASEGroupFields: View {
    @Binding var pick: SASEGroupPick
    /// The one it is about. Nil when the organization itself is changed.
    let tenant: UUID?
    @ObservedObject private var model = SASEModel.shared

    var body: some View {
        let groups = model.book.organizations.map(\.name)
        VStack(alignment: .leading, spacing: 12) {
            if tenant != nil, !groups.isEmpty {
                line("Organization") {
                    Picker("Organization", selection: $pick.existing) {
                        ForEach(groups, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
                        // A new one needs somebody who isn't in one yet.
                        if !others.isEmpty {
                            Divider()
                            Text("Another one").tag(String?.none)
                        }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            if pick.existing == nil {
                line(tenant == nil || groups.isEmpty ? "Organization" : "Its name") {
                    TextField("", text: $pick.name, prompt: Text(verbatim: "Example Group")).textFieldStyle(.roundedBorder).accessibilityLabel("The organization’s name")
                }
                let others = others
                if tenant == nil || others.count > 1 {
                    line(tenant == nil ? "Tenants" : "Together with") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(others) { t in
                                    Toggle(isOn: Binding(get: { pick.with.contains(t.id) }, set: { if $0 { pick.with.insert(t.id) } else { pick.with.remove(t.id) } })) {
                                        HStack(spacing: 8) { SASETile(tenant: t.id, size: 20); Text(verbatim: t.name).lineLimit(1) }
                                    }
                                    .toggleStyle(.checkbox)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(1)
                        }
                        .frame(height: min(190, CGFloat(others.count) * 27 - 5))
                    }
                }
            }
        }
        .font(.system(size: 13))
    }

    /// Those it can have: nobody is taken out of another organization.
    private var others: [SASETenant] {
        let alone = Set(model.book.alone.map(\.id))
        return model.tenants.filter { $0.id != tenant && (alone.contains($0.id) || pick.with.contains($0.id)) }
    }

    private func line<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title).frame(width: 92, alignment: .leading).padding(.top, 3)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// How a tenant is managed, asked later than when it was added.
struct SASEGroupSheet: View {
    let tenant: SASETenant
    @ObservedObject private var model = SASEModel.shared
    @State private var together = true
    @State private var pick: SASEGroupPick?

    var body: some View {
        let now = model.book.organization(of: tenant.id)
        SheetFrame(title: "How do you want to manage \(tenant.name)?", width: 600, saysProblem: false) {
            SASEGroupAnswers(together: $together, one: true)
            if together, let p = pick { SASEGroupFields(pick: Binding(get: { p }, set: { pick = $0 }), tenant: now == nil ? tenant.id : nil) }
            SASESmall("Nothing changes at Check Point." + (!together && model.templates?.all.contains { $0.everywhere.contains(tenant.id) } == true ? " It leaves its templates, and keeps the rules it got from them as its own." : ""))
            if let p = model.problem { SASETrouble(p) }
        } foot: {
            Spacer(minLength: 0)
            Button("Cancel") { model.problem = nil; model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Save") { save(now) }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
                .disabled(together && !(pick?.ready ?? false))
        }
        .onAppear { if pick == nil { pick = now.map { SASEGroupPick(changing: $0) } ?? SASEGroupPick(for: tenant.id) } }
    }

    private func save(_ now: String?) {
        let ok: Bool
        if !together { ok = now == nil || model.leave(tenant.id) }
        else if let p = pick { ok = now == nil ? model.join(tenant.id, p) : SASEBook.cleanName(p.name).map { model.arrange($0, p.with, replacing: now) } ?? false }
        else { ok = false }
        if ok { model.sheet = nil }
    }
}

struct SASEGroupAnswers: View {
    @Binding var together: Bool
    /// It is asked about one tenant, and not about all of them.
    var one = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SASEAnswer(title: "Together", say: "You look after them as one. Tunnels compares their networks, says when two use the same addresses, and can write the same rules into several of them from a template.", on: together) { together = true }
            SASEAnswer(title: one ? "On its own" : "Each on its own", say: (one ? "It only stands beside your other tenants." : "They only stand beside each other.") + " A change in one never touches the other.", on: !together) { together = false }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
