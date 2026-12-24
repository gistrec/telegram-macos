import Foundation

extension PlatformFormulaDrawing {
    public func raster(scale: CGFloat, color: PlatformColor) -> PlatformImage? {
        let maximumDimension = 16_384, maximumPixels = 16 * 1024 * 1024, maximumMarks = 65_536
        guard let font = font as? OpenTypeFormulaFont, scale.isFinite, scale > 0,
              color.components.count == 4, color.components.allSatisfy({ (0...1).contains($0) }),
              let width = Int(exactly: ceil(size.width * scale)), let height = Int(exactly: ceil(size.height * scale)),
              (1...maximumDimension).contains(width), (1...maximumDimension).contains(height),
              width * height <= maximumPixels, marks.count <= maximumMarks else { return nil }
        var canvas = FormulaCanvas(width: width, height: height, scale: scale)
        do {
            for mark in marks { try canvas.draw(mark, font: font) }
        } catch { return nil }
        return PlatformImage(width: width, height: height, scale: scale, pixels: canvas.pixels(color))
    }
}

private struct FormulaCrossing {
    private static let columnBits = 17
    private static let orderBits = 21
    let key: Int

    init(row: Int, x: Int, order: Int, isDown: Bool) {
        key = ((row << Self.columnBits | x) << Self.orderBits | order) << 1 | (isDown ? 1 : 0)
    }

    var row: Int { key >> (Self.columnBits + Self.orderBits + 1) }
    var x: Int { key >> (Self.orderBits + 1) & ((1 << Self.columnBits) - 1) }
    var winding: Int { key & 1 == 1 ? 1 : -1 }
}

private struct FormulaCanvas {
    private enum Failure: Error { case invalid, tooComplex }
    private static let samplesPerAxis = 4
    private static let flatness: CGFloat = 0.125
    private static let maximumDepth = 14
    private static let maximumFontSteps = 1 << 20
    private let width: Int
    private let height: Int
    private let scale: CGFloat
    private var mask: [UInt16]
    private var crossings: [FormulaCrossing] = []
    private var sorted: [FormulaCrossing] = []
    private var rowEnds: [Int]
    private var firstRow = Int.max
    private var lastRow = 0
    private var firstInk = Int.max
    private var lastInk = 0
    private var outlines: [UInt16: (path: [FormulaOutlineElement], steps: Int)] = [:]
    private var fontSteps = 0
    private var remainingSteps = 1 << 20
    private var remainingPixels = 1 << 26

    init(width: Int, height: Int, scale: CGFloat) {
        self.width = width
        self.height = height
        self.scale = scale
        mask = .init(repeating: 0, count: width * height)
        rowEnds = .init(repeating: 0, count: height * Self.samplesPerAxis)
    }

    func pixels(_ color: PlatformColor) -> PlatformPixels {
        var data = Data(count: mask.count * 4)
        if firstInk < lastInk {
            let samples = Self.samplesPerAxis * Self.samplesPerAxis
            let parts = [color.components[0], color.components[1], color.components[2], 1]
            var rgba: [UInt8] = []
            rgba.reserveCapacity((samples + 1) * 4)
            for count in 0...samples {
                let alpha = CGFloat(count) * color.components[3] * 255 / CGFloat(samples)
                for part in parts { rgba.append(UInt8((part * alpha).rounded())) }
            }
            let start = firstInk / Self.samplesPerAxis * width, end = ((lastInk - 1) / Self.samplesPerAxis + 1) * width
            var ink = [UInt8](repeating: 0, count: (end - start) * 4)
            for index in start..<end {
                let sample = mask[index]
                guard sample != 0 else { continue }
                let from = sample.nonzeroBitCount * 4, to = (index - start) * 4
                ink[to] = rgba[from]
                ink[to + 1] = rgba[from + 1]
                ink[to + 2] = rgba[from + 2]
                ink[to + 3] = rgba[from + 3]
            }
            data.replaceSubrange(start * 4..<end * 4, with: ink)
        }
        return PlatformPixels(premultipliedRGBA: data, colorSpace: color.space)
    }

