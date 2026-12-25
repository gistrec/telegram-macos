import Foundation
import LoomCore
import LoomTelegram
import XCTest

final class LoomValueEncoderReferenceTests: XCTestCase {
    func testRandomValuesMatchTheReference() {
        var random = Random(state: 2026), failures = 0
        for index in 0..<20_000 {
            let input = random.item(4)
            let (expected, actual) = compare(input)
            if expected.failed { failures += 1 }
            guard actual.text == expected.text else { return XCTFail("Input \(index)\n\(expected.text)\n\(actual.text)") }
        }
        XCTAssertGreaterThan(failures, 200)
        XCTAssertLessThan(failures, 19_000)
    }

    func testFieldsStayInPlaceWhenOptionalOnesComeAndGo() throws {
        for round in 0..<3 {
            for present in 0..<16 {
                let input = Sparse(zone: present & 1 == 0 ? nil : round, key: "k\(present)", apple: present & 2 == 0 ? nil : 1.5,
                                   middle: present & 4 == 0 ? nil : "m", bar: present & 8 == 0 ? nil : true)
                var expected: [String: Value] = ["key": .string("k\(present)")]
                if present & 1 != 0 { expected["zone"] = .int(round) }
                if present & 2 != 0 { expected["apple"] = .double(1.5) }
                if present & 4 != 0 { expected["middle"] = "m" }
                if present & 8 != 0 { expected["bar"] = true }
                XCTAssertEqual(try LoomValueEncoder.encode(input), .record(LoomRecord(expected)))
            }
        }
    }

    func testMoreKeyOrdersThanAreRememberedStayRight() throws {
        let keys = Shuffled.Key.allCases
        for _ in 0..<2 {
            for a in 0..<4 {
                for b in 0..<4 {
                    for c in 0..<4 {
                        for d in 0..<4 where Set([a, b, c, d]).count == 4 {
                            for count in 0...4 {
                                let order = Array([a, b, c, d].prefix(count))
                                let expected = Dictionary(uniqueKeysWithValues: order.map { (keys[$0].rawValue, Value.int($0)) })
                                XCTAssertEqual(try LoomValueEncoder.encode(Shuffled(order: order)), .record(LoomRecord(expected)))
                            }
                        }
                    }
                }
            }
        }
    }

    func testKeysThatOnlyLookEqualKeepTheirSpelling() throws {
        for key in ["K", "\u{212A}", "K", "\u{212A}"] {
            guard case let .record(record) = try LoomValueEncoder.encode([key: 1]) else { return XCTFail("Expected a record") }
            XCTAssertEqual(record.keys.map { Array($0.utf8) }, [Array(key.utf8)])
        }
    }

    func testIntegersOfOtherTypesStayIntegers() throws {
        XCTAssertEqual(try LoomValueEncoder.encode(Packed(number: -7)), .int(-7))
        XCTAssertEqual(try LoomValueEncoder.encode(Holder(one: Packed(number: 1), many: [2, 3])), .record(["one": .int(1), "many": .list([.int(2), .int(3)])]))
        assertSame(Packed(number: Int.min))
        assertSame(Optional<Packed>.some(Packed(number: 4)))
        assertSame(Optional<Packed?>.some(nil))
        assertSame([Packed(number: 5), nil] as [Packed?])
        assertSame(["key": Packed(number: 6)])
        assertSame(Holder<UInt64>(one: UInt64.max, many: []))
        guard #available(macOS 15, *) else { return }
        XCTAssertEqual(try LoomValueEncoder.encode(Int128(5)), .int(5))
        XCTAssertEqual(try LoomValueEncoder.encode(UInt128(5)), .int(5))
        XCTAssertThrowsError(try LoomValueEncoder.encode(Int128.max))
        XCTAssertThrowsError(try LoomValueEncoder.encode(UInt128.max))
        assertSame(Int128.max)
        assertSame(UInt128.max)
        assertSame(Optional<Int128>.some(Int128(-8)))
        assertSame(Optional<Int128>.some(Int128.min))
        assertSame(Optional<UInt128>.none)
        assertSame([Int128(1), Int128.max])
        assertSame([UInt128(1), nil] as [UInt128?])
        assertSame(Holder(one: Int128(9), many: [Int128(10)]))
        assertSame(Holder(one: UInt128.max, many: []))
        assertSame(Wide.near)
        assertSame(Wide.far)
        assertSame([Wide.near, Wide.far])
    }

