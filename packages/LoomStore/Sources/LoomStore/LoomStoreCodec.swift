import Foundation
import LoomCore

protocol LoomStoreBytes {
    static var isBuffered: Bool { get }
    var data: Data { get set }
    var count: Int { get }
    mutating func append(_ byte: UInt8)
    mutating func append(_ data: Data)
    mutating func append(contentsOf text: String.UTF8View)
}

extension Data: LoomStoreBytes {
    static var isBuffered: Bool { false }
    var data: Data {
        get { self }
        set { self = newValue }
    }
}

private struct LoomStoreBuffer: LoomStoreBytes {
    private static let size = 960
    private static let longText = 512
    static var isBuffered: Bool { true }

    var data: Data
    private var pending: [UInt8] = []

    init(_ data: Data) {
        self.data = data
        pending.reserveCapacity(Self.size)
    }

    var count: Int { data.count + pending.count }

    mutating func append(_ byte: UInt8) { pending.append(byte) }
    mutating func append(_ data: Data) { pending.append(contentsOf: data) }

    mutating func append(contentsOf text: String.UTF8View) {
        let isLong = text.count >= Self.longText
        if isLong || pending.count + text.count > Self.size { flush() }
        if isLong { data.append(contentsOf: text) } else { pending.append(contentsOf: text) }
    }

    mutating func flush() {
        data.append(contentsOf: pending)
        pending.removeAll(keepingCapacity: true)
    }
}

public enum LoomStoreCodec {
    public static let maxDepth = 16
    public static let maxNodes = 100_000
    public static let maxString = 1 << 20
    static let blobMagic = Data("LST1".utf8)

    private enum Tag: UInt8 {
        case null = 0
        case no = 1
        case yes = 2
        case int = 3
        case double = 4
        case string = 5
        case list = 6
        case record = 7

        var hasItems: Bool { rawValue >= Tag.list.rawValue }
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
        var reader = Reader(data)
        guard let value = reader.value(depth: 0), reader.atEnd else { return nil }
        return value
    }

    static func encodeBlob(_ entries: [(String, Data)], capacity: Int = 0) -> Data {
        var writer = Writer(limit: Int.max)
        if capacity > 0 { writer.out.reserveCapacity(capacity) }
        writer.out.append(blobMagic)
        writer.varint(UInt64(entries.count))
        for (key, value) in entries {
            writer.string(key)
            writer.out.append(value)
        }
        return writer.out
    }

    public static func decodeBlob(_ data: Data, limits: LoomStoreLimits) -> [String: (Value, Data)]? {
        guard data.count >= blobMagic.count, data.prefix(blobMagic.count) == blobMagic else { return nil }
        var reader = Reader(data.suffix(from: data.startIndex + blobMagic.count))
        guard let count = reader.varint(), count <= UInt64(limits.maxKeys) else { return nil }
        var shapes: [LoomShape]? = []
        var out: [String: (Value, Data)] = [:]
        var previous: String?
        for _ in 0..<Int(count) {
            guard let key = reader.string(), LoomStoreKey.isValid(key, maxBytes: limits.maxKeyBytes) else { return nil }
            if let previous, !(previous < key) { return nil }
            previous = key
            let start = reader.offset
            reader.nodes = 0
            guard let value = reader.value(depth: 0, shapes: &shapes) else { return nil }
            out[key] = (value, reader.data[start..<reader.offset])
        }
        guard reader.atEnd else { return nil }
        return out
    }

    typealias Writer = Output<Data>

    struct Output<Bytes: LoomStoreBytes> {
        var out: Bytes
        private var needsNormalization = false
        var error: LoomStoreError { out.count > limit ? .quota : .value }
        var nodes = 0
        let limit: Int

        init(limit: Int) where Bytes == Data { self.init(Data(), limit: limit) }

        private init(_ out: Bytes, limit: Int) {
            self.out = out
            self.limit = limit
        }

        private mutating func buffered(_ v: Value, depth: Int) -> Bool {
            var rows = Output<LoomStoreBuffer>(LoomStoreBuffer(out.data), limit: limit)
            out.data = Data()
            rows.nodes = nodes - 1
            let isWritten = rows.value(v, depth: depth)
            rows.out.flush()
            out.data = rows.out.data
            nodes = rows.nodes
            if rows.needsNormalization { needsNormalization = true }
            return isWritten
        }

