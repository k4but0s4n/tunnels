import AppKit
import SwiftUI
import TunnelsCore
import UniformTypeIdentifiers

// SASE: the tenants that Tunnels reads through Check Point's MCP and its API.
// Networks is in SASENetworksPage, and which tenant is looked at in
// SASETenantsView; ZTNA has the applications, each with its network and who may
// open it. Policies and Users are in SASEPolicies.

struct SASEPage: View {
    @ObservedObject private var model = SASEModel.shared
    @ObservedObject private var networks = NetworksModel.shared
    @EnvironmentObject private var app: AppModel

    private var subtitle: String {
        // With several, the choice of a tenant stands here.
        guard model.tenants.count == 1 else { return "" }
        return model.half == .ztna ? Wording.saseApplications(model.readings, tenants: 1) : model.tenants[0].name
    }

    var body: some View {
        VStack(spacing: 0) {
            PageBar("SASE", subtitle) {
                if !model.tenants.isEmpty {
                    SASEHalves()
                    if model.tenants.count == 1 { Button { model.ask(.add) } label: { Tag("Add a tenant…", .plus) }.buttonStyle(.pill(.soft, 32)) }
                }
            }
            .beside(model.tenants.count > 1 ? SASEPicker() : nil)
            if model.unreadable { note(Wording.sase(SASETenant.Problem.unreadable)) {} }
            if model.sheet == nil, let p = model.problem { note(p) { Button("OK") { model.problem = nil }.buttonStyle(.pill(.soft, 28)) } }
            if let p = networks.problem, networks.sheet == nil { note(p) { Button("OK") { networks.problem = nil }.buttonStyle(.pill(.soft, 28)) } }
            if model.book.asks, !model.unreadable {
                note("Do your \(model.tenants.count) tenants belong to the same organization? Managed together, Tunnels compares their networks, and one template can write rules into several of them. Nothing changes at Check Point.") {
                    Button("Each on its own") { model.keepApart() }.buttonStyle(.pill(.soft, 28))
                    Button("Together…") { model.ask(.group(model.tenants[0].id)) }.buttonStyle(.pill(.primary, 28))
                }
            }
            if model.tenants.isEmpty { SASEStart() } else if model.half == .networks { SASENetworksPage() } else {
                if model.half != .settings { SASEFilterBar().padding(EdgeInsets(top: 0, leading: 24, bottom: 10, trailing: 16)) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if model.half == .policies, model.tenants.count > 1 { SASETemplatesCard().padding(.bottom, 14) }
                        ForEach(model.shown) { t in
                            TenantPart(tenant: t, half: model.half).padding(.top, t.id == model.shown.first?.id ? 0 : 14)
                        }
                    }
                    .padding(EdgeInsets(top: 0, leading: 24, bottom: 20, trailing: 16))
                }
            }
        }
        .sheet(item: $model.sheet, onDismiss: { model.tidy() }) { SASESheet(sheet: $0) }
        .sheet(item: $model.work) { SASEWorkSheet(work: $0) }
    }

    private func note<A: View>(_ text: String, @ViewBuilder _ actions: () -> A) -> some View {
        NoteBar(text: text, actions: actions).padding(EdgeInsets(top: 0, leading: 24, bottom: 8, trailing: 16))
    }
}

private struct SASEHalves: View {
    @ObservedObject private var model = SASEModel.shared
    var body: some View { SASEChoice(label: "Pages of SASE", chosen: $model.half, all: SASEModel.Half.allCases.map { ($0, $0.rawValue) }) }
}

