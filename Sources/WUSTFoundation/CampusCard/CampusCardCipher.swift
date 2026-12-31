import Foundation

/// PC V8 uses SM4-ECB/PKCS#7 for the server wrapper and SM2 C1C3C2 for the form.
struct CampusCardCipher {
    func unwrap(_ base64: String) throws -> Data {
        guard let data = Data(base64Encoded: base64), !data.isEmpty, data.count.isMultiple(of: 16) else {
            throw ParsingDiagnostics.located(CampusCardError.invalidResponse)
        }
        let keys = CardSM4.decryptionKeys(Array("w687-9+3C_H&je_5".utf8))
        var result = Data(capacity: data.count)
        for offset in stride(from: 0, to: data.count, by: 16) {
            result.append(contentsOf: CardSM4.decrypt(Array(data[offset..<(offset + 16)]), keys: keys))
        }
        guard let padding = result.last, (1...16).contains(padding),
              result.suffix(Int(padding)).allSatisfy({ $0 == padding }) else {
            throw ParsingDiagnostics.located(CampusCardError.invalidResponse)
        }
        result.removeLast(Int(padding))
        return result
    }

    func seal(_ payload: Data, publicKey: String) throws -> String {
        let unwrapped = try unwrap(publicKey)
        guard unwrapped.count == 130, let key = String(data: unwrapped, encoding: .ascii),
              let bytes = CardSM2.decodeHex(key) else { throw ParsingDiagnostics.located(CampusCardError.invalidResponse) }
        let sealed = try CardSM2.encrypt(Array(payload), publicKey: bytes)
        return sealed.map { String(format: "%02x", $0) }.joined()
    }
}

private extension UInt32 {
    func rotated(_ amount: Int) -> UInt32 {
        (self &<< amount) | (self &>> (32 - amount))
    }

