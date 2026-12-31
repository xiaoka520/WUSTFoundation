import Foundation
import Security

/// GB/T 32918.4 encryption for the SM2 curve. V8 omits the uncompressed point prefix.
enum CardSM2 {
    private static let order = decodeHex("FFFFFFFEFFFFFFFFFFFFFFFFFFFFFFFF7203DF6B21C6052B53BBF40939D54123")!
    private static let generator = Point(
        x: Field(hex: "32C4AE2C1F1981195F9904466A39C9948FE30BBFF2660BE1715A4589334C74C7"),
        y: Field(hex: "BC3736A2F4F6779C59BDCEE36B692153D0A9877CC62A474002DF32E52139F0A0")
    )

    static func decodeHex(_ string: String) -> [UInt8]? {
        guard string.utf8.count.isMultiple(of: 2), string.utf8.allSatisfy({ $0 < 128 }),
              string.allSatisfy(\.isHexDigit) else { return nil }
        var bytes = [UInt8]()
        var index = string.startIndex
        while index < string.endIndex {
            let end = string.index(index, offsetBy: 2)
            guard let byte = UInt8(string[index..<end], radix: 16) else { return nil }
            bytes.append(byte)
            index = end
        }
        return bytes
    }

    static func encrypt(_ message: [UInt8], publicKey: [UInt8]) throws -> [UInt8] {
        guard !message.isEmpty, publicKey.count == 65, publicKey[0] == 4,
              let x = Field(bytes: Array(publicKey[1...32])),
              let y = Field(bytes: Array(publicKey[33...64])) else { throw ParsingDiagnostics.located(CampusCardError.invalidResponse) }
        let b = Field(hex: "28E9FA9E9D9F5E344D5A9E4BCF6509A7F39789F515AB8F92DDBCBD414D940E93")
        guard y * y == x * x * x - (x + x + x) + b else { throw ParsingDiagnostics.located(CampusCardError.invalidResponse) }
        let recipient = Point(x: x, y: y)
        var scalar = [UInt8](repeating: 0, count: 32)
        while true {
            guard SecRandomCopyBytes(kSecRandomDefault, 32, &scalar) == errSecSuccess else {
                throw ParsingDiagnostics.located(CampusCardError.invalidResponse)
            }
            guard scalar.contains(where: { $0 != 0 }), scalar.lexicographicallyPrecedes(order) else { continue }
            let shared = recipient.multiplied(by: scalar)
            let (sx, sy) = (shared.x.bytes, shared.y.bytes)
            var mask = [UInt8]()
            var counter: UInt32 = 1
            while mask.count < message.count {
                let suffix = withUnsafeBytes(of: counter.bigEndian) { Array($0) }
                mask += CardSM3.hash(sx + sy + suffix)
                counter += 1
            }
            guard mask.prefix(message.count).contains(where: { $0 != 0 }) else { continue }
            let c1 = generator.multiplied(by: scalar)
            let c3 = CardSM3.hash(sx + message + sy)
            let c2 = zip(message, mask).map(^)
            return c1.x.bytes + c1.y.bytes + c3 + c2
        }
    }

    /// Jacobian coordinates. The addend is always the original affine point.
    private struct Point {
        let x, y: Field
        var z: Field = .one

        func doubled() -> Point {
            let zz = z * z
            let yy = y * y
            let slope = (x - zz) * (x + zz)
            let m = slope + slope + slope
            let s = (x * yy).twice.twice
            let nx = m * m - s.twice
            return Point(x: nx, y: m * (s - nx) - (yy * yy).twice.twice.twice, z: (y * z).twice)
        }

        func addingAffine(_ other: Point) -> Point {
            let zz = z * z
            let h = other.x * zz - x
            let r = other.y * zz * z - y
            let hh = h * h
            let hhh = h * hh
            let v = x * hh
            let nx = r * r - hhh - v.twice
            let sum = Point(x: nx, y: r * (v - nx) - y * hhh, z: z * h)
            // The doubled prefix is even and below the group order, so it cannot equal 1.
            return sum.selecting(other, mask: z.zeroMask)
        }

        func selecting(_ other: Point, mask: UInt32) -> Point {
            Point(x: x.selecting(other.x, mask), y: y.selecting(other.y, mask), z: z.selecting(other.z, mask))
        }

        func multiplied(by scalar: [UInt8]) -> Point {
            var point = Point(x: .zero, y: .one, z: .zero)
            for byte in scalar {
                for bit in (0..<8).reversed() {
                    let twice = point.doubled()
                    let mask = UInt32(0) &- UInt32((byte >> bit) & 1)
                    point = twice.selecting(twice.addingAffine(self), mask: mask)
                }
            }
            let iz = point.z.inverse()
            let iz2 = iz * iz
            return Point(x: point.x * iz2, y: point.y * iz2 * iz)
        }
    }

