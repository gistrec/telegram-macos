import Foundation
import LoomCore

private protocol StoredBytes: RandomAccessCollection where Element == UInt8, Index == Int {
    func text(in range: Range<Int>) -> String?
}

extension Data: StoredBytes {
    fileprivate func text(in range: Range<Int>) -> String? {
        guard let text = String(data: self[range], encoding: .utf8) else { return nil }
        return text.utf8.count == range.count ? text : String(decoding: self[range], as: UTF8.self)
    }
}

extension Array: StoredBytes where Element == UInt8 {
    fileprivate func text(in range: Range<Int>) -> String? {
        let text = String(decoding: self[range], as: UTF8.self)
        guard text.utf8.count == range.count else { return nil }
        var largest: UInt8 = 0
        for i in range { largest = Swift.max(largest, self[i]) }
        return largest < 0xe0 || Data(text.utf8) == Data(self[range]) ? text : nil
    }
}

public enum LoomStoreCodec {
    public static let maxDepth = 16
    public static let maxNodes = 100_000
    public static let maxString = 1 << 20
    static let blobMagic = Data("LST1".utf8)
    private static let smallCount = 16
    private static let maxForms = 8

    private enum Tag: UInt8 {
        case null = 0
        case no = 1
        case yes = 2
        case int = 3
        case double = 4
        case string = 5
        case list = 6
        case record = 7
    }

    public static func encode(_ value: Value, limit: Int = Int.max) -> Data? {
        try? encodeChecked(value, limit: limit).get()
    }

    public static func encodeChecked(_ value: Value, limit: Int) -> Result<Data, LoomStoreError> {
        var writer = Writer(limit: limit)
        guard writer.value(value, depth: 0) else { return .failure(writer.error) }
        return .success(writer.out)
    }

    public static func decode(_ data: Data) -> Value? {
        let end = data.endIndex
        var offset = data.startIndex
        guard offset < end, let tag = Tag(rawValue: data[offset]) else { return nil }
        offset += 1
        guard tag.rawValue < Tag.list.rawValue else {
            if end - offset == 1, data[offset] == 0 { return tag == .list ? .list([]) : .record(LoomRecord()) }
            return end - offset < smallCount ? container(in: data) : container(in: [UInt8](data))
        }
        guard let value = scalar(tag, in: data, at: &offset, end: end), offset == end else { return nil }
        return value
    }

    private static func container<Bytes: StoredBytes>(in bytes: Bytes) -> Value? {
        var reader = Reader(bytes)
        guard let value = reader.value(depth: 0), reader.atEnd else { return nil }
        return value
    }

    @inline(__always)
    private static func varint<Bytes: StoredBytes>(in bytes: Bytes, at offset: inout Int, end: Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while offset < end {
            let byte = bytes[offset]
            offset += 1
            if shift == 63, byte > 1 { return nil }
            result |= UInt64(byte & 0x7f) << shift
            if byte < 0x80 { return result }
            shift += 7
        }
        return nil
    }

    @inline(__always)
    private static func string<Bytes: StoredBytes>(in bytes: Bytes, at offset: inout Int, end: Int) -> String? {
        guard let count = varint(in: bytes, at: &offset, end: end), count <= UInt64(maxString), count <= UInt64(end - offset) else { return nil }
        let start = offset
        offset += Int(count)
        return bytes.text(in: start..<offset)
    }

    @inline(__always)
    private static func scalar<Bytes: StoredBytes>(_ tag: Tag, in bytes: Bytes, at offset: inout Int, end: Int) -> Value? {
        switch tag {
        case .null: return .null
        case .no: return .bool(false)
        case .yes: return .bool(true)
        case .int:
            guard let z = varint(in: bytes, at: &offset, end: end) else { return nil }
            let n = Int64(bitPattern: (z >> 1) ^ (0 &- (z & 1)))
            guard let i = Int(exactly: n) else { return nil }
            return .int(i)
        case .double:
            guard end - offset >= 8 else { return nil }
            var bits: UInt64 = 0
            for i in 0..<8 { bits |= UInt64(bytes[offset + i]) << UInt64(i * 8) }
            offset += 8
            let d = Double(bitPattern: bits)
            return d.isFinite ? .double(d) : nil
        case .string:
            return string(in: bytes, at: &offset, end: end).map { .string($0) }
        case .list, .record:
            return nil
        }
    }

