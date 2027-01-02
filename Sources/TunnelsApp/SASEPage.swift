import AppKit
import SwiftUI
import TunnelsCore
import UniformTypeIdentifiers

// SASE: the tenants that Tunnels reads through Check Point's MCP and its API.
// Networks goes from a network to its regions, their gateways and their
// tunnels; ZTNA has the applications, each with its network and who may open
// it. Policies and Users are in SASEPolicies.

struct SASEPage: View {
    @ObservedObject private var model = SASEModel.shared
    @ObservedObject private var networks = NetworksModel.shared
    @EnvironmentObject private var app: AppModel

    private var subtitle: String {
        guard !model.tenants.isEmpty else { return "" }
        // What could not be read now isn't counted as working.
        let now = model.tenants.filter { model.state($0.id).problem == nil }.compactMap { model.last($0.id)?.reading }
        switch model.half {
        case .networks: return Wording.saseRegions(now, tenants: model.tenants.count, needKey: model.needKey)
        case .ztna: return Wording.saseApplications(model.readings, tenants: model.tenants.count)
        case .policies, .users, .objects, .settings: return model.tenants.count == 1 ? "1 tenant" : "\(model.tenants.count) tenants"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            PageBar("SASE", subtitle) {
                if !model.tenants.isEmpty {
                    SASEHalves()
                    Button { model.ask(.add) } label: { Tag("Add a tenant…", .plus) }.buttonStyle(.pill(.primary, 32))
                }
            }
            if model.unreadable { note(Wording.sase(SASETenant.Problem.unreadable)) {} }
            if model.sheet == nil, let p = model.problem { note(p) { Button("OK") { model.problem = nil }.buttonStyle(.pill(.soft, 28)) } }
            if let p = networks.problem, networks.sheet == nil { note(p) { Button("OK") { networks.problem = nil }.buttonStyle(.pill(.soft, 28)) } }
            if model.tenants.isEmpty { SASEStart() } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.tenants) { t in
                            TenantPart(tenant: t, half: model.half).padding(.top, t.id == model.tenants.first?.id ? 0 : 14)
                        }
                    }
                    .padding(EdgeInsets(top: 0, leading: 24, bottom: 20, trailing: 20))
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
    var body: some View {
        HStack(spacing: 2) {
            ForEach(SASEModel.Half.allCases, id: \.self) { h in
                let on = model.half == h
                Button { model.half = h } label: {
                    Text(h.rawValue).font(.system(size: 13, weight: .medium)).foregroundStyle(Tint.text)
                        .padding(.horizontal, 11).frame(height: 26)
                        .background { if on { ChosenHalf() } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Tint.side, in: Capsule())
        .fixedSize()
    }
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

/// One tenant: its name, and its regions or its applications.
private struct TenantPart: View {
    let tenant: SASETenant
    let half: SASEModel.Half
    @ObservedObject private var model = SASEModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        let t = tenant, s = model.state(t.id), last = model.last(t.id)
        VStack(alignment: .leading, spacing: 10) {
            head(s)
            strips
            if let r = last?.reading {
                // What it said before, when it can't be asked now.
                let old = s.problem == nil ? nil : last?.at
                switch half {
                case .networks: regions(r, old)
                case .ztna: applications(r)
                case .policies: PoliciesPart(tenant: t, reading: r, more: model.more[t.id])
                case .users: UsersPart(tenant: t, reading: r, more: model.more[t.id])
                case .objects: ObjectsPart(tenant: t, more: model.more[t.id])
                case .settings: SASESettingsPart(tenant: t, more: model.more[t.id])
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(t.name)
    }

    private func head(_ s: SASEModel.State) -> some View {
        let t = tenant, line = model.line(t, app.now)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(t.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Tint.text).lineLimit(1)
                Text(line.text).font(.system(size: 12.5)).foregroundStyle(line.wrong ? Tint.red : Tint.dim).monospacedDigit().textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if s.problem == nil, let p = model.more[t.id]?.problem {
                    Text("Check Point’s API: " + Wording.sase(p)).font(.system(size: 12.5)).foregroundStyle(Tint.amber).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if s.busy { ProgressView().controlSize(.small) }
            if model.mayChange(t.id), model.more[t.id] != nil {
                if half == .networks { Button { model.open(t.id, .form(.newNetwork)) } label: { Tag("New network…", .plus) }.buttonStyle(.pill(.soft, 28)) }
                if half == .ztna { Button { model.open(t.id, .form(.application)) } label: { Tag("New application…", .plus) }.buttonStyle(.pill(.soft, 28)) }
            }
            if s.needsKey { Button("New API key…") { model.ask(.key(t.id)) }.buttonStyle(.pill(.primary, 28)) }
            else if s.problem != nil { Button("Try again") { model.checkNow(t) }.buttonStyle(.pill(.soft, 28)).disabled(s.busy) }
            IconMenu(glyph: .more, label: "More for \(t.name)", size: 26) {
                Button("Check now") { model.checkNow(t) }.disabled(s.busy)
                Button("Open the portal") { model.openPortal(t) }
                Divider()
                Button("Edit…") { model.ask(.edit(t.id)) }
                Button("New API key…") { model.ask(.key(t.id)) }
                Divider()
                Button("Remove…", role: .destructive) { model.ask(.remove(t.id)) }
            }
        }
        .padding(.horizontal, 4)
    }

    /// What is on its way to Check Point, or being made there.
    @ViewBuilder private var strips: some View {
        let waiting = model.waiting(tenant.id)
        if model.sending.contains(tenant.id) {
            NoteBar(text: "Sending your change to Check Point…") { ProgressView().controlSize(.small).padding(.trailing, 8) }
        }
        if !waiting.isEmpty {
            NoteBar(text: "Check Point is working on " + Wording.and(waiting.prefix(3).map(\.title)) + (waiting.count > 3 ? " and \(waiting.count - 3) more" : "") + ". It takes a few minutes, and shows here when it is done.") {
                ProgressView().controlSize(.small).padding(.trailing, 8)
            }
        }
    }

    // MARK: Regions

    @ViewBuilder private func regions(_ r: SASEReading, _ old: Date?) -> some View {
        let all = r.byNetwork
        if all.isEmpty { nothing("This tenant has no regions yet.") }
        ForEach(all) { NetworkCard(network: $0, tenant: tenant.id, more: model.more[tenant.id], old: old, alone: all.count == 1) }
    }

    private func nothing(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Tint.dim).padding(14).frame(maxWidth: .infinity, alignment: .leading).whiteCard()
    }

    // MARK: ZTNA

    @ViewBuilder private func applications(_ r: SASEReading) -> some View {
        if r.applications.isEmpty { nothing("This tenant has no ZTNA applications yet.") } else {
            VStack(spacing: 0) {
                ApplicationRow.head
                ForEach(r.applications) { a in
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
            .whiteCard()
        }
    }
}

/// A network with its totals, and once it is opened its regions, their
/// gateways and their tunnels side by side.
private struct NetworkCard: View {
    let network: SASEReading.Network
    let tenant: UUID
    let more: SASEMore?
    /// When this was read, if it can't be read now.
    let old: Date?
    /// The only one there is: it is open at first.
    let alone: Bool
    @ObservedObject private var model = SASEModel.shared
    @EnvironmentObject private var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var key: String { "network " + network.id }
    private var open: Bool { model.opened.contains(key) != alone }
    private var also: SASEMore.Network? { network.regions.first?.networkID.flatMap { more?.networks[$0] } }

    private var networkID: String? { network.regions.first?.networkID }
    /// Whether it may be changed from here.
    private var can: Bool { model.mayChange(tenant) && old == nil && also?.enhanced != nil }

    private func menu(_ id: String) -> some View {
        IconMenu(glyph: .more, label: "More for the network \(network.name)", size: 26) {
            Button("Name and tags…") { model.open(tenant, .form(.network(id))) }
            Button("Split tunneling…") { model.open(tenant, .form(.split(id))) }
            if also?.enhanced == true {
                Button("Private DNS…") { model.open(tenant, .form(.dns(id))) }
                Button("Routes…") { model.open(tenant, .routes(id)) }
            }
            Button("Firewall rules") { (model.policy, model.half) = (.firewall, .policies) }
            Divider()
            Button("Add a region…") { model.open(tenant, .form(.region(id))) }
            Divider()
            Button("Delete network…", role: .destructive) { model.open(tenant, .delete(.network(id))) }
        }
    }

    private var look: (Color, String) {
        if old != nil { return (Tint.dim, "Unknown") }
        if network.failed > 0 { return (Tint.red, network.failed == 1 ? "1 gateway failed" : "\(network.failed) gateways failed") }
        if network.unreported > 0 { return (Tint.dim, "\(network.unreported) not reported") }
        return network.gateways.isEmpty ? (Tint.dim, "No gateway") : (Tint.green, "OK")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { model.opened.formSymmetricDifference([key]) } } label: { head }
                .buttonStyle(.plain).help(open ? "Hide its regions" : "Show its regions, gateways and tunnels")
                .overlay(alignment: .topTrailing) { if can, let id = networkID { menu(id).padding(.top, 12).padding(.trailing, 10) } }
            if !groups.isEmpty { access }
            if open {
                Rule()
                SASEColumns {
                    Text("Regions")
                } gateways: { Text("Gateways") } tunnels: { Text("Tunnels") }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim).padding(.vertical, 8).accessibilityHidden(true)
                ForEach(network.regions) { r in
                    Rule().padding(.leading, 16)
                    RegionRows(region: r, tenant: tenant, old: old != nil, enhanced: also?.enhanced == true, can: can)
                }
                if can, let id = networkID {
                    Rule().padding(.leading, 16)
                    HStack {
                        LinkButton("Add a region…", size: 13) { model.open(tenant, .form(.region(id))) }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 5)
                }
            }
        }
        .whiteCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(network.name)
    }

    private var groups: [String] { network.regions.first?.networkID.flatMap { more?.access($0) } ?? [] }

    private var head: some View {
        totals
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, groups.isEmpty ? 11 : 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tint.side, in: Rectangle())
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }

    /// Who may use it. A long list shows its first few, and opens.
    private var access: some View {
        let all = groups, key = "groups " + network.id, few = 6
        let long = all.count > few + 2, whole = !long || model.opened.contains(key)
        func flip() { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { model.opened.formSymmetricDifference([key]) } }
        return HStack(alignment: .top, spacing: 10) {
            Text(long ? "Access groups (\(all.count))" : "Access groups").font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.vertical, 2).fixedSize()
            FlowRow(spacing: 6) {
                ForEach(Array((whole ? all : Array(all.prefix(few))).enumerated()), id: \.offset) { _, g in
                    Text(verbatim: g).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.text)
                        .padding(.horizontal, 10).padding(.vertical, 2)
                        .background(Tint.card, in: Capsule(style: .circular)).overlay(Capsule(style: .circular).strokeBorder(Tint.edge))
                }
                if long {
                    Button(action: flip) {
                        Text(whole ? "Show fewer" : "+\(all.count - few) more").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.link)
                            .padding(.horizontal, 10).padding(.vertical, 2)
                            .background(Tint.blueBack, in: Capsule(style: .circular)).contentShape(Capsule(style: .circular))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(whole ? "Show fewer access groups" : "Show all \(all.count) access groups")
                }
            }
        }
        .lineLimit(1)
        // Under the network's name.
        .padding(.leading, 91).padding(.trailing, 14).padding(.bottom, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.side, in: Rectangle())
        .accessibilityElement(children: .contain)
    }

    private var totals: some View {
        let n = network, look = look
        return HStack(spacing: 14) {
            Icon(open ? .down : .right, 15, weight: 2).foregroundStyle(Tint.dim)
            Icon(.network, 18, weight: 1.9).foregroundStyle(Tint.link).frame(width: 34, height: 34)
                .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 7) {
                    Text(verbatim: n.name.isEmpty ? "Network" : n.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Tint.text).help(n.name)
                    if also?.enhanced == true {
                        Text("Enhanced").font(.system(size: 11, weight: .semibold)).foregroundStyle(Tint.link).padding(.horizontal, 7).padding(.vertical, 1).background(Tint.blueBack, in: Capsule()).fixedSize()
                    }
                }
                Text(verbatim: ([n.subnet] + (also?.tags ?? [])).filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                HStack(spacing: 6) {
                    Circle().fill(look.0).frame(width: 7, height: 7)
                    Text(look.1).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(look.0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            fact("Regions", "\(n.regions.count)", 52)
            fact("Gateways", "\(n.gateways.count)", 62)
            fact("Tunnels", n.down > 0 && old == nil ? "\(n.tunnels.count), \(n.down) down" : "\(n.tunnels.count)", 78, n.down > 0 && old == nil ? Tint.amber : Tint.text)
            fact("Firewall", also?.firewall == nil ? "–" : Wording.saseFirewall(also?.firewall), 92)
            // Where its menu is.
            if can { Color.clear.frame(width: 22, height: 1) }
        }
    }

    private func fact(_ name: String, _ value: String, _ width: CGFloat, _ color: Color = Tint.text) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.system(size: 12)).foregroundStyle(Tint.dim)
            Text(verbatim: value).font(.system(size: 13, weight: .semibold)).foregroundStyle(color).monospacedDigit()
        }
        .frame(width: width, alignment: .leading).help(value)
    }
}

