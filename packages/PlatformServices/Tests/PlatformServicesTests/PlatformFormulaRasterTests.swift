import XCTest
@testable import PlatformServices

final class PlatformFormulaRasterTests: XCTestCase {
    private static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../SwiftMath/Sources/SwiftMath/Resources/latinmodern-math.otf").standardizedFileURL
    private let black = PlatformColor(red: 0, green: 0, blue: 0)

    private func font() throws -> OpenTypeFormulaFont {
        try XCTUnwrap(OpenTypeFormulaFont([UInt8](try Data(contentsOf: Self.file))))
    }

    func testRandomDrawingsHaveTheSamplesOfTheReference() throws {
        let font = try font()
        var random = Generator(state: 41), drawn = 0
        for round in 0..<200 {
            let size = CGSize(width: Int.random(in: 1...40, using: &random), height: Int.random(in: 1...30, using: &random))
            let marks = (0..<Int.random(in: 1...5, using: &random)).map { _ in mark(size, &random) }
            let drawing = PlatformFormulaDrawing(font: font, size: size, marks: marks), scale = CGFloat(Int.random(in: 1...2, using: &random))
            var reference = FormulaReference(width: Int(size.width * scale), height: Int(size.height * scale), scale: scale)
            let image = drawing.raster(scale: scale, color: PlatformColor(red: 1, green: 0.5, blue: 0, alpha: 0.75))
            let expected = reference.draw(marks, font: font) ? reference.pixels([1, 0.5, 0, 0.75]) : nil
            XCTAssertEqual((image?.pixels).map { [UInt8]($0.premultipliedRGBA) }, expected, "\(round): \(size) \(scale) \(marks)")
            drawn += expected == nil ? 0 : 1
        }
        XCTAssertGreaterThan(drawn, 150)
    }

    func testTheBudgetsOfPixelsRowsAndFontStepsEndAtTheSameMark() throws {
        let font = try font()
        func isDrawn(_ mark: PlatformFormulaMark, _ count: Int, width: CGFloat, font: OpenTypeFormulaFont) -> Bool {
            let drawing = PlatformFormulaDrawing(font: font, size: CGSize(width: width, height: 64), marks: Array(repeating: mark, count: count))
            return drawing.raster(scale: 1, color: black) != nil
        }
        let wide = PlatformFormulaMark.line(from: CGPoint(x: 0, y: 32), to: CGPoint(x: 1024, y: 32), thickness: 64, round: false)
        XCTAssertTrue(isDrawn(wide, 256, width: 1024, font: font))
        XCTAssertFalse(isDrawn(wide, 257, width: 1024, font: font))
        let narrow = PlatformFormulaMark.line(from: CGPoint(x: 0, y: 32), to: CGPoint(x: 1, y: 32), thickness: 64, round: false)
        XCTAssertTrue(isDrawn(narrow, 2032, width: 1, font: font))
        XCTAssertFalse(isDrawn(narrow, 2033, width: 1, font: font))
        var steps = 0
        XCTAssertNotNil(font.outline(of: 72, steps: &steps))
        let far = PlatformFormulaMark.glyphs(Array(repeating: 72, count: (1 << 20) / steps), offsets: Array(repeating: CGPoint(), count: (1 << 20) / steps),
                                             size: 1, stretch: 1, at: CGPoint(x: 0, y: 500))
        XCTAssertTrue(isDrawn(far, 1, width: 1, font: font))
        XCTAssertFalse(isDrawn(far, 2, width: 1, font: font))
    }

    private func mark(_ size: CGSize, _ random: inout Generator) -> PlatformFormulaMark {
        func number(_ range: ClosedRange<CGFloat>) -> CGFloat {
            let value = CGFloat.random(in: range, using: &random)
            return Bool.random(using: &random) ? value : (value * 4).rounded() / 4
        }
        func point() -> CGPoint { CGPoint(x: number(-8...(size.width + 8)), y: number(-8...(size.height + 8))) }
        switch Int.random(in: 0..<4, using: &random) {
        case 0:
            let from = point(), to = Bool.random(using: &random) ? point() : from
            return .line(from: from, to: to, thickness: number(0...6), round: Bool.random(using: &random))
        case 1:
            return .text("x=2π(a+8)", size: number(4...40), at: point(), origin: CGPoint())
        default:
            let glyphs = (0..<4).map { _ in UInt16.random(in: 0..<3515, using: &random) }
            return .glyphs(glyphs + glyphs, offsets: (0..<8).map { _ in point() }, size: number(4...40), stretch: number(0.5...2), at: CGPoint())
        }
    }
}

private struct FormulaReference {
    private let width: Int, height: Int, scale: CGFloat
    private var samples: [Bool]
    private var crossings: [Int: [(x: Int, winding: Int)]] = [:]
    private var stepCount = 0, pixelCount = 0, fontSteps = 0

    init(width: Int, height: Int, scale: CGFloat) {
        (self.width, self.height, self.scale) = (width, height, scale)
        samples = Array(repeating: false, count: width * height * 16)
    }

    func pixels(_ color: [CGFloat]) -> [UInt8] {
        let table = (0...16).map { count -> [UInt8] in
            let alpha = CGFloat(count) * color[3] * 255 / 16
            return [color[0], color[1], color[2], 1].map { UInt8(($0 * alpha).rounded()) }
        }
        var counts = Array(repeating: 0, count: width * height)
        for index in samples.indices where samples[index] {
            let row = index / (width * 4), column = index % (width * 4)
            counts[row / 4 * width + column / 4] += 1
        }
        return counts.flatMap { table[$0] }
    }

