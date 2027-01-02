import SwiftUI
import TunnelsCore

// Web consoles that no tunnel leads to, such as Kibana, under the tunnels:
// whether what the browser sends them is encrypted, and a tunnel for those
// where it isn't.

extension KeyServersModel {
    var looseWeb: [WebApp] { WebApp.withoutTunnel(book.apps, tunnels: AppModel.shared.tunnels, book) }
    /// Proxmox and ESXi servers that Tunnels watches, and aren't listed yet.
    var webSuggestions: [WebApp] {
        let have = Set(book.apps.map(\.id))
        return ProxmoxModel.shared.servers.map { WebApp(name: $0.name, host: $0.host, port: $0.port) }.filter { !have.contains($0.id) }
    }
}

struct WebConsoles: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = KeyServersModel.shared

    var body: some View {
        let all = model.looseWeb
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                GroupTitle(title: "Without a tunnel", text: Wording.count(all.count, "web console"))
                ForEach(all) { WebConsoleCard(console: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct WebConsoleCard: View {
    let console: WebApp
    @ObservedObject private var model = KeyServersModel.shared
    @State private var more = false

    var body: some View {
        let a = console, w = Wording.webEncryption(model.book.web[a.id]), plain = model.book.web[a.id]?.found == WebEncryption.none
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 11) { who(a, w, plain); Spacer(minLength: 16); found(a, w, plain, .trailing); make(a, w.wrong); buttons(a) }
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 11) { who(a, w, plain); Spacer(minLength: 8); buttons(a) }
                HStack(spacing: 11) { found(a, w, plain, .leading); Spacer(minLength: 8); make(a, w.wrong) }.padding(.leading, 39)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10).whiteCard()
    }

    @ViewBuilder private func who(_ a: WebApp, _ w: (title: String, text: String, wrong: Bool), _ plain: Bool) -> some View {
        InfoDot(glyph: .share, kind: plain ? .bad : w.wrong ? .warn : w.title == "Post-quantum" ? .ok : .blue, size: 28)
        TwoLines(a.name, "\(a.host), port \(a.port)", size: 13.5)
    }

    private func found(_ a: WebApp, _ w: (title: String, text: String, wrong: Bool), _ plain: Bool, _ side: HorizontalAlignment) -> some View {
        VStack(alignment: side, spacing: 1) {
            if model.webChecking.contains(a.id) {
                Text("Checking\u{2026}").foregroundStyle(Tint.dim)
            } else if let p = model.webProblems[a.id] {
                Text("Couldn\u{2019}t check").fontWeight(.semibold).foregroundStyle(Tint.amber)
                Text(p).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            } else {
                Text(w.title).fontWeight(.semibold).foregroundStyle(plain ? Tint.red : w.wrong ? Tint.amber : w.title == "Post-quantum" ? Tint.green : Tint.dim)
                if !w.text.isEmpty { Text(w.text).font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
            }
        }
        .font(.system(size: 13)).lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func make(_ a: WebApp, _ wrong: Bool) -> some View {
        if wrong {
            Button("Make the tunnel\u{2026}") { model.makeTunnel(a) }.buttonStyle(.pill(.primary, 30)).fixedSize()
                .help("Your browser\u{2019}s traffic then travels inside post-quantum SSH")
        }
    }

    @ViewBuilder private func buttons(_ a: WebApp) -> some View {
        Button { more.toggle() } label: { Icon(.info, 15) }.buttonStyle(.round(.ghost, 28))
            .help("What this means").accessibilityLabel("About \(a.name)")
            .popover(isPresented: $more, arrowEdge: .bottom) { WebConsoleFacts(console: a).padding(16).frame(width: 340) }
        IconMenu(glyph: .more, label: "More for \(a.name)", size: 28) {
            Button("Check again") { model.check(web: [a]) }.disabled(model.webChecking.contains(a.id))
            Button("Remove from this list") { model.remove(web: a) }
        }
    }
}

/// What was found, what helps, and what a check can't see.
private struct WebConsoleFacts: View {
    let console: WebApp
    @ObservedObject private var model = KeyServersModel.shared

    var body: some View {
        let a = console, found = model.book.web[a.id]?.found, w = Wording.webEncryption(model.book.web[a.id])
        VStack(alignment: .leading, spacing: 12) {
            if found == WebEncryption.none {
                Note("Your browser opens it without encryption. Anyone on the network in between can read what you type there, also your password.", color: Tint.text)
            } else if w.wrong {
                Note("It is encrypted, but someone who records the traffic today may read it later with a quantum computer.", color: Tint.text)
            } else if found?.isPostQuantum == true {
                Note("A recent browser encrypts with \(found?.method ?? "") here. An old one still gets a classical method.", color: Tint.text)
            }
            if w.wrong {
                TwoLines("Make a tunnel", "To its own machine, or to one near it", size: 13)
                if a.port == 5601 {
                    if found == WebEncryption.none { TwoLines("Or turn on HTTPS in Kibana", "Post-quantum from Kibana 9.6 on", size: 13) } else { TwoLines("Or update Kibana to 9.6", "Then it does this with a recent browser", size: 13) }
                }
                if a.port == 8006 { TwoLines("Or keep Proxmox up to date", "Its OpenSSL needs version 3.5", size: 13) }
                TwoLines("Or put an HTTPS proxy in front", "Caddy 2.10, or nginx with OpenSSL 3.5", size: 13)
            }
            Rule()
            Note(a.port == 5601 || a.port == 9200 ? "Tunnels can\u{2019}t see how Kibana talks to Elasticsearch, or how your servers send their logs. Check those in Elastic."
                : "Tunnels can\u{2019}t see how it talks to other machines behind it, such as its database.")
            if let at = model.book.web[a.id]?.at { Note("Checked \(at.formatted(.relative(presentation: .named))), with one connection and without signing in.") }
        }
    }
}

struct AddWebSheet: View {
    @ObservedObject private var model = KeyServersModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    var body: some View {
        let a = WebApp(address: address, name: name), led = a.map { x in WebApp.withoutTunnel([x], tunnels: AppModel.shared.tunnels, model.book).isEmpty } == true
        SheetFrame(title: "Check a web console", width: 460, saysProblem: false) {
            Note("A console that you open in your browser. Tunnels connects to it once, without signing in, to see how it encrypts.", size: 13)
            TextField(text: $address, prompt: Text(verbatim: "Address, such as https://192.0.2.30:5601")) { Text("Address") }.textFieldStyle(.roundedBorder).accessibilityLabel("Address")
            TextField(a?.name ?? "Name", text: $name).textFieldStyle(.roundedBorder).accessibilityLabel("Name")
            if led { Note("You already have a tunnel to it.", size: 13, color: Tint.text) }
            if !model.webSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("From your servers").font(.system(size: 13, weight: .semibold))
                    ForEach(model.webSuggestions.prefix(4)) { s in
                        HStack {
                            TwoLines(s.name, "\(s.host), port \(s.port)", size: 13)
                            Spacer()
                            Button("Check") { model.add(web: s); dismiss() }.buttonStyle(.pill(.soft, 28))
                        }
                    }
                }
            }
        } foot: {
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Check") { if let a { model.add(web: a); dismiss() } }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction).disabled(a == nil || led)
        }
    }
}