    func testObjectsThatHoldTheirOwnType() {
        for length in [1, 2, 17, 40] {
            let chain = (0..<length).reduce(Chain(id: -1, next: nil)) { Chain(id: $1, next: $0) }
            assertSame(chain)
            assertSame([chain, chain])
        }
    }

    func testThreadsEncodeTheSameTypeAtOnce() {
        let lock = NSLock()
        var wrong = 0
        DispatchQueue.concurrentPerform(iterations: 400) { index in
            let value = try? LoomValueEncoder.encode(Shared(id: index, note: index % 2 == 0 ? nil : "n", active: index % 3 == 0))
            var expected: [String: Value] = ["id": .int(index), "active": .bool(index % 3 == 0)]
            if index % 2 != 0 { expected["note"] = "n" }
            guard value != .record(LoomRecord(expected)) else { return }
            lock.lock()
            wrong += 1
            lock.unlock()
        }
        XCTAssertEqual(wrong, 0)
    }

    private struct Shuffled: Encodable {
        enum Key: String, CodingKey, CaseIterable { case delta, alpha, charlie, bravo }
        let order: [Int]

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: Key.self)
            for index in order { try container.encode(index, forKey: Key.allCases[index]) }
        }
    }

    private struct Holder<Number: Encodable>: Encodable { let one: Number, many: [Number] }

    @available(macOS 15, *)
    private enum Wide: Encodable {
        case near, far

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(self == .near ? Int128(11) : Int128.min)
        }
    }

    private struct Sparse: Encodable { let zone: Int?, key: String, apple: Double?, middle: String?, bar: Bool? }
    private struct Shared: Encodable { let id: Int, note: String?, active: Bool }

    private func assertSame<T: Encodable>(_ input: T, line: UInt = #line) {
        let (expected, actual) = compare(input)
        XCTAssertEqual(actual.text, expected.text, line: line)
    }

    private func compare<T: Encodable>(_ input: T) -> (expected: (text: String, failed: Bool), actual: (text: String, failed: Bool)) {
        (outcome { try ReferenceEncoder.encode(input) }, outcome { try LoomValueEncoder.encode(input) })
    }
}

private enum ReferenceEncoder {
    static func encode<T: Encodable>(_ value: T) throws -> Value {
        try Node(parent: nil, key: nil).converted(value, key: nil)
    }

    fileprivate final class Node: Encoder, SingleValueEncodingContainer {
        private let parent: Node?
        private let key: (any CodingKey)?
        private var pending: [(index: Int, node: Node)] = []
        var fields: [(String, Value)]?, elements: [Value]?, scalar: Value?
        var userInfo: [CodingUserInfoKey: Any] { [:] }
        var codingPath: [any CodingKey] { (parent?.codingPath ?? []) + (key.map { [$0] } ?? []) }

        init(parent: Node?, key: (any CodingKey)?) {
            (self.parent, self.key) = (parent, key)
        }

        var value: Value {
            for (index, node) in pending {
                if fields != nil { fields?[index].1 = node.value } else { elements?[index] = node.value }
            }
            if let fields { return .record(LoomRecord(pairs: fields)) }
            if let elements { return .list(elements) }
            return scalar ?? .record([:])
        }

        func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
            if fields == nil { fields = [] }
            fields?.reserveCapacity(16)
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
            if let key { fields?.append((key, value)) } else { elements?.append(value) }
        }

