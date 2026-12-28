import BoundedInflate
import Foundation
import Svg
import TelegramRust

public final class PDFFonts {
    fileprivate let id: UInt64, files: (SvgFontStyle) -> [Data]

    public init(_ files: @escaping (SvgFontStyle) -> [Data]) { (id, self.files) = (telegram_pdf_fonts(0, [], 0).object ?? 0, files) }

    deinit { _ = loom_bridge_free(id) }

    fileprivate func file(_ index: UInt8, _ style: UInt8) -> Data {
        let family: SvgFontStyle.Family = style < 4 ? .sans : style < 8 ? .serif : .mono
        return files(SvgFontStyle(family, isBold: style & 1 != 0, isItalic: style & 2 != 0)).lazy.filter { !$0.isEmpty }.dropFirst(Int(index)).first ?? Data()
    }
}

public final class PDFDocument {
    private enum Command { static let next: UInt8 = 0, pixels: UInt8 = 1, text: UInt8 = 2 }
    private enum Reply { static let isCancelled: UInt8 = 1, unpack: UInt8 = 2, fonts: UInt8 = 3, opened: UInt8 = 4, drawn: UInt8 = 5, text: UInt8 = 6, letters: UInt8 = 7, more: UInt8 = 8 }

    private static let mostPixels = 1 << 24, part = 1 << 16

    private let id: UInt64, fonts: PDFFonts, isCancelled: () -> Bool
    public private(set) var pageCount = 0

    public init?(_ data: Data, isCancelled: @escaping () -> Bool = { false }, fonts: PDFFonts) {
        guard let id = telegram_pdf_open(fonts.id, Self.number(data.count), 8).object else { return nil }
        (self.id, self.fonts, self.isCancelled) = (id, fonts, isCancelled)
        var rest = data[...]
        while rest.count > Self.part {
            guard answer([Command.next] + rest.prefix(Self.part), Reply.more) != nil else { return nil }
            rest = rest.dropFirst(Self.part)
        }
        guard let count = answer([Command.next] + rest, Reply.opened) else { return nil }
        pageCount = Self.integer(count)
    }

    deinit { _ = loom_bridge_free(id) }

    public func size(ofPage index: Int) -> CGSize? {
        var sides = [UInt8](repeating: 0, count: 16)
        guard index >= 0, telegram_pdf_size(id, Self.number(index), 8, &sides, sides.count) == TELEGRAM_RUST_DONE else { return nil }
        func side(_ bytes: ArraySlice<UInt8>) -> Double { Double(bitPattern: UInt64(bitPattern: Int64(Self.integer(bytes)))) }
        return CGSize(width: side(sides[..<8]), height: side(sides[8...]))
    }

    public func bgraPixels(ofPage index: Int, width: Int, height: Int) -> Data? {
        guard index >= 0, width > 0, height > 0, width <= Self.mostPixels / height,
              answer([Command.pixels] + Self.number(index) + Self.number(width) + Self.number(height), Reply.drawn) != nil else { return nil }
        let total = width * height * 4
        var pixels = Data(capacity: total), part = [UInt8](repeating: 0, count: min(total, Self.part))
        for start in stride(from: 0, to: total, by: Self.part) {
            let count = min(Self.part, total - start)
            guard telegram_pdf_pixels(id, Self.number(start), 8, &part, count) == TELEGRAM_RUST_DONE else { return nil }
            pixels.append(contentsOf: part[..<count])
        }
        return pixels
    }

    public func text(ofPage index: Int) -> String? {
        guard index >= 0 else { return nil }
        return answer([Command.text] + Self.number(index), Reply.text).map { String(decoding: $0, as: UTF8.self) }
    }

    private func answer(_ command: [UInt8], _ wanted: UInt8) -> ArraySlice<UInt8>? {
        var command = command
        while let reply = telegram_pdf_step(id, command, command.count).bytes, let kind = reply.first {
            switch kind {
            case Reply.isCancelled: command = [Command.next, isCancelled() ? 1 : 0]
            case Reply.unpack: command = Self.inflate(reply).map { [Command.next, 1] + $0 } ?? [Command.next, 0]
            case Reply.fonts: command = [Command.next] + fonts.file(reply[2], reply[1])
            case Reply.letters: command = [Command.next] + Self.letters(reply)
            default: return kind == wanted ? reply.dropFirst() : nil
            }
        }
        return nil
    }

    private static func letters(_ request: [UInt8]) -> [UInt8] {
        let encoding = String.Encoding(rawValue: UInt(integer(request[1 ..< 5]))), lead = request[5]
        return (UInt8.min ... .max).reduce(into: []) { bytes, trail in
            let text = String(data: Data(lead == 0 ? [trail] : [lead, trail]), encoding: encoding).map { Array($0.utf8) }
            bytes += [text.map { UInt8($0.count) } ?? 255] + (text ?? [])
        }
    }

    private static func inflate(_ request: [UInt8]) -> [UInt8]? {
        let limit = integer(request[1 ..< 9]), end = request.count
        if let output = BoundedInflate.decompress(request, in: 9 ..< end, format: .zlib, maximumOutputSize: limit, allowsTrailingBytes: true, keepsPartialOutput: true), !output.isEmpty { return output }
        let start = request[9] & 15 == 8 ? 11 : 9
        return BoundedInflate.decompress(request, in: start ..< end, format: .raw, maximumOutputSize: limit, allowsTrailingBytes: true, keepsPartialOutput: true)
    }

    private static func number(_ value: Int) -> [UInt8] { (0 ..< 8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }

    private static func integer(_ bytes: ArraySlice<UInt8>) -> Int { bytes.reversed().reduce(0) { $0 << 8 | Int($1) } }
}
