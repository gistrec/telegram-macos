import Foundation
import LoomCore

extension Value: @retroactive Encodable {
    public func encode(to encoder: any Encoder) throws {
        guard let node = encoder as? LoomValueEncoder.Node else { throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "Needs LoomValueEncoder")) }
        node.scalar = self
    }
}

private protocol OptionalType {
    static var wrapped: Any.Type { get }
}

extension Optional: OptionalType {
    fileprivate static var wrapped: Any.Type { Wrapped.self }
}

public enum LoomValueEncoder {
    public static func encode<T: Encodable>(_ value: T) throws -> Value {
        try converted(value, in: nil, key: nil)
    }

    private static func converted<T: Encodable>(_ value: T, in parent: Node?, key: @autoclosure () -> (any CodingKey)?) throws -> Value {
        if let known = plain(value) { return known }
        let facts = TypeFacts.known(for: T.self)
        if facts.mayBeInteger, let integer = value as? any BinaryInteger {
            guard let exact = Int(exactly: integer) else {
                throw EncodingError.invalidValue(value, .init(codingPath: Node(parent: parent, key: key()).codingPath, debugDescription: "Integer is outside Loom's Int range"))
            }
            return .int(exact)
        }
        let node = Node(parent: parent, key: key(), type: ObjectIdentifier(T.self), orders: facts.orders)
        try value.encode(to: node)
        return node.finish()
    }

    private static func plain<T>(_ value: T) -> Value? {
        if T.self == Value.self || T.self == Value?.self { return value as? Value }
        if T.self == String.self || T.self == String?.self { return (value as? String).map(Value.string) }
        if T.self == Double.self || T.self == Double?.self { return (value as? Double).map(Value.double) }
        if T.self == CGFloat.self { return (value as? CGFloat).map { .double(Double($0)) } }
        if T.self == [Value].self { return (value as? [Value]).map(Value.list) }
        if T.self == Bool.self || T.self == Bool?.self { return (value as? Bool).map(Value.bool) }
        if T.self == Int.self || T.self == Int?.self { return (value as? Int).map(Value.int) }
        if T.self == Int32.self { return (value as? Int32).map { .int(Int($0)) } }
        if T.self == Int64.self { return (value as? Int64).map { .int(Int($0)) } }
        if T.self == UInt32.self { return (value as? UInt32).map { .int(Int($0)) } }
        if T.self == UInt64.self { return (value as? UInt64).flatMap { Int(exactly: $0) }.map(Value.int) }
        if T.self == UInt.self { return (value as? UInt).flatMap { Int(exactly: $0) }.map(Value.int) }
        if T.self == UInt16.self { return (value as? UInt16).map { .int(Int($0)) } }
        if T.self == UInt8.self { return (value as? UInt8).map { .int(Int($0)) } }
        if T.self == Int16.self { return (value as? Int16).map { .int(Int($0)) } }
        if T.self == Int8.self { return (value as? Int8).map { .int(Int($0)) } }
        if T.self == Float.self || T.self == Float?.self { return (value as? Float).map { .double(Double($0)) } }
        if T.self == [String].self { return (value as? [String]).map { .list($0.map(Value.string)) } }
        return nil
    }

    fileprivate final class Node: Encoder, SingleValueEncodingContainer {
        private let parent: Node?
        private let key: (any CodingKey)?
        private let type: ObjectIdentifier?
        private let orders: [KeyOrder]
        private var pending: [(index: Int, node: Node)] = []
        private var fields: Fields?
        var elements: [Value]?, scalar: Value?
        var userInfo: [CodingUserInfoKey: Any] { [:] }
        var codingPath: [any CodingKey] { (parent?.codingPath ?? []) + (key.map { [$0] } ?? []) }

        init(parent: Node?, key: (any CodingKey)?, type: ObjectIdentifier? = nil, orders: [KeyOrder] = []) {
            (self.parent, self.key, self.type, self.orders) = (parent, key, type, orders)
        }

        func finish() -> Value {
            for (index, node) in pending {
                if fields != nil { fields?.values[index] = node.finish() } else { elements?[index] = node.finish() }
            }
            if let record = fields?.finish() { return .record(record) }
            if let elements { return .list(elements) }
            return scalar ?? .record([:])
        }

        func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
            if fields == nil { fields = Fields(of: self.type, orders: orders) }
            return KeyedEncodingContainer(Keyed<Key>(node: self))
        }

        func unkeyedContainer() -> any UnkeyedEncodingContainer {
            if elements == nil { elements = [] }
            return Unkeyed(node: self)
        }

        func singleValueContainer() -> any SingleValueEncodingContainer { self }
        func encodeNil() { scalar = .null }
        func encode<T: Encodable>(_ value: T) throws { scalar = try LoomValueEncoder.converted(value, in: self, key: nil) }

        func child(for key: (any CodingKey)? = nil) -> Node {
            let node = Node(parent: self, key: key ?? PathKey(intValue: elements?.count ?? 0))
            pending.append((fields?.values.count ?? elements?.count ?? 0, node))
            append(.null, for: key?.stringValue)
            return node
        }

