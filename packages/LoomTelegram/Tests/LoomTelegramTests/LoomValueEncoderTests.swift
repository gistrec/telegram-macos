#if os(macOS) && LOOM_PORTABLE
import Foundation
#else
import LoomAssetClient
import LoomAssetWire
#endif
import LoomCore
import LoomTelegram
import XCTest

final class LoomValueEncoderTests: XCTestCase {
    private struct Model: Codable, Equatable {
        enum State: String, Codable { case ready }
        let state: State
        let nested: [String: [Int?]]
        let omitted: String?
        let empty: [String]
        let double: Double
        let flag: Bool

        enum CodingKeys: String, CodingKey {
            case state = "status"
            case nested, omitted, empty, double, flag
        }
    }

    func testSynthesizedRecordMatchesHandBuiltRecordAndRoundTrips() throws {
        let model = Model(state: .ready, nested: ["β": [Int.min, nil], "alpha": [Int.max]], omitted: nil, empty: [], double: 1.0, flag: false)
        let value = try LoomValueEncoder.encode(model)
        let expected: Value = .record([
            "status": "ready",
            "nested": .record(["β": .list([.int(Int.min), .null]), "alpha": .list([.int(Int.max)])]),
            "empty": .list([]),
            "double": .double(1.0),
            "flag": false,
        ])
        XCTAssertEqual(value, expected)
        guard case let .record(record) = value else { return XCTFail("Expected a record") }
        XCTAssertEqual(record.keys, ["double", "empty", "flag", "nested", "status"])
        guard case let .record(nested) = record["nested"] else { return XCTFail("Expected a nested record") }
        XCTAssertEqual(nested.keys, ["alpha", "β"])
        #if os(macOS) && LOOM_PORTABLE
        let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(LoomJSON.boundedObject(value)))
        XCTAssertEqual(try JSONDecoder().decode(Model.self, from: data), model)
        #else
        let encoded = try XCTUnwrap(LoomAssetValue(value, limits: .pluginMetadata))
        XCTAssertEqual(try LoomAssetMetadataDecoder.decode(Model.self, from: encoded), model)
        #endif
    }

    func testScalarKindsAndEmptyContainers() throws {
        func assertEncoding<T: Encodable>(_ input: T, _ expected: Value, line: UInt = #line) throws {
            XCTAssertEqual(try LoomValueEncoder.encode(input), expected, line: line)
        }
        try assertEncoding(true, .bool(true))
        try assertEncoding("👋\n", .string("👋\n"))
        try assertEncoding(Optional<String>.none, .null)
        try assertEncoding(Float(0.1), .double(Double(Float(0.1))))
        try assertEncoding(-Double.infinity, .double(-Double.infinity))
        try assertEncoding(Int8.min, .int(Int(Int8.min)))
        try assertEncoding(Int16.min, .int(Int(Int16.min)))
        try assertEncoding(Int32.min, .int(Int(Int32.min)))
        try assertEncoding(Int64.max, .int(Int.max))
        try assertEncoding(UInt8.max, .int(Int(UInt8.max)))
        try assertEncoding(UInt16.max, .int(Int(UInt16.max)))
        try assertEncoding(UInt32.max, .int(Int(UInt32.max)))
        try assertEncoding(UInt64(Int.max), .int(Int.max))
        try assertEncoding(UInt(0), .int(0))
        try assertEncoding([String: Int](), .record([:]))
        try assertEncoding([Int](), .list([]))
        try assertEncoding([9: "nine", 2: "two"], .record(["9": "nine", "2": "two"]))
    }

    private struct Custom: Encodable {
        enum Key: String, CodingKey { case list, explicitNil, namedSuper, empty }

        func encode(to encoder: any Encoder) throws {
            var record = encoder.container(keyedBy: Key.self)
            try record.encodeNil(forKey: .explicitNil)
            _ = record.nestedContainer(keyedBy: Key.self, forKey: .empty)
            var list = record.nestedUnkeyedContainer(forKey: .list)
            try list.encodeNil()
            var nested = list.nestedContainer(keyedBy: Key.self)
            try nested.encode(true, forKey: .namedSuper)
            var innerList = list.nestedUnkeyedContainer()
            try innerList.encode("text")
            var item = list.superEncoder().singleValueContainer()
            try item.encode(Int16(7))
            XCTAssertEqual(list.count, 4)
            var defaultSuper = record.superEncoder().singleValueContainer()
            try defaultSuper.encode("ancestor")
            var namedSuper = record.superEncoder(forKey: .namedSuper).singleValueContainer()
            try namedSuper.encode(4.0)
        }
    }

    func testCustomContainersAndExplicitNulls() throws {
        XCTAssertEqual(try LoomValueEncoder.encode(Custom()), .record([
            "empty": .record([:]),
            "explicitNil": .null,
            "list": .list([.null, .record(["namedSuper": true]), .list(["text"]), .int(7)]),
            "namedSuper": .double(4),
            "super": "ancestor",
        ]))
    }

    func testOverflowReportsPath() {
        XCTAssertThrowsError(try LoomValueEncoder.encode(["outer": [UInt64.max]])) { error in
            guard case let EncodingError.invalidValue(_, context) = error else { return XCTFail("Unexpected error \(error)") }
            XCTAssertEqual(context.codingPath.first?.stringValue, "outer")
            XCTAssertEqual(context.codingPath.last?.intValue, 0)
        }
    }

    private struct Row: Encodable {
        let x: CGFloat, count: Int32, id: Int64?, scale: Float?, title: String?, omitted: CGFloat?
        let value: Value, ready: [Value], twice: [Int??], frame: [[CGFloat]]
    }

    func testFieldsOfEveryCommonTypeKeepTheirValue() throws {
        let row = Row(x: 12.75, count: .min, id: .max, scale: 0.1, title: "é", omitted: nil, value: .record(["a": .null]),
                      ready: [.null, .int(3), .list([true])], twice: [.some(.some(4)), .some(.none), .none], frame: [[0.5, 2], []])
        let expected: Value = .record([
            "x": .double(12.75), "count": .int(-2_147_483_648), "id": .int(9_223_372_036_854_775_807), "scale": .double(Double(Float(0.1))), "title": "é",
            "value": .record(["a": .null]), "ready": .list([.null, .int(3), .list([true])]), "twice": .list([.int(4), .null, .null]),
            "frame": .list([.list([.double(0.5), .double(2)]), .list([])]),
        ])
        XCTAssertEqual(try LoomValueEncoder.encode(row), expected)
        XCTAssertEqual(try LoomValueEncoder.encode([row, row]), .list([expected, expected]))
        XCTAssertEqual(try LoomValueEncoder.encode(["ready": [Value.null]]), .record(["ready": .list([.null])]))
    }

    private struct Failing: Encodable {
        struct Failure: Error { let path: [String], indexes: [Int?] }

        func encode(to encoder: any Encoder) throws {
            var list = encoder.unkeyedContainer()
            try list.encode(1)
            let path = list.superEncoder().codingPath
            throw Failure(path: path.map(\.stringValue), indexes: path.map(\.intValue))
        }
    }

    func testPathsNameEveryIndex() {
        XCTAssertThrowsError(try LoomValueEncoder.encode(["outer": [[Failing()]]])) { error in
            guard let failure = error as? Failing.Failure else { return XCTFail("Unexpected error \(error)") }
            XCTAssertEqual(failure.path, ["outer", "Index 0", "Index 0", "Index 1"])
            XCTAssertEqual(failure.indexes, [nil, 0, 0, 1])
        }
        XCTAssertThrowsError(try LoomValueEncoder.encode([[1], [2, UInt64(Int.max) + 1]])) { error in
            guard case let EncodingError.invalidValue(_, context) = error else { return XCTFail("Unexpected error \(error)") }
            XCTAssertEqual(context.codingPath.map(\.stringValue), ["Index 1", "Index 1"])
        }
    }

    private struct Ordered<Tag>: Encodable {
        struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }
        let keys: [String]

        func encode(to encoder: any Encoder) throws {
            var record = encoder.container(keyedBy: Key.self)
            for (index, key) in keys.enumerated() { try record.encode(index, forKey: Key(stringValue: key)) }
        }
    }

    func testFieldsKeepTheirValueInEveryOrder() throws {
        func check<Tag>(_ type: Ordered<Tag>.Type, _ orders: [[String]]) throws {
            for keys in orders {
                guard case let .record(record) = try LoomValueEncoder.encode(Ordered<Tag>(keys: keys)) else { return XCTFail("Expected a record") }
                XCTAssertEqual(record.count, Set(keys).count)
                for key in record.keys { XCTAssertEqual(record[key], keys.lastIndex { Array($0.utf8) == Array(key.utf8) }.map(Value.int), "\(keys)") }
            }
        }
        let few = [["b", "a", "c"], ["b", "c", "a"], ["b", "a"], [], ["a", "b", "c"], ["b"], ["b", "c", "d", "a"], ["b", "a", "d", "c"]]
        let many = (0..<20).map { first in (0..<20).map { "\(($0 + first) % 20)" } }
        for orders in [few, few, many, few] { try check(Ordered<Int>.self, orders) }
        try check(Ordered<Bool>.self, [["K"], ["K"], ["\u{212A}"], ["K"], ["\u{212A}"]])
        try check(Ordered<String>.self, [["a", "b"], ["a", "b", "a"], ["a", "b"]])
    }
}
