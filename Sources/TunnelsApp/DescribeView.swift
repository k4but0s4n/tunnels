import SwiftUI
import TunnelsCore

/// "Describe it", at the top of the right side of New tunnel: one sentence fills in the form. Shown once an
/// AI is connected. Nothing is sent before "Fill in".
struct DescribeBox: View {
    @ObservedObject var s: EditorState
    @ObservedObject private var ai = AIModel.shared
    @State private var sentence = ""
    /// The sentence that filled in the form.
    @State private var done: String?
    @State private var asking: AICancel?
    @State private var problem: String?
    @FocusState private var typing: Bool

    private var isDone: Bool { s.described != nil && done == sentence }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Icon(.spark, 16).foregroundStyle(Tint.link)
                Text(Wording.AI.describe).font(.system(size: 13.5, weight: .bold))
            }
            TextField("", text: $sentence, prompt: Text(Wording.AI.describeHint).foregroundColor(Tint.dim), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(isDone ? 2...4 : 3...6)
                .focused($typing)
                .disabled(asking != nil)
                .onSubmit(fill)
                .accessibilityLabel(Wording.AI.describe)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(Tint.card, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(typing ? Tint.link : Tint.edge))
                .contentShape(Rectangle())
                .onTapGesture { typing = true }
            if let a = ai.settings.accounts.first { who(a) }
            if asking != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(Wording.AI.asking).foregroundStyle(Tint.dim)
                    Spacer(minLength: 0)
                    Button("Stop", action: stop).buttonStyle(.pill())
                }
                .font(.system(size: 13))
            } else if isDone {
                HStack(spacing: 8) {
                    say(Wording.AI.describeDone)
                    Spacer(minLength: 0)
                    Button(Wording.AI.change) { done = nil; typing = true }.buttonStyle(.pill())
                }
            } else {
                Button(Wording.AI.fillIn, action: fill).buttonStyle(.pill(.primary, wide: true))
                    // Return in the sentence asks. It never saves the form.
                    .keyboardShortcut(typing ? .defaultAction : nil)
                    .disabled(sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                say(problem ?? Wording.AI.describeText, bad: problem != nil)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 12))
        .background(Tint.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Tint.link))
        .onChange(of: typing) { s.isDescribing = typing || asking != nil }
        .onDisappear(perform: stop)
    }

    private func say(_ words: String, bad: Bool = false) -> some View {
        Text(words).font(.system(size: 12)).foregroundStyle(bad ? Tint.amber : Tint.dim).fixedSize(horizontal: false, vertical: true)
    }

    /// Which AI and which model, and the others to choose from.
    @ViewBuilder private func who(_ a: AIAccount) -> some View {
        HStack(spacing: 5) {
            if ai.settings.accounts.count > 1 {
                Menu {
                    ForEach(ai.settings.accounts) { x in Button(x.name) { ai.prefer(x) } }
                } label: {
                    HStack(spacing: 3) { Text(Wording.AI.reader(a)).truncationMode(.middle); Icon(.down, 12) }.contentShape(Rectangle())
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
            } else { Text(Wording.AI.reader(a)).truncationMode(.middle) }
            if a.canPickModel {
                Spacer(minLength: 6)
                ModelMenu(account: a, small: true) { ai.use($0, for: a) }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Tint.dim)
        .lineLimit(1)
        .disabled(asking != nil)
    }

    private func fill() {
        let q = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard asking == nil, !isDone, !q.isEmpty, let a = ai.settings.accounts.first else { return }
        let cancel = AICancel()
        asking = cancel
        s.isDescribing = true
        problem = nil
        Task {
            let r = await ai.describe(q, a, cancel)
            // Stopped, or the window was closed.
            guard asking === cancel else { return }
            asking = nil
            backToSentence()
            switch r {
            case .success(let d):
                withAnimation { s.fill(fromDescription: d) }
                done = sentence
                AccessibilityNotification.Announcement(Wording.AI.describeDone).post()
            case .failure(let p): problem = Wording.AI.problem(p, a)
            }
        }
    }

    private func stop() {
        guard let a = asking else { return }
        a.cancel()
        asking = nil
        backToSentence()
    }

    /// Asking turned the sentence off, which took the focus away. A second
    /// Return must not reach "Save and start", unless another field has the
    /// focus now.
    private func backToSentence() {
        let now = NSApp.keyWindow?.firstResponder
        if now == nil || now is NSWindow {
            Task { typing = true }
        } else { s.isDescribing = false }
    }
}

/// Beside the form that a sentence filled in.
struct Understood: View {
    let draft: AIDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !draft.understood.isEmpty {
                heading(Wording.AI.understoodTitle)
                VStack(alignment: .leading, spacing: 9) { ForEach(draft.understood, id: \.self) { line(.check, Tint.green, $0) } }
            }
            if !draft.choose.isEmpty {
                if !draft.understood.isEmpty { Rule() }
                heading(Wording.AI.chooseTitle)
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(draft.choose, id: \.self) { line($0 == Wording.AI.chooseKey ? .key : .edit, Tint.amber, $0) }
                }
            }
            if let p = draft.plain {
                Rule()
                heading(Wording.AI.plainTitle)
                Text(p).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }

    private func heading(_ s: String) -> some View { Text(s).font(.system(size: 13.5, weight: .bold)).accessibilityAddTraits(.isHeader) }
    private func line(_ g: Glyph, _ c: Color, _ s: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Icon(g, 15, weight: 2.2).foregroundStyle(c)
            Text(s).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
    }
}
