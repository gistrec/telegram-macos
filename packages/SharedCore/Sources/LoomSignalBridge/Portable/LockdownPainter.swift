import Foundation
import LoomCore
import LoomUI
import TelegramRust

final class LockdownPainter: SpriteProgram {
    struct Caption: SpriteMask {
        let picture: LoomPixelImage
        let pixels: [UInt8]
        let rect: CGRect

        init?(picture: LoomPixelImage, rect: CGRect) {
            guard let pixels = LoomBitmap.packedRows(picture) else { return nil }
            (self.picture, self.pixels, self.rect) = (picture, pixels, rect)
        }
    }

    static func track(_ values: [SIMD4<Float>], caption: Caption?, uniforms: SpriteUniforms) -> LoomPixelImage? {
        let (color, view, place, _) = uniforms, width = (view.x * view.z).rounded(), height = (view.y * view.z).rounded()
        guard values.count >= 242, 1 ... 8192 ~= width, 1 ... 8192 ~= height else { return nil }
        let sides = SIMD4(Float(caption?.picture.width ?? 0), Float(caption?.picture.height ?? 0), 0, 0)
        let input = ([color, view, place, sides] + values.prefix(242)).withUnsafeBytes { Array($0) } + (caption?.pixels ?? [])
        return LoomPixelImage.drawn(width: Int(width), height: Int(height)) { telegram_lockdown_track(0, input, input.count, $0, $1) }
    }

    static func grains(_ instances: [Float], uniforms: SpriteUniforms) -> (image: LoomPixelImage, frame: CGRect)? {
        let (color, view, _, origin) = uniforms, points = CGFloat(view.z)
        guard let dust = telegram_lockdown_dust(0, [color.x, view.x, view.y, view.z, origin.x, origin.y], 24).object else { return nil }
        defer { _ = loom_bridge_free(dust) }
        guard var pixels = telegram_lockdown_grains(dust, instances, instances.count * 4).bytes else { return nil }
        let place = pixels.withUnsafeBytes { bytes in (0 ..< 4).map { Int(bytes.load(fromByteOffset: bytes.count - 16 + $0 * 4, as: UInt32.self)) } }
        pixels.removeLast(16)
        let frame = CGRect(x: CGFloat(place[0]) / points, y: CGFloat(place[1]) / points, width: CGFloat(place[2]) / points, height: CGFloat(place[3]) / points)
        return LoomPixelImage(width: place[2], height: place[3], bytesPerRow: place[2] * 4, pixels: pixels).map { ($0, frame) }
    }

    func mask(_ label: LoomCoreTextBackend.Label, rect: CGRect, scale: CGFloat) -> SpriteMask? {
        guard scale > 0, scale.isFinite, !rect.isEmpty, !rect.isInfinite else { return nil }
        return label.picture(size: rect.size, at: CGPoint(x: 0, y: rect.height - label.size.height), scale: scale).flatMap { Caption(picture: $0, rect: rect) }
    }

    func draw(on background: SpriteSurface, overlay: SpriteSurface, mask: SpriteMask?, values: [SIMD4<Float>], instances: [Float],
              uniforms: SpriteUniforms, overlayUniforms: () -> SpriteUniforms) -> (() -> LoomPixelImage?)? {
        guard let background = background as? PortableSurface, let overlay = overlay as? PortableSurface, let track = Self.track(values, caption: mask as? Caption, uniforms: uniforms) else { return nil }
        background.show(track, in: CGRect(origin: .zero, size: background.boundsSize))
        let grains = Self.grains(instances, uniforms: overlayUniforms())
        overlay.show(grains?.image, in: grains?.frame ?? .zero)
        return { track }
    }
}
