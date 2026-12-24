import AppKit
import SwiftTerm
import SwiftUI
import TunnelsCore

// The commands of a session: a tick or a cross at each, how long it took, a
// frame around the one jumped to, and copying what it printed. Where they are
// comes from marks the server's shell writes (OSC 133), which anything on the
// server can fake. So a mark only says where to look, and a command is shown
// only while the line it was marked on is still there and still a prompt:
// no block is better than the wrong one.

@MainActor
final class CommandMarks: ObservableObject {
    /// A line of the terminal, by which object it is: it stays the same while
    /// the text scrolls, and when old lines are dropped above it.
    struct Line: Equatable {
        let line: BufferLine
        static func == (a: Line, b: Line) -> Bool { a.line === b.line }
    }
    typealias Command = CommandLog<Line>.Command

    /// A command on the screen, in the terminal view's own points.
    struct Block: Equatable, Identifiable {
        let id: Int
        var top: Double
        var height: Double
        var line: Double
        var ended: Bool
        var failed: Bool
        var took: String?
        var framed: Bool
        /// Its first line leaves room at the right for the time.
        var hasRoom: Bool
    }

    @Published private(set) var blocks: [Block] = []
    /// The shell says where its commands are.
    @Published private(set) var heard = false
    @Published private(set) var framed: Int?
    /// The marks were removed from the server. Its shell goes on writing them
    /// until it ends, and they are not shown any more.
    private(set) var stopped = false

    private weak var view: TunnelsTerminalView?
    private var log = CommandLog<Line>()
    private var due = false

    init(_ v: TunnelsTerminalView) { view = v }

    private var terminal: Terminal? { view?.getTerminal() }

    /// After "Remove the command marks": nothing more in this session.
    func stop() {
        stopped = true
        log.clear()
        framed = nil
        blocks = []
        heard = false
    }

    // MARK: What the server says

    /// Called with the terminal fed up to the end of the mark.
    func take(_ s: SessionSignal, at now: Date) {
        guard let t = terminal, !t.isCurrentBufferAlternate else { return }
        switch s {
        case .attention: return
        case .prompt:
            // SwiftTerm put its own mark on the line, unless it didn't
            // understand this one: then it is none of ours either.
            guard let row = t.activeSemanticPromptOrigin?.row, row == count(t) - t.rows + t.getCursorLocation().y,
                  let l = t.bufferLine(atRow: row) else { return }
            log.take(s, line: Line(line: l), at: now)
            if !heard { heard = true }
        case .started, .ended:
            guard let last = log.commands.last else { return }
            if case .started = s, framed != nil { framed = nil }
            log.take(s, line: last.prompt, at: now)
        }
        refresh()
    }

    // MARK: Where they are

    /// How many lines the terminal has. It only says whether one exists.
    private func count(_ t: Terminal) -> Int {
        var low = 0, high = TunnelsTerminalView.keptLines + 4_096
        while low < high {
            let mid = (low + high) / 2
            if t.bufferLine(atRow: mid) == nil { high = mid } else { low = mid + 1 }
        }
        return low
    }

    private func typed(_ s: SemanticContent) -> Bool {
        switch s {
        case .prompt, .input: return true
        default: return false
        }
    }

    /// The row starts a prompt, and its text is still there: clearing the
    /// screen leaves the mark on an empty line.
    private func isPrompt(_ t: Terminal, _ row: Int) -> Bool {
        t.semanticPromptMarks(at: row).contains { $0.kind == .initial } && holds(t, row, typed)
    }

    private func holds(_ t: Terminal, _ row: Int, _ ok: (SemanticContent) -> Bool) -> Bool {
        for c in 0..<t.cols { if let s = t.semanticContent(at: Position(col: c, row: row)), ok(s) { return true } }
        return false
    }

    /// The commands that ran and are still there, from top to bottom.
    private func found(_ t: Terminal, in rows: Range<Int>) -> [(row: Int, command: Command)] {
        var by: [ObjectIdentifier: Command] = [:]
        for c in log.commands { by[ObjectIdentifier(c.prompt.line)] = c }
        guard !by.isEmpty else { return [] }
        var out: [(row: Int, command: Command)] = []
        for r in rows {
            guard let l = t.bufferLine(atRow: r) else { break }
            guard let c = by[ObjectIdentifier(l)], isPrompt(t, r) else { continue }
            // One that is older but further down is left from before a clear.
            if let last = out.last, last.command.id > c.id { continue }
            out.append((r, c))
        }
        return out.filter { $0.command.startedAt != nil }
    }

