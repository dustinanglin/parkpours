import CoreGraphics
import Foundation

/// A piece of text the camera found inside the scan box.
struct ScannedBlock {
    let text: String
    /// Distance from the top of the view, for reading order.
    let top: CGFloat
}

/// Turns the text found in the scan box into a drink name and description.
/// The box holds one drink, so the first line is taken as the name and the
/// rest as the description. The person checks both before adding.
enum DrinkTextParser {
    struct Result {
        var name: String
        var details: String
        /// Every line found, in reading order, so a different one can be
        /// picked as the name.
        var lines: [String]
    }

    static func parse(_ blocks: [ScannedBlock]) -> Result {
        let lines = blocks
            .sorted { $0.top < $1.top }
            .flatMap { $0.text.components(separatedBy: .newlines) }
            .map(clean)
            .filter { !$0.isEmpty }
        return split(lines, nameIndex: 0)
    }

    /// Rebuilds the result with a different line as the name.
    static func split(_ lines: [String], nameIndex: Int) -> Result {
        guard lines.indices.contains(nameIndex) else {
            return Result(name: "", details: "", lines: lines)
        }
        var rest = lines
        let name = rest.remove(at: nameIndex)
        return Result(name: tidyCase(name), details: rest.joined(separator: " "), lines: lines)
    }

    /// A price amount: "17", "17.5", "17.00".
    private static let amount = #"\d{1,3}(?:[.,]\d{1,2})?"#

    /// Trailing prices that are clearly marked as such, tried in order.
    private static let pricePatterns: [String] = [
        // A currency amount, with whatever leads up to it: " - $17.50", "$19", "$7+".
        #"[\s.·•…|:/,–—-]*[\$€£]\s*"# + amount + #"\s*\+?\s*$"#,
        // A second price after a slash or bar: "16/19", "16 | 19".
        #"(?<=\d)\s*[/|]\s*"# + amount + #"\s*$"#,
        // A number set off by a spaced dash, a dot leader, a bar, a bullet or
        // a colon: " - 17", ".....16", " | 18", "• 12", ": 14". A dash with no
        // space either side is left alone, so "WD-40" keeps its number.
        #"(?:\s+[-–—]+\s*|\s*[-–—]+\s+|\s*\.{2,}\s*|\s*…+\s*|\s*[|·•]\s*|\s*:\s+)"# + amount + #"\s*$"#,
        // A bare amount with cents: " 16.00".
        #"\s+\d{1,3}[.,]\d{2}\s*$"#
    ]

    /// A bare whole number at the end, with nothing marking it as a price.
    private static let bareNumber = #"\s+\d{1,2}\s*$"#

    /// Bare numbers in this range are treated as prices. Outside it they are
    /// more likely part of the name: "French 75", "Route 66", "7 & 7".
    private static let barePriceRange = 8...40

    /// Strips trailing prices and stray punctuation.
    private static func clean(_ line: String) -> String {
        var text = line
        // Repeat, since a line can end in more than one price: "$17 / $65".
        for _ in 0..<4 {
            let before = text
            for pattern in pricePatterns {
                text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            }
            if let range = text.range(of: bareNumber, options: .regularExpression) {
                let digits = text[range].filter { $0.isNumber }
                if let value = Int(digits), barePriceRange.contains(value) {
                    text.removeSubrange(range)
                }
            }
            if text == before {
                break
            }
        }
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " .·•-–—|*:\t"))
        let letters = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        return letters >= 2 ? trimmed : ""
    }

    /// Menus often print names in capitals. "LEAPING LEPRECHAUN" becomes
    /// "Leaping Leprechaun"; mixed-case names are left alone.
    private static func tidyCase(_ name: String) -> String {
        guard name == name.uppercased(), name != name.lowercased() else { return name }
        return name
            .lowercased()
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}