/// Regions, gateways and tunnels, each under its heading.
private struct SASEColumns<R: View, G: View, T: View>: View {
    @ViewBuilder let regions: R
    @ViewBuilder let gateways: G
    @ViewBuilder let tunnels: T
    init(@ViewBuilder regions: () -> R, @ViewBuilder gateways: () -> G, @ViewBuilder tunnels: () -> T) {
        self.regions = regions()
        self.gateways = gateways()
        self.tunnels = tunnels()
    }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            regions.frame(width: 168, alignment: .leading)
            gateways.frame(width: 206, alignment: .leading)
            tunnels.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
    }
}

/// One region: a line for each gateway, with its tunnels beside it.
private struct RegionRows: View {
    let region: SASEReading.Region
    let tenant: UUID
    let old: Bool
    var enhanced = false
    /// Whether it may be changed from here.
    var can = false
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = SASEModel.shared

    private func newTunnel(_ g: String?) -> some View {
        LinkButton("New tunnel…") { if let n = region.networkID { model.open(tenant, .form(.tunnel(network: n, region: region.id, gateway: g))) } }.padding(.leading, -4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if region.gateways.isEmpty {
                SASEColumns { name } gateways: { Text("No gateway").font(.system(size: 13)).foregroundStyle(Tint.dim) } tunnels: {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(region.tunnels) { SASETunnelRow(tunnel: $0, tenant: tenant, old: old, network: can ? region.networkID : nil) }
                        if can, enhanced { newTunnel(nil) }
                    }
                }
                .padding(.vertical, 10)
            }
            ForEach(region.gateways) { g in
                SASEColumns {
                    if g.id == region.gateways.first?.id { name } else { Color.clear.frame(height: 1) }
                } gateways: { gateway(g) } tunnels: {
                    VStack(alignment: .leading, spacing: 9) {
                        if g.tunnels.isEmpty { Text("None").font(.system(size: 13)).foregroundStyle(Tint.dim) }
                        ForEach(g.tunnels) { SASETunnelRow(tunnel: $0, tenant: tenant, old: old, network: can ? region.networkID : nil) }
                        if can, !enhanced || g.id == region.gateways.first?.id { newTunnel(enhanced ? nil : g.id) }
                    }
                }
                .padding(.vertical, 10)
            }
        }
    }

    private var name: some View {
        HStack(spacing: 4) {
            Text(verbatim: region.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text).lineLimit(1).help(region.name)
            Spacer(minLength: 0)
            if can, let n = region.networkID {
                IconMenu(glyph: .more, label: "More for the region \(region.name)", size: 22) {
                    if enhanced { Button("Scale units…") { model.open(tenant, .form(.units(network: n, region: region.id))) } } else {
                        Button("Add a gateway…") { model.open(tenant, .form(.gateway(network: n, region: region.id))) }
                    }
                    Divider()
                    Button("Remove region…", role: .destructive) { model.open(tenant, .delete(.region(network: n, region: region.id))) }
                }
            }
        }
    }

    private func gateway(_ g: SASEReading.Gateway) -> some View {
        let (color, words): (Color, String) = old ? (Tint.dim, "Unknown") : g.status == .ok ? (Tint.green, "OK") : g.status == .unknown ? (Tint.dim, "Not reported") : (Tint.red, failed(g))
        return HStack(alignment: .top, spacing: 9) {
            Icon(.host, 16).foregroundStyle(Tint.dim)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: g.ip).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Tint.text).monospacedDigit().textSelection(.enabled)
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(words).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .help(g.name)
        .accessibilityElement(children: .combine).accessibilityLabel("Gateway \(g.ip), \(words)")
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            if can, !enhanced, let n = region.networkID {
                IconMenu(glyph: .more, label: "More for the gateway \(g.ip)", size: 22) {
                    Button("Remove gateway…", role: .destructive) { model.open(tenant, .delete(.gateway(network: n, region: region.id, gateway: g.id))) }
                }
            }
        }
    }

    private func failed(_ g: SASEReading.Gateway) -> String {
        guard let d = g.failedSince else { return "Failed" }
        return "Failed since " + (Calendar.current.isDate(d, inSameDayAs: app.now) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(date: .abbreviated, time: .omitted))
    }
}

