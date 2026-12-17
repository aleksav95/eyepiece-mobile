// Elligator 2 for Curve25519 (RFC 9380, u coordinate only): the one piece of CPace that CryptoKit does
// not have. Field elements are 16 limbs of 16 bits; no branch or index depends on a value.

public enum Curve25519Map {
    typealias Element = [Int64]
    private static let one: Element = [1] + Array(repeating: 0, count: 15)
    private static let a: Element = [0x6d06, 7] + Array(repeating: 0, count: 14)    // 486662

    /// `bytes`: 32, little-endian; bit 255 is ignored.
    public static func elligator2(_ bytes: [UInt8]) -> [UInt8] {
        precondition(bytes.count == 32)
        var r = (0..<16).map { Int64(bytes[2 * $0]) | Int64(bytes[2 * $0 + 1]) << 8 }
        r[15] &= 0x7fff
        let r2 = mul(r, r)
        // v = -A / (1 + 2 r^2), and v^3 + A v^2 + v is a square when v is on the curve
        let v = mul(sub(zero, a), invert(add(one, add(r2, r2))))
        let y = mul(add(mul(add(v, a), v), one), v)
        // y^((p-1)/2): 1 for a square, else p - 1, whose top byte is 0x7f
        let other = Int64(pack(power(y, bits: 254, low: 246))[31] >> 6 & 1)
        let w = sub(sub(zero, v), a)
        return pack((0..<16).map { v[$0] &+ other &* (w[$0] &- v[$0]) })
    }

    private static let zero = Element(repeating: 0, count: 16)

    private static func carry(_ o: inout Element) {
        for i in 0..<16 {
            let c = o[i] >> 16
            o[i] &-= c << 16
            if i < 15 { o[i + 1] &+= c } else { o[0] &+= 38 &* c }
        }
    }

    private static func add(_ x: Element, _ y: Element) -> Element { zip(x, y).map { $0 &+ $1 } }
    private static func sub(_ x: Element, _ y: Element) -> Element { zip(x, y).map { $0 &- $1 } }

    private static func mul(_ x: Element, _ y: Element) -> Element {
        var t = [Int64](repeating: 0, count: 31)
        for i in 0..<16 { for j in 0..<16 { t[i + j] &+= x[i] &* y[j] } }
        for i in 0..<15 { t[i] &+= 38 &* t[i + 16] }
        var o = Element(t[0..<16])
        carry(&o)
        carry(&o)
        return o
    }

    /// x to the power whose `bits` bits are all 1 but for its last byte, `low`.
    private static func power(_ x: Element, bits: Int, low: Int) -> Element {
        var r = one
        for i in stride(from: bits - 1, through: 0, by: -1) {
            r = mul(r, r)
            if i >= 8 || low >> i & 1 == 1 { r = mul(r, x) }
        }
        return r
    }

    private static func invert(_ x: Element) -> Element { power(x, bits: 255, low: 235) }   // p - 2

    private static func pack(_ x: Element) -> [UInt8] {
        var t = x
        for _ in 0..<3 { carry(&t) }
        for _ in 0..<2 {            // subtract p while that leaves nothing negative
            var m = Element(repeating: 0, count: 16)
            m[0] = t[0] - 0xffed
            for i in 1..<15 {
                m[i] = t[i] - 0xffff - (m[i - 1] >> 16 & 1)
                m[i - 1] &= 0xffff
            }
            m[15] = t[15] - 0x7fff - (m[14] >> 16 & 1)
            let negative = m[15] >> 16 & 1
            m[14] &= 0xffff
            for i in 0..<16 { t[i] = m[i] &+ negative &* (t[i] &- m[i]) }
        }
        return t.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }
    }
}
