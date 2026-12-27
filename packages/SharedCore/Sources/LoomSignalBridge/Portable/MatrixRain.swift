import LoomCore
import LoomUI
import TelegramRust

final class MatrixRain {
    private let id: UInt64

    init?(symbols: LoomPixelImage, noise: LoomPixelImage) {
        guard let letters = LoomBitmap.packedRows(symbols), let waves = LoomBitmap.packedRows(noise) else { return nil }
        let sides = [symbols.width, symbols.height, noise.width, noise.height].map { UInt32($0) }
        let input = sides.withUnsafeBytes { Array($0) } + letters + waves
        guard let id = telegram_rain_open(0, input, input.count).object else { return nil }
        self.id = id
    }

    deinit { _ = loom_bridge_free(id) }

    func image(width: Int, height: Int, time: Float) -> LoomPixelImage? {
        guard 1 ... 4096 ~= width, 1 ... 4096 ~= height else { return nil }
        let input = [UInt32(width), UInt32(height), time.bitPattern]
        return LoomPixelImage.drawn(width: width, height: height) { telegram_rain_draw(id, input, input.count * 4, $0, $1) }
    }
}

extension LoomPixelImage {
    static func drawn(width: Int, height: Int, by draw: (UnsafeMutablePointer<UInt8>, Int) -> UInt32) -> LoomPixelImage? {
        let count = width * height * 4
        let pixels = [UInt8](unsafeUninitializedCapacity: count) { buffer, written in
            guard let start = buffer.baseAddress, draw(start, count) == TELEGRAM_RUST_DONE else { return }
            written = count
        }
        return LoomPixelImage(width: width, height: height, bytesPerRow: width * 4, pixels: pixels)
    }
}