        func converted<T: Encodable>(_ value: T, key: (any CodingKey)?) throws -> Value {
            switch value {
            case let value as Value: return value
            case let string as String: return .string(string)
            case let double as Double: return .double(double)
            case let flag as Bool: return .bool(flag)
            case let float as Float: return .double(Double(float))
            case let integer as any BinaryInteger:
                guard let exact = Int(exactly: integer) else {
                    throw EncodingError.invalidValue(value, .init(codingPath: codingPath + (key.map { [$0] } ?? []), debugDescription: "Integer is outside Loom's Int range"))
                }
                return .int(exact)
            default:
                let node = Node(parent: self, key: key)
                try value.encode(to: node)
                return node.value
            }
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
        let stringValue: String
        let intValue: Int?

        init(stringValue: String) { (self.stringValue, intValue) = (stringValue, nil) }
        init(intValue: Int) { (stringValue, self.intValue) = ("Index \(intValue)", intValue) }
    }
}

private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

private var trace = ""

private struct AnyKey: CodingKey {
    let stringValue: String
    let intValue: Int?
    init(_ name: String, _ index: Int? = nil) { (stringValue, intValue) = (name, index) }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { self.init("\(intValue)", intValue) }
}

private struct Damage: Error { let id: Int }

private func describe(_ path: [any CodingKey]) -> String { path.map { "\($0.stringValue)/\($0.intValue.map { String($0) } ?? "-")" }.joined(separator: ">") }

private struct Erased: Encodable {
    let value: any Encodable
    func encode(to encoder: any Encoder) throws {
        guard let value = value as? Value else { return try value.encode(to: encoder) }
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

private struct Step { let kind: Int, key: AnyKey, value: any Encodable, children: [Step] }

private func put<T: Encodable>(_ value: T, _ c: inout KeyedEncodingContainer<AnyKey>, _ key: AnyKey) throws { try c.encode(value, forKey: key) }
private func put<T: Encodable>(_ value: T, _ c: inout any UnkeyedEncodingContainer) throws { try c.encode(value) }
private func put<T: Encodable>(_ value: T, _ c: inout any SingleValueEncodingContainer) throws { try c.encode(value) }

private func fill(_ c: inout KeyedEncodingContainer<AnyKey>, _ steps: [Step]) throws {
    var late: [(any Encoder, any Encodable)] = []
    for s in steps {
        trace += "k" + describe(c.codingPath) + ";"
        switch s.kind {
        case 1: try c.encodeNil(forKey: s.key)
        case 2:
            var inner = c.nestedContainer(keyedBy: AnyKey.self, forKey: s.key)
            try fill(&inner, s.children)
        case 3:
            var inner = c.nestedUnkeyedContainer(forKey: s.key)
            try fill(&inner, s.children)
        case 4:
            let encoder = c.superEncoder()
            trace += "s" + describe(encoder.codingPath) + ";"
            try Erased(value: s.value).encode(to: encoder)
        case 5: late.append((c.superEncoder(forKey: s.key), s.value))
        case 6:
            try c.encode(Int32(s.key.stringValue.utf8.count), forKey: s.key)
            try c.encodeIfPresent(Optional<Int64>.none, forKey: s.key)
            try c.encodeIfPresent(Optional(Float(0.1)), forKey: AnyKey(s.key.stringValue + "f"))
        default: try put(s.value, &c, s.key)
        }
    }
    for (encoder, value) in late { try Erased(value: value).encode(to: encoder) }
}

private func fill(_ c: inout any UnkeyedEncodingContainer, _ steps: [Step]) throws {
    var late: [(any Encoder, any Encodable)] = []
    for s in steps {
        trace += "u\(c.count)" + describe(c.codingPath) + ";"
        switch s.kind {
        case 1: try c.encodeNil()
        case 2:
            var inner = c.nestedContainer(keyedBy: AnyKey.self)
            try fill(&inner, s.children)
        case 3:
            var inner = c.nestedUnkeyedContainer()
            try fill(&inner, s.children)
        case 4:
            let encoder = c.superEncoder()
            trace += "s" + describe(encoder.codingPath) + ";"
            try Erased(value: s.value).encode(to: encoder)
        case 5: late.append((c.superEncoder(), s.value))
        case 6:
            try c.encode(true)
            try c.encode(UInt16(9))
            try c.encode(contentsOf: [1.5, -0.0] as [Double])
        default: try put(s.value, &c)
        }
    }
    for (encoder, value) in late { try Erased(value: value).encode(to: encoder) }
}

private struct Tree: Encodable {
    let shape: Int, id: Int, steps: [Step]
    func encode(to encoder: any Encoder) throws {
        trace += "e" + describe(encoder.codingPath) + "\(encoder.userInfo.count);"
        switch shape {
        case 0, 1, 2:
            var c = encoder.container(keyedBy: AnyKey.self)
            try fill(&c, steps)
        case 3, 4:
            var c = encoder.unkeyedContainer()
            try fill(&c, steps)
        case 5:
            var c = encoder.singleValueContainer()
            trace += "v" + describe(c.codingPath) + ";"
            for s in steps { if s.kind == 1 { try c.encodeNil() } else { try put(s.value, &c) } }
        case 6:
            var c = encoder.container(keyedBy: AnyKey.self)
            try fill(&c, steps)
            var d = encoder.container(keyedBy: AnyKey.self)
            try fill(&d, steps.reversed())
        case 7:
            var single = encoder.singleValueContainer()
            try single.encode(id)
            var list = encoder.unkeyedContainer()
            for s in steps { try put(s.value, &list) }
            if id % 2 == 0 {
                var c = encoder.container(keyedBy: AnyKey.self)
                for s in steps { try put(s.value, &c, s.key) }
            }
        case 8: break
        default:
            var c = encoder.container(keyedBy: AnyKey.self)
            try fill(&c, steps)
            throw Damage(id: id)
        }
    }
}

private enum Name: String, Encodable, CaseIterable { case one, two = "второй", three = "" }
private enum Code: Int16, Encodable, CaseIterable { case low = -5, high = 900 }
private enum Choice: Encodable { case empty, pair(Int, String), named(value: UInt64) }

private struct Everything: Encodable {
    let u: CGFloat, v: [[CGFloat]], w: Value, x: [Int?], y: [String: Int32], z: [Float]
    var a: Int8?, b: Int16?, c: Int32?, d: Int64?, e: UInt8?, f: UInt16?, g: UInt32?, h: UInt64?, i: UInt?
    var j: Float?, k: Double?, l: Bool?, m: String?, n: Value?, o: [Value]?, p: CGFloat?, q: Name?, r: Code?, s: [String]?, t: Choice?
}

private class Base: Encodable {
    let id: Int
    init(_ id: Int) { self.id = id }
}

private final class Derived: Base {
    let name: String
    enum Keys: String, CodingKey { case name }
    init(_ id: Int, _ name: String) { self.name = name; super.init(id) }
    override func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(name, forKey: .name)
        try super.encode(to: c.superEncoder())
    }
}

private struct Packed: BinaryInteger, Encodable {
    static var isSigned: Bool { true }
    var number: Int
    var words: Int.Words { number.words }
    var magnitude: UInt { number.magnitude }
    var bitWidth: Int { number.bitWidth }
    var trailingZeroBitCount: Int { number.trailingZeroBitCount }

