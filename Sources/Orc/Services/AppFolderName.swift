import Foundation

/// Readable folder names for apps: `Apps/<slug>` holds the app, `Data/<slug>` its runtime data.
enum AppFolderName {
    private static let cyrillic: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "ґ": "g", "д": "d", "е": "e", "ё": "e", "є": "ye", "ж": "zh",
        "з": "z", "и": "i", "і": "i", "ї": "yi", "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o",
        "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh",
        "щ": "shch", "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya"
    ]

    /// Lowercase ASCII with hyphens, Cyrillic transliterated, "app" when nothing usable is left.
    /// Appends -2, -3, ... until the name is not in `taken` (compared lowercased).
    static func slug(for name: String, avoiding taken: Set<String> = []) -> String {
        let latin = name.lowercased().map { cyrillic[$0] ?? String($0) }.joined()
        let folded = latin.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US"))
        var base = ""
        for scalar in folded.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                base.unicodeScalars.append(scalar)
            } else if !base.hasSuffix("-") {
                base += "-"
            }
        }
        base = String(base.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(40))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if base.isEmpty { base = "app" }
        let lowered = Set(taken.map { $0.lowercased() })
        var candidate = base
        var number = 2
        while lowered.contains(candidate) {
            candidate = "\(base)-\(number)"
            number += 1
        }
        return candidate
    }
}
