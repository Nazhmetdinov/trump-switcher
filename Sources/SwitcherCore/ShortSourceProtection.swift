import Foundation

// Adapted from RuSwitcher ShortWords.swift (MIT), revision
// 436061c7fe7839ea52b1a5b4776c13611a868ddb.
// Copyright (c) 2025 Rashns. Full notice: Dictionaries/Licenses/RuSwitcher/LICENSE.
// Protect uppercase abbreviations, or lowercase tokens inside an established
// English context. Unconditional lowercase protection blocked ordinary Russian
// function words: bp = из, ds = вы, vs = мы. No previous text is retained.
enum ShortSourceProtection {
    private static let english: Set<String> = ["vs", "dj", "kb", "jr", "bp", "ye", "ds"]

    // These names and command tokens collide with ordinary Russian words.
    // In particular, never unconditionally suppress фрукт, суде or сыр.
    private static let contextual: Set<String> = [
        "ahern", "celt", "ghent", "atq", "csh", "fc", "jdb", "jps", "jq",
        "atos", "mig", "nettop", "perl", "sed", "uniq"
    ]

    static func recognizes(_ word: String, _ layout: Layout, establishedLanguage: Layout?) -> Bool {
        guard layout == .english else { return false }
        if establishedLanguage == .english {
            if word.utf8.count == 1, word.first?.isLetter == true { return true }
            return english.contains(word.lowercased()) || contextual.contains(word.lowercased())
        }
        return word.utf8.count == 2 && word == word.uppercased() && english.contains(word.lowercased())
    }

    // Meaningful words in running Russian prose that also have a valid
    // English interpretation. Never use this list to create corrections.
    private static let russianInProse: Set<String> = [
        "мск", "мгу", "вшэ", "спб", "тувы", "тулы", "уфы", "рузы", "яше",
        "рур", "вуфер", "хэш", "хэша", "фигею", "кузю", "учеб", "туту", "чум",
        "сру", "срут"
    ]

    /// Evaluate only a proposed English edit, never every keystroke. A
    /// matched quote, a contraction and an ordinary sentence ending can be
    /// legitimate. A dangling quote, orphan bracket or invented middle
    /// separator is weak evidence against a real Cyrillic spelling.
    static func preservesRussian(_ original: String, mapped: String, language: Layout?,
                                 priority: Bool, spelling: ((String, Layout) -> Bool)?,
                                 uncommon: ((String, String) -> Bool)?) -> Bool {
        guard language != .english, !mapped.isEmpty, original.utf8.count >= 4 else { return false }
        let inProse = language == .russian && priority
        let bytes = mapped.utf8
        // Shift turns the physical Х/Э keys into { and " on ABC.
        // Check the two bracket pairs and quotation styles independently.
        let bracket = (bytes.contains(91) && !bytes.contains(93)) ||
            (bytes.contains(123) && !bytes.contains(125))
        // A trailing mark doesn't close a quotation ("a'." vs "'a'.").
        let quoted = (bytes.last == 44 || bytes.last == 46) ? bytes.dropLast() : bytes[...]
        let unmatchedQuote = ((quoted.first == 39) != (quoted.last == 39)) ||
            ((quoted.first == 34) != (quoted.last == 34))
        let separator = bytes.dropLast().contains(44) || bytes.dropLast().contains(59)
        let malformed = bracket || unmatchedQuote || separator
        guard malformed || inProse else { return false }
        guard original.unicodeScalars.allSatisfy({ (0x410...0x44f).contains($0.value) || $0.value == 0x401 || $0.value == 0x451 }) else { return false }
        if malformed, spelling?(original, .russian) == true { return true }
        guard inProse else { return false }
        if russianInProse.contains(original.lowercased()) { return true }
        // Keep one- and two-letter English function words and ordinary
        // punctuation available even when Russian is the preferred language.
        guard (3...8).contains(bytes.count), bytes.allSatisfy({ (97...122).contains($0 | 32) }) else { return false }
        return uncommon?(original, mapped) == true
    }
}
