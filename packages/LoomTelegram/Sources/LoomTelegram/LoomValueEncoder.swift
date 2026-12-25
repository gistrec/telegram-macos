import Foundation
import LoomCore

extension Value: @retroactive Encodable {
    public func encode(to encoder: any Encoder) throws {
        guard let node = encoder as? LoomValueEncoder.Node else { throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "Needs LoomValueEncoder")) }
        node.scalar = self
    }
}

public enum LoomValueEncoder {
    public static func encode<T: Encodable>(_ value: T) throws -> Value {
        try Node(parent: nil, key: nil).converted(value, key: nil)
    }

    fileprivate final class Node: Encoder, SingleValueEncodingContainer {
        private let parent: Node?
        private let key: (any CodingKey)?
        private let type: ObjectIdentifier?
        private var pending: [(index: Int, node: Node)] = []
        private var fields: Fields?
        var elements: [Value]?, scalar: Value?
        var userInfo: [CodingUserInfoKey: Any] { [:] }
        var codingPath: [any CodingKey] { (parent?.codingPath ?? []) + (key.map { [$0] } ?? []) }

        init(parent: Node?, key: (any CodingKey)?, type: ObjectIdentifier? = nil) {
            (self.parent, self.key, self.type) = (parent, key, type)
        }

        var value: Value {
            for (index, node) in pending {
                let value = node.value
                if fields != nil { fields?.set(value, at: index) } else { elements?[index] = value }
            }
            if let record = fields?.record() { return .record(record) }
            if let elements { return .list(elements) }
            return scalar ?? .record([:])
        }

        func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
            if fields == nil { fields = Fields(self.type) }
            return KeyedEncodingContainer(Keyed<Key>(node: self))
        }

        func unkeyedContainer() -> any UnkeyedEncodingContainer {
            if elements == nil { elements = [] }
            return Unkeyed(node: self)
        }

        func singleValueContainer() -> any SingleValueEncodingContainer { self }
        func encodeNil() { scalar = .null }
        func encode<T: Encodable>(_ value: T) throws { scalar = try converted(value, key: nil) }

        func child(for key: (any CodingKey)? = nil) -> Node {
            let node = Node(parent: self, key: key ?? PathKey(intValue: elements?.count ?? 0))
            pending.append((fields?.count ?? elements?.count ?? 0, node))
            append(.null, for: key?.stringValue)
            return node
        }

        func append(_ value: Value, for key: String?) {
            if let key { fields?.append(value, for: key) } else { elements?.append(value) }
        }

        func converted<T: Encodable>(_ value: T, key: @autoclosure () -> (any CodingKey)?) throws -> Value {
            if let known = plain(value) { return known }
            switch value {
            case let integer as any BinaryInteger:
                guard let exact = Int(exactly: integer) else {
                    throw EncodingError.invalidValue(value, .init(codingPath: codingPath + (key().map { [$0] } ?? []), debugDescription: "Integer is outside Loom's Int range"))
                }
                return .int(exact)
            default:
                let node = Node(parent: self, key: key(), type: ObjectIdentifier(T.self))
                try value.encode(to: node)
                return node.value
            }
        }

