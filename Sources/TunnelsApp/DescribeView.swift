import SwiftUI
import TunnelsCore

/// "Describe it", at the top of the right side of New tunnel and of Share a
/// port: one sentence fills in the form. Shown once an AI is connected.
/// Nothing is sent before "Fill in".
struct DescribeBox: View {
    var hint = Wording.AI.describeHint
    var words = Wording.AI.describeText
    var after = Wording.AI.describeDone
    /// The form still has what a sentence filled in.
    let filled: Bool
    /// The sentence is being typed: Return belongs to it.
    @Binding var isDescribing: Bool
    /// What fills in the form, once there is an answer.
    let ask: (String, AIAccount, AICancel) async -> Result<() -> Void, AIProblem>
    @ObservedObject private var ai = AIModel.shared
    @State private var sentence = ""
    /// The sentence that filled in the form.
    @State private var done: String?
    @State private var asking: AICancel?
    @State private var problem: String?
    @FocusState private var typing: Bool

    private var isDone: Bool { filled && done == sentence }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Icon(.spark, 16).foregroundStyle(Tint.link)
                Text(Wording.AI.describe).font(.system(size: 13.5, weight: .bold))
            }
            TextField("", text: $sentence, prompt: Text(hint).foregroundColor(Tint.dim), axis: .vertical)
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
                    say(after)
                    Spacer(minLength: 0)
                    Button(Wording.AI.change) { done = nil; typing = true }.buttonStyle(.pill())
                }
            } else {
                Button(Wording.AI.fillIn, action: fill).buttonStyle(.pill(.primary, wide: true))
                    // Return in the sentence asks. It never saves the form.
                    .keyboardShortcut(typing ? .defaultAction : nil)
                    .disabled(sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                say(problem ?? words, bad: problem != nil)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 12))
        .background(Tint.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Tint.link))
        .onChange(of: typing) { isDescribing = typing || asking != nil }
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
        isDescribing = true
        problem = nil
        Task {
            let r = await ask(q, a, cancel)
            // Stopped, or the window was closed.
            guard asking === cancel else { return }
            asking = nil
            backToSentence()
            switch r {
            case .success(let fill):
                withAnimation { fill() }
                done = sentence
                AccessibilityNotification.Announcement(after).post()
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
        } else { isDescribing = false }
    }
}

/// "Filled in", or "Your choice", beside a field.
struct FilledMark: View {
    let filled: Bool
    var choose = false
    var body: some View {
        HStack(spacing: 4) {
            if filled {
                Icon(.spark, 12)
                Text(Wording.AI.filledIn)
            } else if choose { Text(Wording.AI.yourChoice) }
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(filled ? Tint.blueText : Tint.amber)
        .lineLimit(1).fixedSize()
    }
}

/// Beside the form that a sentence filled in.
struct Understood: View {
    let understood: [String], choose: [String]
    var plain: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !understood.isEmpty {
                heading(Wording.AI.understoodTitle)
                VStack(alignment: .leading, spacing: 9) { ForEach(understood, id: \.self) { line(.check, Tint.green, $0) } }
            }
            if !choose.isEmpty {
                if !understood.isEmpty { Rule() }
                heading(Wording.AI.chooseTitle)
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(choose, id: \.self) { line($0 == Wording.AI.chooseKey ? .key : .edit, Tint.amber, $0) }
                }
            }
            if let p = plain {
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