private struct SASEStart: View {
    @ObservedObject private var model = SASEModel.shared
    var body: some View {
        VStack(spacing: 18) {
            Icon(.sase, 26).foregroundStyle(Tint.blueText).frame(width: 52, height: 52).background(Tint.blueBack, in: Circle()).accessibilityHidden(true)
            VStack(spacing: 8) {
                Text("See your Check Point SASE here").font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Tunnels reads your tenant through Check Point’s own MCP and API: networks, gateways and tunnels, ZTNA applications, policies, members and groups. It only reads, until you allow changes for a tenant.")
                    .font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Tint.dim).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560)
            }
            Button("Add a tenant…") { model.ask(.add) }.buttonStyle(.pill(.primary, 34)).disabled(model.unreadable)
            Text("You need Check Point’s package (.mcpb) and an API key from the SASE portal.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One tenant: its name, and what belongs to it.
private struct TenantPart: View {
    let tenant: SASETenant
    let half: SASEModel.Half
    @ObservedObject private var model = SASEModel.shared

    var body: some View {
        let t = tenant, last = model.last(t.id), key = "tenant " + t.id.uuidString
        let several = model.tenants.count > 1, shut = several && model.isShut(key)
        VStack(alignment: .leading, spacing: 10) {
            TenantHead(tenant: t, half: half, shut: several ? shut : nil) { model.fold(key, !shut) }
            SASEStrips(tenant: t)
            if !shut, let r = last?.reading {
                switch half {
                case .networks: EmptyView()
                case .ztna: applications(r)
                case .policies: PoliciesPart(tenant: t, reading: r, more: model.more[t.id])
                case .users: UsersPart(tenant: t, reading: r, more: model.more[t.id])
                case .objects: ObjectsPart(tenant: t, more: model.more[t.id])
                case .settings: SASESettingsPart(tenant: t, more: model.more[t.id])
                }
            }
        }
        .environment(\.saseTenant, t.id.uuidString)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(t.name)
    }

    private func nothing(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Tint.dim).padding(14).frame(maxWidth: .infinity, alignment: .leading).whiteCard()
    }

    // MARK: ZTNA

    @ViewBuilder private func applications(_ r: SASEReading) -> some View {
        if r.applications.isEmpty { nothing("This tenant has no ZTNA applications yet.") } else {
            let l = model.find.applications(r.applications), all = r.applications.count
            SASECard(glyph: .box, title: "Applications", say: l.count == all ? "\(all)" : "\(l.count) of \(all)") {
                if l.isEmpty { SASENote("Nothing fits here.") } else { ApplicationRow.head }
                ForEach(l) { a in
                    Rule()
                    ApplicationRow(application: a, tenant: tenant)
                }
                if r.unlisted > 0 {
                    Rule()
                    HStack {
                        Text(r.unlisted == 1 ? "1 more application is in the portal." : "\(r.unlisted) more applications are in the portal.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                        Spacer(minLength: 8)
                        LinkButton("Open the portal") { model.openPortal(tenant) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 7)
                }
            }
        }
    }
}

/// A tenant's name over its part of the page. On its own, for its age changes every second.
private struct TenantHead: View {
    let tenant: SASETenant
    let half: SASEModel.Half
    /// Nil when it can't be folded.
    let shut: Bool?
    let flip: () -> Void
    @ObservedObject private var model = SASEModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        let t = tenant, s = model.state(t.id)
        HStack(spacing: 10) {
            if let shut {
                SASEFoldButton(shut: shut, name: t.name, flip: flip) {
                    SASETile(tenant: t.id, size: 28)
                    names(t, s)
                }
            } else { names(t, s) }
            Spacer(minLength: 8)
            if s.busy { ProgressView().controlSize(.small) }
            if model.mayChange(t.id), model.more[t.id] != nil {
                if half == .ztna { Button { model.open(t.id, .form(.application)) } label: { Tag("New application…", .plus) }.buttonStyle(.pill(.soft, 28)) }
            }
            if s.needsKey { Button("New API key…") { model.ask(.key(t.id)) }.buttonStyle(.pill(.primary, 28)) }
            else if s.problem != nil { Button("Try again") { model.checkNow(t) }.buttonStyle(.pill(.soft, 28)).disabled(s.busy) }
            SASETenantMenu(tenant: t)
        }
        .padding(.horizontal, 4)
    }

    private func names(_ t: SASETenant, _ s: SASEModel.State) -> some View {
        let line = model.line(t, app.now)
        return VStack(alignment: .leading, spacing: 1) {
                Text(t.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Tint.text).lineLimit(1)
                Text(line.text).font(.system(size: 12.5)).foregroundStyle(line.wrong ? Tint.red : Tint.dim).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                if s.problem == nil, let p = model.more[t.id]?.problem {
                    Text("Check Point’s API: " + Wording.sase(p)).font(.system(size: 12.5)).foregroundStyle(Tint.amber).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

private struct ApplicationRow: View {
    let application: SASEReading.Application
    let tenant: SASETenant

    private static let inset = EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 10)
    private static func line<A: View, N: View, U: View, S: View, B: View>(@ViewBuilder _ a: () -> A, @ViewBuilder _ n: () -> N, @ViewBuilder _ u: () -> U, @ViewBuilder _ s: () -> S, @ViewBuilder _ b: () -> B) -> some View {
        HStack(spacing: 14) {
            a().frame(maxWidth: .infinity, alignment: .leading)
            n().frame(width: 122, alignment: .leading)
            u().frame(maxWidth: .infinity, alignment: .leading)
            s().frame(width: 48, alignment: .leading)
            b().frame(width: 190, alignment: .trailing)
        }
    }

    static var head: some View {
        line { Text("Application") } _: { Text("Network") } _: { Text("Users") } _: { Text("Status") } _: { Text("") }
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim)
            .padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 10))
            .background(Tint.side, in: Rectangle())
            .accessibilityHidden(true)
    }

    private func two(_ a: String, _ b: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: a).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text)
            Text(verbatim: b).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        }
        .lineLimit(1).truncationMode(.tail).textSelection(.enabled).help(a + "\n" + b)
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let a = application, color = a.on ? Tint.green : Tint.dim
        Self.line {
            two(a.name, Wording.saseApplication(a))
        } _: {
            two(a.network, a.subnet)
        } _: {
            two(Wording.saseUsers(a), a.policy.map { "Policy: \($0)" } ?? (a.isDetailed ? "No policy" : ""))
        } _: {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(a.on ? "On" : "Off").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(color).fixedSize()
            }
        } _: {
            HStack(spacing: 6) {
                Button { if let u = a.link { NSWorkspace.shared.open(u) } } label: { Tag("Open", .open) }.buttonStyle(.pill(.soft, 28, padding: 11)).disabled(!a.on || a.link == nil)
                    .help("Opens it in the browser, where Check Point asks you to sign in").accessibilityLabel("Open \(a.name) in the browser")
                Button { if let u = a.link { AppModel.shared.copy(u.absoluteString, toast: "Copied the address of \(a.name)") } } label: { Tag("Copy", .copy) }.buttonStyle(.pill(.soft, 28, padding: 11))
                    .disabled(a.link == nil).accessibilityLabel("Copy the address of \(a.name)")
                IconMenu(glyph: .more, label: "More for \(a.name)", size: 26) {
                    Button("Copy its address on the network") { AppModel.shared.copy(a.address, toast: "Copied \(a.address)") }.disabled(a.address.isEmpty)
                    Button("Open the portal") { SASEModel.shared.openPortal(tenant) }
                }
            }
        }
        .padding(Self.inset)
    }
}