        private func plain<T>(_ value: T) -> Value? {
            if T.self == Value.self || T.self == Value?.self { return value as? Value }
            if T.self == [Value].self { return (value as? [Value]).map(Value.list) }
            if T.self == String.self || T.self == String?.self { return (value as? String).map(Value.string) }
            if T.self == Double.self || T.self == Double?.self { return (value as? Double).map(Value.double) }
            if T.self == CGFloat.self { return (value as? CGFloat).map { .double(Double($0)) } }
            if T.self == Bool.self || T.self == Bool?.self { return (value as? Bool).map(Value.bool) }
            if T.self == Int.self { return (value as? Int).map(Value.int) }
            if T.self == Int32.self { return (value as? Int32).map { .int(Int($0)) } }
            if T.self == Int64.self { return (value as? Int64).map { .int(Int($0)) } }
            if T.self == Float.self { return (value as? Float).map { .double(Double($0)) } }
            return nil
        }
    }

    private struct Fields {
        private let type: ObjectIdentifier?
        private let orders: [KeyOrder]
        private var place = 0, values: [Value] = [], pairs: [(String, Value)]?
        var count: Int { pairs?.count ?? values.count }

        init(_ type: ObjectIdentifier?) {
            let known = type.flatMap(KeyOrder.known)
            (self.type, orders) = (known == nil ? nil : type, known ?? [])
            if let first = orders.first { values.reserveCapacity(first.keys.count) } else { pairs = [] }
            pairs?.reserveCapacity(16)
        }

        mutating func append(_ value: Value, for key: String) {
            let index = values.count
            if pairs == nil, follows({ $0.count > index && $0[index] == key && $0[index].utf8.count == key.utf8.count }) {
                values.append(value)
            } else {
                pairs?.append((key, value))
            }
        }

        mutating func set(_ value: Value, at index: Int) {
            if pairs != nil { pairs?[index].1 = value } else { values[index] = value }
        }

        mutating func record() -> LoomRecord {
            let count = values.count
            if pairs == nil, follows({ $0.count == count }) { return orders[place].record(&values) }
            let pairs = pairs ?? [], record = LoomRecord(pairs: pairs)
            if let type, !pairs.isEmpty { KeyOrder.learn(KeyOrder(pairs.map { $0.0 }, shape: record.shape), for: type) }
            return record
        }

        private mutating func follows(_ fits: ([String]) -> Bool) -> Bool {
            if fits(orders[place].keys) { return true }
            let written = orders[place].keys.prefix(values.count)
            guard let next = orders[place...].firstIndex(where: { fits($0.keys) && $0.keys.starts(with: written.prefix(1)) }) else {
                pairs = Array(zip(written, values))
                return false
            }
            place = next
            return true
        }
    }

    private final class KeyOrder {
        private static let lock = NSLock()
        private static var orders: [ObjectIdentifier: [KeyOrder]?] = [:]

        let keys: [String]
        private let shape: LoomShape
        private var swaps: [(Int, Int)] = []

        init?(_ keys: [String], shape: LoomShape) {
            guard shape.count == keys.count, keys.allSatisfy({ $0.utf8.allSatisfy { $0 < 0x80 } }) else { return nil }
            (self.keys, self.shape) = (keys, shape)
            var moved = keys
            for (place, key) in shape.keys.enumerated() {
                guard let source = moved[place...].firstIndex(of: key), source != place else { continue }
                moved.swapAt(place, source)
                swaps.append((place, source))
            }
        }

        func record(_ values: inout [Value]) -> LoomRecord {
            for (place, source) in swaps { values.swapAt(place, source) }
            return LoomRecord(shape: shape, values: values)
        }

        static func known(for type: ObjectIdentifier) -> [KeyOrder]? {
            lock.lock()
            defer { lock.unlock() }
            return orders[type, default: []]
        }

        static func learn(_ order: KeyOrder?, for type: ObjectIdentifier) {
            lock.lock()
            defer { lock.unlock() }
            guard let known = orders[type, default: []], !known.contains(where: { $0.keys == order?.keys }) else { return }
            orders.updateValue(known.count < 16 ? order.map { known + [$0] } : nil, forKey: type)
        }
    }

    private struct Keyed<Key: CodingKey>: KeyedEncodingContainerProtocol {
        let node: Node
        var codingPath: [any CodingKey] { node.codingPath }

        func encodeNil(forKey key: Key) { node.append(.null, for: key.stringValue) }
        func encode(_ value: Double, forKey key: Key) { node.append(.double(value), for: key.stringValue) }
        func encode(_ value: String, forKey key: Key) { node.append(.string(value), for: key.stringValue) }
        func encode(_ value: Bool, forKey key: Key) { node.append(.bool(value), for: key.stringValue) }
        func encode(_ value: Int, forKey key: Key) { node.append(.int(value), for: key.stringValue) }
        func encode<T: Encodable>(_ value: T, forKey key: Key) throws { node.append(try node.converted(value, key: key), for: key.stringValue) }

        func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) -> KeyedEncodingContainer<NestedKey> { node.child(for: key).container(keyedBy: type) }
        func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer { node.child(for: key).unkeyedContainer() }
        func superEncoder() -> any Encoder { node.child(for: PathKey(stringValue: "super")) }
        func superEncoder(forKey key: Key) -> any Encoder { node.child(for: key) }
    }

    private struct Unkeyed: UnkeyedEncodingContainer {
        let node: Node
        var codingPath: [any CodingKey] { node.codingPath }
        var count: Int { node.elements?.count ?? 0 }

        func encodeNil() { node.append(.null, for: nil) }
        func encode<T: Encodable>(_ value: T) throws { node.append(try node.converted(value, key: PathKey(intValue: count)), for: nil) }

        func nestedContainer<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> { node.child().container(keyedBy: type) }
        func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer { node.child().unkeyedContainer() }
        func superEncoder() -> any Encoder { node.child() }
    }

    private struct PathKey: CodingKey {
        private let name: String, index: Int
        var stringValue: String { index < 0 ? name : "Index \(index)" }
        var intValue: Int? { index < 0 ? nil : index }

        init(stringValue: String) { (name, index) = (stringValue, -1) }
        init(intValue: Int) { (name, index) = ("", intValue) }
    }
}