/// A tunnel, and how it is set up once it is opened.
private struct SASETunnelRow: View {
    let tunnel: SASEReading.Tunnel
    let tenant: UUID
    let old: Bool
    /// Its network, when it may be changed from here.
    var network: String?
    @ObservedObject private var model = SASEModel.shared
    @ObservedObject private var networks = NetworksModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var look: (Color, String)? {
        guard !old, let s = tunnel.status else { return nil }
        return s == .ok ? (Tint.green, "Up") : s == .failed ? (Tint.red, "Down") : (Tint.dim, "Not reported")
    }

    var body: some View {
        let t = tunnel, open = model.opened.contains(t.id)
        let mine = model.network(at: t.id, of: tenant, in: networks.list)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { model.opened.formSymmetricDifference([t.id]) } } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Icon(.tunnel, 16).foregroundStyle(Tint.dim)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(verbatim: t.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text)
                                if let l = look {
                                    HStack(spacing: 5) {
                                        Circle().fill(l.0).frame(width: 7, height: 7)
                                        Text(l.1).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(l.0)
                                    }
                                    .fixedSize()
                                }
                                HStack(spacing: 3) {
                                    Text("Details").font(.system(size: 12.5, weight: .medium))
                                    Icon(open ? .down : .right, 13, weight: 2)
                                }
                                .foregroundStyle(Tint.link).fixedSize()
                            }
                            Text(verbatim: Wording.saseTunnel(t)).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                            if let n = mine { (Text("Your network ") + Text(verbatim: n.name).fontWeight(.semibold)).font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
                        }
                        Spacer(minLength: 0)
                    }
                    .lineLimit(1).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(open ? "Hide its details" : "Show its details")
                if let n = mine {
                    Toggle("Connect to \(n.name)", isOn: Binding(get: { n.isOn }, set: { networks.turnFromMenu(n, on: $0) }))
                        .toggleStyle(Switch()).disabled(networks.busy)
                }
                if let n = network {
                    IconMenu(glyph: .more, label: "More for the tunnel \(t.name)", size: 22) {
                        if SASEWhat.canChange(t) { Button("Change…") { model.open(tenant, .form(.editTunnel(network: n, tunnel: t.id))) } }
                        Button("Delete…", role: .destructive) { model.open(tenant, .delete(.tunnel(network: n, tunnel: t.id))) }
                    }
                }
            }
            if open { details }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(tunnel.facts ?? []) { f in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(f.name).foregroundStyle(Tint.dim).frame(width: 156, alignment: .leading)
                    Text(verbatim: f.value.replacingOccurrences(of: #"(\d) (?=[a-z]{1,3}\b)"#, with: "$1\u{00A0}", options: .regularExpression)).foregroundStyle(Tint.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
            if tunnel.facts == nil { Text("They come with the next reading.").foregroundStyle(Tint.dim) }
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tint.line))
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
        (t.changes, t.guarded) = (old?.changes, old?.guarded)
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
        .foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue)
        .onAppear(perform: load)
        .onDisappear { key = ""; works = nil }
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
        guard let w = works, model.keep(w.tenant, key: w.key.isEmpty ? nil : w.key, w.reading, w.more) else { return }
        close(w.tenant.id)
    }
}