    @inline(__always)
    private static func varint(_ v: UInt64, _ append: (UInt8) -> Void) {
        var v = v
        while v >= 0x80 {
            append(UInt8(v & 0x7f) | 0x80)
            v >>= 7
        }
        append(UInt8(v))
    }

    static func encodeBlob(_ entries: [(String, Data)], capacity: Int = 0) -> Data {
        var out = Data()
        if capacity > 0 { out.reserveCapacity(capacity) }
        out.append(blobMagic)
        varint(UInt64(entries.count)) { out.append($0) }
        for (key, value) in entries {
            let text = key.utf8
            varint(UInt64(text.count)) { out.append($0) }
            out.append(contentsOf: text)
            out.append(value)
        }
        return out
    }

    public static func decodeBlob(_ data: Data, limits: LoomStoreLimits) -> [String: (Value, Data)]? {
        guard data.count >= blobMagic.count, data.prefix(blobMagic.count) == blobMagic else { return nil }
        var reader = Reader([UInt8](data))
        reader.skipMagic()
        guard let count = reader.varint(), count <= UInt64(limits.maxKeys) else { return nil }
        var out: [String: (Value, Data)] = [:]
        var previous: String?
        for _ in 0..<Int(count) {
            guard let key = reader.string(), LoomStoreKey.isValid(key, maxBytes: limits.maxKeyBytes) else { return nil }
            if let previous, !(previous < key) { return nil }
            previous = key
            let start = data.startIndex + reader.offset
            reader.nodes = 0
            guard let value = reader.value(depth: 0) else { return nil }
            out[key] = (value, data[start..<(data.startIndex + reader.offset)])
        }
        guard reader.atEnd else { return nil }
        return out
    }

    private struct Small {
        private static let null = Data([Tag.null.rawValue])
        private static let no = Data([Tag.no.rawValue])
        private static let yes = Data([Tag.yes.rawValue])

        var text = ""
        private var words: (UInt64, UInt64) = (0, 0)
        private var used = 0

        var count: Int { used + text.utf8.count }

        var data: Data {
            if used == 1 { return words.0 == 0 ? Self.null : words.0 == 1 ? Self.no : Self.yes }
            var bytes = (words.0.littleEndian, words.1.littleEndian)
            var out = Data(bytes: &bytes, count: used)
            if !text.isEmpty { out.append(contentsOf: text.utf8) }
            return out
        }

        mutating func append(_ byte: UInt8) {
            if used < 8 { words.0 |= UInt64(byte) << UInt64(used * 8) } else { words.1 |= UInt64(byte) << UInt64(used * 8 - 64) }
            used += 1
        }

        mutating func append(tag: Tag, bits: UInt64) {
            words = (UInt64(tag.rawValue) | bits << 8, bits >> 56)
            used = 9
        }
    }

    struct Writer {
        private static let maxOrdered = 8

        private var small = Small()
        private var bytes: [UInt8] = []
        private var isSmall = true
        private var ordered: [LoomShape]?
        private var needsNormalization = false
        var out: Data { isSmall ? small.data : Data(bytes) }
        private var isWithinLimit: Bool { (isSmall ? small.count : bytes.count) <= limit }
        var error: LoomStoreError { isWithinLimit ? .value : .quota }
        var nodes = 0
        let limit: Int

        init(limit: Int) { self.limit = limit }

        private mutating func grow() {
            guard isSmall else { return }
            isSmall = false
            bytes.reserveCapacity(64)
        }

