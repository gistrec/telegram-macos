import Foundation
import TelegramRust

struct MediaOrientation {
    let transform: AffineTransform
    let size: CGSize

    init(_ track: MediaTimeline) { self.init(track.transform, track.size) }

    init(_ t: AffineTransform, _ edges: CGSize) {
        let x = [0, t.m11 * edges.width], y = [0, t.m21 * edges.height]
        let u = [0, t.m12 * edges.width], v = [0, t.m22 * edges.height]
        let across = (min: min(x[0], x[1]) + min(y[0], y[1]), max: max(x[0], x[1]) + max(y[0], y[1]))
        let down = (min: min(u[0], u[1]) + min(v[0], v[1]), max: max(u[0], u[1]) + max(v[0], v[1]))
        size = CGSize(width: across.max - across.min, height: down.max - down.min)
        transform = AffineTransform(m11: t.m11, m12: -t.m12, m21: -t.m21, m22: t.m22,
                                    tX: t.m21 * edges.height - across.min, tY: size.height + down.min - t.m22 * edges.height)
    }

    var isIdentity: Bool { transform == AffineTransform() }

    static func upward(_ t: AffineTransform, _ edges: CGSize, in size: CGSize) -> AffineTransform {
        AffineTransform(m11: t.m11, m12: -t.m12, m21: -t.m21, m22: t.m22, tX: t.tX + t.m21 * edges.height, tY: size.height - t.tY - t.m22 * edges.height)
    }
}

struct MediaColorWeights {
    let red, green, blue: Double
    let luma, chroma: Double
    let base: Int

    init(_ look: PlatformVideoFrame.Look) {
        (red, blue) = look.matrix == .bt709 ? (0.2126, 0.0722) : (0.299, 0.114)
        green = 1 - red - blue
        (luma, chroma, base) = look.isFullRange ? (1, 1, 0) : (219.0 / 255, 224.0 / 255, 16)
    }

    static func fixed(_ value: Double) -> Int { Int((value * 65536).rounded()) }
}

extension PlatformVideoFrame {
    public var upright: PlatformVideoFrame? {
        let turn: AffineTransform, across = CGFloat(width), down = CGFloat(height)
        switch look.turn {
        case .none: return self
        case .quarter: turn = AffineTransform(m11: 0, m12: 1, m21: -1, m22: 0, tX: down, tY: 0)
        case .half: turn = AffineTransform(m11: -1, m12: 0, m21: 0, m22: -1, tX: across, tY: down)
        case .threeQuarters: turn = AffineTransform(m11: 0, m12: -1, m21: 1, m22: 0, tX: 0, tY: across)
        }
        guard let turned = turned(by: turn) ?? placed(by: turn, width: Int(displaySize.width), height: Int(displaySize.height)) else { return nil }
        return PlatformVideoFrame(width: turned.width, height: turned.height, look: Look(matrix: look.matrix, isFullRange: look.isFullRange), planes: turned.planes)
    }

    func turned(by transform: AffineTransform) -> PlatformVideoFrame? {
        let isUpright = transform.m12 == 0 && transform.m21 == 0
        let across = isUpright ? transform.m11 : transform.m21, down = isUpright ? transform.m22 : transform.m12
        guard abs(across) == 1, abs(down) == 1, isUpright || (transform.m11 == 0 && transform.m22 == 0) else { return nil }
        if isUpright, across > 0, down > 0 { return self }
        guard width.isMultiple(of: 2), height.isMultiple(of: 2) else { return nil }
        var result = [UInt8](repeating: 0, count: planes.count)
        let luma = width * height
        for (start, row, rows) in [(0, width, height), (luma, width / 2, height / 2), (luma + luma / 4, width / 2, height / 2)] {
            let edges = isUpright ? (row, rows) : (rows, row), steps = isUpright ? (1, row) : (row, 1)
            let step = across > 0 ? steps.0 : -steps.0, line = down > 0 ? steps.1 : -steps.1
            let first = start + (across > 0 ? 0 : (edges.0 - 1) * steps.0) + (down > 0 ? 0 : (edges.1 - 1) * steps.1)
            Self.copy(planes, from: first, step: step, line: line, to: &result, at: start, edges: edges)
        }
        return PlatformVideoFrame(width: isUpright ? width : height, height: isUpright ? height : width, look: look, planes: result)
    }

    private static func copy(_ source: [UInt8], from first: Int, step: Int, line: Int, to target: inout [UInt8], at start: Int, edges: (Int, Int)) {
        let tile = abs(step) == 1 ? edges.0 : 32
        for left in stride(from: 0, to: edges.0, by: tile) {
            let count = min(tile, edges.0 - left)
            for y in 0 ..< edges.1 {
                var index = first + y * line + left * step
                let place = start + y * edges.0 + left
                for output in place ..< place + count {
                    target[output] = source[index]
                    index &+= step
                }
            }
        }
    }

    var image: PlatformImage? { PlatformImage(width: width, height: height, pixels: PlatformPixels(premultipliedRGBA: Data(pixels()))) }

    public func pixels(blueFirst: Bool = false) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        precondition(telegram_media_mix_pixels(Self.layout(width, height, look, blueFirst), planes, planes.count, &bytes, bytes.count) == TELEGRAM_RUST_DONE)
        return bytes
    }

    private static func layout(_ width: Int, _ height: Int, _ look: Look, _ blueFirst: Bool) -> UInt64 {
        UInt64(width) | UInt64(height) << 16 | (look.matrix == .bt709 ? 1 << 32 : 0) | (look.isFullRange ? 1 << 33 : 0) | (blueFirst ? 1 << 34 : 0)
    }

    public init?(_ image: PlatformImage, look: Look = Look()) {
        guard let pixels = image.pixels?.converted(to: .sRGB) else { return nil }
        self.init(width: image.width, height: image.height, look: look, pixels: [UInt8](pixels.premultipliedRGBA))
    }

    public init?(width: Int, height: Int, look: Look = Look(), pixels bytes: [UInt8], blueFirst: Bool = false) {
        guard Self.bytes(width: width, height: height) > 0, bytes.count == width * height * 4 else { return nil }
        var planes = [UInt8](repeating: 0, count: Self.bytes(width: width, height: height))
        guard telegram_media_mix_planes(Self.layout(width, height, look, blueFirst), bytes, bytes.count, &planes, planes.count) == TELEGRAM_RUST_DONE else { return nil }
        self.init(width: width, height: height, look: look, planes: planes)
    }
}
