import Foundation
import TelegramRust

private struct PortablePDFStyle {
    var font = PlatformPDFFont(size: 12)
    var color: [CGFloat] = [0, 0, 0]
    var background: [CGFloat]?
    var isUnderlined = false
    var isStruck = false
    var rise: CGFloat = 0
    var kern: CGFloat = 0
    var alignment = PlatformPDFAlignment.leading

    init(_ attributes: [NSAttributedString.Key: Any]) {
        func value(_ key: String) -> Any? { attributes[NSAttributedString.Key(key)] }
        func number(_ key: String) -> CGFloat? {
            let found = value(key)
            let number = (found as? CGFloat) ?? (found as? Double).map { CGFloat($0) } ?? (found as? Int).map { CGFloat($0) }
            guard let number = number ?? (found as? NSNumber).map({ CGFloat($0.doubleValue) }), number.isFinite else { return nil }
            return min(max(number, -1000), 1000)
        }
        if let named = (value("NSFont") as? PlatformPDFFontValue)?.pdfFont {
            let size = named.size.isFinite && named.size > 0 ? min(named.size, 1000) : 12
            font = PlatformPDFFont(name: named.name, size: size, isBold: named.isBold, isItalic: named.isItalic, isMonospaced: named.isMonospaced)
        }
        color = Self.components((value("NSColor") as? PlatformPDFColorValue)?.pdfColor) ?? [0, 0, 0]
        background = Self.components((value("NSBackgroundColor") as? PlatformPDFColorValue)?.pdfColor)
        isUnderlined = (number("NSUnderline") ?? 0) != 0
        isStruck = (number("NSStrikethrough") ?? 0) != 0
        rise = number("NSBaselineOffset") ?? 0
        kern = number("NSKern") ?? 0
        alignment = attributes.values.lazy.compactMap { $0 as? PlatformPDFAlignment }.first ?? .leading
    }

    private static func components(_ color: PlatformColor?) -> [CGFloat]? {
        guard let color, color.alpha > 0 else { return nil }
        let parts = color.components.map { $0.isFinite ? min(max($0, 0), 1) : 0 }
        if parts.count >= 3 { return Array(parts.prefix(3)) }
        return parts.first.map { [$0, $0, $0] }
    }
}

public struct PortablePDF {
    private enum Fact: Int { case run, file, font, plain, fallback, form, outline, table }

    private static let portion = 1 << 16
    private static let tables = ["head", "hhea", "maxp", "hmtx", "loca", "glyf", "cmap", "OS/2", "post", "name", "GSUB", "GPOS", "cvt ", "fpgm", "prep"]

    private let job: OpenTypeHandle
    private let fonts: PlatformFonts
    private let files: PlatformRegularFiles
    private var requested: [PlatformPDFFont: Int] = [:]
    private var keys: [PlatformPDFFont] = []
    private var styled = 0
    private var stylesPerReply = 1 << 14
    private var opened: [PlatformFontFile: Int?] = [:]
    private var faces: [OpenTypeFace] = []
    private var message = Message()
    private var isTaken = true

    static func document(of text: NSAttributedString, layout: PlatformPDFLayout, fonts: PlatformFonts, files: PlatformRegularFiles, stores: Bool = false) -> Data? {
        var start = Message()
        for side in [layout.page.width, layout.page.height, layout.margin] { start.add(side) }
        for limit in [layout.maximumPages, layout.maximumBytes, text.length] { start.add(limit) }
        guard let job = telegram_pdf_writer_start(stores ? 1 : 0, start.bytes, start.bytes.count).object else { return nil }
        var writer = Self(job: OpenTypeHandle(job), fonts: fonts, files: files)
        return writer.write(text)
    }

    public static func needsShaping(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        var answer: UInt8 = 0
        return telegram_pdf_writer_needs_shaping(0, bytes, bytes.count, &answer, 1) == TELEGRAM_RUST_DONE && answer == 1
    }

    private init(job: OpenTypeHandle, fonts: PlatformFonts, files: PlatformRegularFiles) {
        (self.job, self.fonts, self.files) = (job, fonts, files)
    }

    private mutating func write(_ text: NSAttributedString) -> Data? {
        let bytes = Array(text.string.utf8)
        guard let letters = telegram_pdf_writer_letters(job.id, bytes, bytes.count).bytes else { return nil }
        addStyles(of: text)
        addForms(of: letters)
        while isSent(), let answer = telegram_pdf_writer_next(job.id, [], 0).bytes {
            let questions = Message.words(answer)
            if answer.last == 1 { return file(of: questions[0]) }
            for place in stride(from: 0, to: questions.count, by: 4) { reply(questions[place], questions[place + 1], questions[place + 2], questions[place + 3], text) }
        }
        return nil
    }

    private mutating func add(_ fact: Fact) {
        if message.bytes.count >= Self.portion { _ = isSent() }
        message.add(fact.rawValue)
    }

    private mutating func isSent() -> Bool {
        var none: UInt8 = 0
        isTaken = isTaken && telegram_pdf_writer_add(job.id, message.bytes, message.bytes.count, &none, 0) == TELEGRAM_RUST_DONE
        message.bytes.removeAll(keepingCapacity: message.bytes.count <= 2 * Self.portion)
        return isTaken
    }

