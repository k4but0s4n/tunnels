import Foundation

/// A QR code for a share's address, to open it on a phone: bytes, error
/// correction level M, versions 1 to 10 (up to 213 bytes). The Mac app draws
/// its own with Core Image; Linux has nothing of the kind.
public struct QRSquares: Equatable, Sendable {
    /// Squares on each side, without the white border (4 of them) it needs.
    public let size: Int
    private var dark: [Bool]
    private var fixed: [Bool]

    public func isDark(_ x: Int, _ y: Int) -> Bool { dark[y * size + x] }

    /// Per version: error correction bytes per block, blocks, and bytes in all.
    private static let sizes: [(ecc: Int, blocks: Int, total: Int)] = [
        (10, 1, 26), (16, 1, 44), (26, 1, 70), (18, 2, 100), (24, 2, 134),
        (16, 4, 172), (18, 4, 196), (22, 4, 242), (22, 5, 292), (26, 5, 346),
    ]
    private static let centers: [[Int]] = [
        [], [6, 18], [6, 22], [6, 26], [6, 30], [6, 34], [6, 22, 38], [6, 24, 42], [6, 26, 46], [6, 28, 50],
    ]

    /// Nil when the text is too long.
    public init?(_ text: String) {
        let bytes = Array(text.utf8)
        // The mode (4 bits), the length (8, or 16 from version 10), the bytes.
        guard let version = (1...10).first(where: { v in
            let s = Self.sizes[v - 1]
            return 4 + (v < 10 ? 8 : 16) + bytes.count * 8 <= (s.total - s.ecc * s.blocks) * 8
        }) else { return nil }
        let s = Self.sizes[version - 1]
        let all = Self.interleaved(Self.data(bytes, version: version, room: s.total - s.ecc * s.blocks), s)
        size = version * 4 + 17
        dark = Array(repeating: false, count: size * size)
        fixed = dark
        drawFixed(version)
        drawData(all)
        // The mask with the lowest penalty reads best.
        var best: (penalty: Int, code: [Bool])?
        let plain = dark
        for m in 0..<8 {
            dark = plain
            apply(mask: m)
            drawFormat(m)
            let p = penalty
            if best == nil || p < best!.penalty { best = (p, dark) }
        }
        dark = best!.code
    }

    // MARK: The bytes

    private static func data(_ bytes: [UInt8], version: Int, room: Int) -> [UInt8] {
        var bits: [Bool] = []
        func add(_ v: Int, _ n: Int) { for i in stride(from: n - 1, through: 0, by: -1) { bits.append((v >> i) & 1 == 1) } }
        add(4, 4)
        add(bytes.count, version < 10 ? 8 : 16)
        for b in bytes { add(Int(b), 8) }
        add(0, min(4, room * 8 - bits.count))
        add(0, (8 - bits.count % 8) % 8)
        var out = stride(from: 0, to: bits.count, by: 8).map { i in bits[i..<(i + 8)].reduce(UInt8(0)) { $0 << 1 | ($1 ? 1 : 0) } }
        var pad: UInt8 = 0xEC
        while out.count < room { out.append(pad); pad ^= 0xEC ^ 0x11 }
        return out
    }

    /// Cut in blocks, each with its error correction, and mixed so that one
    /// smudge harms every block a little.
    private static func interleaved(_ data: [UInt8], _ s: (ecc: Int, blocks: Int, total: Int)) -> [UInt8] {
        let short = data.count / s.blocks, long = data.count % s.blocks
        var blocks: [[UInt8]] = [], at = 0
        for i in 0..<s.blocks {
            // The longer blocks come last.
            let n = short + (i >= s.blocks - long ? 1 : 0)
            blocks.append(Array(data[at..<(at + n)]))
            at += n
        }
        let divisor = Self.divisor(s.ecc)
        let ecc = blocks.map { remainder($0, divisor) }
        var out: [UInt8] = []
        for i in 0...short { for b in blocks where i < b.count { out.append(b[i]) } }
        for i in 0..<s.ecc { for e in ecc { out.append(e[i]) } }
        return out
    }

    /// Multiplication in GF(256) with 0x11D.
    private static func times(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var z = 0
        for i in stride(from: 7, through: 0, by: -1) {
            z = (z << 1) ^ ((z >> 7) * 0x11D)
            z ^= Int((b >> UInt8(i)) & 1) * Int(a)
        }
        return UInt8(z)
    }

    private static func divisor(_ degree: Int) -> [UInt8] {
        var r = [UInt8](repeating: 0, count: degree)
        r[degree - 1] = 1
        var root: UInt8 = 1
        for _ in 0..<degree {
            for j in 0..<degree { r[j] = times(r[j], root) ^ (j + 1 < degree ? r[j + 1] : 0) }
            root = times(root, 2)
        }
        return r
    }

    private static func remainder(_ data: [UInt8], _ divisor: [UInt8]) -> [UInt8] {
        var r = [UInt8](repeating: 0, count: divisor.count)
        for b in data {
            let f = b ^ r.removeFirst()
            r.append(0)
            for i in r.indices { r[i] ^= times(divisor[i], f) }
        }
        return r
    }