        func canonicalValue(_ value: Value) -> Value? {
            guard needsNormalization else { return value }
            if case let .spans(spans) = value { return .string(spans.string) }
            return LoomStoreCodec.decode(out)
        }

        private mutating func byte(_ byte: UInt8) {
            if isSmall { small.append(byte) } else { bytes.append(byte) }
        }

        mutating func varint(_ v: UInt64) {
            LoomStoreCodec.varint(v) { byte($0) }
        }

        mutating func beginList(_ count: Int, depth: Int) -> Bool {
            nodes += 1
            guard nodes <= LoomStoreCodec.maxNodes, depth <= LoomStoreCodec.maxDepth else { return false }
            listHeader(count)
            return isWithinLimit
        }

        private mutating func listHeader(_ count: Int) {
            if count > 0 { grow() }
            byte(Tag.list.rawValue)
            varint(UInt64(count))
        }

        mutating func string(_ s: String) {
            let text = s.utf8
            varint(UInt64(text.count))
            if isSmall { small.text = s } else { bytes.append(contentsOf: text) }
        }

        private mutating func field(_ key: String, _ item: Value, depth: Int) -> Bool {
            guard key.utf8.count <= LoomStoreCodec.maxString else { return false }
            string(key)
            return value(item, depth: depth + 1)
        }

        private mutating func isOrdered(_ shape: LoomShape) -> Bool {
            let keys = shape.keys
            guard keys.count > 1, ordered?.contains(where: { $0 === shape }) != true else { return true }
            for i in 1..<keys.count where !(keys[i - 1] < keys[i]) { return false }
            if let held = ordered?.count, held < Self.maxOrdered { ordered?.append(shape) }
            return true
        }

        mutating func value(_ v: Value, depth: Int) -> Bool {
            nodes += 1
            guard nodes <= LoomStoreCodec.maxNodes, depth <= LoomStoreCodec.maxDepth, isWithinLimit else { return false }
            switch v {
            case .null:
                byte(Tag.null.rawValue)
            case let .bool(b):
                byte(b ? Tag.yes.rawValue : Tag.no.rawValue)
            case let .int(i):
                byte(Tag.int.rawValue)
                let n = Int64(i)
                varint(UInt64(bitPattern: (n << 1) ^ (n >> 63)))
            case let .double(d):
                guard d.isFinite else { return false }
                if isSmall {
                    small.append(tag: .double, bits: d.bitPattern)
                    break
                }
                bytes.append(Tag.double.rawValue)
                for shift in stride(from: 0, to: 64, by: 8) { bytes.append(UInt8(truncatingIfNeeded: d.bitPattern >> UInt64(shift))) }
            case let .string(s):
                guard s.utf8.count <= LoomStoreCodec.maxString else { return false }
                byte(Tag.string.rawValue)
                string(s)
            case let .spans(s):
                needsNormalization = true
                return value(.string(s.string), depth: depth)
            case let .list(l):
                if l.capacity > max(8, l.count * 2) { needsNormalization = true }
                if l.count > 1, ordered == nil { ordered = [] }
                listHeader(l.count)
                for e in l where !value(e, depth: depth + 1) { return false }
            case let .record(r):
                let keys = r.keys
                if !keys.isEmpty { grow() }
                byte(Tag.record.rawValue)
                let values = r.values
                if values.capacity > max(8, values.count * 2) { needsNormalization = true }
                varint(UInt64(keys.count))
                if isOrdered(r.shape) {
                    for i in keys.indices where !field(keys[i], values[i], depth: depth) { return false }
                } else {
                    needsNormalization = true
                    let order = keys.indices.sorted { keys[$0] < keys[$1] }
                    for i in order where !field(keys[i], values[i], depth: depth) { return false }
                }
            }
            return isWithinLimit
        }
    }

    private struct Form {
        let names: [Range<Int>]
        let shape: LoomShape
    }