        func append(_ value: Value, for key: String?) {
            if let key { fields?.append(value, for: key) } else { elements?.append(value) }
        }
    }

    private struct Fields {
        private let type: ObjectIdentifier?
        private let orders: [KeyOrder]
        private var order: KeyOrder?
        private var keys: [String]?
        var values: [Value] = []

        init(of type: ObjectIdentifier?, orders: [KeyOrder]) {
            (self.type, self.orders) = (type, orders)
            values.reserveCapacity(orders.first?.keys.count ?? 16)
        }

        mutating func append(_ value: Value, for key: String) {
            let index = values.count
            if keys == nil, order?.has(key, at: index) != true {
                let last = order
                order = orders.first { $0.has(key, at: index) && $0.starts(like: last, count: index) }
                if order == nil { keys = last.map { Array($0.keys.prefix(index)) } ?? [] }
            }
            keys?.append(key)
            values.append(value)
        }

        mutating func finish() -> LoomRecord {
            let count = values.count
            if let last = order {
                let whole = last.keys.count == count ? last : orders.first { $0.keys.count == count && $0.starts(like: last, count: count) }
                if let whole { return whole.record(taking: &values) }
            }
            let names = keys ?? order.map { Array($0.keys.prefix(count)) } ?? []
            let record = LoomRecord(pairs: Array(zip(names, values)))
            if let type, orders.count < KeyOrder.limit, let new = KeyOrder(names, shape: record.shape) { TypeFacts.remember(new, for: type) }
            return record
        }
    }

    private struct TypeFacts {
        private static let lock = NSLock()
        private static var types: [ObjectIdentifier: TypeFacts] = [:]

        let mayBeInteger: Bool
        private(set) var orders: [KeyOrder] = []

        private init(of type: Any.Type) {
            var type = type
            while let optional = type as? any OptionalType.Type { type = optional.wrapped }
            mayBeInteger = type is any BinaryInteger.Type || type is AnyClass
        }

        static func known(for type: Any.Type) -> TypeFacts {
            lock.lock()
            defer { lock.unlock() }
            if let known = types[ObjectIdentifier(type)] { return known }
            let new = TypeFacts(of: type)
            types[ObjectIdentifier(type)] = new
            return new
        }

        static func remember(_ order: KeyOrder, for type: ObjectIdentifier) {
            lock.lock()
            defer { lock.unlock() }
            guard let orders = types[type]?.orders, orders.count < KeyOrder.limit, !orders.contains(where: { $0.keys == order.keys }) else { return }
            types[type]?.orders.append(order)
        }
    }

    fileprivate final class KeyOrder {
        static let limit = 16

        let keys: [String]
        private let shape: LoomShape
        private let swaps: [(Int, Int)]

        init?(_ keys: [String], shape: LoomShape) {
            guard !keys.isEmpty, keys.count <= 64, shape.count == keys.count, keys.allSatisfy({ $0.utf8.allSatisfy { $0 < 0x80 } }) else { return nil }
            var sources = [Int](repeating: 0, count: keys.count), swaps: [(Int, Int)] = []
            for (index, key) in keys.enumerated() {
                guard let place = shape.index(of: key) else { return nil }
                sources[place] = index
            }
            for place in sources.indices {
                var source = sources[place]
                while source < place { source = sources[source] }
                if source != place { swaps.append((place, source)) }
            }
            (self.keys, self.shape, self.swaps) = (keys, shape, swaps)
        }

        func has(_ key: String, at index: Int) -> Bool {
            index < keys.count && keys[index] == key && keys[index].utf8.count == key.utf8.count
        }

        func starts(like other: KeyOrder?, count: Int) -> Bool {
            guard let other else { return count == 0 }
            for index in 0..<count where index == 0 && keys[index] != other.keys[index] { return false }
            return true
        }

        func record(taking values: inout [Value]) -> LoomRecord {
            var ordered: [Value] = []
            swap(&ordered, &values)
            for (place, source) in swaps { ordered.swapAt(place, source) }
            return LoomRecord(shape: shape, values: ordered)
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
        func encode<T: Encodable>(_ value: T, forKey key: Key) throws { node.append(try LoomValueEncoder.converted(value, in: node, key: key), for: key.stringValue) }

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
        func encode<T: Encodable>(_ value: T) throws { node.append(try LoomValueEncoder.converted(value, in: node, key: PathKey(intValue: count)), for: nil) }

        func nestedContainer<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> { node.child().container(keyedBy: type) }
        func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer { node.child().unkeyedContainer() }
        func superEncoder() -> any Encoder { node.child() }
    }

    private enum PathKey: CodingKey {
        case name(String)
        case index(Int)

        var stringValue: String {
            switch self {
            case let .name(name): return name
            case let .index(index): return "Index \(index)"
            }
        }

        var intValue: Int? {
            guard case let .index(index) = self else { return nil }
            return index
        }

        init(stringValue: String) { self = .name(stringValue) }
        init(intValue: Int) { self = .index(intValue) }
    }
}