    // MARK: The squares

    private mutating func set(_ x: Int, _ y: Int, _ on: Bool) {
        dark[y * size + x] = on
        fixed[y * size + x] = true
    }

    private mutating func drawFixed(_ version: Int) {
        for i in 0..<size { set(6, i, i % 2 == 0); set(i, 6, i % 2 == 0) }
        for (cx, cy) in [(3, 3), (size - 4, 3), (3, size - 4)] {
            for dy in -4...4 {
                for dx in -4...4 where (0..<size).contains(cx + dx) && (0..<size).contains(cy + dy) {
                    let d = max(abs(dx), abs(dy))
                    set(cx + dx, cy + dy, d != 2 && d != 4)
                }
            }
        }
        let c = Self.centers[version - 1]
        for (i, y) in c.enumerated() {
            for (j, x) in c.enumerated() where !((i == 0 && j == 0) || (i == 0 && j == c.count - 1) || (i == c.count - 1 && j == 0)) {
                for dy in -2...2 { for dx in -2...2 { set(x + dx, y + dy, max(abs(dx), abs(dy)) != 1) } }
            }
        }
        drawFormat(0)
        guard version >= 7 else { return }
        var r = version
        for _ in 0..<12 { r = (r << 1) ^ ((r >> 11) * 0x1F25) }
        let bits = version << 12 | r
        for i in 0..<18 {
            let a = size - 11 + i % 3, b = i / 3, on = (bits >> i) & 1 == 1
            set(a, b, on)
            set(b, a, on)
        }
    }

    /// The correction level (M is 0) and the mask, twice.
    private mutating func drawFormat(_ mask: Int) {
        var r = mask
        for _ in 0..<10 { r = (r << 1) ^ ((r >> 9) * 0x537) }
        let bits = (mask << 10 | r) ^ 0x5412
        func on(_ i: Int) -> Bool { (bits >> i) & 1 == 1 }
        for i in 0...5 { set(8, i, on(i)) }
        set(8, 7, on(6)); set(8, 8, on(7)); set(7, 8, on(8))
        for i in 9..<15 { set(14 - i, 8, on(i)) }
        for i in 0..<8 { set(size - 1 - i, 8, on(i)) }
        for i in 8..<15 { set(8, size - 15 + i, on(i)) }
        set(8, size - 8, true)
    }

    private mutating func drawData(_ bytes: [UInt8]) {
        var i = 0
        var right = size - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            for v in 0..<size {
                for j in 0..<2 {
                    let x = right - j, up = (right + 1) & 2 == 0, y = up ? size - 1 - v : v
                    if !fixed[y * size + x], i < bytes.count * 8 {
                        dark[y * size + x] = (bytes[i >> 3] >> UInt8(7 - i & 7)) & 1 == 1
                        i += 1
                    }
                }
            }
            right -= 2
        }
    }

    private mutating func apply(mask: Int) {
        for y in 0..<size {
            for x in 0..<size where !fixed[y * size + x] {
                let flip: Bool
                switch mask {
                case 0: flip = (x + y) % 2 == 0
                case 1: flip = y % 2 == 0
                case 2: flip = x % 3 == 0
                case 3: flip = (x + y) % 3 == 0
                case 4: flip = (x / 3 + y / 2) % 2 == 0
                case 5: flip = x * y % 2 + x * y % 3 == 0
                case 6: flip = (x * y % 2 + x * y % 3) % 2 == 0
                default: flip = ((x + y) % 2 + x * y % 3) % 2 == 0
                }
                if flip { dark[y * size + x].toggle() }
            }
        }
    }

    /// Long runs, blocks, patterns that look like a corner, and too much of
    /// one colour make a code harder to read.
    private var penalty: Int {
        var sum = 0
        let corner = [true, false, true, true, true, false, true]
        for turned in [false, true] {
            for a in 0..<size {
                let line = (0..<size).map { turned ? isDark(a, $0) : isDark($0, a) }
                var run = 1
                for i in 1...size {
                    if i < size, line[i] == line[i - 1] { run += 1; continue }
                    if run >= 5 { sum += run - 2 }
                    run = 1
                }
                for i in 0...(size - 7) where Array(line[i..<(i + 7)]) == corner {
                    func light(_ r: Range<Int>) -> Bool { r.allSatisfy { !(0..<size).contains($0) || !line[$0] } }
                    if light((i - 4)..<i) || light((i + 7)..<(i + 11)) { sum += 40 }
                }
            }
        }
        for y in 0..<(size - 1) {
            for x in 0..<(size - 1) where isDark(x, y) == isDark(x + 1, y) && isDark(x, y) == isDark(x, y + 1) && isDark(x, y) == isDark(x + 1, y + 1) { sum += 3 }
        }
        let share = dark.filter { $0 }.count * 100 / dark.count
        return sum + abs(share - 50) / 5 * 10
    }
}
