import Foundation
import LoomCore
import XCTest
@testable import LoomStore

final class LoomStoreCodecComparisonTests: XCTestCase {
    private let rows = Value.list((0..<3).map { i in
        .record(["author": .record(["id": "peer:0:7", "title": "Анна 🌿"]), "id": .int(i * 1000), "share": .double(Double(i) / 3), "text": "\u{feff}語 text"])
    })

    func testRandomAndDamagedInputsMatchTheReference() {
        for seed in [11, 2026] as [UInt64] {
            var comparison = LoomStoreCodecComparison(seed: seed)
            for round in 0..<3000 {
                guard comparison.step() else { return XCTFail("seed \(seed), round \(round), \(comparison.failure)") }
            }
            XCTAssertGreaterThan(comparison.inputs, 20_000)
            XCTAssertGreaterThan(comparison.accepted, 5000)
        }
    }

    func testDamageAtEveryPositionMatchesTheReference() throws {
        var comparison = LoomStoreCodecComparison(seed: 5)
        let data = try XCTUnwrap(LoomStoreCodecReference.encode(rows))
        XCTAssertTrue(comparison.everyPosition(data, blob: false))
        XCTAssertTrue(comparison.everyPosition(LoomStoreCodecReference.encodeBlob([("a", data), ("é", data)]), blob: true))
    }

    func testNodeAndDepthLimitsMatchTheReference() {
        var comparison = LoomStoreCodecComparison(seed: 5)
        for count in [LoomStoreCodec.maxNodes - 2, LoomStoreCodec.maxNodes - 1, LoomStoreCodec.maxNodes] {
            XCTAssertTrue(comparison.encodes(.list(Array(repeating: .null, count: count))))
            var header = LoomStoreCodecReference.Writer(limit: .max)
            header.varint(UInt64(count))
            XCTAssertTrue(comparison.decodes(Data([6]) + header.out + Data(count: count)))
        }
        for depth in 14...18 {
            for (open, count) in [([6, 1], 0), ([7, 1, 1, 97], 0), ([6, 1], 1)] as [([UInt8], Int)] {
                let front = Data((0..<depth).flatMap { _ in open })
                XCTAssertTrue(comparison.decodes(front + (count == 0 ? Data([0]) : Data([6, 1, 0]))))
            }
        }
        XCTAssertEqual(comparison.accepted, 10)
    }
}
