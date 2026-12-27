import Foundation

// What signing in to ChatGPT needs, for the Mac and for Linux alike: SHA-256
// for PKCE, and checking the RS256 signature of the identity it sends back.
// Only public values go through here, so nothing depends on timing.

enum SHA256Hash {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

    static func hash(_ data: Data) -> [UInt8] {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var m = [UInt8](data)
        let bits = UInt64(m.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in (0..<8).reversed() { m.append(UInt8(truncatingIfNeeded: bits >> (UInt64(i) * 8))) }
        func r(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
        var w = [UInt32](repeating: 0, count: 64)
        for start in stride(from: 0, to: m.count, by: 64) {
            for i in 0..<16 {
                let j = start + i * 4
                w[i] = UInt32(m[j]) << 24 | UInt32(m[j + 1]) << 16 | UInt32(m[j + 2]) << 8 | UInt32(m[j + 3])
            }
            for i in 16..<64 {
                let a = w[i - 15], b = w[i - 2]
                w[i] = w[i - 16] &+ (r(a, 7) ^ r(a, 18) ^ a >> 3) &+ w[i - 7] &+ (r(b, 17) ^ r(b, 19) ^ b >> 10)
            }
            var v = h
            for i in 0..<64 {
                let s1 = r(v[4], 6) ^ r(v[4], 11) ^ r(v[4], 25)
                let t1 = v[7] &+ s1 &+ (v[4] & v[5] ^ ~v[4] & v[6]) &+ k[i] &+ w[i]
                let s0 = r(v[0], 2) ^ r(v[0], 13) ^ r(v[0], 22)
                let t2 = s0 &+ (v[0] & v[1] ^ v[0] & v[2] ^ v[1] & v[2])
                v = [t1 &+ t2, v[0], v[1], v[2], v[3] &+ t1, v[4], v[5], v[6]]
            }
            for i in 0..<8 { h[i] = h[i] &+ v[i] }
        }
        return h.flatMap { [UInt8(truncatingIfNeeded: $0 >> 24), UInt8(truncatingIfNeeded: $0 >> 16), UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0)] }
    }
}

enum Base64URL {
    static func encode<D: DataProtocol>(_ d: D) -> String {
        Data(d).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func decode(_ s: String) -> Data? {
        guard !s.contains(where: { "+/=".contains($0) }) else { return nil }
        let t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: t + String(repeating: "=", count: (4 - t.count % 4) % 4))
    }
}

/// RSASSA-PKCS1-v1_5 with SHA-256 ("RS256"): only checking a signature.
enum RS256 {
    /// What stands before the hash in a signature, in DER: "this is SHA-256".
    private static let prefix: [UInt8] = [0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20]

    static func verify(_ message: Data, signature: Data, modulus: Data, exponent: Data) -> Bool {
        let n = [UInt8](modulus.drop { $0 == 0 }), e = [UInt8](exponent.drop { $0 == 0 })
        // 2048 bits at least, and an exponent that can't make this take forever.
        guard n.count >= 256, n.count <= 1024, n.last! & 1 == 1, !e.isEmpty, e.count <= 4, signature.count == n.count else { return false }
        let mod = limbs(n), s = limbs([UInt8](signature))
        guard less(s, mod) else { return false }
        var r: [UInt32] = [1] + [UInt32](repeating: 0, count: mod.count - 1)
        for byte in e {
            for bit in (0..<8).reversed() {
                r = multiply(r, r, mod)
                if byte >> UInt8(bit) & 1 == 1 { r = multiply(r, s, mod) }
            }
        }
        let tail = prefix + SHA256Hash.hash(message)
        let want = [0, 1] + [UInt8](repeating: 0xff, count: n.count - tail.count - 3) + [0] + tail
        return bytes(r, n.count) == want
    }

    // Numbers are 32-bit pieces, the smallest first.
    private static func limbs(_ b: [UInt8]) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: (b.count + 3) / 4)
        for (i, x) in b.reversed().enumerated() { out[i / 4] |= UInt32(x) << UInt32(i % 4 * 8) }
        return out
    }
    private static func bytes(_ l: [UInt32], _ count: Int) -> [UInt8] {
        (0..<count).reversed().map { UInt8(truncatingIfNeeded: l[$0 / 4] >> UInt32($0 % 4 * 8)) }
    }
    private static func less(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        for i in a.indices.reversed() where a[i] != b[i] { return a[i] < b[i] }
        return false
    }
    /// a = (2a or a+b) mod n, where a and b are below n.
    private static func add(_ a: inout [UInt32], _ b: [UInt32], _ n: [UInt32]) {
        var carry: UInt64 = 0
        for i in a.indices {
            let t = UInt64(a[i]) + UInt64(b[i]) + carry
            a[i] = UInt32(truncatingIfNeeded: t)
            carry = t >> 32
        }
        guard carry == 1 || !less(a, n) else { return }
        var borrow: Int64 = 0
        for i in a.indices {
            let t = Int64(a[i]) - Int64(n[i]) + borrow
            a[i] = UInt32(truncatingIfNeeded: t)
            borrow = t >> 32
        }
    }
    private static func multiply(_ a: [UInt32], _ b: [UInt32], _ n: [UInt32]) -> [UInt32] {
        var r = [UInt32](repeating: 0, count: n.count)
        for i in a.indices.reversed() {
            for bit in (0..<32).reversed() {
                let twice = r
                add(&r, twice, n)
                if a[i] >> UInt32(bit) & 1 == 1 { add(&r, b, n) }
            }
        }
        return r
    }
}

enum RandomText {
    /// 32 random bytes, as text that fits in an address.
    static func token() -> String {
        var g = SystemRandomNumberGenerator()
        return Base64URL.encode((0..<32).map { _ in UInt8.random(in: 0...255, using: &g) })
    }
}