    init(number: Int) { self.number = number }
    init(integerLiteral value: Int) { number = value }
    init?<T: BinaryInteger>(exactly source: T) {
        guard let number = Int(exactly: source) else { return nil }
        self.number = number
    }
    init?<T: BinaryFloatingPoint>(exactly source: T) {
        guard let number = Int(exactly: source) else { return nil }
        self.number = number
    }
    init<T: BinaryInteger>(_ source: T) { number = Int(source) }
    init<T: BinaryFloatingPoint>(_ source: T) { number = Int(source) }
    init<T: BinaryInteger>(truncatingIfNeeded source: T) { number = Int(truncatingIfNeeded: source) }
    init<T: BinaryInteger>(clamping source: T) { number = Int(clamping: source) }

    static func == (lhs: Packed, rhs: Packed) -> Bool { lhs.number == rhs.number }
    static func < (lhs: Packed, rhs: Packed) -> Bool { lhs.number < rhs.number }
    static func + (lhs: Packed, rhs: Packed) -> Packed { Packed(number: lhs.number + rhs.number) }
    static func - (lhs: Packed, rhs: Packed) -> Packed { Packed(number: lhs.number - rhs.number) }
    static func * (lhs: Packed, rhs: Packed) -> Packed { Packed(number: lhs.number * rhs.number) }
    static func / (lhs: Packed, rhs: Packed) -> Packed { Packed(number: lhs.number / rhs.number) }
    static func % (lhs: Packed, rhs: Packed) -> Packed { Packed(number: lhs.number % rhs.number) }
    static func *= (lhs: inout Packed, rhs: Packed) { lhs.number *= rhs.number }
    static func /= (lhs: inout Packed, rhs: Packed) { lhs.number /= rhs.number }
    static func %= (lhs: inout Packed, rhs: Packed) { lhs.number %= rhs.number }
    static func &= (lhs: inout Packed, rhs: Packed) { lhs.number &= rhs.number }
    static func |= (lhs: inout Packed, rhs: Packed) { lhs.number |= rhs.number }
    static func ^= (lhs: inout Packed, rhs: Packed) { lhs.number ^= rhs.number }
    static func <<= <RHS: BinaryInteger>(lhs: inout Packed, rhs: RHS) { lhs.number <<= rhs }
    static func >>= <RHS: BinaryInteger>(lhs: inout Packed, rhs: RHS) { lhs.number >>= rhs }
    static prefix func ~ (value: Packed) -> Packed { Packed(number: ~value.number) }