// MARK: - The questions

private struct SASESheet: View {
    let sheet: SASEModel.Sheet
    @ObservedObject private var model = SASEModel.shared

    var body: some View {
        Group {
            switch sheet {
            case .add: TenantSheet(old: nil) { _ in model.sheet = nil }
            case .edit(let id): if let t = model.tenant(id) { TenantSheet(old: t) { _ in model.sheet = nil } }
            case .key(let id): if let t = model.tenant(id) { TenantSheet(old: t, onlyKey: true) { _ in model.sheet = nil } }
            case .remove(let id): if let t = model.tenant(id) { remove(t) }
            case .group(let id): if let t = model.tenant(id) { SASEGroupSheet(tenant: t) }
            case .template(let id): SASETemplateSheet(old: id)
            case .send(let id): SASESendSheet(template: id)
            }
        }
        .foregroundStyle(Tint.text)
        .background(Tint.card)
        .tint(Tint.blue)
    }

    private func remove(_ t: SASETenant) -> some View {
        SheetFrame(title: "Remove \(t.name)?", width: 480, saysProblem: false) {
            Small("Tunnels stops reading it, and deletes its API key and what it last said from this Mac. Nothing at Check Point changes. To end the key itself, delete it in the SASE portal.")
            if let p = model.problem { Trouble(p) }
        } foot: {
            Spacer(minLength: 0)
            Button("Cancel") { model.problem = nil; model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Remove") { model.remove(t.id) }.buttonStyle(.pill(.danger, 32))
        }
    }
}

private struct Small: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true) }
}

private struct Trouble: View {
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

/// A tenant to add, all that can be changed of one, or only its new key. It
/// is read once as typed before anything is kept.
struct TenantSheet: View {
    enum Way: String, CaseIterable { case package = "Package file", command = "Command", web = "Web address" }

    /// Nil for a new one.
    let old: SASETenant?
    var onlyKey = false
    /// With the tenant that was kept, or nil.
    let close: (UUID?) -> Void

