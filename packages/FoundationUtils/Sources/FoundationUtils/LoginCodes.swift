import Foundation

private let otherDigits = CharacterSet.decimalDigits

private struct LoginCodeScan {
    private(set) var ranges: [NSRange] = []
    private var offset = 0
    private var beforeLast: UInt32 = 0
    private var last: UInt32 = 0
    private var codeStart = 0
    private var codeLength = 0
    private var tokenStart = 0
    private var tokenLength = 0
    private var tokenIsAfterColon = false
    private var digits = 0
    private var upper = 0
    private var lower = 0
    private var innerUpper = 0

    mutating func read(_ scalar: Unicode.Scalar) {
        let value = scalar.value
        var isDigit = false
        var isToken = true
        if tokenLength == 0 {
            tokenStart = offset
            tokenIsAfterColon = last == 0x20 && beforeLast == 0x3A
        }
        switch value {
        case 0x30 ... 0x39:
            isDigit = true
            digits += 1
        case 0x41 ... 0x5A:
            upper += 1
            if tokenLength > 0 {
                innerUpper += 1
            }
        case 0x61 ... 0x7A:
            lower += 1
        case 0x2D, 0x5F:
            break
        default:
            isToken = false
            isDigit = value >= 0x660 && !(0x2000 ..< 0xA620 ~= value) && otherDigits.contains(scalar)
            endToken()
        }
        if isToken {
            tokenLength += 1
        }
        if isDigit || codeLength > 0 && value == 0x2D {
            if codeLength == 0 {
                codeStart = offset
            }
            codeLength += 1
        } else {
            endCode()
        }
        offset += value > 0xFFFF ? 2 : 1
        (beforeLast, last) = (last, value)
    }

    mutating func end() {
        endCode()
        endToken()
    }

    private mutating func endCode() {
        if codeLength >= 3 {
            ranges.append(NSRange(location: codeStart, length: offset - codeStart))
        }
        codeLength = 0
    }

    private mutating func endToken() {
        guard tokenLength > 0 else { return }
        if 5 ... 64 ~= tokenLength, isLoginCode {
            ranges.append(NSRange(location: tokenStart, length: tokenLength))
        }
        (tokenLength, digits, upper, lower, innerUpper) = (0, 0, 0, 0, 0)
    }

    private var isLoginCode: Bool {
        if digits > 0 {
            return upper + lower > 0
        }
        return tokenIsAfterColon && (lower == 0 && upper >= 5 || tokenLength >= 6 && innerUpper > 0 && lower > 0)
    }
}

public func loginCodeRanges(in text: String) -> [NSRange] {
    var scan = LoginCodeScan()
    for scalar in text.unicodeScalars {
        scan.read(scalar)
    }
    scan.end()
    var ranges = scan.ranges
    ranges.sort { $0.location < $1.location }
    var merged: [NSRange] = []
    for range in ranges {
        if let last = merged.last, range.location <= NSMaxRange(last) {
            merged[merged.count - 1] = NSUnionRange(last, range)
        } else {
            merged.append(range)
        }
    }
    return merged
}