    func encode(to encoder: any Encoder) throws {
        var list = encoder.unkeyedContainer()
        try list.encode(number < 0)
        try list.encode(number.magnitude)
    }
}

private final class Chain: Encodable {
    let id: Int, next: Chain?
    init(id: Int, next: Chain?) { (self.id, self.next) = (id, next) }
}

private let texts = ["", "a", "id", "title", "x", "w", "é", "e\u{301}", "👋🏽", "Index 1", "super", "a longer string that is stored on the heap", "\u{0}", "\n\"", "ключ", "10", "9", "K", "\u{212A}", ";", "\u{37E}"]

private extension Random {
    mutating func maybe<T>(_ value: T) -> T? { below(3) == 0 ? nil : value }

    mutating func bits() -> UInt64 {
        switch below(6) {
        case 0: return next()
        case 1: return UInt64(Int.max) &+ UInt64(below(3)) &- 1
        case 2: return .max
        case 3: return UInt64(below(256))
        default: return next() >> UInt64(below(64))
        }
    }

    mutating func double() -> Double {
        pick([0, -0.0, 1, .nan, .infinity, -.infinity, .leastNonzeroMagnitude, .greatestFiniteMagnitude, Double(bitPattern: next()), Double(below(1000)) / 8])
    }

    mutating func text() -> String { pick(texts) }

    mutating func value(_ depth: Int) -> Value {
        switch below(depth > 0 ? 7 : 5) {
        case 0: return .null
        case 1: return .bool(below(2) == 0)
        case 2: return .int(Int(bitPattern: UInt(truncatingIfNeeded: next())))
        case 3: return .double(double())
        case 4: return .string(text())
        case 5: return .list((0..<below(4)).map { _ in value(depth - 1) })
        default: return .record(LoomRecord(pairs: (0..<below(4)).map { _ in (text(), value(depth - 1)) }))
        }
    }

    mutating func list<T>(_ make: (inout Random) -> T) -> [T] {
        var out: [T] = []
        for _ in 0..<below(5) { out.append(make(&self)) }
        return out
    }

    mutating func everything() -> Everything {
        let n = bits()
        let frame = [[1, CGFloat(double())], [3, 4]], counts = [text(): Int32(truncatingIfNeeded: n)]
        let numbers: [Int?] = list { $0.maybe(3) }, floats: [Float] = list { Float($0.double()) }
        let choices: [Choice] = [.empty, .pair(3, "x"), .named(value: below(4) == 0 ? n : 1)]
        var out = Everything(u: CGFloat(double()), v: frame, w: value(2), x: numbers, y: counts, z: floats)
        out.a = maybe(Int8(truncatingIfNeeded: n))
        out.b = maybe(Int16(truncatingIfNeeded: n))
        out.c = maybe(Int32(truncatingIfNeeded: n))
        out.d = maybe(Int64(truncatingIfNeeded: n))
        out.e = maybe(UInt8(truncatingIfNeeded: n))
        out.f = maybe(UInt16(truncatingIfNeeded: n))
        out.g = maybe(UInt32(truncatingIfNeeded: n))
        out.h = maybe(below(4) == 0 ? n : n >> 1)
        out.i = maybe(UInt(n >> 1))
        out.j = maybe(Float(double()))
        out.k = maybe(double())
        out.l = maybe(below(2) == 0)
        out.m = maybe(text())
        out.n = maybe(value(2))
        out.o = maybe(list { $0.value(1) })
        out.p = maybe(CGFloat(double()))
        out.q = maybe(pick(Name.allCases))
        out.r = maybe(pick(Code.allCases))
        out.s = maybe(list { $0.text() })
        out.t = maybe(pick(choices))
        return out
    }

