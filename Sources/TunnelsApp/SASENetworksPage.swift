import SwiftUI
import TunnelsCore

// SASE, Networks: the networks of every tenant that is looked at on the left,
// and the chosen one on the right, with its gateways, its tunnels and what can
// be done with them. The address plan shows which ranges are taken.

struct SASENetworksPage: View {
    @ObservedObject private var model = SASEModel.shared

    var body: some View {
        let all = model.look, ids = Set(model.shown.map(\.id))
        let here = all.spots.filter { ids.contains($0.tenant.id) }
        let found = all.find(model.typed).filter { ids.contains($0.spot.tenant.id) }
        let listed = found.map(\.spot).filter { !model.onlyTroubled || $0.trouble != nil }
        let chosen = listed.first { $0.id == model.spot } ?? SASELook.first(listed)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.shown) { t in
                Trouble(tenant: t)
                SASEStrips(tenant: t)
            }
            bar(here, all)
            if model.showsPlan { AddressPlan(look: all) } else {
                if let s = Wording.saseFound(model.typed, found, alone: model.tenants.count == 1) { NoteBar(text: s) { EmptyView() } }
                GeometryReader { g in
                    HStack(spacing: 0) {
                        NetworkList(listed: listed, chosen: chosen?.id).frame(width: min(276, max(216, g.size.width * 0.27)))
                        Rectangle().fill(Tint.line).frame(width: 1)
                        if let c = chosen { SpotPage(spot: c, twins: c.twins.compactMap { all[$0] }).id(c.id) } else { nothing(here) }
                    }
                }
                .whiteCard()
            }
            HStack(spacing: 10) {
                Text(Wording.saseLook(here, tenants: model.shown.count)).foregroundStyle(Tint.dim)
                Checked(tenants: model.shown)
            }
            .font(.system(size: 12.5)).lineLimit(1).padding(.horizontal, 4)
        }
        .padding(EdgeInsets(top: 0, leading: 24, bottom: 10, trailing: 16))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func bar(_ here: [SASELook.Spot], _ all: SASELook) -> some View {
        let can = model.shown.filter { model.mayChange($0.id) && model.more[$0.id] != nil }
        return HStack(spacing: 8) {
            SASEChoice(label: "What to show", chosen: $model.showsPlan, all: [(false, "Networks"), (true, "Address plan")])
            if !model.showsPlan {
                SASESearch(prompt: "Find a name, city or IP address", typed: $model.typed)
                SASEChoice(label: "Which networks", chosen: $model.onlyTroubled, all: [(false, "All \(here.count)"), (true, "Problems \(here.filter { $0.trouble != nil }.count)")])
            }
            Spacer(minLength: 0)
            SASEFoldAll()
            NewNetwork(tenants: can, range: all.spots.isEmpty ? nil : all.free)
            if model.shown.count == 1 { SASETenantMenu(tenant: model.shown[0], size: 30) }
        }
        // The same with and without the search.
        .frame(height: 32)
    }

    private func nothing(_ here: [SASELook.Spot]) -> some View {
        let reading = model.shown.contains { model.last($0.id) == nil && model.state($0.id).problem == nil }
        return Text(reading && here.isEmpty ? "Reading it for the first time…" : here.isEmpty ? "No networks yet." : model.onlyTroubled && model.typed.isEmpty ? "No problems. Every network works." : "Nothing fits here.")
            .font(.system(size: 13)).foregroundStyle(Tint.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// When the tenants were read: the one that is longest ago. On its own, for it changes every second.
private struct Checked: View {
    let tenants: [SASETenant]
    @ObservedObject private var model = SASEModel.shared
    @EnvironmentObject private var app: AppModel
    var body: some View {
        if tenants.contains(where: { model.state($0.id).busy }) { ProgressView().controlSize(.small) }
        if let at = tenants.compactMap({ model.last($0.id)?.at }).min() {
            Text("Checked " + Wording.ago(at, now: app.now)).foregroundStyle(Tint.dim).monospacedDigit()
        }
    }
}

/// Why a tenant can't be read, and what to do about it.
private struct Trouble: View {
    let tenant: SASETenant
    @ObservedObject private var model = SASEModel.shared
    var body: some View {
        let t = tenant, s = model.state(t.id), several = model.tenants.count > 1
        let why = s.problem.map { Wording.sase($0) } ?? model.more[t.id]?.problem.map { "Check Point’s API: " + Wording.sase($0) }
        if let why {
            HStack(spacing: 10) {
                if several { SASETile(tenant: t.id, size: 22) } else { Icon(.warning, 17).foregroundStyle(Tint.amber) }
                (Text(verbatim: several ? t.name + ": " : "").fontWeight(.semibold) + Text(verbatim: why)).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if s.needsKey { Button("New API key…") { model.ask(.key(t.id)) }.buttonStyle(.pill(.soft, 26, padding: 10)) }
                else { Button("Try again") { model.checkNow(t) }.buttonStyle(.pill(.soft, 26, padding: 10)).disabled(s.busy) }
            }
            .padding(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 8))
            .background(Tint.amberBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityElement(children: .contain)
        }
    }
}

/// What is on its way to Check Point, or being made there.
struct SASEStrips: View {
    let tenant: SASETenant
    @ObservedObject private var model = SASEModel.shared
    var body: some View {
        let waiting = model.waiting(tenant.id), there = model.tenants.count > 1 ? " in " + tenant.name : ""
        if model.sending.contains(tenant.id) {
            NoteBar(text: "Sending your change to Check Point…") { ProgressView().controlSize(.small).padding(.trailing, 8) }
        }
        if !waiting.isEmpty {
            NoteBar(text: "Check Point is working on " + Wording.and(waiting.prefix(3).map(\.title)) + (waiting.count > 3 ? " and \(waiting.count - 3) more" : "") + there + ". It takes a few minutes, and shows here when it is done.") {
                ProgressView().controlSize(.small).padding(.trailing, 8)
            }
        }
    }
}

/// "New network…", in the one tenant that may be changed, or in which of them.
private struct NewNetwork: View {
    let tenants: [SASETenant]
    let range: String?
    @ObservedObject private var model = SASEModel.shared
    var body: some View {
        if tenants.count == 1 {
            Button { model.open(tenants[0].id, .form(.newNetwork(range))) } label: { Tag("New network…", .plus) }.buttonStyle(.pill(.primary, 30))
        } else if !tenants.isEmpty {
            Menu { ForEach(tenants) { t in Button("In \(t.name)…") { model.open(t.id, .form(.newNetwork(range))) } } } label: { Tag("New network…", .plus) }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill(.primary, 30)).fixedSize()
        }
    }
}

// MARK: - The list

private struct NetworkList: View {
    let listed: [SASELook.Spot]
    let chosen: String?
    @ObservedObject private var model = SASEModel.shared

    var body: some View {
        let heads = model.shown.count > 1, filtered = !model.typed.isEmpty || model.onlyTroubled
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.shown) { t in
                    let mine = listed.filter { $0.tenant.id == t.id }
                    let shut = heads && !filtered && model.isShut("list " + t.id.uuidString)
                    if heads, !mine.isEmpty || !filtered { head(t, mine.count, shut) }
                    if !shut { ForEach(mine) { row($0, heads) } }
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: .infinity)
        .background(Tint.inset, in: Rectangle())
        .accessibilityLabel("Networks")
    }

    private func head(_ t: SASETenant, _ count: Int, _ shut: Bool) -> some View {
        HStack(spacing: 4) {
            SASEFoldButton(shut: shut, name: t.name) { model.fold("list " + t.id.uuidString, !shut) } content: {
                SASETile(tenant: t.id, size: 22)
                Text(verbatim: t.name).font(.system(size: 13, weight: .bold)).foregroundStyle(Tint.text).truncationMode(.middle)
                Text(model.last(t.id) == nil ? "" : "\(count)").font(.system(size: 12.5)).foregroundStyle(Tint.dim).monospacedDigit()
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            SASETenantMenu(tenant: t, size: 22)
        }
        .padding(EdgeInsets(top: 7, leading: 12, bottom: 5, trailing: 8))
    }

    private func row(_ s: SASELook.Spot, _ inside: Bool) -> some View {
        let on = s.id == chosen, colour = SpotLook.colour(s)
        return Button { model.spot = s.id } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Circle().fill(colour).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1.5 }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: s.network.name.isEmpty ? "Network" : s.network.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text).help(s.network.name)
                    HStack(spacing: 6) {
                        Text(verbatim: s.network.subnet).foregroundStyle(Tint.dim).monospacedDigit()
                        Spacer(minLength: 4)
                        Text(Wording.saseSpot(s)).fontWeight(s.trouble == nil ? .regular : .semibold).foregroundStyle(s.trouble == nil ? Tint.dim : colour).fixedSize()
                    }
                    .font(.system(size: 12))
                }
            }
            .lineLimit(1)
            .padding(EdgeInsets(top: 6, leading: inside ? 26 : 8, bottom: 6, trailing: 8))
            .background(on ? Tint.selected : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

private enum SpotLook {
    static func colour(_ s: SASELook.Spot) -> Color { s.trouble != nil ? Tint.red : s.old || !s.network.gateways.contains { $0.status == .ok } ? Tint.dim : Tint.green }
}

// MARK: - One network

private struct SpotPage: View {
    let spot: SASELook.Spot
    let twins: [SASELook.Spot]
    @ObservedObject private var model = SASEModel.shared

    private var tenant: UUID { spot.tenant.id }
    private var networkID: String? { spot.network.regions.first?.networkID }
    private var more: SASEMore? { model.more[tenant] }
    private var also: SASEMore.Network? { networkID.flatMap { more?.networks[$0] } }
    private var enhanced: Bool { also?.enhanced == true }
    /// Whether it may be changed from here now.
    private var can: Bool { model.mayChange(tenant) && !spot.old && also?.enhanced != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                head.padding(EdgeInsets(top: 14, leading: 18, bottom: 12, trailing: 14))
                if !twins.isEmpty { overlap.padding(EdgeInsets(top: 0, leading: 18, bottom: 12, trailing: 14)) }
                facts.padding(EdgeInsets(top: 0, leading: 18, bottom: 14, trailing: 14))
                titles
                ForEach(spot.network.regions) { r in
                    Rule()
                    RegionPart(spot: spot, region: r, enhanced: enhanced, can: can)
                }
                Rule()
                foot.padding(EdgeInsets(top: 8, leading: 14, bottom: 12, trailing: 14))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain).accessibilityLabel(spot.network.name)
    }

    private var head: some View {
        let n = spot.network
        return HStack(alignment: .top, spacing: 12) {
            if model.tenants.count > 1 { SASETile(tenant: tenant, size: 32) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(verbatim: n.name.isEmpty ? "Network" : n.name).font(.system(size: 17, weight: .bold)).foregroundStyle(Tint.text).help(n.name).accessibilityAddTraits(.isHeader)
                    if enhanced { WordTag("Enhanced") }
                }
                Text(verbatim: ([model.tenants.count > 1 ? spot.tenant.name : "", n.subnet] + (also?.tags ?? [])).filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(Tint.dim).textSelection(.enabled)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if can, let id = networkID {
                newTunnel(id)
                IconMenu(glyph: .more, label: "More for the network \(n.name)", kind: .soft, size: 28) {
                    Button("Name and tags…") { model.open(tenant, .form(.network(id))) }
                    Button("Split tunneling…") { model.open(tenant, .form(.split(id))) }
                    if enhanced {
                        Button("Private DNS…") { model.open(tenant, .form(.dns(id))) }
                        Button("Routes…") { model.open(tenant, .routes(id)) }
                    }
                    Divider()
                    Button("Add a region…") { model.open(tenant, .form(.region(id))) }
                    Divider()
                    Button("Delete network…", role: .destructive) { model.open(tenant, .delete(.network(id))) }
                }
            }
        }
    }

    /// Where a tunnel can begin: at a gateway, or in a region of an enhanced network.
    private func starts() -> [(name: String, region: String, gateway: String?)] {
        spot.network.regions.flatMap { r -> [(name: String, region: String, gateway: String?)] in
            if enhanced { return [(r.name, r.id, nil)] }
            return r.gateways.map { (r.name + ", " + $0.ip, r.id, $0.id) }
        }
    }

    @ViewBuilder private func newTunnel(_ id: String) -> some View {
        let l = starts()
        if l.count == 1 {
            Button { model.open(tenant, .form(.tunnel(network: id, region: l[0].region, gateway: l[0].gateway))) } label: { Tag("New tunnel…", .plus) }.buttonStyle(.pill(.soft, 28))
        } else if !l.isEmpty {
            Menu {
                ForEach(l.indices, id: \.self) { i in Button(l[i].name + "…") { model.open(tenant, .form(.tunnel(network: id, region: l[i].region, gateway: l[i].gateway))) } }
            } label: { Tag("New tunnel…", .plus) }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill(.soft, 28)).fixedSize()
        }
    }

    private var overlap: some View {
        HStack(spacing: 10) {
            Icon(.info, 15).foregroundStyle(Tint.amber)
            Text(Wording.saseTwins(spot, twins)).font(.system(size: 12.5)).foregroundStyle(Tint.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if twins.count == 1 { Button("Open it") { show(twins[0]) }.buttonStyle(.pill(.soft, 24, padding: 10)) } else {
                Menu { ForEach(twins) { t in Button("\(t.network.name) in \(t.tenant.name)") { show(t) } } } label: { Text("Open…") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill(.soft, 24, padding: 10)).fixedSize()
            }
        }
        .padding(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 7))
        .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func show(_ t: SASELook.Spot) {
        // It may be in a tenant that isn't looked at.
        if model.scope != nil { model.choose(nil) }
        (model.typed, model.onlyTroubled, model.spot) = ("", false, t.id)
        model.fold("list " + t.tenant.id.uuidString, false)
    }

    private var facts: some View {
        let groups = networkID.flatMap { more?.access($0) } ?? []
        return VStack(alignment: .leading, spacing: 7) {
            fact("Firewall") {
                HStack(spacing: 4) {
                    Text(verbatim: also?.firewall == nil ? "Not read" : Wording.saseFirewall(also?.firewall)).font(.system(size: 13, weight: .medium)).foregroundStyle(Tint.text)
                    LinkButton("Show the rules") {
                        let id = tenant
                        if model.tenants.count > 1 { model.choose(id) }
                        (model.policy, model.half) = (.firewall, .policies)
                    }
                }
            }
            if !groups.isEmpty { fact("May use it") { Groups(all: groups) } }
        }
    }

    private func fact<C: View>(_ name: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(name).font(.system(size: 13)).foregroundStyle(Tint.dim).frame(width: 84, alignment: .leading).padding(.top, 3)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var titles: some View {
        TunnelColumns {
            Text("State")
        } name: { Text("Tunnel") } kind: { Text("Kind") } end: { Text("Other end") } behind: { Text("Behind it") }
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim)
            .padding(EdgeInsets(top: 7, leading: TunnelColumns<Text, Text, Text, Text, Text>.inset, bottom: 7, trailing: 18))
            .background(Tint.side, in: Rectangle())
            .accessibilityHidden(true)
    }

    @ViewBuilder private var foot: some View {
        HStack(spacing: 8) {
            if can, let id = networkID {
                LinkButton("Add a region…", size: 13) { model.open(tenant, .form(.region(id))) }
                Spacer(minLength: 8)
                Button { model.open(tenant, .delete(.network(id))) } label: {
                    Text("Delete this network…").font(.system(size: 13, weight: .medium)).foregroundStyle(Tint.red).padding(4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if !model.mayChange(tenant) {
                Text("Tunnels only reads this tenant.").font(.system(size: 13)).foregroundStyle(Tint.dim).padding(.leading, 4)
                LinkButton("Allow changes…", size: 13) {
                    let id = tenant
                    if model.tenants.count > 1 { model.choose(id) }
                    model.half = .settings
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// Who may use a network. A long list shows its first few, and opens.
private struct Groups: View {
    let all: [String]
    @State private var whole = false
    private let few = 4

    var body: some View {
        let long = all.count > few + 2
        FlowRow(spacing: 6) {
            ForEach(Array((whole || !long ? all : Array(all.prefix(few))).enumerated()), id: \.offset) { _, g in
                Text(verbatim: g).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.text).lineLimit(1)
                    .padding(.horizontal, 10).padding(.vertical, 2)
                    .overlay(Capsule(style: .circular).strokeBorder(Tint.edge))
            }
            if long {
                Button { whole.toggle() } label: {
                    Text(whole ? "Show fewer" : "+\(all.count - few) more").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.link)
                        .padding(.horizontal, 10).padding(.vertical, 2)
                        .background(Tint.blueBack, in: Capsule(style: .circular)).contentShape(Capsule(style: .circular))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(whole ? "Show fewer groups" : "Show all \(all.count) groups")
            }
        }
    }
}

/// The columns of a tunnel, which the heading has too.
private struct TunnelColumns<S: View, N: View, K: View, E: View, B: View>: View {
    /// Under a region's name.
    static var inset: CGFloat { 39 }
    @ViewBuilder let state: S
    @ViewBuilder let name: N
    @ViewBuilder let kind: K
    @ViewBuilder let end: E
    @ViewBuilder let behind: B
    init(@ViewBuilder state: () -> S, @ViewBuilder name: () -> N, @ViewBuilder kind: () -> K, @ViewBuilder end: () -> E, @ViewBuilder behind: () -> B) {
        (self.state, self.name, self.kind, self.end, self.behind) = (state(), name(), kind(), end(), behind())
    }
    var body: some View {
        HStack(spacing: 10) {
            state.frame(width: 92, alignment: .leading)
            name.frame(minWidth: 90, maxWidth: 190, alignment: .leading)
            kind.frame(width: 94, alignment: .leading)
            end.frame(width: 112, alignment: .leading)
            behind.frame(minWidth: 60, maxWidth: .infinity, alignment: .leading)
        }
        .lineLimit(1)
    }
}

/// One region on a line, and once it is opened its gateways with their tunnels.
private struct RegionPart: View {
    let spot: SASELook.Spot, region: SASEReading.Region
    let enhanced: Bool, can: Bool
    @ObservedObject private var model = SASEModel.shared
    /// The gateways without a tunnel show.
    @State private var quiet = false

    private var key: String { "region " + spot.id + " " + region.id }

    var body: some View {
        let r = region, state = Wording.saseState(r), mute = r.gateways.allSatisfy { $0.status == .unknown }
        // What has nothing to look at is folded.
        let shut = model.isShut(key, otherwise: r.tunnels.isEmpty && !state.bad)
        let idle = r.gateways.filter { $0.tunnels.isEmpty && $0.status != .failed }, busy = r.gateways.filter { !$0.tunnels.isEmpty || $0.status == .failed }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SASEFoldButton(shut: shut, name: r.name) { model.fold(key, !shut) } content: {
                    Text(verbatim: r.name).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Tint.text)
                    Text(Wording.saseRegion(r)).font(.system(size: 12.5)).foregroundStyle(Tint.dim).monospacedDigit()
                    Spacer(minLength: 8)
                    if !spot.old, !state.text.isEmpty { Word(text: state.text, colour: state.bad ? Tint.red : mute ? Tint.dim : Tint.green) }
                }
                if can, let n = r.networkID { IconMenu(glyph: .more, label: "More for \(r.name)", size: 22) { menu(n) } }
            }
            .lineLimit(1).padding(EdgeInsets(top: 7, leading: 18, bottom: 7, trailing: can ? 12 : 18))
            if !shut {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(busy) { g in
                        GatewayLine(tenant: spot.tenant.id, region: r, gateway: g, enhanced: enhanced, can: can, old: spot.old)
                        ForEach(g.tunnels) { TunnelLine(tunnel: $0, tenant: spot.tenant.id, network: can ? r.networkID : nil, gateway: g.ip, old: spot.old) }
                    }
                    ForEach(r.loose ?? []) { TunnelLine(tunnel: $0, tenant: spot.tenant.id, network: can ? r.networkID : nil, gateway: "", old: spot.old) }
                    if idle.count > 2, !busy.isEmpty {
                        SASEFoldButton(shut: !quiet, name: "the gateways without a tunnel") { quiet.toggle() } content: {
                            Text("\(idle.count) gateways without a tunnel").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                        }
                        .padding(EdgeInsets(top: 5, leading: 18, bottom: 5, trailing: 18))
                    }
                    if quiet || idle.count <= 2 || busy.isEmpty {
                        ForEach(idle) { GatewayLine(tenant: spot.tenant.id, region: r, gateway: $0, enhanced: enhanced, can: can, old: spot.old) }
                    }
                    if r.gateways.isEmpty, r.tunnels.isEmpty { Text("No gateway and no tunnel").font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.leading, 39) }
                }
                .padding(.bottom, 8)
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func menu(_ n: String) -> some View {
        let t = spot.tenant.id
        Button("New tunnel…") { model.open(t, .form(.tunnel(network: n, region: region.id, gateway: nil))) }.disabled(!enhanced && region.gateways.isEmpty)
        if enhanced { Button("Scale units…") { model.open(t, .form(.units(network: n, region: region.id))) } } else {
            Button("Add a gateway…") { model.open(t, .form(.gateway(network: n, region: region.id))) }
        }
        Divider()
        Button("Remove the region \(region.name)…", role: .destructive) { model.open(t, .delete(.region(network: n, region: region.id))) }
    }
}

/// A dot and a word.
private struct Word: View {
    let text: String, colour: Color
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(colour).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(verbatim: text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(colour)
        }
        .fixedSize()
    }
}

/// A gateway's address over its tunnels, and how it is.
private struct GatewayLine: View {
    let tenant: UUID, region: SASEReading.Region, gateway: SASEReading.Gateway
    let enhanced: Bool, can: Bool, old: Bool
    @ObservedObject private var model = SASEModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        let g = gateway
        HStack(spacing: 8) {
            Icon(.host, 14).foregroundStyle(Tint.dim)
            Text(verbatim: g.ip).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.text).monospacedDigit().textSelection(.enabled).help(g.name)
            if old { Text("Unknown").foregroundStyle(Tint.dim) } else {
                switch g.status {
                case .ok: Word(text: "OK", colour: Tint.green)
                case .unknown: Text("Not reported").foregroundStyle(Tint.dim).help("Check Point says nothing about this gateway.")
                case .failed: Word(text: failed, colour: Tint.red)
                }
            }
            if g.tunnels.isEmpty { Text("No tunnel").foregroundStyle(Tint.dim) }
            Spacer(minLength: 0)
            if can, !enhanced, let n = region.networkID {
                IconMenu(glyph: .more, label: "More for the gateway \(g.ip)", size: 22) {
                    Button("New tunnel…") { model.open(tenant, .form(.tunnel(network: n, region: region.id, gateway: g.id))) }
                    Button("Copy its address") { AppModel.shared.copy(g.ip, toast: "Copied \(g.ip)") }
                    Divider()
                    Button("Remove this gateway…", role: .destructive) { model.open(tenant, .delete(.gateway(network: n, region: region.id, gateway: g.id))) }
                }
            }
        }
        .font(.system(size: 12.5)).lineLimit(1)
        .padding(EdgeInsets(top: 3, leading: 39, bottom: 3, trailing: can ? 12 : 18))
        .accessibilityElement(children: .contain)
    }

    private var failed: String {
        guard let d = gateway.failedSince else { return "Failed" }
        return "Failed since " + (Calendar.current.isDate(d, inSameDayAs: app.now) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(date: .abbreviated, time: .omitted))
    }
}

/// A tunnel on a line, and how it is set up once it is opened.
private struct TunnelLine: View {
    let tunnel: SASEReading.Tunnel
    let tenant: UUID
    /// Its network, when it may be changed from here.
    let network: String?
    let gateway: String
    let old: Bool
    @ObservedObject private var model = SASEModel.shared
    @ObservedObject private var networks = NetworksModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var over = false

    private var look: (colour: Color, words: String) {
        if old { return (Tint.dim, "Unknown") }
        switch tunnel.status {
        case .ok?: return (Tint.green, "Up")
        case .failed?: return (Tint.red, "Down")
        case .unknown?, nil: return (Tint.dim, "Not reported")
        }
    }

    var body: some View {
        let t = tunnel, open = model.opened.contains(t.id), mine = model.network(at: t.id, of: tenant, in: networks.list)
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { model.opened.formSymmetricDifference([t.id]) } } label: { line(open) }
                .buttonStyle(.plain).help(open ? "Hide its details" : "Show its details")
                .accessibilityLabel("Tunnel \(t.name), \(look.words), \(Wording.saseTunnel(t))")
                .accessibilityHint(open ? "Hides its details" : "Shows its details")
            if let n = mine {
                HStack(spacing: 8) {
                    (Text("Your network ") + Text(verbatim: n.name).fontWeight(.semibold)).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1)
                    Toggle("Connect to \(n.name)", isOn: Binding(get: { n.isOn }, set: { networks.turnFromMenu(n, on: $0) })).toggleStyle(Switch()).disabled(networks.busy)
                    Spacer(minLength: 0)
                }
                .padding(EdgeInsets(top: 2, leading: 141, bottom: 4, trailing: 18))
            }
            if open { details.padding(EdgeInsets(top: 4, leading: 39, bottom: 8, trailing: 18)) }
        }
    }

    private func line(_ open: Bool) -> some View {
        let t = tunnel, l = look
        return TunnelColumns {
            if l.colour == Tint.dim { Text(l.words).font(.system(size: 12.5)).foregroundStyle(Tint.dim) } else { Word(text: l.words, colour: l.colour) }
        } name: {
            HStack(spacing: 5) {
                Text(verbatim: t.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text).truncationMode(.middle).help(t.name)
                Icon(.right, 11, weight: 2).foregroundStyle(Tint.dim).rotationEffect(.degrees(open ? 90 : 0))
            }
        } kind: {
            Text(verbatim: Wording.saseTunnel(.kind(t))).foregroundStyle(Tint.dim)
        } end: {
            Text(verbatim: t.end ?? "Any address").foregroundStyle(t.end == nil ? Tint.dim : Tint.text).monospacedDigit()
        } behind: {
            Text(verbatim: Wording.saseBehind(t)).foregroundStyle(Tint.dim).monospacedDigit().help(t.leads.joined(separator: "\n"))
        }
        .font(.system(size: 12.5))
        .padding(EdgeInsets(top: 5, leading: 39, bottom: 5, trailing: 18))
        .background(open || over ? Tint.well : .clear, in: Rectangle())
        .contentShape(Rectangle()).onHover { over = $0 }
    }

    private var details: some View {
        let t = tunnel
        return VStack(alignment: .leading, spacing: 6) {
            if t.status == .failed, !old {
                HStack(alignment: .top, spacing: 8) {
                    Icon(.warning, 14).foregroundStyle(Tint.red).padding(.top, 1)
                    Text(Wording.saseDown(t)).font(.system(size: 12.5)).foregroundStyle(Tint.text).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 3)
            }
            ForEach(t.facts ?? []) { f in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(f.name).foregroundStyle(Tint.dim).frame(width: 136, alignment: .leading)
                    Text(verbatim: f.value.replacingOccurrences(of: #"(\d) (?=[a-z]{1,3}\b)"#, with: "$1\u{00A0}", options: .regularExpression)).foregroundStyle(Tint.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
            if t.facts == nil { Text("They come with the next reading.").foregroundStyle(Tint.dim) }
            HStack(spacing: 6) {
                if let n = network, SASEWhat.canChange(t) { Button("Edit…") { model.open(tenant, .form(.editTunnel(network: n, tunnel: t.id))) }.buttonStyle(.pill(.soft, 26, padding: 10)) }
                if t.facts != nil {
                    Button("Copy for the router") { AppModel.shared.copy(Wording.saseCopy(t, gateway: gateway), toast: "Copied how \(t.name) is set up") }.buttonStyle(.pill(.soft, 26, padding: 10))
                        .help("Its addresses and encryption as text. The shared key is never in it.")
                }
                Spacer(minLength: 0)
                if let n = network {
                    Button { model.open(tenant, .delete(.tunnel(network: n, tunnel: t.id))) } label: {
                        Text("Delete…").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.red).padding(4).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 4)
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tint.line))
    }
}

// MARK: - The address plan

private struct AddressPlan: View {
    let look: SASELook
    @ObservedObject private var model = SASEModel.shared

    var body: some View {
        // Every tenant, so that what is free here is free everywhere.
        let can = model.shown.filter { model.mayChange($0.id) && model.more[$0.id] != nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.scope != nil { Text("This shows every tenant, so that a free range is free everywhere.").font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.horizontal, 4) }
                ForEach(look.blocks) { b in
                    SASECard(glyph: .network, title: b.title, say: "\(b.free) of \(b.cells.count) are free") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 4), spacing: 8) {
                            ForEach(b.cells) { cell($0, can) }
                        }
                        .padding(14)
                    }
                }
                others
            }
        }
    }

    @ViewBuilder private func cell(_ c: SASELook.Cell, _ can: [SASETenant]) -> some View {
        if !c.isFree {
            Button { show(c) } label: { Box(cell: c, makes: false) }.buttonStyle(.plain).help("Show what is in \(c.range)")
        } else if can.count == 1 {
            Button { model.open(can[0].id, .form(.newNetwork(c.range))) } label: { Box(cell: c, makes: true) }.buttonStyle(.plain).help("New network with \(c.range)")
        } else if !can.isEmpty {
            Menu { ForEach(can) { t in Button("New network in \(t.name)…") { model.open(t.id, .form(.newNetwork(c.range))) } } } label: { Box(cell: c, makes: true) }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).help("New network with \(c.range)")
        } else { Box(cell: c, makes: false) }
    }

    private func show(_ c: SASELook.Cell) {
        if model.scope != nil { model.choose(nil) }
        model.onlyTroubled = false
        if c.spots.count == 1, c.tunnels.isEmpty { (model.typed, model.spot) = ("", c.spots[0].id) } else { (model.typed, model.spot) = (c.range, nil) }
        for t in model.tenants { model.fold("list " + t.id.uuidString, false) }
        model.showsPlan = false
    }

    @ViewBuilder private var others: some View {
        let l = look.others, several = model.tenants.count > 1
        if !l.isEmpty {
            SASECard(glyph: .tunnel, title: "Other ranges in use", say: "\(l.count)") {
                SASETable(titles: [("Range", 150), (several ? "Network and tenant" : "Network", nil), ("Where it is", nil), ("", 54)], rows: l, acts: true) { o in
                    Text(verbatim: o.range).fontWeight(.medium).monospacedDigit().textSelection(.enabled).cell(150)
                    HStack(spacing: 8) {
                        if several { SASETile(tenant: o.spot.tenant.id, size: 20) }
                        Text(verbatim: several ? "\(o.spot.network.name), \(o.spot.tenant.name)" : o.spot.network.name).lineLimit(1)
                    }
                    .cell()
                    Text(verbatim: o.tunnel.map { "Behind the tunnel \($0)" } ?? "The network itself").foregroundStyle(Tint.dim).lineLimit(1).cell()
                    LinkButton("Show") {
                        if model.scope != nil { model.choose(nil) }
                        (model.typed, model.onlyTroubled, model.spot, model.showsPlan) = ("", false, o.spot.id, false)
                        model.fold("list " + o.spot.tenant.id.uuidString, false)
                    }
                    .padding(.vertical, -4).cell(54)
                }
            }
        }
    }

    private struct Box: View {
        let cell: SASELook.Cell
        /// A press makes a network in it.
        let makes: Bool
        @ObservedObject private var model = SASEModel.shared
        @State private var over = false

        var body: some View {
            let c = cell, shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: c.range).font(.system(size: 12.5)).foregroundStyle(Tint.dim).monospacedDigit()
                ForEach(c.spots.prefix(3)) { s in
                    HStack(spacing: 6) {
                        if model.tenants.count > 1 { SASETile(tenant: s.tenant.id, size: 18) }
                        Text(verbatim: s.network.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text)
                    }
                }
                if c.spots.count > 3 { Text("and \(c.spots.count - 3) more").font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
                if c.spots.isEmpty, let t = c.tunnels.first { Text(verbatim: "Behind \(t)" + (c.tunnels.count > 1 ? ", +\(c.tunnels.count - 1)" : "")).font(.system(size: 13)).foregroundStyle(Tint.text) }
                if c.twice { Text("Used twice").font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.amber) }
                if c.isFree { Text(makes && over ? "New network…" : "Free").font(.system(size: 13, weight: makes && over ? .medium : .regular)).foregroundStyle(makes && over ? Tint.link : Tint.dim) }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .padding(.horizontal, 11).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .background(c.isFree ? Tint.inset : Tint.card, in: shape)
            .overlay(shape.strokeBorder(c.twice ? Tint.amber : Tint.edge, style: StrokeStyle(lineWidth: c.twice ? 2 : 1, dash: c.isFree ? [4, 3] : [])))
            .contentShape(Rectangle()).onHover { over = $0 }
            .accessibilityElement(children: .combine)
        }
    }
}
