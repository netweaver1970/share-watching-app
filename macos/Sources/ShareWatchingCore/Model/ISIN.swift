// SPDX-License-Identifier: Apache-2.0
// ISIN (ISO 6166): two letters for the country, nine letters or digits, one check digit.
import Foundation

public enum ISIN {
    /// Whether `s` is a well-formed ISIN with a correct check digit.
    public static func isValid(_ s: String) -> Bool {
        let c = Array(s.uppercased())
        guard c.count == 12, c[0].isASCII, c[0].isLetter, c[1].isASCII, c[1].isLetter, c[11].isASCII, c[11].isNumber,
              c.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        // Letters become two digits (A = 10 … Z = 35); then the Luhn check over all digits.
        var digits: [Int] = []
        for ch in c {
            if let d = ch.wholeNumberValue { digits.append(d) } else if let a = ch.asciiValue {
                let v = Int(a) - 55
                digits.append(v / 10)
                digits.append(v % 10)
            }
        }
        var sum = 0
        for (i, d) in digits.reversed().enumerated() {
            if i % 2 == 1 {
                let x = d * 2
                sum += x > 9 ? x - 9 : x
            } else {
                sum += d
            }
        }
        return sum % 10 == 0
    }

    /// The first valid ISIN written in a text, such as a fund name ending in "… - IE00B4L5Y983".
    public static func find(in text: String) -> String? {
        let words = text.uppercased().split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
        return words.map(String.init).first { $0.count == 12 && isValid($0) }
    }
}