        func canonicalValue(_ value: Value) -> Value? {
            guard needsNormalization else { return value }
            if case let .spans(spans) = value { return .string(spans.string) }
            return LoomStoreCodec.decode(out.data)
        }

        mutating func varint(_ v: UInt64) {
            var v = v
            while v >= 0x80 {
                out.append(UInt8(v & 0x7f) | 0x80)
                v >>= 7
            }
            out.append(UInt8(v))
        }

        mutating func beginList(_ count: Int, depth: Int) -> Bool {
            nodes += 1
            guard nodes <= LoomStoreCodec.maxNodes, depth <= LoomStoreCodec.maxDepth else { return false }
            listHeader(count)
            return out.count <= limit
        }

        private mutating func listHeader(_ count: Int) {
            out.append(Tag.list.rawValue)
            varint(UInt64(count))
        }

        mutating func string(_ s: String) {
            let bytes = s.utf8
            varint(UInt64(bytes.count))
            out.append(contentsOf: bytes)
        }

        private mutating func field(_ key: String, _ item: Value, depth: Int) -> Bool {
            guard key.utf8.count <= LoomStoreCodec.maxString else { return false }
            string(key)
            return value(item, depth: depth + 1)
        }

        mutating func value(_ v: Value, depth: Int) -> Bool {
            nodes += 1
            guard nodes <= LoomStoreCodec.maxNodes, depth <= LoomStoreCodec.maxDepth, out.count <= limit else { return false }
            switch v {
            case .null:
                out.append(Tag.null.rawValue)
            case let .bool(b):
                out.append(b ? Tag.yes.rawValue : Tag.no.rawValue)
            case let .int(i):
                out.append(Tag.int.rawValue)
                let n = Int64(i)
                varint(UInt64(bitPattern: (n << 1) ^ (n >> 63)))
            case let .double(d):
                guard d.isFinite else { return false }
                out.append(Tag.double.rawValue)
                var bits = d.bitPattern.littleEndian
                out.append(Data(bytes: &bits, count: 8))
            case let .string(s):
                guard s.utf8.count <= LoomStoreCodec.maxString else { return false }
                out.append(Tag.string.rawValue)
                string(s)
            case let .spans(s):
                needsNormalization = true
                return value(.string(s.string), depth: depth)
            case let .list(l):
                if !Bytes.isBuffered, l.count > 1 { return buffered(v, depth: depth) }
                if l.capacity > max(8, l.count * 2) { needsNormalization = true }
                listHeader(l.count)
                for e in l where !value(e, depth: depth + 1) { return false }
            case let .record(r):
                if !Bytes.isBuffered, !r.isEmpty { return buffered(v, depth: depth) }
                out.append(Tag.record.rawValue)
                let keys = r.keys
                let values = r.values
                if values.capacity > max(8, values.count * 2) { needsNormalization = true }
                varint(UInt64(keys.count))
                if keys.indices.dropFirst().contains(where: { !(keys[$0 - 1] < keys[$0]) }) {
                    needsNormalization = true
                    let order = keys.indices.sorted { keys[$0] < keys[$1] }
                    for i in order where !field(keys[i], values[i], depth: depth) { return false }
                } else {
                    for i in keys.indices where !field(keys[i], values[i], depth: depth) { return false }
                }
            }
            return out.count <= limit
        }
    }

    struct Reader {
        private static let maxShapes = 8

        let data: Data
        private let end: Int
        var offset: Int
        var nodes = 0

        init(_ data: Data) {
            self.data = data
            self.end = data.endIndex
            self.offset = data.startIndex
        }

        var atEnd: Bool { offset == end }

        mutating func byte() -> UInt8? {
            guard offset < end else { return nil }
            defer { offset += 1 }
            return data[offset]
        }

        mutating func varint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while let b = byte() {
                if shift == 63, b > 1 { return nil }
                result |= UInt64(b & 0x7f) &<< shift
                if b & 0x80 == 0 { return result }
                shift += 7
            }
            return nil
        }

