import SwiftUI
import TunnelsCore

/// "Describe it" in New tunnel: one sentence fills in the form. Shown once an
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
                Spacer(minLength: 8)
                if let a = ai.settings.accounts.first { who(a) }
            }
            HStack(spacing: 8) {
                TextField("", text: $sentence, prompt: Text(Wording.AI.describeHint))
                    .textFieldStyle(.roundedBorder)
                    .focused($typing)
                    .disabled(asking != nil)
                    .onSubmit(fill)
                    .accessibilityLabel(Wording.AI.describe)
                if asking != nil {
                    ProgressView().controlSize(.small)
                    Button("Stop", action: stop).buttonStyle(.pill())
                } else if isDone {
                    Button(Wording.AI.change) { done = nil; typing = true }.buttonStyle(.pill())
                } else {
                    Button(Wording.AI.fillIn, action: fill).buttonStyle(.pill(.primary))
                        .disabled(sentence.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Text(problem ?? (isDone ? Wording.AI.describeDone : Wording.AI.describeText))
                .font(.system(size: 12.5))
                .foregroundStyle(problem == nil ? Tint.dim : Tint.amber)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 12))
        .background(Tint.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Tint.link))
        .onDisappear(perform: stop)
    }

    /// Which AI and which model, and the others to choose from.
    @ViewBuilder private func who(_ a: AIAccount) -> some View {
        HStack(spacing: 5) {
            if ai.settings.accounts.count > 1 {
                Menu {
                    ForEach(ai.settings.accounts) { x in Button(x.name) { ai.prefer(x) } }
                } label: {
                    HStack(spacing: 3) { Text(Wording.AI.uses(a)); Icon(.down, 12) }.contentShape(Rectangle())
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
            } else { Text(Wording.AI.uses(a)) }
            if a.canPickModel {
                Text("·")
                ModelMenu(account: a, small: true) { ai.use($0, for: a) }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Tint.dim)
        .lineLimit(1)
        .disabled(asking != nil)
    }

    private func fill() {
        let q = sentence.trimmingCharacters(in: .whitespaces)
        guard asking == nil, !q.isEmpty, let a = ai.settings.accounts.first else { return }
        let cancel = AICancel()
        asking = cancel
        problem = nil
        Task {
            let r = await ai.describe(q, a, cancel)
            // Stopped, or the window was closed.
            guard asking === cancel else { return }
            asking = nil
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
        asking?.cancel()
        asking = nil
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