    mutating func draw(_ mark: PlatformFormulaMark, font: OpenTypeFormulaFont) throws {
        switch mark {
        case let .glyphs(glyphs, offsets, size, stretch, at):
            guard glyphs.count == offsets.count, stretch.isFinite, stretch > 0 else { throw Failure.invalid }
            let unit = size / CGFloat(font.unitsPerEm)
            for (glyph, offset) in zip(glyphs, offsets) {
                let origin = CGPoint(x: at.x + stretch * offset.x, y: at.y + offset.y)
                try paint(glyph, font: font, origin: origin, unit: unit, stretch: stretch)
            }
        case let .text(text, size, at, origin):
            let unit = size / CGFloat(font.unitsPerEm)
            var advance = 0
            for scalar in text.unicodeScalars {
                let glyph = font.glyphIndex(for: scalar)
                guard let step = font.advance(of: glyph) else { throw Failure.invalid }
                let point = CGPoint(x: origin.x + at.x + CGFloat(advance) * unit, y: origin.y + at.y)
                try paint(glyph, font: font, origin: point, unit: unit, stretch: 1)
                advance += step
            }
        case let .line(from, to, thickness, round):
            try stroke(device(from), device(to), radius: thickness * scale / 2, round: round)
        }
    }

    private func device(_ point: CGPoint) throws -> CGPoint {
        let x = point.x * scale, y = CGFloat(height) - point.y * scale
        guard x.isFinite, y.isFinite else { throw Failure.invalid }
        return CGPoint(x: x, y: y)
    }

    private mutating func outline(of glyph: UInt16, font: OpenTypeFormulaFont) -> [FormulaOutlineElement]? {
        if let known = outlines[glyph] {
            fontSteps += known.steps
            return fontSteps <= Self.maximumFontSteps ? known.path : nil
        }
        let start = fontSteps
        guard let path = font.outline(of: glyph, steps: &fontSteps) else { return nil }
        outlines[glyph] = (path, fontSteps - start)
        return path
    }

    private mutating func paint(_ glyph: UInt16, font: OpenTypeFormulaFont, origin: CGPoint, unit: CGFloat, stretch: CGFloat) throws {
        guard unit.isFinite, unit > 0, origin.x.isFinite, origin.y.isFinite,
              let path = outline(of: glyph, font: font) else { throw Failure.invalid }
        func point(_ p: CGPoint) throws -> CGPoint {
            try device(CGPoint(x: origin.x + unit * stretch * p.x, y: origin.y + unit * p.y))
        }
        var first = CGPoint(), current = CGPoint()
        for element in path {
            switch element {
            case let .move(p):
                try edge(current, first)
                first = try point(p)
                current = first
            case let .line(p):
                let end = try point(p)
                try edge(current, end)
                current = end
            case let .curve(a, b, p):
                let end = try point(p)
                try curve(current, point(a), point(b), end, depth: 0)
                current = end
            }
        }
        try edge(current, first)
        try fill()
    }

    private mutating func curve(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, depth: Int) throws {
        func bend(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            max(abs(a.x - 2 * b.x + c.x), abs(a.y - 2 * b.y + c.y))
        }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
        if max(bend(a, b, c), bend(b, c, d)) <= Self.flatness { return try edge(a, d) }
        guard depth < Self.maximumDepth else { throw Failure.tooComplex }
        let ab = mid(a, b), bc = mid(b, c), cd = mid(c, d)
        let left = mid(ab, bc), right = mid(bc, cd), center = mid(left, right)
        try curve(a, ab, left, center, depth: depth + 1)
        try curve(center, right, cd, d, depth: depth + 1)
    }

    private mutating func stroke(_ a: CGPoint, _ b: CGPoint, radius: CGFloat, round: Bool) throws {
        let dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
        guard radius.isFinite, radius >= 0, length.isFinite else { throw Failure.invalid }
        guard radius > 0 else { return }
        if length > 0 {
            let x = -dy / length * radius, y = dx / length * radius
            let p = CGPoint(x: a.x + x, y: a.y + y), q = CGPoint(x: b.x + x, y: b.y + y)
            let r = CGPoint(x: b.x - x, y: b.y - y), s = CGPoint(x: a.x - x, y: a.y - y)
            try edge(p, q)
            try edge(q, r)
            try edge(r, s)
            try edge(s, p)
            try fill()
        }
        if round {
            try cap(a, radius: radius)
            if !NSEqualPoints(a, b) { try cap(b, radius: radius) }
        }
    }

