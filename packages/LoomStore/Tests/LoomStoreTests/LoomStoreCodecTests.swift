import Foundation
import XCTest
import LoomCore
@testable import LoomStore

final class LoomStoreCodecTests: XCTestCase {
    private func text(_ s: String) -> [UInt8] {
        let count = s.utf8.count
        return (count < 128 ? [UInt8(count)] : [UInt8(count & 127) | 128, UInt8(count >> 7)]) + Array(s.utf8)
    }

    private func row(_ keys: [String], _ number: UInt8) -> [UInt8] {
        [7, UInt8(keys.count)] + keys.flatMap { text($0) + [3, number * 2] }
    }

    private func record(_ keys: [String], _ number: Int) -> Value {
        .record(LoomRecord(shape: .of(sorted: keys), values: keys.map { _ in .int(number) }))
    }

    private func check(_ rows: [[String]], line: UInt = #line) {
        let value = Value.list(rows.enumerated().map { record($1, $0) })
        var bytes: [UInt8] = [6, UInt8(rows.count)]
        for (number, keys) in rows.enumerated() { bytes += row(keys, UInt8(number)) }
        let data = Data(bytes)
        XCTAssertEqual(LoomStoreCodec.encode(value), data, line: line)
        XCTAssertEqual(LoomStoreCodec.decode(data), value, line: line)
        for end in data.indices { XCTAssertNil(LoomStoreCodec.decode(data[..<end]), "\(end) bytes", line: line) }
    }

    func testRowsReuseOnlyTheSameKeys() {
        check([["a", "b"], ["a", "b"], ["a", "c"], ["a", "b"], ["a"], ["b"], [], ["a", "bb"], ["é", "語"], ["é", "語"]])
        check([["\u{feff}a", "🔑"], ["\u{feff}a", "🔑"], ["", "a"], ["", "a"]])
        let shapes = (0..<12).map { ["k\($0)", "l"] }
        check(shapes + shapes + shapes.reversed())
    }

    func testRepeatedRowsStillRefuseWrongKeys() {
        let first = row(["a", "b"], 1)
        for keys in [["b", "a"], ["a", "a"], ["a", ""]] {
            XCTAssertNil(LoomStoreCodec.decode(Data([6, 2] + first + row(keys, 1))), "\(keys)")
        }
        XCTAssertNil(LoomStoreCodec.decode(Data([6, 2] + first + [7, 2, 1, 0xff, 0, 1, 0x62, 0])))
        XCTAssertEqual(LoomStoreCodec.decode(Data([6, 2] + first + [7, 2, 0x81, 0, 0x61, 3, 2, 1, 0x62, 3, 2])), .list([record(["a", "b"], 1), record(["a", "b"], 1)]))
    }

    func testNamespaceRowsReuseKeys() throws {
        let rows = [row(["a", "b"], 1), row(["a", "b"], 2), row(["a", "c"], 3)]
        var blob = Data("LST1".utf8) + [3]
        for (key, row) in zip(["x", "y", "z"], rows) { blob += text(key) + row }
        let entries = try XCTUnwrap(LoomStoreCodec.decodeBlob(blob, limits: LoomStoreLimits()))
        XCTAssertEqual(entries.mapValues(\.0), ["x": record(["a", "b"], 1), "y": record(["a", "b"], 2), "z": record(["a", "c"], 3)])
        XCTAssertEqual(entries.mapValues(\.1), ["x": Data(rows[0]), "y": Data(rows[1]), "z": Data(rows[2])])
    }

    func testLongTextKeepsItsPlace() {
        for unit in ["a", "語", "🔑"] {
            for count in [255, 1023, 1024, 1025, 3000] {
                let long = String(repeating: unit, count: count)
                var bytes: [UInt8] = [6, 4, 3, 2, 5] + text(long)
                bytes += [7, 1, 1, 0x6b, 5] + text(long) + [2]
                let data = Data(bytes)
                let value = Value.list([1, .string(long), .record(["k": .string(long)]), true])
                XCTAssertEqual(LoomStoreCodec.encode(value), data, "\(count) of \(unit)")
                XCTAssertEqual(LoomStoreCodec.decode(data), value, "\(count) of \(unit)")
            }
        }
    }

    func testWriterKeepsEveryPiece() {
        var writer = LoomStoreCodec.Writer(limit: .max)
        writer.varint(5)
        XCTAssertEqual(writer.out, Data([5]))
        writer.string("hello")
        XCTAssertTrue(writer.value(.list([1.5, .list([true])]), depth: 0))
        XCTAssertTrue(writer.beginList(2, depth: 0))
        XCTAssertTrue(writer.value(.record(["a": 1]), depth: 1))
        XCTAssertFalse(writer.value(.list([true, .double(.nan)]), depth: 1))
        writer.varint(300)
        var expected: [UInt8] = [5] + text("hello")
        expected += [6, 2, 4, 0, 0, 0, 0, 0, 0, 0xf8, 0x3f, 6, 1, 2]
        expected += [6, 2] + row(["a"], 1)
        expected += [6, 2, 2, 0xac, 2]
        XCTAssertEqual(writer.out, Data(expected))
    }

    func testLimitCountsNestedBytes() {
        let long = String(repeating: "a", count: 2000)
        for value in [record(["a", "b"], 1), .list([.string(long), record(["a"], 1)])] {
            let count = LoomStoreCodec.encode(value)!.count
            XCTAssertEqual(try? LoomStoreCodec.encodeChecked(value, limit: count).get().count, count)
            for limit in [0, 1, count - 1] {
                XCTAssertEqual(LoomStoreCodec.encodeChecked(value, limit: limit), .failure(.quota), "\(limit)")
            }
        }
        XCTAssertEqual(LoomStoreCodec.encodeChecked(.list([.double(.nan)]), limit: 100), .failure(.value))
    }
}
