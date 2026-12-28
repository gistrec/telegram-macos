import Foundation
import Svg

public final class PDFDocument {
    public static let mostPixels = 1 << 24

    private let file: PDFFile
    private let fonts: (SvgFontStyle) -> [Data]
    public var pageCount: Int { file.pageCount }

    public init?(_ data: Data, isCancelled: @escaping () -> Bool = { false }, fonts: @escaping (SvgFontStyle) -> [Data]) {
        guard let file = PDFFile(data, isCancelled: isCancelled) else { return nil }
        (self.file, self.fonts) = (file, fonts)
    }

    public func size(ofPage index: Int) -> CGSize? {
        file.pageSize(at: index)
    }

    public func pixels(ofPage index: Int, width: Int, height: Int) -> [UInt8]? {
        guard index >= 0, index < pageCount, width > 0, height > 0, width <= Self.mostPixels / height else { return nil }
        return file.pixels(ofPage: index, width: width, height: height, fonts: fonts)
    }

    public func text(ofPage index: Int) -> String? {
        guard index >= 0, index < pageCount else { return nil }
        return file.text(ofPage: index, fonts: fonts)
    }
}
