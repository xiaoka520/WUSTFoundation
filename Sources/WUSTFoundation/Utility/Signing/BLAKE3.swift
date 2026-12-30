import Foundation
enum BLAKE3 {
    static let blockLen = 64
    static let chunkLen = 1024
    static let flagChunkStart: UInt32 = 1
    static let flagChunkEnd: UInt32 = 2
    static let flagParent: UInt32 = 4
    static let flagRoot: UInt32 = 8
    static let flagKeyedHash: UInt32 = 16
    static let iv: [UInt32] = [
        0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
        0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
    ]
    static let msgPermutation: [Int] = [
        2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8,
    ]
    @inline(__always)
    static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }
    @inline(__always)
    static func mix(_ s: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int,
                    _ mx: UInt32, _ my: UInt32) {
        s[a] = s[a] &+ s[b] &+ mx
        s[d] = rotr(s[d] ^ s[a], 16)
        s[c] = s[c] &+ s[d]
        s[b] = rotr(s[b] ^ s[c], 12)
        s[a] = s[a] &+ s[b] &+ my
        s[d] = rotr(s[d] ^ s[a], 8)
        s[c] = s[c] &+ s[d]
        s[b] = rotr(s[b] ^ s[c], 7)
    }
    static func round(_ s: inout [UInt32], _ m: [UInt32]) {
        mix(&s, 0, 4, 8, 12, m[0], m[1])
        mix(&s, 1, 5, 9, 13, m[2], m[3])
        mix(&s, 2, 6, 10, 14, m[4], m[5])
        mix(&s, 3, 7, 11, 15, m[6], m[7])
        mix(&s, 0, 5, 10, 15, m[8], m[9])
        mix(&s, 1, 6, 11, 12, m[10], m[11])
        mix(&s, 2, 7, 8, 13, m[12], m[13])
        mix(&s, 3, 4, 9, 14, m[14], m[15])
    }
    static func permute(_ m: [UInt32]) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 { out[i] = m[msgPermutation[i]] }
        return out
    }
    static func compress(_ cv: [UInt32], _ blockWords: [UInt32], counter: UInt64,
                         blockLength: UInt32, flags: UInt32) -> [UInt32] {
        var s = [UInt32](repeating: 0, count: 16)
        for i in 0..<8 { s[i] = cv[i] }
        s[8] = iv[0]; s[9] = iv[1]; s[10] = iv[2]; s[11] = iv[3]
        s[12] = UInt32(truncatingIfNeeded: counter)
        s[13] = UInt32(truncatingIfNeeded: counter >> 32)
        s[14] = blockLength
        s[15] = flags
        var m = blockWords
        for r in 0..<7 {
            round(&s, m)
            if r < 6 { m = permute(m) }
        }
        for i in 0..<8 {
            s[i] ^= s[i + 8]
            s[i + 8] ^= cv[i]
        }
        return s
    }
    static func words(from bytes: ArraySlice<UInt8>) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: 16)
        var idx = 0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let end = min(i + 4, bytes.count)
            var w: UInt32 = 0
            var shift: UInt32 = 0
            for j in i..<end {
                w |= UInt32(bytes[bytes.startIndex + j]) << shift
                shift += 8
            }
            out[idx] = w
            idx += 1
        }
        return out
    }
    struct Output {
        var inputCV: [UInt32]
        var blockWords: [UInt32]
        var counter: UInt64
        var blockLength: UInt32
        var flags: UInt32
        func chainingValue() -> [UInt32] {
            Array(compress(inputCV, blockWords, counter: counter,
                           blockLength: blockLength, flags: flags).prefix(8))
        }
        func rootBytes(_ count: Int) -> [UInt8] {
            var out: [UInt8] = []
            var outputBlockCounter: UInt64 = 0
            while out.count < count {
                let words = compress(inputCV, blockWords, counter: outputBlockCounter,
                                     blockLength: blockLength, flags: flags | flagRoot)
                for w in words {
                    out.append(UInt8(truncatingIfNeeded: w))
                    out.append(UInt8(truncatingIfNeeded: w >> 8))
                    out.append(UInt8(truncatingIfNeeded: w >> 16))
                    out.append(UInt8(truncatingIfNeeded: w >> 24))
                }
                outputBlockCounter += 1
            }
            return Array(out.prefix(count))
        }
    }
    struct ChunkState {
        var cv: [UInt32]
        var chunkCounter: UInt64
        var block: [UInt8] = []
        var blocksCompressed: Int = 0
        var flags: UInt32
        var len: Int { blocksCompressed * blockLen + block.count }
        var startFlag: UInt32 { blocksCompressed == 0 ? flagChunkStart : 0 }
        mutating func update(_ input: ArraySlice<UInt8>) {
            var rest = input
            while !rest.isEmpty {
                if block.count == blockLen {
                    cv = Array(BLAKE3.compress(cv, BLAKE3.words(from: block[...]),
                                               counter: chunkCounter,
                                               blockLength: UInt32(blockLen),
                                               flags: flags | startFlag).prefix(8))
                    blocksCompressed += 1
                    block.removeAll(keepingCapacity: true)
                }
                let take = min(blockLen - block.count, rest.count)
                block.append(contentsOf: rest.prefix(take))
                rest = rest.dropFirst(take)
            }
        }
        func output() -> Output {
            let words = BLAKE3.words(from: block[...])
            return Output(inputCV: cv, blockWords: words, counter: chunkCounter,
                          blockLength: UInt32(block.count),
                          flags: flags | startFlag | flagChunkEnd)
        }
    }
    static func keyedHash(key: [UInt8], input: [UInt8], outputLength: Int = 32) -> [UInt8] {
        precondition(key.count == 32, "BLAKE3 keyed hash 需要 32 字节 key")
        var cv = [UInt32](repeating: 0, count: 8)
        let kw = words(from: key[...])
        for i in 0..<8 { cv[i] = kw[i] }
        let flags = flagKeyedHash
        var chunk = ChunkState(cv: cv, chunkCounter: 0, flags: flags)
        var stack: [[UInt32]] = []
        var rest = input[...]
        if input.isEmpty {
        }
        while !rest.isEmpty {
            if chunk.len == chunkLen {
                let ccv = chunk.output().chainingValue()
                let totalChunks = chunk.chunkCounter + 1
                var newCV = ccv
                var total = totalChunks
                while total & 1 == 0 {
                    let left = stack.removeLast()
                    newCV = Array(compress(cv, left + newCV, counter: 0,
                                           blockLength: UInt32(blockLen),
                                           flags: flags | flagParent).prefix(8))
                    total >>= 1
                }
                stack.append(newCV)
                chunk = ChunkState(cv: cv, chunkCounter: totalChunks, flags: flags)
            }
            let take = min(chunkLen - chunk.len, rest.count)
            chunk.update(rest.prefix(take))
            rest = rest.dropFirst(take)
        }
        var output = chunk.output()
        while !stack.isEmpty {
            let left = stack.removeLast()
            output = Output(inputCV: cv, blockWords: left + output.chainingValue(),
                            counter: 0, blockLength: UInt32(blockLen),
                            flags: flags | flagParent)
        }
        return output.rootBytes(outputLength)
    }
    static func keyedHashHex(key: String, data: String, prefixBytes: Int) -> String {
        let bytes = keyedHash(key: Array(key.utf8), input: Array(data.utf8))
        return bytes.prefix(prefixBytes).map { String(format: "%02x", $0) }.joined()
    }
}