    private mutating func cap(_ center: CGPoint, radius: CGFloat) throws {
        let start = sample(center.y - radius, limit: height), end = sample(center.y + radius, limit: height)
        remainingSteps -= end - start
        guard remainingSteps >= 0 else { throw Failure.tooComplex }
        addInk(start, end)
        for row in start..<end {
            let y = ((CGFloat(row) + 0.5) / CGFloat(Self.samplesPerAxis) - center.y) / radius
            let dx = radius * sqrt(max(0, 1 - y * y))
            try span(row, sample(center.x - dx, limit: width), sample(center.x + dx, limit: width))
        }
    }

    private func sample(_ coordinate: CGFloat, limit: Int) -> Int {
        Int(ceil(min(CGFloat(limit), max(0, coordinate)) * CGFloat(Self.samplesPerAxis) - 0.5))
    }

    private mutating func edge(_ a: CGPoint, _ b: CGPoint) throws {
        let isDown = a.y < b.y
        let (low, high) = isDown ? (a, b) : (b, a)
        let start = sample(low.y, limit: height), end = sample(high.y, limit: height)
        remainingSteps -= 1 + end - start
        guard remainingSteps >= 0 else { throw Failure.tooComplex }
        guard start < end else { return }
        let dx = high.x - low.x, dy = high.y - low.y
        guard dx.isFinite, dy.isFinite else { throw Failure.invalid }
        firstRow = min(firstRow, start)
        lastRow = max(lastRow, end)
        for row in start..<end {
            let t = ((CGFloat(row) + 0.5) / CGFloat(Self.samplesPerAxis) - low.y) / dy
            rowEnds[row] += 1
            crossings.append(FormulaCrossing(row: row, x: sample(low.x + t * dx, limit: width), order: crossings.count, isDown: isDown))
        }
    }

    private mutating func fill() throws {
        guard let last = crossings.last else { return }
        addInk(firstRow, lastRow)
        var total = 0
        for row in firstRow..<lastRow {
            total += rowEnds[row]
            rowEnds[row] = total - rowEnds[row]
        }
        if sorted.count < total { sorted.append(contentsOf: repeatElement(last, count: total - sorted.count)) }
        for crossing in crossings {
            let row = crossing.row, slot = rowEnds[row]
            sorted[slot] = crossing
            rowEnds[row] = slot + 1
        }
        var from = 0
        for row in firstRow..<lastRow {
            let to = rowEnds[row]
            rowEnds[row] = 0
            sort(from, to)
            var winding = 0, start = 0
            for index in from..<to {
                let crossing = sorted[index]
                if winding == 0 { start = crossing.x }
                winding += crossing.winding
                if winding == 0 { try span(row, start, crossing.x) }
            }
            from = to
        }
        crossings.removeAll(keepingCapacity: true)
        (firstRow, lastRow) = (.max, 0)
    }

    private mutating func addInk(_ start: Int, _ end: Int) {
        guard start < end else { return }
        firstInk = min(firstInk, start)
        lastInk = max(lastInk, end)
    }

    private mutating func sort(_ from: Int, _ to: Int) {
        guard to - from <= 8 else { return sorted[from..<to].sort { $0.key < $1.key } }
        guard to - from > 1 else { return }
        for index in from + 1..<to {
            let crossing = sorted[index]
            var slot = index
            while slot > from, sorted[slot - 1].key > crossing.key {
                sorted[slot] = sorted[slot - 1]
                slot -= 1
            }
            if slot < index { sorted[slot] = crossing }
        }
    }

    private mutating func span(_ row: Int, _ start: Int, _ end: Int) throws {
        guard start < end else { return }
        let n = Self.samplesPerAxis
        let first = start / n, last = (end - 1) / n, base = row / n * width
        remainingPixels -= last - first + 1
        guard remainingPixels >= 0 else { throw Failure.tooComplex }
        let full = UInt16((1 << n) - 1), shift = UInt16(row % n * n)
        let head = full &<< UInt16(start - first * n) & full, tail = full &>> UInt16((last + 1) * n - end)
        guard first < last else {
            mask[base + first] |= (head & tail) &<< shift
            return
        }
        mask[base + first] |= head &<< shift
        for index in base + first + 1..<base + last { mask[index] |= full &<< shift }
        mask[base + last] |= tail &<< shift
    }
}
