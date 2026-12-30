import AppKit
import SwiftUI
import TunnelsCore

// Settings, AI: the AIs that Tunnels may ask, and the agents that use Tunnels.

struct AIPage: View {
    @ObservedObject private var ai = AIModel.shared
    @State private var agents = false
    @State private var choosing = false

    var body: some View {
        // The gaps are the mockups', one for each of the three.
        VStack(alignment: .leading, spacing: agents ? 16 : ai.settings.accounts.isEmpty ? 20 : 18) { content }
            .padding(.top, -4)
            .environment(\.aiScreen, true)
            .sheet(isPresented: $choosing) { ChooseAI(agents: { choosing = false; agents = true }, close: { choosing = false }) }
            .sheet(item: $ai.planNotice) { PlanNotice(account: $0) }
    }

    @ViewBuilder private var content: some View {
        HStack(spacing: 2) {
            half(Wording.AI.inTunnels, !agents) { agents = false }
            half(Wording.AI.agents, agents) { agents = true }
        }
        .padding(3)
        .frame(width: 446)
        .background(Tint.well, in: Capsule())
        .accessibilityElement(children: .contain)
        if agents {
            AgentSettings()
        } else if ai.settings.accounts.isEmpty {
            offer
        } else {
            connected
        }
    }

    private func half(_ s: String, _ on: Bool, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            Text(s).font(.system(size: 13, weight: .medium)).foregroundStyle(on ? Color.white : Tint.text)
                .frame(maxWidth: .infinity).frame(height: 30)
                .background(on ? Tint.blue : .clear, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Nothing connected

    @ViewBuilder private var offer: some View {
        HStack(spacing: 16) {
            Tile(.spark, 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(Wording.AI.offerTitle).font(.system(size: 16, weight: .bold))
                Text(Wording.AI.offer).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Tint.dim)
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button(Wording.AI.connect) { choosing = true }.buttonStyle(.pill(.primary))
        }
        .padding(.horizontal, 18).padding(.vertical, 20)
        .whiteCard()
        SetGroup(Wording.AI.neverTitle) {
            let rows = Wording.AI.never, icons: [Glyph] = [.lock, .shield, .pause]
            ForEach(rows.indices, id: \.self) { i in
                SetRow(rows[i].0, rows[i].1, last: i == rows.count - 1) { Icon(icons[i], 17).foregroundStyle(Tint.dim) }
            }
        }
        HStack(spacing: 8) {
            Icon(.info, 15)
            Text(Wording.AI.noService).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Tint.dim).padding(.horizontal, 4)
    }

    // MARK: Connected

    @ViewBuilder private var connected: some View {
        SetGroup(Wording.AI.yourAI) {
            ForEach(ai.settings.accounts) { a in
                TileRow(Tile(a), a.name, Wording.AI.account(a)) {
                    if a.kind == .chatgpt {
                        Button { if let u = URL(string: ChatGPTSignIn.usage) { NSWorkspace.shared.open(u) } } label: { Tag(Wording.AI.manageUsage, .open) }.buttonStyle(.pill())
                    }
                    Button("Disconnect") { ai.disconnect(a) }.buttonStyle(.pill())
                }
                if a.canPickModel {
                    let w = Wording.AI.modelFor(a)
                    SetRow(w.0, w.1) { ModelMenu(account: a) { ai.use($0, for: a) } }
                }
                let old = ai.settings.readsServers(a) && !ai.settings.readsSessions(a), w = old ? Wording.AI.readsServers : Wording.AI.readsBoth
                SetSwitch(w.0, w.1, on: Binding(get: { ai.settings.readsServers(a) }, set: { on in ai.change { $0.setReads(a, on) } }))
            }
            SetRow(Wording.AI.another.0, Wording.AI.another.1, last: true) { Button("Add…") { choosing = true }.buttonStyle(.pill()) }
        }
        SetGroup(Wording.AI.mayInclude) {
            SetSwitch(Wording.AI.showFirst.0, Wording.AI.showFirst.1, on: ai.setting(\.showFirst))
            SetSwitch(Wording.AI.replaceNames.0, Wording.AI.replaceNames.1, last: true, on: ai.setting(\.replaceNames))
        }
        SetGroup(Wording.AI.helps) {
            SetSwitch(Wording.AI.explainProblem, Wording.AI.explainWhere, on: ai.setting(\.explain))
            SetSwitch(Wording.AI.fromSentence, on: ai.setting(\.describe))
            SetSwitch(Wording.AI.terminalHelp.0, Wording.AI.terminalHelp.1, on: ai.setting(\.terminal))
            SetSwitch(Wording.AI.requestsHelp.0, Wording.AI.requestsHelp.1, last: true, on: ai.setting(\.requests))
        }
    }
}

/// A setting with a tile in front of it.
struct TileRow<Control: View>: View {
    let tile: Tile, title: String, text: String
    var last = false
    @ViewBuilder let control: Control
    init(_ tile: Tile, _ title: String, _ text: String, last: Bool = false, @ViewBuilder control: () -> Control) {
        self.tile = tile
        self.title = title
        self.text = text
        self.last = last
        self.control = control()
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                tile
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13.5, weight: .medium))
                    Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.vertical, 1.5)
                }
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) { control }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            if !last { Rule() }
        }
    }
}

