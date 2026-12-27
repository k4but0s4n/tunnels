import AppKit
import SwiftUI
import TunnelsCore

/// "Explain this" for a pairing that failed, in the sheet it failed in: what
/// is sent, then the answer. The invitation is in neither.
struct PairingExplained: View {
    @ObservedObject private var ai = AIModel.shared
    @State var draft: AIModel.Draft
    let close: () -> Void
    /// Back to the form.
    let tryAgain: () -> Void
    @State private var editing = false
    @State private var asksMore = false
    @State private var question = ""
    /// It was sent, or needs no look first.
    @State private var sent = false

    private var id: UUID { draft.tunnel.id }
    private var talk: AIModel.Talk? { sent ? ai.talks[id] : nil }
    private var busy: Bool { if case .asking? = talk?.state { return true }; return false }

    var body: some View {
        SheetFrame(title: "Let another computer use this one", width: 540, saysProblem: false) {
            // As high as what it says, up to what fits on the screen.
            ScrollViewReader { at in
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) { if let k = talk { answer(k) } else { preview } }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: asksMore) { _, on in if on { DispatchQueue.main.async { at.scrollTo("ask", anchor: .bottom) } } }
                // The new question at the top, with the room under it for its answer.
                .onChange(of: busy) { _, b in if !b, let n = talk?.more.count, n > 0 { DispatchQueue.main.async { at.scrollTo(n - 1, anchor: .top) } } }
            }
            .frame(maxHeight: min(560, max(200, (NSScreen.main?.visibleFrame.height ?? 800) - 240))).fixedSize(horizontal: false, vertical: true)
        } foot: {
            if let k = talk { foot(k) } else { sendFoot }
        }
        .foregroundStyle(Tint.text)
        .tint(Tint.blue)
        .environment(\.aiScreen, true)
        .onAppear { if !ai.settings.showsFirst(draft.account) { send() } }
        .onDisappear { ai.close(id) }
    }

    private func send() {
        ai.prefer(draft.account)
        ai.start(id, draft.report, draft.account)
        sent = true
    }

    /// Another AI or model. One that sends it somewhere else shows it first.
    private func again(_ a: AIAccount) {
        let first = ai.settings.showsAgain(draft.account, a)
        draft.account = a
        asksMore = false
        if first { ai.close(id); sent = false } else { send() }
    }

    private func words(_ s: String) -> some View {
        Text(s).font(.system(size: 13)).lineSpacing(3.5).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
    private func lock(_ s: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Icon(.lock, 14)
            Text(s).font(.system(size: 12.5)).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Tint.dim)
    }

    // MARK: What is sent

    @ViewBuilder private var preview: some View {
        let a = draft.account, shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Text(a.isLocal ? Wording.AI.askTitle(a) : Wording.AI.sendTitle(a.name)).font(.system(size: 15, weight: .bold))
        words(a.isLocal ? Wording.AI.askText : Wording.AI.sendText(names: ai.settings.replaceNames)).foregroundStyle(Tint.dim)
        if editing {
            TextEditor(text: $draft.report.text).font(.system(size: 12, weight: .medium, design: .monospaced)).lineSpacing(3)
                .scrollContentBackground(.hidden).padding(8).frame(height: 220)
                .background(Tint.card, in: shape).overlay(shape.strokeBorder(Tint.line)).accessibilityLabel("What is sent")
        } else { CodeBox(text: draft.report.text, wide: true) }
        HStack {
            lock(Wording.AI.sendNever)
            Spacer(minLength: 8)
            if !editing { LinkButton(Wording.AI.editText, size: 13) { editing = true } }
        }
    }

    @ViewBuilder private var sendFoot: some View {
        let a = draft.account
        if ai.settings.accounts.count > 1 {
            PickMenu(a.name) { ForEach(ai.settings.accounts) { x in Button(x.name) { draft.account = x } } }
        }
        if a.canPickModel { ModelMenu(account: a) { draft.account = a.with($0) } }
        Spacer(minLength: 8)
        Button("Cancel", action: tryAgain).buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
        Button(action: send) { Tag(a.isLocal ? "Ask" : "Send", .up) }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
            .disabled(draft.report.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    // MARK: The answer

    private func title(_ k: AIModel.Talk) -> String {
        if let a = k.answer { return a.title }
        if case .problem(let p) = k.state { return Wording.AI.title(p) }
        return Wording.AI.asking
    }

    @ViewBuilder private func answer(_ k: AIModel.Talk) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Tile(.spark, 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(title(k)).font(.system(size: 15, weight: .bold)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text(Wording.AI.pairingWith(draft.tunnel.host) + " · " + (k.answer == nil ? k.account.name : "just now")).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
        }
        if let a = k.answer {
            words(a.cause)
            if let e = a.evidence { CodeBox(text: e, wide: true) }
            steps(a.steps)
            ForEach(k.more.indices, id: \.self) { i in
                words(k.more[i].question).padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Tint.blueBack, in: UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12, bottomTrailingRadius: 4, topTrailingRadius: 12))
                    .padding(.leading, 46).frame(maxWidth: .infinity, alignment: .trailing)
                if let m = k.more[i].answer { words(m.cause); steps(m.steps) }
            }
        }
        if case .problem(let p) = k.state { words(Wording.AI.problem(p, k.account)) }
        if busy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(Wording.AI.asking).font(.system(size: 13)).foregroundStyle(Tint.dim)
                LinkButton("Stop") {
                    ai.stop(id)
                    if ai.talks[id] == nil { tryAgain() }
                }
            }
        }
        if asksMore, k.answer != nil {
            AskField(hint: Wording.AI.followUp, text: $question, busy: busy) { ai.followUp(id, question); question = "" }.id("ask")
        }
        if k.answer != nil { lock(Wording.AI.pairingNote) }
        if !busy {
            UsageLine(account: k.account, link: k.account.kind == .chatgpt, title: Wording.AI.askAgainWith, other: again) { m in
                ai.use(m, for: k.account)
                again(k.account.with(m))
            }
        }
    }

    private func steps(_ list: [AIAnswer.Step]) -> some View {
        ForEach(list) { s in
            HStack(alignment: .top, spacing: 10) {
                Text("\(s.id)").font(.system(size: 11.5, weight: .bold)).foregroundStyle(Tint.blueText).frame(width: 20, height: 20).background(Tint.blueBack, in: Circle())
                words(s.text).padding(.top, 1)
            }
        }
    }

    @ViewBuilder private func foot(_ k: AIModel.Talk) -> some View {
        if k.answer != nil, !asksMore { LinkButton(Wording.AI.followUpLink, size: 13) { asksMore = true } }
        Spacer(minLength: 8)
        Button("Close", action: close).buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
        // With no answer, the same question again; with one, the pairing.
        Button { if k.answer == nil { send() } else { tryAgain() } } label: { Tag("Try again", .retry) }.buttonStyle(.pill(.primary, 32)).disabled(busy)
    }
}