    /// Eight little-endian 32-bit limbs in Montgomery form with R = 2^256.
    private struct Field: Equatable {
        typealias Words = SIMD8<UInt32>
        private static let p = Words(.max, .max, 0, .max, .max, .max, .max, 0xfffffffe)
        private static let rSquared = Words(3, 2, .max, 2, 1, 1, 2, 4)
        static let zero = Field(.zero)
        static let one = Field(Words(1, 0, .max, 0, 0, 0, 0, 1))
        let words: Words

        private init(_ words: Words) { self.words = words }

        init(hex: String) { self = Field(bytes: CardSM2.decodeHex(hex)!)! }

        init?(bytes: [UInt8]) {
            var w = Words.zero
            for (i, byte) in bytes.reversed().enumerated() {
                w[i / 4] |= UInt32(byte) << (8 * (i % 4))
            }
            guard Self.difference(w, Self.p).borrow == 1 else { return nil }
            self = Field(w) * Field(Self.rSquared)
        }

        var bytes: [UInt8] {
            let raw = (self * Field(Words(1, 0, 0, 0, 0, 0, 0, 0))).words
            return (0..<32).reversed().map { UInt8(truncatingIfNeeded: raw[$0 / 4] >> (8 * ($0 % 4))) }
        }

        var twice: Field { self + self }

        var zeroMask: UInt32 {
            let v = (0..<8).reduce(UInt32(0)) { $0 | words[$1] }
            return ((v | (0 &- v)) >> 31) &- 1
        }

        func selecting(_ other: Field, _ mask: UInt32) -> Field {
            Field(words ^ ((words ^ other.words) & Words(repeating: mask)))
        }

        private static func difference(_ a: Words, _ b: Words) -> (value: Words, borrow: UInt32) {
            var result = Words.zero
            var borrow: UInt64 = 0
            for i in 0..<8 {
                let v = UInt64(a[i]) &- UInt64(b[i]) &- borrow
                result[i] = UInt32(truncatingIfNeeded: v)
                borrow = v >> 63
            }
            return (result, UInt32(borrow))
        }

        private static func reduced(_ low: Words, high: UInt32) -> Field {
            let (d, borrow) = difference(low, p)
            return Field(d).selecting(Field(low), high &- borrow)
        }

        static func + (a: Field, b: Field) -> Field {
            var result = Words.zero
            var carry: UInt64 = 0
            for i in 0..<8 {
                let v = UInt64(a.words[i]) &+ UInt64(b.words[i]) &+ carry
                result[i] = UInt32(truncatingIfNeeded: v)
                carry = v >> 32
            }
            return reduced(result, high: UInt32(carry))
        }

        static func - (a: Field, b: Field) -> Field {
            let (d, borrow) = difference(a.words, b.words)
            var result = Words.zero
            var carry: UInt64 = 0
            for i in 0..<8 {
                let v = UInt64(d[i]) &+ UInt64(p[i] & (0 &- borrow)) &+ carry
                result[i] = UInt32(truncatingIfNeeded: v)
                carry = v >> 32
            }
            return Field(result)
        }

        static func * (a: Field, b: Field) -> Field {
            var t = SIMD16<UInt32>.zero
            for i in 0..<8 {
                var carry: UInt64 = 0
                for j in 0..<8 {
                    let v = UInt64(a.words[i]) &* UInt64(b.words[j]) &+ UInt64(t[i + j]) &+ carry
                    t[i + j] = UInt32(truncatingIfNeeded: v)
                    carry = v >> 32
                }
                t[i + 8] = UInt32(truncatingIfNeeded: carry)
            }
            // p[0] == -1 modulo 2^32, so the cancellation factor is the low word.
            var high: UInt32 = 0
            for i in 0..<8 {
                let factor = UInt64(t[i])
                var carry: UInt64 = 0
                for j in 0..<8 {
                    let v = factor &* UInt64(p[j]) &+ UInt64(t[i + j]) &+ carry
                    t[i + j] = UInt32(truncatingIfNeeded: v)
                    carry = v >> 32
                }
                for j in (i + 8)..<16 {
                    carry &+= UInt64(t[j])
                    t[j] = UInt32(truncatingIfNeeded: carry)
                    carry >>= 32
                }
                high &+= UInt32(carry)
            }
            return reduced(t.highHalf, high: high)
        }

        func inverse() -> Field {
            var exponent = Self.p
            exponent[0] -= 2
            var result = Self.one
            for i in (0..<256).reversed() {
                result = result * result
                if (exponent[i / 32] >> (i % 32)) & 1 == 1 { result = result * self }
            }
            return result
        }
    }
}