    /// The last row of the command whose prompt is on `row`.
    private func end(_ t: Terminal, _ row: Int, _ count: Int) -> Int {
        var r = row + 1
        while r < count, !isPrompt(t, r) { r += 1 }
        return r - 1
    }

    /// The first row of its output: after the prompt and what was typed.
    private func output(_ t: Terminal, _ row: Int, _ end: Int) -> Int {
        var r = row + 1
        while r <= end, holds(t, r, typed) { r += 1 }
        return r
    }

    // MARK: On the screen

    /// Soon: many pieces of output come together.
    func refresh() {
        guard !due, heard else { return }
        due = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            MainActor.assumeIsolated {
                self?.due = false
                self?.place()
            }
        }
    }

    private func place() {
        guard let v = view, let t = terminal, !t.isCurrentBufferAlternate else {
            if !blocks.isEmpty { blocks = [] }
            return
        }
        let cell = v.caretFrame.size, n = count(t), top = t.getTopVisibleRow()
        guard cell.height > 1, cell.width > 0 else { return }
        func block(_ row: Int, _ c: Command, rows: Int) -> Block {
            var used = 0
            for x in stride(from: t.cols - 1, through: 0, by: -1) where t.bufferLine(atRow: row)?.hasContent(index: x) == true { used = x + 1; break }
            return Block(id: c.id, top: Double(row - top) * cell.height + 2, height: Double(rows) * cell.height, line: cell.height,
                         ended: c.endedAt != nil, failed: c.failed, took: c.seconds.flatMap { $0 < 0.05 ? nil : Wording.took($0) }, framed: c.id == framed,
                         hasRoom: Double(t.cols - used) * cell.width > 80)
        }
        var new = found(t, in: top..<min(n, top + t.rows)).filter { $0.command.id != framed }.map { block($0.row, $0.command, rows: 1) }
        if framed != nil {
            if let f = found(t, in: 0..<n).first(where: { $0.command.id == framed }) {
                let last = end(t, f.row, n)
                if last >= top, f.row < top + t.rows { new.append(block(f.row, f.command, rows: last - f.row + 1)) }
            } else {
                framed = nil
            }
        }
        if new != blocks { blocks = new }
    }

    // MARK: What the person does

    /// ⌘↑ and ⌘↓. Past the last one, the frame goes and the prompt is back.
    func jump(up: Bool) {
        guard let v = view, let t = terminal, !t.isCurrentBufferAlternate else { return }
        let n = count(t), all = found(t, in: 0..<n)
        let at = framed.flatMap { id in all.firstIndex { $0.command.id == id } }
        let next = at.map { up ? $0 - 1 : $0 + 1 } ?? (up ? all.count - 1 : all.count)
        if next < 0 { return NSSound.beep() }
        guard all.indices.contains(next) else {
            framed = nil
            v.scrollTo(row: n)
            return place()
        }
        let row = all[next].row, top = t.getTopVisibleRow()
        framed = all[next].command.id
        if row < top || min(end(t, row, n), row + t.rows / 2) >= top + t.rows { v.scrollTo(row: max(0, row - 2)) }
        place()
    }

    /// What the framed command printed, as it is on the screen and above it.
    func framedOutput() -> String? {
        guard let t = terminal, !t.isCurrentBufferAlternate, let id = framed else { return nil }
        let n = count(t)
        guard let f = found(t, in: 0..<n).first(where: { $0.command.id == id }) else { return nil }
        let last = end(t, f.row, n), first = output(t, f.row, last)
        guard first <= last else { return "" }
        var text = ""
        for r in first...last {
            guard let l = t.bufferLine(atRow: r) else { break }
            // A long line goes on in the next row: one line again.
            if r > first, !l.isWrapped { text += "\n" }
            let goesOn = r < last && t.bufferLine(atRow: r + 1)?.isWrapped == true
            text += l.translateToString(trimRight: !goesOn, skipNullCellsFollowingWide: true) { t.getCharacter(for: $0) }
        }
        return ServerSays.copied(text.replacingOccurrences(of: "\0", with: " "))
    }

    /// What was typed for it; nil when the shell doesn't mark that part.
    func framedCommand() -> String? {
        guard let t = terminal, !t.isCurrentBufferAlternate, let id = framed else { return nil }
        let n = count(t)
        guard let f = found(t, in: 0..<n).first(where: { $0.command.id == id }) else { return nil }
        // A prompt drawn again, after a resize, looks like typed text.
        guard holds(t, f.row, { if case .prompt = $0 { return true }; return false }) else { return nil }
        let stop = output(t, f.row, end(t, f.row, n))
        var text = ""
        for r in f.row..<stop {
            guard let l = t.bufferLine(atRow: r) else { break }
            if r > f.row, !l.isWrapped { text += "\n" }
            var typed = false
            for c in 0..<t.cols where t.semanticContent(at: Position(col: c, row: r)) == .input {
                // Nothing was ever written here: what follows is a prompt at the right.
                if !l.hasContent(index: c) { if typed { break } else { continue } }
                if l.getWidth(index: c) == 0 { continue }
                typed = true
                text.append(t.getCharacter(for: l[c]))
            }
        }
        let c = ServerSays.copiedCommand(text.replacingOccurrences(of: "\0", with: " "))
        return c.isEmpty ? nil : c
    }

    func copyOutput() {
        guard let s = framedOutput() else { return AppModel.shared.showToast("Go to a command first, with ⌘↑") }
        guard !s.isEmpty else { return AppModel.shared.showToast("That command printed nothing") }
        AppModel.shared.copy(s, toast: "Copied the output")
    }

    func copyCommand() {
        guard let s = framedCommand() else { return AppModel.shared.showToast("Can't tell what was typed there") }
        AppModel.shared.copy(s, toast: "Copied the command")
    }
}