    private func file(of total: Int) -> Data? {
        var file = Data(capacity: total), part = [UInt8](repeating: 0, count: min(total, Self.portion))
        for start in stride(from: 0, to: total, by: Self.portion) {
            let count = min(Self.portion, total - start)
            guard telegram_pdf_writer_read(job.id, OpenTypeCodec.u64(UInt64(start)), 8, &part, count) == TELEGRAM_RUST_DONE else { return nil }
            file.append(contentsOf: part[..<count])
        }
        return file
    }

    private mutating func addStyles(of text: NSAttributedString) {
        var left = stylesPerReply
        stylesPerReply *= 4
        while styled < text.length, left > 0 {
            var range = NSRange(location: 0, length: 0)
            let style = PortablePDFStyle(text.attributes(at: styled, effectiveRange: &range)), font = number(of: style.font)
            styled = NSMaxRange(range)
            left -= 1
            var flags = style.alignment == .leading ? 0 : style.alignment == .center ? 16 : 32
            for (isOn, flag) in [(style.font.isItalic, 1), (style.background != nil, 2), (style.isUnderlined, 4), (style.isStruck, 8)] where isOn { flags |= flag }
            add(.run)
            message.add(styled)
            message.add(font)
            message.add(style.font.size)
            message.add(flags)
            for part in style.color { message.add(part) }
            for part in style.background ?? [0, 0, 0] { message.add(part) }
            message.add(style.rise)
            message.add(style.kern)
        }
    }

    private mutating func addForms(of letters: [UInt8]) {
        var at = 0
        while at < letters.count {
            let size = Int(OpenTypeCodec.readU64(letters, at)), letter = letters[at + 8 ..< at + 8 + size]
            let form = Array(String(decoding: letter, as: UTF8.self).precomposedStringWithCanonicalMapping.utf8)
            if !form.elementsEqual(letter) {
                add(.form)
                message.add(letter)
                message.add(form)
            }
            at += 8 + size
        }
    }

    private mutating func number(of font: PlatformPDFFont) -> Int {
        let key = PlatformPDFFont(name: font.name, size: 1, isBold: font.isBold, isItalic: font.isItalic, isMonospaced: font.isMonospaced)
        if let known = requested[key] { return known }
        let number = keys.count, named = file(fonts.fontFile(for: key)), plain = named == nil ? plainFile(for: key) : nil
        requested[key] = number
        keys.append(key)
        add(.font)
        message.add(file: named)
        if named == nil { message.add(file: plain) } else { message.add(-1) }
        return number
    }

    private mutating func plainFile(for font: PlatformPDFFont) -> Int? {
        file(fonts.fontFile(for: PlatformPDFFont(size: 1, isMonospaced: font.isMonospaced)))
    }

    private mutating func file(_ file: PlatformFontFile?) -> Int? {
        guard let file else { return nil }
        if let known = opened[file] { return known }
        let found = InstalledFonts.faces(file.path, files: files)
        var number: Int?
        if found.indices.contains(file.face) {
            let face = found[file.face]
            number = faces.count
            faces.append(face)
            add(.file)
            message.add(face.names.style.contains { $0.contains("Italic") || $0.contains("Oblique") } ? 1 : 0)
            for tag in Self.tables where face.has(tag) {
                add(.table)
                message.add(tag.utf8)
                if tag != "glyf", let table = face.table(tag) { message.add(table.bytes) } else { message.add(0) }
            }
        }
        opened[file] = .some(number)
        return number
    }

    private mutating func reply(_ question: Int, _ number: Int, _ detail: Int, _ count: Int, _ text: NSAttributedString) {
        switch question {
        case 0:
            let plain = plainFile(for: keys[number])
            add(.plain)
            message.add(number)
            message.add(file: plain)
        case 1:
            guard let scalar = Unicode.Scalar(UInt32(detail)) else { return }
            let found = file(fonts.fontFile(containing: scalar, for: keys[number]))
            add(.fallback)
            message.add(number)
            message.add(detail)
            message.add(file: found)
        case 2:
            add(.outline)
            message.add(number)
            message.add(detail)
            message.add(count)
            message.add(faces[number].bytes(of: "glyf", at: detail, count: count) ?? [])
        default:
            addStyles(of: text)
        }
    }
}

private struct Message {
    var bytes: [UInt8] = []

    mutating func add(_ value: UInt64) { for place in 0 ..< 8 { bytes.append(UInt8(truncatingIfNeeded: value >> (place * 8))) } }
    mutating func add(_ value: Int) { add(UInt64(bitPattern: Int64(value))) }
    mutating func add(_ value: CGFloat) { add(Double(value).bitPattern) }
    mutating func add(file: Int?) { add(file.map { $0 + 1 } ?? 0) }
    mutating func add(_ data: some Collection<UInt8>) {
        add(data.count)
        bytes += data
    }

    static func words(_ bytes: [UInt8]) -> [Int] {
        stride(from: 0, to: bytes.count - 1, by: 8).map { Int(OpenTypeCodec.readU64(bytes, $0)) }
    }
}
