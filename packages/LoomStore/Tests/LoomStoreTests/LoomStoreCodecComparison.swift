import Foundation
import LoomCore
@testable import LoomStore

struct LoomStoreCodecComparison {
    private(set) var inputs = 0
    private(set) var accepted = 0
    private(set) var failure = ""
    private var state: UInt64

    private static let texts = [
        "", "a", "id", "peerId", "peer:2:42", "\u{feff}", "\u{feff}hello", "a\u{feff}b", "e\u{301}", "é", "\u{0}", "Привет, как дела?",
        "語", "日本語のテキスト", "🔑", "👨‍👩‍👧 family", "\u{fffd}", "\u{ffff}", "A longer line of plain text that never fits into a small string",
        "Длинная строка, которая не помещается в маленькую",
    ]
    private static let names = ["author", "count", "id", "isMuted", "kind", "language of the text", "peerId", "title", "é", "語", "🔑", "\u{feff}k"]
    private static let bytes: [UInt8] = [0, 1, 2, 5, 6, 7, 8, 0x61, 0x7f, 0x80, 0x90, 0x9f, 0xa0, 0xbb, 0xbf, 0xc0, 0xc2, 0xd0, 0xe0, 0xed, 0xef, 0xf0, 0xf4, 0xf5, 0xff]

    init(seed: UInt64) { state = seed }