// MARK: - What is drawn

/// Over the terminal: it draws beside and around the text, and only its two
/// buttons take clicks.
struct CommandOverlay: View {
    @ObservedObject var marks: CommandMarks
    /// The space around the terminal that belongs to it.
    let left: CGFloat
    let right: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach(marks.blocks) { b in
                    if b.framed { frame(b, geo.size.width) }
                    if b.ended {
                        Icon(b.failed ? .close : .check, 13, weight: 2.6).foregroundStyle(b.failed ? Tint.red : Tint.green)
                            .frame(height: b.line)
                            .offset(x: -17, y: b.top)
                            .accessibilityLabel(b.failed ? "Failed" : "Worked")
                    }
                    right(b).frame(width: geo.size.width + right - 8, height: b.line, alignment: .trailing).offset(y: b.top)
                }
            }
        }
    }

    private func frame(_ b: CommandMarks.Block, _ width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return shape.fill(Tint.text.opacity(0.08)).overlay(shape.strokeBorder(Tint.blue, lineWidth: 1))
            .frame(width: width + left + right, height: b.height + 4)
            .offset(x: -left, y: b.top - 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func right(_ b: CommandMarks.Block) -> some View {
        HStack(spacing: 6) {
            if b.framed {
                Button { marks.copyOutput() } label: { HStack(spacing: 7) { Icon(.copy, 15); Text("Copy output") }.font(.system(size: 12, weight: .medium)) }
                    .buttonStyle(.pill(.soft, 24, padding: 9)).help("Copy what it printed (⇧⌘C)")
                Button { marks.copyCommand() } label: { Text("Copy command").font(.system(size: 12, weight: .medium)) }
                    .buttonStyle(.pill(.soft, 24, padding: 9))
            }
            if let t = b.took, b.framed || b.hasRoom {
                Text(t).font(.system(size: 11.5)).foregroundStyle(Tint.dim).monospacedDigit().allowsHitTesting(false)
                    .accessibilityLabel("Took \(t)")
            }
        }
        .fixedSize()
    }
}

/// The two arrows in the session's bar. Where the shell doesn't say where its
/// commands are, they offer to set that up.
struct JumpPill: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject var marks: CommandMarks
    @ObservedObject private var asking = Asking.shared

    var body: some View {
        if marks.heard || tab.phase == .connected && !HostMarks.refused(tab.host) {
            HStack(spacing: 0) {
                arrow(up: true, "Command before", "Go to the command before (⌘↑)")
                arrow(up: false, "Command after", "Go to the command after (⌘↓)")
            }
            .padding(2)
            .background(Tint.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Tint.edge))
            .fixedSize()
        }
    }

    private func arrow(up: Bool, _ label: String, _ help: String) -> some View {
        Button {
            if marks.heard { marks.jump(up: up) } else { Asking.shared.marks(tab) }
        } label: { Icon(.down, 14).rotationEffect(.degrees(up ? 180 : 0)) }
            .buttonStyle(.round(.ghost, 28))
            .help(marks.heard ? help : "Jump between commands: this server's shell needs a small addition first")
            .accessibilityLabel(label)
    }
}