// MARK: - Choosing one

private struct ChooseAI: View {
    @ObservedObject private var ai = AIModel.shared
    let agents: () -> Void
    let close: () -> Void
    @State private var step: Step = .list
    private enum Step { case list, grok(AIAccount), key, own }

    var body: some View {
        Group {
            switch step {
            case .list: list
            case .grok(let a): GrokPlan(account: a, close: end)
            case .key: AddKey(close: end)
            case .own: AddKey(own: true, close: end)
            }
        }
        .onAppear { ai.connectProblem = nil }
    }

    private func end() { ai.stopConnecting(); close() }

    private var list: some View {
        ModalCard(title: Wording.AI.connectTitle, width: 620, close: end) {
            VStack(spacing: 0) {
                option(Tile("Ch", 36), "ChatGPT", Wording.AI.chatgpt, Wording.AI.noExtra) {
                    if ai.connecting == .chatgpt {
                        ProgressView().controlSize(.small)
                        Button("Stop") { ai.stopConnecting() }.buttonStyle(.pill())
                    } else {
                        Button(Wording.AI.continueWithChatGPT) { ai.continueWithChatGPT(done: close) }.buttonStyle(.pill(.primary))
                    }
                }
                Rule()
                option(Tile("Gr", 36), "Grok", Wording.AI.grok, Wording.AI.noExtra) {
                    Button("Set up…") { ai.findGrok { step = .grok($0) } }.buttonStyle(.pill())
                }
                Rule()
                option(Tile(.laptop, 36), Wording.AI.here, Wording.AI.local, Wording.AI.free) {
                    Button("Use") { ai.lookForLocal { if let a = $0 { ai.use(a); close() } } }.buttonStyle(.pill())
                }
                Rule()
                option(Tile(.host, 36), Wording.AI.own, Wording.AI.ownText, Wording.AI.free) { Button("Add…") { step = .own }.buttonStyle(.pill()) }
                Rule()
                option(Tile(.key, 36), "API key", Wording.AI.key, Wording.AI.paid) { Button("Add a key…") { step = .key }.buttonStyle(.pill()) }
            }
            .disabled(ai.connecting != nil && ai.connecting != .chatgpt)
            .whiteCard()
            if ai.connecting == .chatgpt {
                InfoNote(.info, Wording.AI.waitingForBrowser)
            } else if let p = ai.connectProblem {
                InfoNote(.warning, p, amber: true)
            } else {
                InfoNote(.info, Wording.AI.otherPlans)
            }
        } foot: {
            LinkButton(Wording.AI.setThatUp, size: 13) { ai.stopConnecting(); agents() }
            Spacer()
            Button("Cancel", action: end).buttonStyle(.pill())
        }
    }

    private func option<C: View>(_ tile: Tile, _ name: String, _ text: String, _ cost: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 13) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(name).font(.system(size: 14, weight: .semibold))
                    Text(cost).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(cost == Wording.AI.paid ? Tint.dim : Tint.green)
                }
                Text(text).font(.system(size: 12.5)).lineSpacing(2).foregroundStyle(Tint.dim)
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
    }
}