    @ObservedObject private var model = SASEModel.shared
    @State private var id = UUID()
    @State private var way = Way.package
    @State private var package: MCPPackage?
    @State private var command = ""
    @State private var web = ""
    @State private var name = ""
    @State private var key = ""
    @State private var region = SASETenant.Region.us
    @State private var workspace = ""
    @State private var host = ""
    @State private var origin = ""
    @State private var busy = false
    @State private var problem: String?
    /// What was checked, the key with it, and what the tenant said.
    @State private var works: (tenant: SASETenant, key: String, reading: SASEReading, more: SASEMore)?
    /// An answer for what was typed before doesn't count.
    @State private var turn = 0
    /// What is asked about a second tenant, once it is known to work.
    private enum Ask { case belongs, manage, last }
    @State private var ask: Ask?
    @State private var belongs = true
    @State private var together = true
    @State private var group: SASEGroupPick?
    private var joins: SASEGroupPick? { belongs && together ? group : nil }

    private func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var typed: SASETenant? {
        if onlyKey { return old }
        let s: SASETenant.Source
        switch way {
        case .package:
            guard let package else { return nil }
            s = .package(package)
        case .command: s = .command(command)
        case .web: s = .web(web)
        }
        var t = SASETenant(id: old?.id ?? id, name: name, source: s, region: region, workspace: workspace, host: host, origin: origin)
        // What was allowed for it stays.
        (t.changes, t.guarded, t.organization) = (old?.changes, old?.guarded, old?.organization)
        return t
    }
    private var ready: Bool {
        guard !busy, !model.unreadable, !clean(key).isEmpty || old != nil && !onlyKey && !keyAgain else { return false }
        if onlyKey { return true }
        guard !clean(name).isEmpty, way != .command || !clean(command).isEmpty, way != .web || !clean(web).isEmpty, typed != nil else { return false }
        return region == .other ? !clean(host).isEmpty && !clean(origin).isEmpty : !clean(workspace).isEmpty
    }
    /// As typed it goes somewhere else, so the kept key isn't sent there by itself.
    private var keyAgain: Bool { old.flatMap { o in (try? typed?.checked()).map { $0.needsKeyAgain(after: o) } } ?? false }
    private var elsewhere: Bool { old.flatMap { o in (try? typed?.checked()).map { $0.isElsewhere(than: o) } } ?? false }
    /// What was typed is what works.
    private var checked: Bool { works.map { $0.key == clean(key) && $0.tenant == (try? typed?.checked()) } ?? false }

    var body: some View {
        // One view around both, so that the key is forgotten when the sheet closes and not before.
        VStack(spacing: 0) { if let ask { questions(ask) } else { form } }
            .foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue)
            .onAppear(perform: load)
            .onDisappear { key = ""; works = nil }
    }

