// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Minimal gzip reader (RFC 1951/1952) for the Antalia front-end data. Plain Swift, so Linux tests and the extension run the
/// same code. Output is bounded and checked against the stored length and CRC-32.
enum Gunzip {
    enum Failure: Error { case corrupt, tooLarge }

    static func decode(_ data: Data, maximum: Int = 32 * 1_048_576) throws -> Data {
        let input = [UInt8](data)
        guard input.count >= 18, input[0] == 0x1f, input[1] == 0x8b, input[2] == 8 else { throw Failure.corrupt }
        let flags = input[3]
        var p = 10
        if flags & 4 != 0 { guard p + 2 <= input.count else { throw Failure.corrupt }; p += 2 + Int(input[p]) + Int(input[p + 1]) << 8 }
        for bit in [UInt8(8), 16] where flags & bit != 0 {
            while p < input.count, input[p] != 0 { p += 1 }
            p += 1
        }
        if flags & 2 != 0 { p += 2 }
        guard p < input.count - 8 else { throw Failure.corrupt }
        func u32(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(input[o + $1]) << (8 * UInt32($1)) } }
        let size = Int(u32(input.count - 4))
        guard size <= maximum else { throw Failure.tooLarge }
        var inflater = Inflater(input: input, position: p, end: input.count - 8, size: size)
        try inflater.run()
        guard inflater.output.count == size, crc32(inflater.output) == u32(input.count - 8) else { throw Failure.corrupt }
        return Data(inflater.output)
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        let table = (0..<256).map { i -> UInt32 in (0..<8).reduce(UInt32(i)) { c, _ in c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 } }
        return ~bytes.reduce(0xFFFF_FFFF) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }

    private struct Huffman {
        var count = [Int](repeating: 0, count: 16), symbol: [Int]
        init(_ lengths: ArraySlice<Int>) throws {
            symbol = [Int](repeating: 0, count: lengths.count)
            for l in lengths { count[l] += 1 }
            var left = 1
            for l in 1..<16 { left = left << 1 - count[l]; if left < 0 { throw Failure.corrupt } }
            var offsets = [Int](repeating: 0, count: 16)
            for l in 1..<15 { offsets[l + 1] = offsets[l] + count[l] }
            for (s, l) in lengths.enumerated() where l != 0 { symbol[offsets[l]] = s; offsets[l] += 1 }
            count[0] = 0
        }
    }

    private struct Inflater {
        let input: [UInt8], end: Int, size: Int
        var position: Int, bitBuffer = 0, bitCount = 0
        var output: [UInt8] = []
        init(input: [UInt8], position: Int, end: Int, size: Int) {
            self.input = input; self.position = position; self.end = end; self.size = size
            output.reserveCapacity(size)
        }

        mutating func bits(_ need: Int) throws -> Int {
            while bitCount < need {
                guard position < end else { throw Failure.corrupt }
                bitBuffer |= Int(input[position]) << bitCount; position += 1; bitCount += 8
            }
            defer { bitBuffer >>= need; bitCount -= need }
            return bitBuffer & ((1 << need) - 1)
        }
        mutating func symbol(_ h: Huffman) throws -> Int {
            var code = 0, first = 0, index = 0
            for length in 1..<16 {
                code |= try bits(1)
                let count = h.count[length]
                if code - count < first { return h.symbol[index + code - first] }
                index += count; first = (first + count) << 1; code <<= 1
            }
            throw Failure.corrupt
        }

        static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
        static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
        static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
        static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
        static let codeOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

        mutating func run() throws {
            var last = false
            while !last {
                last = try bits(1) == 1
                switch try bits(2) {
                case 0:
                    bitBuffer = 0; bitCount = 0
                    guard position + 4 <= end else { throw Failure.corrupt }
                    let length = Int(input[position]) | Int(input[position + 1]) << 8
                    position += 4
                    guard position + length <= end, output.count + length <= size else { throw Failure.corrupt }
                    output.append(contentsOf: input[position..<(position + length)]); position += length
                case 1:
                    let lengths = [Int](repeating: 8, count: 144) + [Int](repeating: 9, count: 112) + [Int](repeating: 7, count: 24) + [Int](repeating: 8, count: 8)
                    try block(Huffman(lengths[...]), Huffman([Int](repeating: 5, count: 30)[...]))
                case 2:
                    let literals = try bits(5) + 257, distances = try bits(5) + 1, codes = try bits(4) + 4
                    guard literals <= 286, distances <= 30 else { throw Failure.corrupt }
                    var lengths = [Int](repeating: 0, count: 19)
                    for i in 0..<codes { lengths[Self.codeOrder[i]] = try bits(3) }
                    let codeTable = try Huffman(lengths[...])
                    lengths = []
                    while lengths.count < literals + distances {
                        let s = try symbol(codeTable)
                        if s < 16 { lengths.append(s); continue }
                        if s == 16 && lengths.isEmpty { throw Failure.corrupt }
                        let value = s == 16 ? lengths.last! : 0
                        let times = s == 16 ? 3 + (try bits(2)) : s == 17 ? 3 + (try bits(3)) : 11 + (try bits(7))
                        guard lengths.count + times <= literals + distances else { throw Failure.corrupt }
                        lengths += [Int](repeating: value, count: times)
                    }
                    try block(Huffman(lengths[..<literals]), Huffman(lengths[literals...]))
                default: throw Failure.corrupt
                }
            }
        }

        private mutating func block(_ literal: Huffman, _ distance: Huffman) throws {
            while true {
                let s = try symbol(literal)
                if s < 256 { guard output.count < size else { throw Failure.corrupt }; output.append(UInt8(s)); continue }
                if s == 256 { return }
                guard s < 286 else { throw Failure.corrupt }
                let length = Self.lengthBase[s - 257] + (try bits(Self.lengthExtra[s - 257]))
                let d = try symbol(distance)
                guard d < 30 else { throw Failure.corrupt }
                let back = Self.distanceBase[d] + (try bits(Self.distanceExtra[d]))
                guard back <= output.count, output.count + length <= size else { throw Failure.corrupt }
                for _ in 0..<length { output.append(output[output.count - back]) }
            }
        }
    }
}
