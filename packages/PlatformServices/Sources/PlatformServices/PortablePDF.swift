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
    private enum Fact: Int { case run, file, font, plain, fallback, form, outline }

    private static let portion = 1 << 16
    private static let tables = ["head", "hhea", "maxp", "hmtx", "loca", "cmap", "OS/2", "post", "name", "GSUB", "GPOS", "cvt ", "fpgm", "prep"]

    private let job: OpenTypeHandle
    private let fonts: PlatformFonts
    private let files: PlatformRegularFiles
    private var requested: [PlatformPDFFont: Int] = [:]
    private var keys: [PlatformPDFFont] = []
    private var opened: [PlatformFontFile: Int?] = [:]
    private var faces: [OpenTypeFace] = []
    private var message = Message()
    private var isTaken = true

    static func document(of text: NSAttributedString, layout: PlatformPDFLayout, fonts: PlatformFonts, files: PlatformRegularFiles, stores: Bool = false) -> Data? {
        var start = Message()
        for side in [layout.page.width, layout.page.height, layout.margin] { start.add(side) }
        for limit in [layout.maximumPages, layout.maximumBytes] { start.add(limit) }
        start.bytes += Array(text.string.utf8)
        guard let job = telegram_pdf_writer_start(stores ? 1 : 0, start.bytes, start.bytes.count).object else { return nil }
        start = Message()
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
        addStyles(of: text)
        addForms()
        while isSent(), var answer = next() {
            if answer.removeLast() == 1 { return answer }
            let questions = Message.words(answer)
            for place in stride(from: 0, to: questions.count, by: 4) { reply(questions[place], questions[place + 1], questions[place + 2], questions[place + 3]) }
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
        message.bytes.removeAll(keepingCapacity: true)
        return isTaken
    }

    private func next() -> Data? {
        let answer = telegram_pdf_writer_next(job.id, [], 0)
        guard let id = answer.object else { return nil }
        let object = OpenTypeHandle(id)
        var data = Data(count: answer.length)
        let isRead = data.withUnsafeMutableBytes { buffer in
            buffer.bindMemory(to: UInt8.self).baseAddress.map { loom_bridge_read(object.id, $0, answer.length) } ?? false
        }
        return isRead ? data : nil
    }

    private mutating func addStyles(of text: NSAttributedString) {
        var index = 0
        while index < text.length {
            var range = NSRange(location: 0, length: 0)
            let style = PortablePDFStyle(text.attributes(at: index, effectiveRange: &range)), font = number(of: style.font)
            index = NSMaxRange(range)
            var flags = style.alignment == .leading ? 0 : style.alignment == .center ? 16 : 32
            for (isOn, flag) in [(style.font.isItalic, 1), (style.background != nil, 2), (style.isUnderlined, 4), (style.isStruck, 8)] where isOn { flags |= flag }
            add(.run)
            message.add(index)
            message.add(font)
            message.add(style.font.size)
            message.add(flags)
            for part in style.color { message.add(part) }
            for part in style.background ?? [0, 0, 0] { message.add(part) }
            message.add(style.rise)
            message.add(style.kern)
        }
    }

    private mutating func addForms() {
        let letters = telegram_pdf_writer_letters(job.id, [], 0).bytes ?? []
        var at = 0
        while at < letters.count {
            let size = Int(Message.word(letters, at)), letter = letters[at + 8 ..< at + 8 + size]
            let form = Array(String(decoding: letter, as: UTF8.self).precomposedStringWithCanonicalMapping.utf8)
            if !form.elementsEqual(letter) {
                add(.form)
                message.add(Array(letter))
                message.add(form)
            }
            at += 8 + size
        }
    }

    private mutating func number(of font: PlatformPDFFont) -> Int {
        let key = PlatformPDFFont(name: font.name, size: 1, isBold: font.isBold, isItalic: font.isItalic, isMonospaced: font.isMonospaced)
        if let known = requested[key] { return known }
        let number = keys.count, named = file(fonts.fontFile(for: key))
        requested[key] = number
        keys.append(key)
        add(.font)
        message.add(file: named)
        if named == nil { addPlain(number) }
        return number
    }

    private mutating func addPlain(_ number: Int) {
        let plain = file(fonts.fontFile(for: PlatformPDFFont(size: 1, isMonospaced: keys[number].isMonospaced)))
        add(.plain)
        message.add(number)
        message.add(file: plain)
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
            message.add(face.pack(Self.tables, marks: ["glyf", "loca"]))
        }
        opened[file] = .some(number)
        return number
    }

    private mutating func reply(_ question: Int, _ number: Int, _ detail: Int, _ count: Int) {
        switch question {
        case 0:
            addPlain(number)
        case 1:
            guard let scalar = Unicode.Scalar(UInt32(detail)) else { return }
            let found = file(fonts.fontFile(containing: scalar, for: keys[number]))
            add(.fallback)
            message.add(number)
            message.add(detail)
            message.add(file: found)
        default:
            add(.outline)
            message.add(number)
            message.add(detail)
            message.add(count)
            message.add(faces[number].bytes(of: "glyf", at: detail, count: count) ?? [])
        }
    }
}

private struct Message {
    var bytes: [UInt8] = []

    mutating func add(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func add(_ value: Int) { add(UInt64(bitPattern: Int64(value))) }
    mutating func add(_ value: CGFloat) { add(Double(value).bitPattern) }
    mutating func add(file: Int?) { add(file.map { $0 + 1 } ?? 0) }
    mutating func add(_ data: [UInt8]) {
        add(data.count)
        bytes += data
    }

    static func word(_ bytes: [UInt8], _ at: Int) -> UInt64 { OpenTypeCodec.readU64(bytes, at) }

    static func words(_ data: Data) -> [Int] {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count, by: 8).map { Int(word(bytes, $0)) }
    }
}
