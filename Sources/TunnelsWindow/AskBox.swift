import CTunnelsGTK
import Foundation
import TunnelsCore

/// "Describe it": one sentence fills in a form. Nothing is sent before
/// "Fill in".
final class AskBox {
    /// What the form does with the answer, once it is there.
    typealias Fill = () -> Void

    /// Laid out again with the form: taking it out must not free it.
    let box = vbox(9)
    /// The form has what the last answer said.
    private var filled = false
    private let example: String, words: String, done: String
    private var isOpen: () -> Bool
    private var ask: (String, AIAccount, AICancel) throws -> Fill
    private var sentence = "", asking: AICancel?, problem: String?
    private var parts: (entry: W, pick: W, go: W, said: W)?
    /// The sentence is being changed after it filled in the form.
    private var changing = false

    /// `ask` blocks, and is not on the main thread.
    init(hint: String, text: String, done: String, isOpen: @escaping () -> Bool, ask: @escaping (String, AIAccount, AICancel) throws -> Fill) {
        (example, words, self.done, self.isOpen, self.ask) = (hint, text, done, isOpen, ask)
        g_object_ref_sink(UnsafeMutableRawPointer(box))
    }
    deinit { g_object_unref(UnsafeMutableRawPointer(box)) }

    private func stop() { asking?.cancel(); asking = nil }
    /// The form is gone, and this lets go of it.
    func close() {
        stop()
        (isOpen, ask) = ({ false }, { _, _, _ in throw AIProblem.cancelled })
    }
    /// The form was filled in some other way.
    func forget() { filled = false }

    func build() {
        let ai = AI.shared, all = ai.settings.accounts
        guard let a = all.first else { return }
        let hint = pad(top(para(example, "dim")), 8, 11, 0, 11)
        gtk_widget_set_can_target(hint, 0)
        visible(hint, sentence.isEmpty)
        let area = textArea(sentence, height: 74, mono: false) { [self] in
            // Return asks, as in any other field. Pasted lines are one sentence.
            let isReturn = $0.count == sentence.count + 1 && $0.filter(\.isNewline).count == sentence.filter(\.isNewline).count + 1
            if !isReturn { sentence = $0 }
            visible(hint, $0.isEmpty)
            if isReturn { return onMain { [self] in build(); start() } }
            if filled, !changing { changing = true; onMain { [self] in show() } }
        }
        let e = area.view, field = tg_overlay(area.box)!
        tg_overlay_add(field, hint)
        named(e, Wording.AI.describe)
        let who = all.count > 1 ? menuButton(.down, "Choose the AI", .soft) { all.map { x in .item(x.name) { [self] in ai.prefer(x); build() } } } : nil
        let model = modelMenu(a, again: { [self] in if isOpen() { build() } }) { [self] in ai.use($0, for: a); build() }
        let pick = hbox(6, wide(text(Wording.AI.reader(a), "dim s", middle: true)), who, model), go = hbox(0), said = para("", "s")
        parts = (e, pick, go, said)
        fill(box, [hbox(8, css("acc", drawn(.spark, 16)), text(Wording.AI.describe, "b")), field, pick, go])
        show()
    }

    /// What its button does now, and the words under it.
    private func show() {
        guard let (e, pick, go, said) = parts else { return }
        let isDone = filled && !changing
        enabled(e, asking == nil); enabled(pick, asking == nil)
        css(said, "warn", problem != nil); css(said, "dim", problem == nil)
        setText(said, asking != nil ? Wording.AI.asking : problem ?? (isDone ? done : words))
        let act = asking != nil ? button("Stop") { [self] in stop(); onMain { [self] in show() } }
            : isDone ? button(Wording.AI.change) { [self] in changing = true; onMain { [self] in show(); gtk_widget_grab_focus(e) } }
            : wide(button(Wording.AI.fillIn, nil, .primary) { [self] in start() })
        // Beside its button once it is short, and under it before.
        g_object_ref(UnsafeMutableRawPointer(said))
        if let p = gtk_widget_get_parent(said) { tg_remove(p, said) }
        fill(go, asking != nil || isDone ? [hbox(8, middle(wide(said)), middle(act))] : [vbox(8, act, said)])
        g_object_unref(UnsafeMutableRawPointer(said))
    }

    private func start() {
        let q = sentence.trimmingCharacters(in: .whitespacesAndNewlines), ai = AI.shared
        guard asking == nil, !q.isEmpty, let a = ai.settings.accounts.first else { return }
        let cancel = AICancel()
        asking = cancel
        problem = nil
        // Not from inside the signal of a widget that goes away.
        onMain { [self] in show() }
        ai.work({ [ask] in try ask(q, a, cancel) }) { [self] r in
            // Stopped, or closed.
            guard asking === cancel else { return }
            asking = nil
            switch r {
            case .success(let fill):
                (filled, changing) = (true, false)
                fill()
                tg_announce(box, done)
            case .failure(let p): problem = Wording.AI.problem(p, a); show()
            }
        }
    }
}

/// "Filled in", or "Your choice", beside a field.
func filledMark(_ isFilled: Bool, choose: Bool = false) -> [W] {
    isFilled ? [css("acc", drawn(.spark, 12)), text(Wording.AI.filledIn, "acc sb xs")] : choose ? [text(Wording.AI.yourChoice, "warn sb xs")] : []
}

/// Beside a form that a sentence filled in: how it was understood, and what
/// is still open.
func understoodRows(_ understood: [String], _ choose: [String]) -> [W?] {
    func said(_ g: Glyph, _ c: String, _ s: String) -> W { hbox(9, top(css(c, drawn(g, 15, weight: 2.2))), wide(para(s, "s", selectable: true))) }
    var out: [W?] = []
    if !understood.isEmpty { out += [text(Wording.AI.understoodTitle, "b"), vbox(9, list: understood.map { said(.check, "ok", $0) })] }
    if !choose.isEmpty {
        out += [out.isEmpty ? nil : rule(), text(Wording.AI.chooseTitle, "b"), vbox(9, list: choose.map { said($0 == Wording.AI.chooseKey ? .key : .edit, "warn", $0) })]
    }
    return out
}