    mutating func steps(_ depth: Int) -> [Step] {
        var out: [Step] = []
        for _ in 0..<below(below(12) == 0 ? 40 : 6) {
            let kind = below(12), index = below(3) == 0 ? below(9) : nil
            out.append(Step(kind: kind, key: AnyKey(index.map { "\($0)" } ?? text(), index), value: item(depth - 1), children: depth > 0 && (kind == 2 || kind == 3) ? steps(depth - 1) : []))
        }
        return out
    }

    mutating func item(_ depth: Int) -> any Encodable {
        let n = bits()
        if depth > 0, below(2) == 0 {
            switch below(8) {
            case 0, 1, 2: return Tree(shape: below(40) == 0 ? 9 : below(9), id: below(100), steps: steps(depth))
            case 3: return Erased(value: item(depth - 1))
            case 4: return list { Erased(value: $0.item(depth - 1)) }
            case 5: return [text(): Erased(value: item(depth - 1)), text() + "2": Erased(value: item(depth - 1))] as [String: Erased]
            case 6: return Optional(Erased(value: item(depth - 1)))
            default: return everything()
            }
        }
        switch below(45) {
        case 0: return Int(truncatingIfNeeded: n)
        case 1: return Int8(truncatingIfNeeded: n)
        case 2: return Int16(truncatingIfNeeded: n)
        case 3: return Int32(truncatingIfNeeded: n)
        case 4: return Int64(truncatingIfNeeded: n)
        case 5: return UInt(truncatingIfNeeded: n >> 1)
        case 6: return UInt8(truncatingIfNeeded: n)
        case 7: return UInt16(truncatingIfNeeded: n)
        case 8: return UInt32(truncatingIfNeeded: n)
        case 9: return below(6) == 0 ? n : n >> 1
        case 10: return double()
        case 11: return Float(double())
        case 12: return CGFloat(double())
        case 13: return below(2) == 0
        case 14: return text()
        case 15: return value(3)
        case 16: return list { $0.value(1) }
        case 17: return list { $0.text() }
        case 18: return list { $0.maybe($0.text()) }
        case 19: return list { $0.maybe($0.double()) }
        case 20: return list { $0.maybe(Int32($0.below(9))) }
        case 21: return list { $0.maybe($0.value(1)) }
        case 22: return list { $0.maybe(CGFloat($0.double())) }
        case 23: return list { $0.maybe($0.bits() >> UInt64($0.below(12) == 0 ? 0 : 1)) }
        case 24: return list { rng in rng.list { $0.below(100) } }
        case 25: return list { rng in rng.maybe(rng.list { $0.value(1) }) }
        case 26: return Optional<Optional<String>>.some(maybe(text()))
        case 27: return Optional<Optional<Int>>.some(maybe(below(9)))
        case 28: return maybe(value(1))
        case 29: return maybe(below(2) == 0)
        case 30: return maybe(Float(double()))
        case 31: return [below(9): text(), below(9) + 20: text()] as [Int: String]
        case 32: return [.one: below(4), .two: 2] as [Name: Int]
        case 33: return pick(Name.allCases)
        case 34: return pick(Code.allCases)
        case 35: return Date(timeIntervalSinceReferenceDate: Double(below(100_000)) / 4)
        case 36: return URL(string: "https://telegram.org/\(below(50))")!
        case 37: return Data((0..<below(6)).map { UInt8($0) })
        case 38: return Decimal(below(1000)) / 8
        case 39: return [[CGFloat(double()), 2]]
        case 40: return below(9)..<20
        case 41: return Derived(below(9), text()) as Base
        case 42: return Packed(number: Int(truncatingIfNeeded: n))
        case 43: return [Packed(number: below(9)), nil] as [Packed?]
        default: return Set([below(5), 7])
        }
    }
}

private func dump(_ value: Value, _ out: inout String) {
    switch value {
    case .null: out += "null"
    case let .bool(b): out += b ? "true" : "false"
    case let .int(i): out += "i\(i)"
    case let .double(d): out += "d\(d.bitPattern)"
    case let .string(s): out += "s\(s.utf8.count):" + s
    case let .list(l):
        out += "["
        for item in l { dump(item, &out); out += "," }
        out += "]"
    case let .record(r):
        out += "{"
        let isASCII = r.allSatisfy { field in field.key.utf8.allSatisfy { $0 < 0x80 } }
        let fields = isASCII ? Array(r) : r.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
        for (key, item) in fields { out += "\(key.utf8.count):" + key + "="; dump(item, &out); out += "," }
        out += "}"
    case .spans: out += "spans"
    }
}

private func outcome(_ encode: () throws -> Value) -> (text: String, failed: Bool) {
    trace = ""
    do {
        var out = ""
        dump(try encode(), &out)
        return (out + "|" + trace, false)
    } catch let EncodingError.invalidValue(input, context) {
        return ("\(type(of: input)) \(input) at \(describe(context.codingPath)): \(context.debugDescription)|" + trace, true)
    } catch { return ("\(error)|" + trace, true) }
}

private func exactDump(_ value: Value, _ out: inout String) {
    switch value {
    case .null: out += "null"
    case let .bool(b): out += b ? "true" : "false"
    case let .int(i): out += "i\(i)"
    case let .double(d): out += "d\(d.bitPattern)"
    case let .string(s): out += "s\(s.utf8.count):" + s
    case let .list(l):
        out += "["
        for item in l { exactDump(item, &out); out += "," }
        out += "]"
    case let .record(r):
        out += "{"
        for (key, item) in r { out += "\(key.utf8.count):" + key + "="; exactDump(item, &out); out += "," }
        out += "}"
    case .spans: out += "spans"
    }
}


private func exact(_ encode: () throws -> Value) -> String {
    guard let value = try? encode() else { return "error" }
    var out = ""
    exactDump(value, &out)
    return out
}

final class ValueEncoderDiagnosis: XCTestCase {
    private func three<T: Encodable>(_ input: T) -> (String, String, String) {
        (exact { try ReferenceEncoder.encode(input) }, exact { try ReferenceEncoder.encode(input) }, exact { try LoomValueEncoder.encode(input) })
    }