    var bytes: [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: self >> $0) }
    }

    static func words(_ bytes: [UInt8]) -> [UInt32] {
        stride(from: 0, to: bytes.count, by: 4).map { i in
            bytes[i..<(i + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
    }
}

enum CardSM3 {
    static func hash(_ input: [UInt8]) -> [UInt8] {
        var state: [UInt32] = [0x7380166f, 0x4914b2b9, 0x172442d7, 0xda8a0600,
                               0xa96f30bc, 0x163138aa, 0xe38dee4d, 0xb0fb0e4e]
        var data = input
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        withUnsafeBytes(of: (UInt64(input.count) * 8).bigEndian) { data.append(contentsOf: $0) }
        for start in stride(from: 0, to: data.count, by: 64) {
            var w = UInt32.words(Array(data[start..<(start + 64)]))
            for i in 16..<68 {
                let x = w[i - 16] ^ w[i - 9] ^ w[i - 3].rotated(15)
                let p1 = x ^ x.rotated(15) ^ x.rotated(23)
                w.append(p1 ^ w[i - 13].rotated(7) ^ w[i - 6])
            }
            var (a, b, c, d) = (state[0], state[1], state[2], state[3])
            var (e, f, g, h) = (state[4], state[5], state[6], state[7])
            for i in 0..<64 {
                let t: UInt32 = i < 16 ? 0x79cc4519 : 0x7a879d8a
                let s1 = (a.rotated(12) &+ e &+ t.rotated(i)).rotated(7)
                let s2 = s1 ^ a.rotated(12)
                let ff = i < 16 ? a ^ b ^ c : (a & b) | (a & c) | (b & c)
                let gg = i < 16 ? e ^ f ^ g : (e & f) | (~e & g)
                let x = ff &+ d &+ s2 &+ (w[i] ^ w[i + 4])
                let y = gg &+ h &+ s1 &+ w[i]
                (a, b, c, d) = (x, a, b.rotated(9), c)
                (e, f, g, h) = (y ^ y.rotated(9) ^ y.rotated(17), e, f.rotated(19), g)
            }
            state = zip(state, [a, b, c, d, e, f, g, h]).map(^)
        }
        return state.flatMap(\.bytes)
    }
}

enum CardSM4 {
    // Standard SM4 substitution table, GB/T 32907.
    private static let box: [UInt8] = [
        0xd6, 0x90, 0xe9, 0xfe, 0xcc, 0xe1, 0x3d, 0xb7, 0x16, 0xb6, 0x14, 0xc2, 0x28, 0xfb, 0x2c, 0x05,
        0x2b, 0x67, 0x9a, 0x76, 0x2a, 0xbe, 0x04, 0xc3, 0xaa, 0x44, 0x13, 0x26, 0x49, 0x86, 0x06, 0x99,
        0x9c, 0x42, 0x50, 0xf4, 0x91, 0xef, 0x98, 0x7a, 0x33, 0x54, 0x0b, 0x43, 0xed, 0xcf, 0xac, 0x62,
        0xe4, 0xb3, 0x1c, 0xa9, 0xc9, 0x08, 0xe8, 0x95, 0x80, 0xdf, 0x94, 0xfa, 0x75, 0x8f, 0x3f, 0xa6,
        0x47, 0x07, 0xa7, 0xfc, 0xf3, 0x73, 0x17, 0xba, 0x83, 0x59, 0x3c, 0x19, 0xe6, 0x85, 0x4f, 0xa8,
        0x68, 0x6b, 0x81, 0xb2, 0x71, 0x64, 0xda, 0x8b, 0xf8, 0xeb, 0x0f, 0x4b, 0x70, 0x56, 0x9d, 0x35,
        0x1e, 0x24, 0x0e, 0x5e, 0x63, 0x58, 0xd1, 0xa2, 0x25, 0x22, 0x7c, 0x3b, 0x01, 0x21, 0x78, 0x87,
        0xd4, 0x00, 0x46, 0x57, 0x9f, 0xd3, 0x27, 0x52, 0x4c, 0x36, 0x02, 0xe7, 0xa0, 0xc4, 0xc8, 0x9e,
        0xea, 0xbf, 0x8a, 0xd2, 0x40, 0xc7, 0x38, 0xb5, 0xa3, 0xf7, 0xf2, 0xce, 0xf9, 0x61, 0x15, 0xa1,
        0xe0, 0xae, 0x5d, 0xa4, 0x9b, 0x34, 0x1a, 0x55, 0xad, 0x93, 0x32, 0x30, 0xf5, 0x8c, 0xb1, 0xe3,
        0x1d, 0xf6, 0xe2, 0x2e, 0x82, 0x66, 0xca, 0x60, 0xc0, 0x29, 0x23, 0xab, 0x0d, 0x53, 0x4e, 0x6f,
        0xd5, 0xdb, 0x37, 0x45, 0xde, 0xfd, 0x8e, 0x2f, 0x03, 0xff, 0x6a, 0x72, 0x6d, 0x6c, 0x5b, 0x51,
        0x8d, 0x1b, 0xaf, 0x92, 0xbb, 0xdd, 0xbc, 0x7f, 0x11, 0xd9, 0x5c, 0x41, 0x1f, 0x10, 0x5a, 0xd8,
        0x0a, 0xc1, 0x31, 0x88, 0xa5, 0xcd, 0x7b, 0xbd, 0x2d, 0x74, 0xd0, 0x12, 0xb8, 0xe5, 0xb4, 0xb0,
        0x89, 0x69, 0x97, 0x4a, 0x0c, 0x96, 0x77, 0x7e, 0x65, 0xb9, 0xf1, 0x09, 0xc5, 0x6e, 0xc6, 0x84,
        0x18, 0xf0, 0x7d, 0xec, 0x3a, 0xdc, 0x4d, 0x20, 0x79, 0xee, 0x5f, 0x3e, 0xd7, 0xcb, 0x39, 0x48,
    ]

    private static func substitute(_ word: UInt32) -> UInt32 {
        word.bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32(box[Int($1)]) }
    }

    static func decryptionKeys(_ key: [UInt8]) -> [UInt32] {
        let fk: [UInt32] = [0xa3b1bac6, 0x56aa3350, 0x677d9197, 0xb27022dc]
        var k = zip(UInt32.words(key), fk).map(^)
        for i in 0..<32 {
            let ck = (0..<4).reduce(UInt32(0)) { ($0 << 8) | UInt32(((4 * i + $1) * 7) & 255) }
            let x = substitute(k[i + 1] ^ k[i + 2] ^ k[i + 3] ^ ck)
            k.append(k[i] ^ x ^ x.rotated(13) ^ x.rotated(23))
        }
        return Array(k.suffix(32).reversed())
    }

    static func decrypt(_ block: [UInt8], keys: [UInt32]) -> [UInt8] {
        var w = UInt32.words(block)
        for i in 0..<32 {
            let x = substitute(w[i + 1] ^ w[i + 2] ^ w[i + 3] ^ keys[i])
            let linear = x ^ x.rotated(2) ^ x.rotated(10) ^ x.rotated(18) ^ x.rotated(24)
            w.append(w[i] ^ linear)
        }
        return w.suffix(4).reversed().flatMap(\.bytes)
    }
}
