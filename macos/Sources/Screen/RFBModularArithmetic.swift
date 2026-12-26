// Fixed-width unsigned arithmetic for the Diffie-Hellman step of macOS Screen
// Sharing authentication. Numbers are little-endian arrays of 32-bit limbs.
// Only an odd modulus is supported, which every Diffie-Hellman prime is, so
// exponentiation can use Montgomery multiplication instead of long division.
// This is not constant time; the exchange runs inside the SSH forward.
struct RFBModulus {
    let limbs: [UInt32]
    private let inverse: UInt32
    private let rSquared: [UInt32]

    /// Nil unless `bigEndian` is odd and greater than three.
    init?(bigEndian: [UInt8]) {
        let limbs = RFBModulus.parseLimbs(bigEndian: bigEndian)
        guard let low = limbs.first, low & 1 == 1,
              RFBModulus.compare(limbs, RFBModulus.parseLimbs(bigEndian: [3])) > 0 else {
            return nil
        }
        self.limbs = limbs
        // Newton's iteration doubles the correct low bits each round:
        // 1, 2, 4, 8, 16, 32 after five rounds from an odd seed.
        var x: UInt32 = 1
        for _ in 0..<5 { x = x &* (2 &- low &* x) }
        inverse = 0 &- x
        // R^2 mod m, where R = 2^(32n): double 1 a total of 64n times.
        var value = [UInt32](repeating: 0, count: limbs.count)
        value[0] = 1
        for _ in 0..<(64 * limbs.count) {
            value = RFBModulus.doubleModulo(value, limbs)
        }
        rSquared = value
    }

    var byteCount: Int { limbs.count * 4 }

    /// Converts big-endian bytes to limbs of this modulus's width. Nil when the
    /// value has more significant bytes than fit.
    func element(bigEndian: [UInt8]) -> [UInt32]? {
        var value = RFBModulus.parseLimbs(bigEndian: bigEndian)
        if value.count > limbs.count {
            guard value[limbs.count...].allSatisfy({ $0 == 0 }) else { return nil }
            value.removeLast(value.count - limbs.count)
        }
        value += [UInt32](repeating: 0, count: limbs.count - value.count)
        return value
    }

    /// True when 2 <= value <= m - 2, the range that excludes the trivial
    /// Diffie-Hellman values 0, 1 and m - 1.
    func isNontrivial(_ value: [UInt32]) -> Bool {
        var two = [UInt32](repeating: 0, count: limbs.count)
        two[0] = 2
        var mMinusTwo = limbs
        RFBModulus.subtract(&mMinusTwo, two)
        return RFBModulus.compare(value, two) >= 0 && RFBModulus.compare(value, mMinusTwo) <= 0
    }

    /// base^exponent mod m. `base` must already be reduced below m.
    func power(_ base: [UInt32], exponent: [UInt8]) -> [UInt32] {
        var one = [UInt32](repeating: 0, count: limbs.count)
        one[0] = 1
        let montgomeryBase = multiply(base, rSquared)
        var result = multiply(one, rSquared)
        for byte in exponent {
            for bit in (0..<8).reversed() {
                result = multiply(result, result)
                if (byte >> UInt8(bit)) & 1 == 1 {
                    result = multiply(result, montgomeryBase)
                }
            }
        }
        return multiply(result, one)
    }

    /// The value as exactly `count` big-endian bytes, left-padded with zeros.
    func bigEndianBytes(_ value: [UInt32], count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        for index in 0..<count {
            let limb = index / 4
            guard limb < value.count else { break }
            bytes[count - 1 - index] = UInt8(truncatingIfNeeded: value[limb] >> UInt32(8 * (index % 4)))
        }
        return bytes
    }

    /// Montgomery product a * b * R^-1 mod m (coarsely integrated operand scanning).
    private func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        let n = limbs.count
        var t = [UInt32](repeating: 0, count: n + 2)
        for i in 0..<n {
            var carry: UInt64 = 0
            for j in 0..<n {
                let sum = UInt64(t[j]) + UInt64(a[j]) * UInt64(b[i]) + carry
                t[j] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
            }
            var sum = UInt64(t[n]) + carry
            t[n] = UInt32(truncatingIfNeeded: sum)
            t[n + 1] = UInt32(truncatingIfNeeded: sum >> 32)

            let u = t[0] &* inverse
            carry = (UInt64(t[0]) + UInt64(u) * UInt64(limbs[0])) >> 32
            for j in 1..<n {
                sum = UInt64(t[j]) + UInt64(u) * UInt64(limbs[j]) + carry
                t[j - 1] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
            }
            sum = UInt64(t[n]) + carry
            t[n - 1] = UInt32(truncatingIfNeeded: sum)
            sum = UInt64(t[n + 1]) + (sum >> 32)
            t[n] = UInt32(truncatingIfNeeded: sum)
            t[n + 1] = 0
        }
        var result = Array(t[0..<n])
        if t[n] != 0 || RFBModulus.compare(result, limbs) >= 0 {
            RFBModulus.subtract(&result, limbs)
        }
        return result
    }

    private static func parseLimbs(bigEndian bytes: [UInt8]) -> [UInt32] {
        var limbs = [UInt32](repeating: 0, count: max(1, (bytes.count + 3) / 4))
        for (index, byte) in bytes.reversed().enumerated() {
            limbs[index / 4] |= UInt32(byte) << UInt32(8 * (index % 4))
        }
        while limbs.count > 1, limbs.last == 0 { limbs.removeLast() }
        return limbs
    }

    /// Compares equal-width or narrower values by magnitude.
    private static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        for index in (0..<max(a.count, b.count)).reversed() {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    /// a -= b, wrapping modulo 2^(32 * a.count). Callers ensure a >= b, or
    /// that the true value had a carry limb the wrap discards.
    private static func subtract(_ a: inout [UInt32], _ b: [UInt32]) {
        var borrow: UInt64 = 0
        for index in 0..<a.count {
            let y = UInt64(index < b.count ? b[index] : 0) + borrow
            let x = UInt64(a[index])
            a[index] = UInt32(truncatingIfNeeded: x &- y)
            borrow = x < y ? 1 : 0
        }
    }

    private static func doubleModulo(_ value: [UInt32], _ modulus: [UInt32]) -> [UInt32] {
        var result = value
        var carry: UInt32 = 0
        for index in 0..<result.count {
            let next = result[index] >> 31
            result[index] = (result[index] << 1) | carry
            carry = next
        }
        if carry != 0 || compare(result, modulus) >= 0 {
            subtract(&result, modulus)
        }
        return result
    }
}