    func testWhoDisagrees() {
        for round in 0..<3 {
            var random = Random(state: 2026), old = 0, new = 0, shown = 0
            for index in 0..<20_000 {
                let input = random.item(4)
                let (first, second, changed) = three(input)
                if first != second {
                    old += 1
                    if shown < 2, first.utf8.count < 1500 {
                        shown += 1
                        print("DIAG old against old, input \(index):", first, "AND", second)
                    }
                }
                if first != changed { new += 1 }
            }
            print("DIAG round \(round): of 20000 inputs the old encoder differs from itself on \(old), the new one from the old on \(new)")
        }
        let keys = texts + texts.map { $0 + "f" }
        var broken = 0
        for a in keys {
            for b in keys where a < b {
                for c in keys where b < c && !(a < c) {
                    broken += 1
                    if broken <= 10 { print("DIAG order:", Array(a.utf8), "<", Array(b.utf8), "<", Array(c.utf8), "but the first is not below the last") }
                }
            }
        }
        print("DIAG \(broken) triples of keys without a consistent order")
        for (a, b) in [("\u{37E}", ";f"), (";", ";f"), ("\u{37E}", ";")] { print("DIAG", Array(a.utf8), Array(b.utf8), "less \(a < b), greater \(a > b), equal \(a == b)") }
    }
}