    private struct Reader<Bytes: StoredBytes> {
        private let bytes: Bytes
        private let end: Int
        private var forms: [Form]?
        private(set) var offset: Int
        var nodes = 0

        init(_ bytes: Bytes) {
            self.bytes = bytes
            end = bytes.endIndex
            offset = bytes.startIndex
        }

        var atEnd: Bool { offset == end }

        mutating func skipMagic() {
            offset += LoomStoreCodec.blobMagic.count
            forms = []
        }

        mutating func varint() -> UInt64? { LoomStoreCodec.varint(in: bytes, at: &offset, end: end) }

        mutating func string() -> String? { LoomStoreCodec.string(in: bytes, at: &offset, end: end) }

        private mutating func childCount(minBytes: Int) -> Int? {
            guard let count = varint(), count <= UInt64((end - offset) / minBytes),
                  count <= UInt64(LoomStoreCodec.maxNodes - nodes) else { return nil }
            return Int(count)
        }

        mutating func value(depth: Int) -> Value? {
            nodes += 1
            guard nodes <= LoomStoreCodec.maxNodes, depth <= LoomStoreCodec.maxDepth, offset < end,
                  let tag = Tag(rawValue: bytes[offset]) else { return nil }
            offset += 1
            switch tag {
            case .list:
                guard let count = childCount(minBytes: 1) else { return nil }
                if count == 0 { return .list([]) }
                let isFirst = forms == nil && count > 1
                if isFirst { forms = [] }
                defer { if isFirst { forms = nil } }
                var list: [Value] = []
                list.reserveCapacity(count)
                for _ in 0..<count {
                    guard let e = value(depth: depth + 1) else { return nil }
                    list.append(e)
                }
                return .list(list)
            case .record:
                return record(depth: depth)
            default:
                return LoomStoreCodec.scalar(tag, in: bytes, at: &offset, end: end)
            }
        }

        private mutating func record(depth: Int) -> Value? {
            guard let count = childCount(minBytes: 2) else { return nil }
            if count == 0 { return .record(LoomRecord()) }
            let known = forms?.firstIndex { $0.names.count == count && repeats($0.names[0]) }
            let form = known.flatMap { forms?[$0] }
            var matched = 0
            var names: [Range<Int>] = []
            var keys: [String] = []
            var values: [Value] = []
            values.reserveCapacity(count)
            for i in 0..<count {
                if matched == i, let form, repeats(form.names[i]) {
                    offset += form.names[i].count
                    matched += 1
                } else {
                    if matched == i {
                        if forms != nil { names.reserveCapacity(count) }
                        keys.reserveCapacity(count)
                        if let form {
                            names.append(contentsOf: form.names[..<i])
                            keys.append(contentsOf: form.shape.keys[..<i])
                        }
                    }
                    let start = offset
                    guard let key = string() else { return nil }
                    if let last = keys.last, !(last < key) { return nil }
                    if forms != nil { names.append(start..<offset) }
                    keys.append(key)
                }
                guard let item = value(depth: depth + 1) else { return nil }
                values.append(item)
            }
            if let form, matched == count { return .record(LoomRecord(shape: form.shape, values: values)) }
            let shape = LoomShape.of(sorted: keys)
            guard let held = forms?.count else { return .record(LoomRecord(shape: shape, values: values)) }
            let read = Form(names: names, shape: shape)
            if let known {
                forms?[known] = read
            } else if held < LoomStoreCodec.maxForms {
                forms?.append(read)
            } else {
                forms?[nodes % LoomStoreCodec.maxForms] = read
            }
            return .record(LoomRecord(shape: shape, values: values))
        }

        private func repeats(_ name: Range<Int>) -> Bool {
            guard name.count <= end - offset else { return false }
            for i in 0..<name.count where bytes[name.lowerBound + i] != bytes[offset + i] { return false }
            return true
        }
    }
}