        mutating func string() -> String? {
            guard let n = varint(), n <= UInt64(LoomStoreCodec.maxString), n <= UInt64(end - offset) else { return nil }
            let end = offset + Int(n)
            let bytes = data[offset..<end]
            offset = end
            guard let text = String(data: bytes, encoding: .utf8) else { return nil }
            if text.utf8.count == bytes.count { return text }
            return String(decoding: bytes, as: UTF8.self)
        }

        private func repeats(_ key: String) -> Bool {
            let bytes = key.utf8
            guard bytes.count < min(0x80, end - offset), data[offset] == UInt8(bytes.count) else { return false }
            var at = offset + 1
            for byte in bytes {
                if data[at] != byte { return false }
                at += 1
            }
            return true
        }

        @inline(__always)
        private mutating func nextTag(depth: Int) -> Tag? {
            nodes += 1
            guard nodes <= LoomStoreCodec.maxNodes, depth <= LoomStoreCodec.maxDepth, let raw = byte() else { return nil }
            return Tag(rawValue: raw)
        }

        mutating func value(depth: Int) -> Value? {
            guard let tag = nextTag(depth: depth) else { return nil }
            guard tag.hasItems else { return scalar(tag) }
            var shapes: [LoomShape]?
            return items(tag, depth: depth, shapes: &shapes)
        }

        mutating func value(depth: Int, shapes: inout [LoomShape]?) -> Value? {
            guard let tag = nextTag(depth: depth) else { return nil }
            return tag.hasItems ? items(tag, depth: depth, shapes: &shapes) : scalar(tag)
        }

        @inline(__always)
        private mutating func scalar(_ tag: Tag) -> Value? {
            switch tag {
            case .null: return .null
            case .no: return .bool(false)
            case .yes: return .bool(true)
            case .int:
                guard let z = varint() else { return nil }
                let n = Int64(bitPattern: (z >> 1) ^ (0 &- (z & 1)))
                guard let i = Int(exactly: n) else { return nil }
                return .int(i)
            case .double:
                guard end - offset >= 8 else { return nil }
                var bits: UInt64 = 0
                for i in 0..<8 { bits |= UInt64(data[offset + i]) << UInt64(i * 8) }
                offset += 8
                let d = Double(bitPattern: bits)
                return d.isFinite ? .double(d) : nil
            case .string:
                return string().map { .string($0) }
            case .list, .record: return nil
            }
        }

        private mutating func items(_ tag: Tag, depth: Int, shapes: inout [LoomShape]?) -> Value? {
            guard let n = varint(), n <= UInt64(end - offset) else { return nil }
            let count = Int(n)
            if count == 0 { return tag == .list ? .list([]) : .record(LoomRecord()) }
            return tag == .list ? list(count, depth: depth, shapes: &shapes) : record(count, depth: depth, shapes: &shapes)
        }

        private mutating func list(_ count: Int, depth: Int, shapes: inout [LoomShape]?) -> Value? {
            if count > 1, shapes == nil { shapes = [] }
            var list: [Value] = []
            list.reserveCapacity(count)
            for _ in 0..<count {
                guard let e = value(depth: depth + 1, shapes: &shapes) else { return nil }
                list.append(e)
            }
            return .list(list)
        }

        private mutating func record(_ count: Int, depth: Int, shapes: inout [LoomShape]?) -> Value? {
            var keys: [String] = []
            var values: [Value] = []
            values.reserveCapacity(min(count, 64))
            var known = shapes?.last { $0.count == count && repeats($0.keys[0]) }
            for i in 0..<count {
                if let shape = known, repeats(shape.keys[i]) {
                    offset += 1 + shape.keys[i].utf8.count
                } else {
                    if let shape = known {
                        keys.append(contentsOf: shape.keys[..<i])
                        known = nil
                    }
                    guard let k = string() else { return nil }
                    if let last = keys.last, !(last < k) { return nil }
                    keys.append(k)
                }
                guard let e = value(depth: depth + 1, shapes: &shapes) else { return nil }
                values.append(e)
            }
            let shape = known ?? LoomShape.of(sorted: keys)
            if known == nil, let held = shapes?.count, held < Self.maxShapes { shapes?.append(shape) }
            return .record(LoomRecord(shape: shape, values: values))
        }
    }
}