/// A coloured line with an icon, in a sheet.
struct InfoNote: View {
    let glyph: Glyph, text: String, amber: Bool
    init(_ g: Glyph, _ t: String, amber: Bool = false) { glyph = g; text = t; self.amber = amber }
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(glyph, 16, weight: 2).foregroundStyle(amber ? Tint.amber : Tint.blueText).padding(.top, 2)
            Text(text).font(.system(size: 13)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 13).padding(.vertical, 11)
        .background(amber ? Tint.amberBack : Tint.blueBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Facts on a grey ground, in a sheet.
struct FactWell: View {
    let rows: [(String, String)]
    init(_ rows: [(String, String)]) { self.rows = rows }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { ForEach(rows.indices, id: \.self) { Fact(rows[$0].0, rows[$0].1, lines: 2) } }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Shown once, after the first sign-in.
private struct PlanNotice: View {
    let account: AIAccount
    @ObservedObject private var ai = AIModel.shared
    var body: some View {
        ModalCard(title: Wording.AI.planTitle, width: 460, close: done) {
            Text(Wording.AI.plan).font(.system(size: 13.5)).lineSpacing(3.5).fixedSize(horizontal: false, vertical: true)
            FactWell([("Signed in as", account.email ?? "Your ChatGPT account"), ("Sign-in kept", Wording.AI.kept), ("Can read", Wording.AI.canRead)])
        } foot: {
            LinkButton(Wording.AI.manageUsage, size: 13) { if let u = URL(string: ChatGPTSignIn.usage) { NSWorkspace.shared.open(u) } }
            Spacer()
            Button("Got it", action: done).buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
        }
    }
    private func done() { ai.change { $0.sawPlanNotice = true }; ai.planNotice = nil }
}

/// What it means to use Grok this way, before it is connected.
private struct GrokPlan: View {
    let account: AIAccount
    let close: () -> Void
    var body: some View {
        ModalCard(title: Wording.AI.grokTitle, width: 460, close: close) {
            Text(Wording.AI.grokPlan).font(.system(size: 13.5)).lineSpacing(3.5).fixedSize(horizontal: false, vertical: true)
            FactWell([("Signed in as", account.email ?? "Your Grok account"), ("Can do", Wording.AI.grokCanDo), ("Keeps", Wording.AI.grokCopy)])
        } foot: {
            Spacer()
            Button("Cancel", action: close).buttonStyle(.pill())
            Button("Connect") { AIModel.shared.use(account); close() }.buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
        }
    }
}

/// An API key, or the address of a server of your own, with or without a key.
private struct AddKey: View {
    var own = false
    let close: () -> Void
    @State private var provider = AIAccount.Provider.claude
    @State private var key = ""
    @State private var address = ""
    @State private var models: [AIEngine.Model] = []
    @State private var model = ""
    @State private var problem: String?
    @State private var busy = false

    private var account: AIAccount {
        let a = AIAccount(kind: .key, provider: own ? .compatible : provider, address: own ? AIAccount.address(address) : nil)
        return models.first { $0.id == model }.map(a.with) ?? a
    }
    private var clean: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ModalCard(title: own ? Wording.AI.own : "Add an API key", width: 460, close: close) {
            VStack(alignment: .leading, spacing: 10) {
                if own {
                    line("Address") { TextField("", text: $address, prompt: Text(Wording.AI.ownHint)).textFieldStyle(.roundedBorder).accessibilityLabel("Address").onSubmit(next) }
                } else {
                    line("Provider") {
                        PickMenu(provider.name) { ForEach(AIAccount.Provider.allCases.filter { $0 != .compatible }, id: \.self) { p in Button(p.name) { provider = p } } }
                    }
                }
                line("API key") { SecureField("", text: $key, prompt: own ? Text("Optional") : nil).textFieldStyle(.roundedBorder).accessibilityLabel("API key").onSubmit(next) }
                if !models.isEmpty {
                    line("Model") {
                        PickMenu(models.first { $0.id == model }?.name ?? model, shrinks: true) { ForEach(models) { m in Button(m.name) { model = m.id } } }
                    }
                }
            }
            if let problem { InfoNote(.warning, problem, amber: true) } else if own, account.isReadable { InfoNote(.info, Wording.AI.ownReadable, amber: true) } else { InfoNote(.lock, own ? Wording.AI.ownNote : Wording.AI.keyNote) }
        } foot: {
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button("Cancel", action: close).buttonStyle(.pill())
            Button(models.isEmpty ? (own ? "Check the server" : "Check the key") : "Connect", action: next).buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
                .disabled(busy || (own ? address.isEmpty : clean.isEmpty))
        }
        .onChange(of: provider) { reset() }
        .onChange(of: key) { reset() }
        .onChange(of: address) { reset() }
    }

    private func reset() { models = []; model = ""; problem = nil }

    private func line<C: View>(_ name: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 13)).foregroundStyle(Tint.dim).frame(width: 80, alignment: .leading)
            c().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The list of its models shows that the key works, and costs nothing.
    private func next() {
        guard !busy else { return }
        if !models.isEmpty {
            problem = AIModel.shared.add(account, key: clean)
            if problem == nil { close() }
            return
        }
        if own, let p = AIAccount.problem(address: account.address ?? "") { problem = p; return }
        busy = true
        problem = nil
        let a = account, k = clean
        Task {
            let r = await AIModel.shared.models(a, key: k)
            busy = false
            guard a.provider == account.provider, a.address == account.address, k == clean else { return }
            switch r {
            case .success(let m) where !m.isEmpty: models = m; model = m[0].id
            case .success: problem = Wording.AI.problem(.noModel, a)
            case .failure(.signInAgain): problem = Wording.AI.keyRefused(a.name)
            case .failure(let p): problem = Wording.AI.problem(p, a)
            }
        }
    }
}