    mutating func draw(_ marks: [PlatformFormulaMark], font: OpenTypeFormulaFont) -> Bool {
        for mark in marks {
            switch mark {
            case let .glyphs(glyphs, offsets, size, stretch, at):
                for (glyph, offset) in zip(glyphs, offsets) {
                    guard paint(glyph, font, CGPoint(x: at.x + stretch * offset.x, y: at.y + offset.y), size / CGFloat(font.unitsPerEm), stretch) else { return false }
                }
            case let .text(text, size, at, origin):
                var advance = 0
                for scalar in text.unicodeScalars {
                    let glyph = font.glyphIndex(for: scalar), unit = size / CGFloat(font.unitsPerEm)
                    guard paint(glyph, font, CGPoint(x: origin.x + at.x + CGFloat(advance) * unit, y: origin.y + at.y), unit, 1) else { return false }
                    advance += font.advance(of: glyph) ?? 0
                }
            case let .line(from, to, thickness, round):
                stroke(device(from), device(to), thickness * scale / 2, round)
            }
            guard stepCount <= 1 << 20, pixelCount <= 1 << 26 else { return false }
        }
        return true
    }

    private func device(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * scale, y: CGFloat(height) - point.y * scale) }

    private mutating func paint(_ glyph: UInt16, _ font: OpenTypeFormulaFont, _ origin: CGPoint, _ unit: CGFloat, _ stretch: CGFloat) -> Bool {
        guard let path = font.outline(of: glyph, steps: &fontSteps) else { return false }
        func point(_ p: CGPoint) -> CGPoint { device(CGPoint(x: origin.x + unit * stretch * p.x, y: origin.y + unit * p.y)) }
        var first = CGPoint(), current = CGPoint()
        for element in path {
            switch element {
            case let .move(p):
                edge(current, first)
                first = point(p)
                current = first
            case let .line(p):
                edge(current, point(p))
                current = point(p)
            case let .curve(a, b, p):
                curve(current, point(a), point(b), point(p))
                current = point(p)
            }
        }
        edge(current, first)
        fill()
        return true
    }

    private mutating func curve(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
        let bends = [a.x - 2 * b.x + c.x, a.y - 2 * b.y + c.y, b.x - 2 * c.x + d.x, b.y - 2 * c.y + d.y]
        guard bends.contains(where: { abs($0) > 0.125 }) else { return edge(a, d) }
        func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        let ab = middle(a, b), bc = middle(b, c), cd = middle(c, d), left = middle(ab, bc), right = middle(bc, cd), center = middle(left, right)
        curve(a, ab, left, center)
        curve(center, right, cd, d)
    }

    private mutating func stroke(_ a: CGPoint, _ b: CGPoint, _ radius: CGFloat, _ round: Bool) {
        guard radius > 0 else { return }
        let dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
        if length > 0 {
            let x = -dy / length * radius, y = dx / length * radius
            let corners = [CGPoint(x: a.x + x, y: a.y + y), CGPoint(x: b.x + x, y: b.y + y), CGPoint(x: b.x - x, y: b.y - y), CGPoint(x: a.x - x, y: a.y - y)]
            for index in 0..<4 { edge(corners[index], corners[(index + 1) % 4]) }
            fill()
        }
        guard round else { return }
        for center in length > 0 ? [a, b] : [a] {
            let start = sample(center.y - radius, height), end = sample(center.y + radius, height)
            stepCount += end - start
            for row in start..<end {
                let y = ((CGFloat(row) + 0.5) / 4 - center.y) / radius, dx = radius * sqrt(max(0, 1 - y * y))
                span(row, sample(center.x - dx, width), sample(center.x + dx, width))
            }
        }
    }

    private func sample(_ coordinate: CGFloat, _ limit: Int) -> Int { Int(ceil(min(CGFloat(limit), max(0, coordinate)) * 4 - 0.5)) }

    private mutating func edge(_ a: CGPoint, _ b: CGPoint) {
        let (low, high) = a.y < b.y ? (a, b) : (b, a), start = sample(low.y, height), end = sample(high.y, height)
        stepCount += 1 + end - start
        for row in start..<end {
            let t = ((CGFloat(row) + 0.5) / 4 - low.y) / (high.y - low.y)
            crossings[row, default: []].append((sample(low.x + t * (high.x - low.x), width), a.y < b.y ? 1 : -1))
        }
    }

    private mutating func fill() {
        for (row, unordered) in crossings {
            var winding = 0, start = 0
            for (_, crossing) in unordered.enumerated().sorted(by: { ($0.element.x, $0.offset) < ($1.element.x, $1.offset) }) {
                if winding == 0 { start = crossing.x }
                winding += crossing.winding
                if winding == 0 { span(row, start, crossing.x) }
            }
        }
        crossings = [:]
    }

    private mutating func span(_ row: Int, _ start: Int, _ end: Int) {
        guard start < end else { return }
        pixelCount += (end - 1) / 4 - start / 4 + 1
        for x in start..<end { samples[row * width * 4 + x] = true }
    }
}

private struct Generator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 32)
    }
}