    private mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }

    private mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }

    private mutating func value(depth: Int) -> Value {
        switch int(depth > 17 ? 7 : 11) {
        case 0: return .null
        case 1: return .bool(int(2) == 0)
        case 2: return .int(int(300) - 150)
        case 3: return .int(Int(truncatingIfNeeded: next()))
        case 4: return .double([0, -0.0, 1.5, .nan, .infinity, .greatestFiniteMagnitude, .leastNonzeroMagnitude, Double(bitPattern: next())][int(8)])
        case 5: return .string(Self.texts[int(Self.texts.count)])
        case 6: return int(8) == 0 ? .spans(LoomParsedSpans(plain: Self.texts[int(Self.texts.count)])) : .string(String(next()))
        case 7:
            var list = (0..<int(4)).map { _ in value(depth: depth + 1) }
            if int(16) == 0 { list.reserveCapacity(40) }
            return .list(list)
        case 8: return .record(record(names(), depth: depth))
        case 9:
            let shared = names(), other = names()
            return .list((0..<int(6)).map { _ in .record(record(int(4) == 0 ? other : shared, depth: depth + 1)) })
        default:
            var nested = Value.list([])
            for _ in 0..<int(18) { nested = .list([nested]) }
            return nested
        }
    }

    private mutating func names() -> [String] {
        var out = Self.names.filter { _ in int(3) == 0 }
        if int(30) == 0, out.count > 1 { out.swapAt(0, out.count - 1) }
        if int(60) == 0, let last = out.last { out.append(last) }
        return out
    }

    private mutating func record(_ names: [String], depth: Int) -> LoomRecord {
        LoomRecord(shape: .of(sorted: names), values: names.map { _ in value(depth: depth + 1) })
    }

    private mutating func damage(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        for _ in 0..<(1 + int(3)) where !bytes.isEmpty {
            let at = int(bytes.count), byte = int(2) == 0 ? Self.bytes[int(Self.bytes.count)] : UInt8(truncatingIfNeeded: next())
            switch int(5) {
            case 0: bytes.remove(at: at)
            case 1: bytes.insert(byte, at: at)
            case 2: bytes.removeLast(bytes.count - at)
            default: bytes[at] = byte
            }
        }
        return Data(bytes)
    }

    private mutating func placed(_ data: Data) -> Data {
        guard int(2) == 0 else { return data }
        let front = int(5)
        return (Data(repeating: 0xf0, count: front) + data + Data([5, 1]))[front..<(front + data.count)]
    }

    private static func same(_ a: Value, _ b: Value) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case let (.bool(x), .bool(y)): return x == y
        case let (.int(x), .int(y)): return x == y
        case let (.double(x), .double(y)): return x.bitPattern == y.bitPattern
        case let (.string(x), .string(y)): return x.utf8.elementsEqual(y.utf8)
        case let (.spans(x), .spans(y)): return x === y
        case let (.list(x), .list(y)): return x.count == y.count && zip(x, y).allSatisfy { same($0, $1) }
        case let (.record(x), .record(y)):
            return x.count == y.count && zip(x.keys, y.keys).allSatisfy { $0.utf8.elementsEqual($1.utf8) } && zip(x.values, y.values).allSatisfy { same($0, $1) }
        default: return false
        }
    }

    private static func sameResult(_ a: Value?, _ b: Value?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return same(a, b)
    }

    private mutating func expect(_ isEqual: Bool, _ what: String, _ input: @autoclosure () -> String) -> Bool {
        if !isEqual { failure = "\(what): \(input())" }
        return isEqual
    }

    private static func hex(_ data: Data) -> String { data.map { String($0, radix: 16) }.joined(separator: " ") }

    mutating func decodes(_ data: Data) -> Bool {
        inputs += 1
        let input = placed(data)
        let expected = LoomStoreCodecReference.decode(input)
        if expected != nil { accepted += 1 }
        return expect(Self.sameResult(LoomStoreCodec.decode(input), expected), "decode", Self.hex(input))
    }

    mutating func decodesBlob(_ data: Data, limits: LoomStoreLimits) -> Bool {
        inputs += 1
        let input = placed(data)
        let result = LoomStoreCodec.decodeBlob(input, limits: limits)
        guard let expected = LoomStoreCodecReference.decodeBlob(input, limits: limits) else { return expect(result == nil, "blob accepted", Self.hex(input)) }
        accepted += 1
        guard let result, result.count == expected.count else { return expect(false, "blob refused", Self.hex(input)) }
        let isSame = expected.allSatisfy { key, entry in
            guard let at = result.index(forKey: key), result[at].key.utf8.elementsEqual(key.utf8) else { return false }
            let found = result[at].value
            return Self.same(found.0, entry.0) && found.1 == entry.1 && found.1.startIndex == entry.1.startIndex
        }
        return expect(isSame, "blob", Self.hex(input))
    }

    mutating func encodes(_ value: Value) -> Bool {
        let whole = LoomStoreCodecReference.encodeChecked(value, limit: .max)
        let size = (try? whole.get())?.count ?? 40
        for limit in [Int.max, size, size - 1, int(size + 1)] {
            inputs += 1
            let isSame = LoomStoreCodec.encodeChecked(value, limit: limit) == LoomStoreCodecReference.encodeChecked(value, limit: limit)
            guard expect(isSame, "encode with limit \(limit)", String(reflecting: value)) else { return false }
        }
        var writer = LoomStoreCodec.Writer(limit: .max), reference = LoomStoreCodecReference.Writer(limit: .max)
        let isSame = writer.value(value, depth: 0) == reference.value(value, depth: 0) && writer.nodes == reference.nodes && writer.out == reference.out
        guard expect(isSame, "writer", String(reflecting: value)) else { return false }
        guard case let .success(old) = whole, let new = LoomStoreCodec.encode(value) else { return true }
        let oldReadsNew = LoomStoreCodecReference.decode(new), newReadsOld = LoomStoreCodec.decode(old)
        guard expect(Self.sameResult(oldReadsNew, newReadsOld), "exchange", Self.hex(old)) else { return false }
        if let oldReadsNew, let newReadsOld {
            let isStable = LoomStoreCodecReference.encode(newReadsOld) == old && LoomStoreCodec.encode(oldReadsNew) == new
            guard expect(isStable, "written again", Self.hex(old)) else { return false }
        }
        return expect(Self.sameResult(writer.canonicalValue(value), reference.canonicalValue(value)), "canonical", String(reflecting: value))
    }

    mutating func step() -> Bool {
        let value = value(depth: 0)
        guard encodes(value) else { return false }
        if let data = LoomStoreCodecReference.encode(value) {
            guard decodes(data) else { return false }
            for _ in 0..<4 where !decodes(damage(data)) { return false }
        }
        let text = Data((0..<int(20)).map { _ in Self.bytes[int(Self.bytes.count)] })
        guard decodes(Data([5, UInt8(text.count)]) + text), decodes(Data([7, 1, UInt8(text.count)]) + text + Data([0])) else { return false }

        let keys = names().filter { !$0.isEmpty }
        let entries = keys.compactMap { key in LoomStoreCodecReference.encode(self.value(depth: 12)).map { (key, $0) } }
        let blob = LoomStoreCodecReference.encodeBlob(entries)
        guard expect(LoomStoreCodec.encodeBlob(entries, capacity: int(100)) == blob, "encode a blob", Self.hex(blob)) else { return false }
        for limits in [LoomStoreLimits(), LoomStoreLimits(maxKeys: 3, maxKeyBytes: 6)] {
            guard decodesBlob(blob, limits: limits), decodesBlob(damage(blob), limits: limits) else { return false }
        }
        return true
    }

    mutating func everyPosition(_ data: Data, blob: Bool) -> Bool {
        let limits = LoomStoreLimits()
        for at in data.indices {
            for byte in Self.bytes {
                var changed = data
                changed[at] = byte
                guard blob ? decodesBlob(changed, limits: limits) : decodes(changed) else { return false }
            }
            guard blob ? decodesBlob(Data(data[..<at]), limits: limits) : decodes(Data(data[..<at])) else { return false }
        }
        return true
    }
}
