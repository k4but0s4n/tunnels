import SwiftUI
import TunnelsCore

// What the pages of SASE have in common: choices beside each other, a search
// with filters, and sections that fold and stay as they were left.

/// Two or more choices beside each other, like the tabs at the top.
struct SASEChoice<T: Hashable>: View {
    let label: String
    @Binding var chosen: T
    let all: [(T, String)]
    var body: some View {
        HStack(spacing: 2) {
            ForEach(all, id: \.0) { o in
                let on = chosen == o.0
                Button { chosen = o.0 } label: {
                    Text(verbatim: o.1).font(.system(size: 13, weight: .medium)).foregroundStyle(Tint.text).monospacedDigit()
                        .padding(.horizontal, 11).frame(height: 26)
                        .background { if on { ChosenHalf() } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Tint.side, in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

struct SASESearch: View {
    let prompt: String
    @Binding var typed: String
    var body: some View {
        HStack(spacing: 8) {
            Icon(.search, 15).foregroundStyle(Tint.dim)
            TextField("", text: $typed, prompt: Text(prompt).foregroundColor(Tint.dim))
                .textFieldStyle(.plain).font(.system(size: 13)).accessibilityLabel(prompt)
                .onExitCommand { typed = "" }
            if !typed.isEmpty {
                Button { typed = "" } label: { Icon(.close, 13).frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Tint.dim).help("Show all").accessibilityLabel("Show all")
            }
        }
        .padding(.horizontal, 12).frame(height: 30).frame(minWidth: 130, maxWidth: 340)
        .background(Tint.card, in: Capsule(style: .circular)).overlay(Capsule(style: .circular).strokeBorder(Tint.edge))
    }
}

/// "Group ⌄", or what was chosen, in blue.
struct SASEFilter<T: Hashable>: View {
    let title: String
    @Binding var chosen: T?
    let all: [(T, String)]
    var body: some View {
        if !all.isEmpty || chosen != nil {
            Menu {
                Button("Any") { chosen = nil }
                Divider()
                ForEach(all, id: \.0) { o in
                    Toggle(o.1, isOn: Binding(get: { chosen == o.0 }, set: { chosen = $0 ? o.0 : nil }))
                }
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: chosen.map { c in all.first { $0.0 == c }?.1 ?? title } ?? title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 170).fixedSize()
                    Icon(.down, 13)
                }
                .foregroundStyle(chosen == nil ? Tint.text : Tint.link)
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill(.soft, 30, padding: 11)).fixedSize()
            .accessibilityLabel("\(title): \(chosen.flatMap { c in all.first { $0.0 == c }?.1 } ?? "any")")
        }
    }
}

// MARK: - Folding

extension EnvironmentValues {
    /// Whose sections these are, so that each tenant's fold on their own.
    @Entry var saseTenant = ""
}

/// The arrow of a section, and its name as the thing to press.
struct SASEFoldButton<C: View>: View {
    let shut: Bool, name: String
    let flip: () -> Void
    @ViewBuilder let content: C
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18), flip) } label: {
            HStack(spacing: 8) {
                Icon(.right, 13, weight: 2).foregroundStyle(Tint.dim).rotationEffect(.degrees(shut ? 0 : 90))
                content
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shut ? "Show what is in \(name)" : "Fold \(name)")
        .accessibilityHint(shut ? "Folded. Shows what is in it." : "Open. Folds it.")
    }
}

/// Folds or opens every section of the page at once.
struct SASEFoldAll: View {
    @ObservedObject private var model = SASEModel.shared
    var body: some View {
        IconMenu(glyph: .sliders, label: "Fold or open all sections", kind: .soft, size: 30) {
            Button("Open all sections") { model.foldAll(false) }
            Button("Fold all sections") { model.foldAll(true) }
        }
    }
}

// MARK: - Above a page

/// The search and the filters of a page, for all tenants that show.
struct SASEFilterBar: View {
    @ObservedObject private var model = SASEModel.shared

    private func names(_ l: [String]) -> [(String, String)] {
        Array(Set(l.filter { !$0.isEmpty })).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { ($0, $0) }
    }

    var body: some View {
        let more = model.shown.compactMap { model.more[$0.id] }, readings = model.shown.compactMap { model.last($0.id)?.reading }
        HStack(spacing: 8) {
            switch model.half {
            case .users:
                SASEChoice(label: "How members are shown", chosen: $model.byGroup, all: [(true, "By group"), (false, "All members")])
                SASESearch(prompt: "Find a member or a group", typed: $model.find.typed)
                SASEFilter(title: "Group", chosen: $model.find.group, all: more.isEmpty ? [] : [(SASEFind.nobody, "In no group of their own")] + names(more.flatMap { $0.groups.map(\.name) }))
                SASEFilter(title: "Network", chosen: $model.find.network, all: names(readings.flatMap { $0.byNetwork.map(\.name) }))
                let roles = names(more.flatMap { $0.members.map(\.role) })
                if roles.count > 0 { SASEFilter(title: "Role", chosen: $model.find.role, all: roles) }
            case .objects:
                SASESearch(prompt: "Find a name or an address", typed: $model.find.typed)
                SASEChoice(label: "Which objects", chosen: $model.find.used, all: [(nil, "All"), (true, "Used in rules"), (false, "Not used")])
            case .policies:
                SASESearch(prompt: "Find a rule, a group or an address", typed: $model.find.typed)
                SASEFilter(title: "Action", chosen: $model.find.action, all: ["allow", "block", "warning", "inspect", "bypass"].map { ($0, Wording.saseAction($0)) })
                SASEFilter(title: "On or off", chosen: $model.find.on, all: [(true, "On"), (false, "Turned off")])
            case .ztna:
                SASESearch(prompt: "Find an application, a group or an address", typed: $model.find.typed)
                SASEFilter(title: "Network", chosen: $model.find.network, all: names(readings.flatMap { $0.applications.map(\.network) }))
                SASEFilter(title: "On or off", chosen: $model.find.on, all: [(true, "On"), (false, "Off")])
            case .networks, .settings: EmptyView()
            }
            if model.find.isOn { LinkButton("Clear", size: 13) { model.find = SASEFind() } }
            Spacer(minLength: 0)
            SASEFoldAll()
        }
        .frame(height: 32)
    }
}