    private var form: some View {
        SheetFrame(title: onlyKey ? "New API key for \(old?.name ?? "")" : old.map { "Edit \($0.name)" } ?? "Add a SASE tenant", width: onlyKey ? 540 : 600, saysProblem: false) {
            if !onlyKey { server }
            keyField
            if !onlyKey { place }
            result
            if !onlyKey, way != .web {
                Small((way == .package ? "The package" : "The command") + " runs on this Mac and needs Node.js \(MCPPackage.oldestNode) or later. Tunnels turns off its usage reports to Check Point.")
            } else if !onlyKey { Small("That server gets the API key with every question. Use only one that you trust.") }
        } foot: {
            Button(checked ? "Check again" : "Check") { check(thenKeep: false) }.buttonStyle(.pill(.soft, 32)).disabled(!ready)
            if busy { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            Button("Cancel") { turn += 1; model.problem = nil; close(nil) }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button(old == nil ? "Add" : "Save") { if checked { keep() } else { check(thenKeep: true) } }.buttonStyle(.pill(.primary, 32)).disabled(!ready).keyboardShortcut(.defaultAction)
        }
    }

    private func load() {
        guard let t = old, name.isEmpty else {
            if name.isEmpty, model.tenants.isEmpty { name = "Check Point SASE" }
            // The same package does for the next tenant.
            if package == nil { package = model.tenants.lazy.compactMap { if case .package(let p) = $0.source, p.isHere() { return p }; return nil }.first }
            return
        }
        (name, region, workspace, host, origin) = (t.name, t.region, t.workspace, t.host ?? "", t.origin ?? "")
        switch t.source {
        case .package(let p): (way, package) = (.package, p.isHere() ? p : nil)
        case .command(let c): (way, command) = (.command, c)
        case .web(let a): (way, web) = (.web, a)
        }
    }

    // MARK: The fields

    private func field<C: View>(_ title: String, _ say: String = "", @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title).font(.system(size: 13)).frame(width: 82, alignment: .leading).padding(.top, 3)
            VStack(alignment: .leading, spacing: 5) {
                content()
                if !say.isEmpty { Small(say) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .textFieldStyle(.roundedBorder).font(.system(size: 13))
    }

    @ViewBuilder private var server: some View {
        Picker("How its MCP server runs", selection: $way) { ForEach(Way.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        switch way {
        case .package:
            field("Package", package == nil ? "Check Point offers it for Claude Desktop, as a file that ends in .mcpb." : "") {
                HStack(spacing: 10) {
                    Icon(.box, 20).foregroundStyle(Tint.link)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: package?.name ?? "No package yet").font(.system(size: 13, weight: .semibold)).foregroundStyle(package == nil ? Tint.dim : Tint.text)
                        if let p = package { Text(verbatim: p.version + (p.maker.isEmpty ? "" : ", by " + p.maker)).font(.system(size: 12)).foregroundStyle(Tint.dim) }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 8)
                    Button(package == nil ? "Choose…" : "Replace…", action: pick).buttonStyle(.pill(.soft, 28)).disabled(busy)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Tint.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tint.line))
            }
        case .command:
            field("Command", "It is started without a shell, and is given the API key.") {
                TextField("", text: $command, prompt: Text(verbatim: SASETenant.command)).font(.system(size: 12.5, design: .monospaced)).accessibilityLabel("Command")
                if let p = SASETenant.pinned(command) {
                    Small("This gets the newest package each time it starts. With a version, the same one starts each time.")
                    LinkButton("Use version \(SASETenant.packageVersion)") { command = p }.padding(.leading, -4)
                }
            }
        case .web:
            field("Address") { TextField("", text: $web, prompt: Text(verbatim: "https://mcp.example.com/mcp")).accessibilityLabel("Web address") }
        }
        field("Name") { TextField("", text: $name, prompt: Text(verbatim: "Office")).accessibilityLabel("Name") }
    }

    private var keyField: some View {
        field("API key", "Make one in the SASE portal: Settings, API Support. Read access is enough to look; to change things from here it needs that access too. It stays in your Keychain."
              + (elsewhere ? " This is another tenant now, so type its key. Changes from here are off for it until you allow them." : keyAgain ? " Another server gets the key now, so type it again." : "")) {
            SecureField("", text: $key, prompt: old == nil || onlyKey || keyAgain ? nil : Text("Kept in the Keychain")).accessibilityLabel("API key")
        }
    }

    @ViewBuilder private var place: some View {
        field("Hosted in") {
            Picker("Hosted in", selection: $region) { ForEach(SASETenant.Region.allCases, id: \.self) { Text($0.name).tag($0) } }.labelsHidden().fixedSize()
        }
        if region == .other {
            field("API") { TextField("", text: $host, prompt: Text(verbatim: "https://api.example.com/api")).accessibilityLabel("Address of the API") }
            field("Portal") { TextField("", text: $origin, prompt: Text(verbatim: "https://example.example.com")).accessibilityLabel("Address of the portal") }
        } else {
            field("Workspace", "The name you see in the portal, under Dashboard.") {
                HStack(spacing: 6) {
                    TextField("", text: $workspace, prompt: Text(verbatim: "example")).accessibilityLabel("Workspace")
                    Text(verbatim: "." + region.ending).foregroundStyle(Tint.dim).fixedSize()
                }
            }
        }
    }

    @ViewBuilder private var result: some View {
        if let p = problem ?? model.problem { Trouble(p) }
        else if checked, let w = works {
            HStack(alignment: .top, spacing: 8) {
                Icon(.check, 16, weight: 2.2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Wording.saseWorks(w.reading)).font(.system(size: 13, weight: .medium))
                    Text(Wording.saseAlso(w.more)).font(.system(size: 12.5)).foregroundStyle(Tint.text).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Tint.green)
            .padding(.horizontal, 13).padding(.vertical, 10)
            .background(Tint.greenBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: What they do

    private func pick() {
        let p = NSOpenPanel()
        p.message = "Choose Check Point’s MCP package for SASE (.mcpb)"
        p.allowedContentTypes = [UTType(filenameExtension: "mcpb"), UTType(filenameExtension: "dxt")].compactMap { $0 }
        guard p.runModal() == .OK, let u = p.url else { return }
        busy = true
        problem = nil
        turn += 1
        let mine = turn
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try MCPPackage.unpack(u) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard mine == turn else { return }
                    busy = false
                    switch r {
                    case .success(let new): package = new
                    case .failure(let e): problem = Wording.sase(e)
                    }
                }
            }
        }
    }

    private func check(thenKeep: Bool) {
        guard let typed else { return }
        problem = nil
        model.problem = nil
        let t: SASETenant
        do { t = try typed.checked() } catch { problem = Wording.sase(error); return }
        let k = clean(key)
        // The kept key goes only where it went before.
        guard !k.isEmpty || old.map({ !t.needsKeyAgain(after: $0) }) ?? false else { return }
        busy = true
        turn += 1
        let mine = turn
        model.check(t, key: k.isEmpty ? nil : k) { r in
            guard mine == turn else { return }
            busy = false
            switch r {
            case .success(let (reading, more)):
                works = (t, k, reading, more)
                if thenKeep { keep() }
            case .failure(let p):
                works = nil
                problem = Wording.sase(p)
            }
        }
    }

    private func keep() {
        guard let w = works else { return }
        if old == nil, !model.tenants.isEmpty, ask == nil {
            if group == nil { group = SASEGroupPick(for: w.tenant.id) }
            return ask = .belongs
        }
        guard model.keep(w.tenant, key: w.key.isEmpty ? nil : w.key, w.reading, w.more) else { return }
        // It is there now. If this can't be written down, it is on its own, and the page says why.
        if old == nil, let g = joins { _ = model.join(w.tenant.id, g) }
        close(w.tenant.id)
    }

    // MARK: A second tenant

    @ViewBuilder private func questions(_ now: Ask) -> some View {
        let name = works?.tenant.name ?? ""
        SheetFrame(title: "Add \(name)", width: 600, saysProblem: false) {
            // The buttons stay where they are from one question to the next.
            VStack(alignment: .leading, spacing: 15) { switch now {
            case .belongs:
                HStack(spacing: 8) {
                    Icon(.check, 16, weight: 2.2).foregroundStyle(Tint.green)
                    Text("The API key works. Two questions before it is added.").font(.system(size: 13))
                }
                .accessibilityElement(children: .combine)
                head("Does it belong to the same organization as your other tenants?")
                HStack(alignment: .top, spacing: 10) {
                    SASEAnswer(title: "Yes, the same organization", say: "For example another country, brand or business unit.", on: belongs) { belongs = true }
                    SASEAnswer(title: "No, a different one", say: "For example a customer or a partner. Nothing is ever shared between them.", on: !belongs) { belongs = false }
                }
                .fixedSize(horizontal: false, vertical: true)
            case .manage:
                head("How do you want to manage them?")
                SASEGroupAnswers(together: $together)
                if together, let g = group { SASEGroupFields(pick: Binding(get: { g }, set: { group = $0 }), tenant: works?.tenant.id ?? id) }
                Small("You can change this later for each tenant, under Settings.")
            case .last:
                if joins != nil {
                    head("They will be managed together")
                    Text("Nothing changes at Check Point. Networks shows them in one list, and says when two of them use the same addresses. Each tenant keeps its own rules, members and key.")
                        .font(.system(size: 13)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                } else {
                    head("\(name) will be managed on its own")
                    Text("You switch between your tenants at the top of the page. A change in one never touches the other.").font(.system(size: 13)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
            } }
            .frame(maxWidth: .infinity, minHeight: 210, alignment: .topLeading)
            if let p = model.problem { Trouble(p) }
        } foot: {
            Button("Back") { ask = now == .last && belongs ? .manage : now == .belongs ? nil : .belongs }.buttonStyle(.pill(.soft, 32))
            Spacer(minLength: 0)
            Button("Cancel") { turn += 1; model.problem = nil; close(nil) }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button(now == .last ? "Add the tenant" : "Next") {
                switch now {
                case .belongs: ask = belongs ? .manage : .last
                case .manage: ask = .last
                case .last: keep()
                }
            }
            .buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
            .disabled(now == .manage && together && !(group?.ready ?? false))
        }
    }

    private func head(_ s: String) -> some View {
        Text(s).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
    }
}
