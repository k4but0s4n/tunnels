import AppKit
import SwiftUI
import TunnelsCore

// The Web apps part of the Keys page: consoles such as Kibana, whether what
// the browser sends them is encrypted with a post-quantum method, and what
// helps when it isn't.

extension KeyServersModel {
    var webRows: [WebRow] { WebRow.all(tunnels: AppModel.shared.tunnels, apps: book.apps, book) }
    /// Proxmox and ESXi servers that Tunnels watches, and aren't listed yet.
    var webSuggestions: [WebApp] {
        let have = Set(book.apps.map(\.id))
        return ProxmoxModel.shared.servers.map { WebApp(name: $0.name, host: $0.host, port: $0.port) }.filter { !have.contains($0.id) }
    }
}

struct WebAppsPage: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = KeyServersModel.shared
    @ObservedObject private var proxmox = ProxmoxModel.shared

    private static let columns: [(name: String, share: CGFloat)] = [("Web app", 34), ("Encryption now", 30), ("Best next step", 36)]

    private var subtitle: String {
        let all = model.webRows, n = all.filter { Wording.webEncryption($0, model.book).wrong }.count
        return all.isEmpty ? "" : n == 0 ? Wording.count(all.count, "web app") : "\(n) of \(Wording.count(all.count, "web app")) \(n == 1 ? "needs" : "need") a look"
    }

    private var note: String {
        let start = "One connection to each app, without signing in. "
        guard let last = model.book.web.values.map(\.at).max() else { return model.webRows.isEmpty ? "" : start + "Those behind a tunnel are as safe as the tunnel." }
        return start + "Last checked \(last.formatted(.relative(presentation: .named)))."
    }

    var body: some View {
        let rows = model.webRows
        VStack(spacing: 0) {
            PageBar("Keys", subtitle) {
                KeyTabs()
                Button { model.sheet = .web } label: { Tag("Add a web app", .plus) }.buttonStyle(.pill(model.book.apps.isEmpty ? .primary : .soft, 32))
                if !model.book.apps.isEmpty {
                    Button(model.webChecking.isEmpty ? "Check web apps" : "Checking\u{2026}") { model.check(web: model.book.apps) }.buttonStyle(.pill(.primary, 32)).disabled(!model.webChecking.isEmpty)
                }
            }
            PageBody(note: note) {
                if rows.isEmpty {
                    Note("Add a web console that you open without a tunnel, such as Kibana or Proxmox. Tunnels tells you how your browser\u{2019}s traffic to it is encrypted.").padding(.horizontal, 4)
                } else {
                    TableCard(columns: Self.columns) { ForEach(rows) { r in row(r) } }
                }
                if !model.webSuggestions.isEmpty {
                    GroupTitle(title: "From your servers", text: "")
                    ForEach(model.webSuggestions) { a in
                        HStack(spacing: 11) {
                            InfoDot(glyph: .host, kind: .blue, size: 28)
                            TwoLines(a.name, "\(a.host), port \(a.port)", size: 13.5)
                            Button("Add") { model.add(web: a) }.buttonStyle(.pill(.soft, 28))
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10).whiteCard()
                    }
                }
            } details: {
                if let r = rows.first(where: { $0.id == model.webSelected }) ?? rows.first { WebDetails(row: r) }
            }
        }
        .onReceive(app.$tunnels) { _ in DispatchQueue.main.async { model.look() } }
    }

    private func row(_ r: WebRow) -> some View {
        let w = Wording.webEncryption(r, model.book), id: String? = { if case .direct(let a) = r.way { return a.id }; return nil }()
        let on = r.id == (model.webSelected ?? model.webRows.first?.id)
        return TableRow(shares: Self.columns.map(\.share), selected: on, action: { model.webSelected = r.id }) {
            TwoLines(r.name, r.place, size: 13.5)
            VStack(alignment: .leading, spacing: 1) {
                if let id, model.webChecking.contains(id) {
                    Text("Checking").foregroundStyle(Tint.dim)
                } else if let id, let p = model.webProblems[id] {
                    Text("Couldn\u{2019}t check").fontWeight(.semibold).foregroundStyle(Tint.amber)
                    Text(p).font(.system(size: 12.5)).foregroundStyle(Tint.dim).help(p)
                } else {
                    Text(w.title).fontWeight(.semibold).foregroundStyle(w.text == "HTTP" ? Tint.red : w.wrong ? Tint.amber : w.title == "Post-quantum" ? Tint.green : Tint.dim)
                    if !w.text.isEmpty { Text(w.text).font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
                }
            }
            .font(.system(size: 13)).lineLimit(2)
            Text(next(r, w.wrong)).font(.system(size: 13, weight: w.wrong ? .semibold : .regular)).foregroundStyle(w.wrong ? Tint.text : Tint.dim).lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    private func next(_ r: WebRow, _ wrong: Bool) -> String {
        switch r.way {
        case .direct(let a): return wrong ? "Open it through a tunnel" : model.book.web[a.id] == nil ? "Check it" : "Nothing to do"
        case .tunnel(_, let e): return wrong ? "Update the tunnel\u{2019}s server" : e == nil ? "Check its server" : "Nothing to do"
        }
    }
}

private struct WebDetails: View {
    let row: WebRow
    @ObservedObject private var model = KeyServersModel.shared

    var body: some View {
        let w = Wording.webEncryption(row, model.book)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    InfoDot(glyph: .share, kind: w.text == "HTTP" ? .bad : w.wrong ? .warn : .blue, size: 32)
                    TwoLines(row.name, w.title == "Classical" ? "Classical encryption" : w.title, size: 16)
                }
                switch row.way {
                case .direct(let a): direct(a, w.wrong)
                case .tunnel(let id, let e): tunnel(id, e)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .detailsPanel()
    }

    @ViewBuilder private func direct(_ a: WebApp, _ wrong: Bool) -> some View {
        let found = model.book.web[a.id]?.found
        if wrong {
            InfoBox(kind: found == WebEncryption.none ? .bad : .warn) {
                Text("Protect it without changing it").font(.system(size: 13.5, weight: .semibold))
                Note("Open \(row.name) through a tunnel to a server near it. Your browser\u{2019}s traffic then travels inside post-quantum SSH.", color: Tint.text)
                Button("Make the tunnel\u{2026}") { model.makeTunnel(a) }.buttonStyle(.pill(.primary, 30))
            }
            Text("Other ways").font(.system(size: 13, weight: .semibold))
            if a.port == 5601 { TwoLines("Update Kibana to 9.6", "Then it does this with a recent browser", size: 13) }
            if a.port == 8006 { TwoLines("Keep Proxmox up to date", "Its OpenSSL needs version 3.5", size: 13) }
            TwoLines("Put a proxy in front", "Caddy 2.10, or nginx with OpenSSL 3.5", size: 13)
            Rule()
        } else if found?.isPostQuantum == true {
            Note("A recent browser encrypts with \(found?.method ?? "") here. An old one still gets a classical method.")
        }
        Text("What Tunnels can\u{2019}t see").font(.system(size: 13, weight: .semibold))
        Note(a.port == 5601 || a.port == 9200 ? "How Kibana talks to Elasticsearch, and how your servers send their logs. Check those in Elastic." : "How it talks to other machines behind it, such as its database.")
        HStack(spacing: 8) {
            Button("Check again") { model.check(web: [a]) }.buttonStyle(.pill(.soft, 30)).disabled(model.webChecking.contains(a.id))
            Button("Remove") { model.remove(web: a) }.buttonStyle(.pill(.soft, 30)).help("Takes it off this list. Nothing changes at the app")
        }
    }

    @ViewBuilder private func tunnel(_ id: UUID, _ e: KeyExchange?) -> some View {
        let t = AppModel.shared.tunnels.first { $0.id == id }
        switch e {
        case .standard?, .other?: Note("What your browser sends travels inside the tunnel \u{201C}\(t?.name ?? "")\u{201D}, which encrypts with a post-quantum method.")
        case .classical?: Note("It travels inside the tunnel \u{201C}\(t?.name ?? "")\u{201D}, and that tunnel\u{2019}s server uses old encryption. Look under Servers for what helps.")
        case nil: Note("It travels inside the tunnel \u{201C}\(t?.name ?? "")\u{201D}. Check that tunnel\u{2019}s server to see how it encrypts.")
        }
        if e?.isPostQuantum != true { Button("Open Servers") { model.tab = .servers }.buttonStyle(.pill(.soft, 30)) }
        Text("What Tunnels can\u{2019}t see").font(.system(size: 13, weight: .semibold))
        Note("How the app talks to other machines behind it, and the part from the tunnel\u{2019}s server to the app when they are two machines.")
    }
}

struct AddWebSheet: View {
    @ObservedObject private var model = KeyServersModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    var body: some View {
        let a = WebApp(address: address, name: name)
        SheetFrame(title: "Add a web app", width: 460, saysProblem: false) {
            Note("A console that you open in your browser. Tunnels connects to it once, without signing in, to see how it encrypts.", size: 13)
            TextField("Address, such as https://192.0.2.30:5601", text: $address).textFieldStyle(.roundedBorder).accessibilityLabel("Address")
            TextField(a?.name ?? "Name", text: $name).textFieldStyle(.roundedBorder).accessibilityLabel("Name")
        } foot: {
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Add and check") { if let a { model.add(web: a); dismiss() } }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction).disabled(a == nil)
        }
    }
}
