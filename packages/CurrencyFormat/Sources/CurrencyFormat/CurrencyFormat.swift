import Foundation

private struct CurrencyFormatterEntry: Decodable {
    let symbol: String
    let thousandsSeparator: String
    let decimalSeparator: String
    let symbolOnLeft: Bool
    let spaceBetweenAmountAndSymbol: Bool
    let decimalDigits: Int
}

private let currencyFormatterEntries: [String: CurrencyFormatterEntry] = {
    guard let url = Bundle.module.url(forResource: "currencies", withExtension: "json"),
          let data = try? Data(contentsOf: url) else {
        return [:]
    }
    return (try? JSONDecoder().decode([String: CurrencyFormatterEntry].self, from: data)) ?? [:]
}()

private func currencyFormatterEntry(_ currency: String) -> CurrencyFormatterEntry {
    let code = currency.uppercased()
    switch code {
    case "TON", "XTR":
        return CurrencyFormatterEntry(symbol: "", thousandsSeparator: ",", decimalSeparator: ".", symbolOnLeft: true, spaceBetweenAmountAndSymbol: false, decimalDigits: code == "TON" ? 9 : 0)
    default:
        return currencyFormatterEntries[code] ?? CurrencyFormatterEntry(symbol: currency, thousandsSeparator: ",", decimalSeparator: ".", symbolOnLeft: false, spaceBetweenAmountAndSymbol: !currency.isEmpty, decimalDigits: 2)
    }
}

public func currencyDecimalDigits(_ currency: String) -> Int {
    return currencyFormatterEntry(currency).decimalDigits
}

public func fractionalToCurrencyAmount(value: Double, currency: String) -> Int64? {
    return currencyMinorUnits(value: value, decimalDigits: currencyDecimalDigits(currency))
}

func currencyMinorUnits(value: Double, decimalDigits: Int) -> Int64? {
    let factor = pow(10.0, Double(decimalDigits))
    return Int64(exactly: (value * factor).rounded())
}

public func formatCurrencyAmount(_ amount: Int64, currency: String) -> String {
    let entry = currencyFormatterEntry(currency)
    var result = ""
    if amount < 0 {
        result.append("-")
    }
    if entry.symbolOnLeft {
        result.append(entry.symbol)
        if entry.spaceBetweenAmountAndSymbol {
            result.append(" ")
        }
    }

    var digits: [UInt8] = []
    digits.reserveCapacity(40)
    var rest = amount.magnitude
    var position = -entry.decimalDigits
    repeat {
        if position == 0, entry.decimalDigits > 0 {
            digits.append(contentsOf: entry.decimalSeparator.utf8.reversed())
        } else if position > 3, position % 3 == 0 {
            digits.append(contentsOf: entry.thousandsSeparator.utf8.reversed())
        }
        digits.append(UInt8(ascii: "0") + UInt8(rest % 10))
        rest /= 10
        position += 1
    } while rest > 0 || position <= 0
    digits.reverse()
    result.append(String(decoding: digits, as: UTF8.self))

    if !entry.symbolOnLeft {
        if entry.spaceBetweenAmountAndSymbol {
            result.append(" ")
        }
        result.append(entry.symbol)
    }
    return result
}
