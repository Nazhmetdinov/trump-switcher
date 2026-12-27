import Foundation
import Hunspell

private final class PackagedSpeller {
    let handle: OpaquePointer
    let encoding: String.Encoding
    init?(directory: URL?, name: String, probe: String) {
        guard let directory,
              FileManager.default.isReadableFile(atPath: directory.appendingPathComponent(name + ".aff").path),
              FileManager.default.isReadableFile(atPath: directory.appendingPathComponent(name + ".dic").path),
              let handle = Hunspell_create(directory.appendingPathComponent(name + ".aff").path,
                                           directory.appendingPathComponent(name + ".dic").path) else { return nil }
        let name = String(cString: Hunspell_get_dic_encoding(handle)).uppercased()
        switch name {
        case "UTF-8": encoding = .utf8
        case "KOI8-R": encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.KOI8_R.rawValue)))
        default: Hunspell_destroy(handle); return nil
        }
        self.handle = handle
        guard recognizes(probe) else { return nil }
    }
    func recognizes(_ word: String) -> Bool {
        guard let bytes = word.cString(using: encoding) else { return false }
        return bytes.withUnsafeBufferPointer { Hunspell_spell(handle, $0.baseAddress) != 0 }
    }
    deinit { Hunspell_destroy(handle) }
}

/// Immutable packaged data, loaded once. No learned words, input cache or network.
/// Call on the main thread: Hunspell instances are not shared across threads.
public final class LocalDictionary {
    public static let shared = LocalDictionary()
    // A subtitle-frequency token is not proof of a word. This entry has no
    // support in either packaged Russian speller and shadows English "cat"
    // under the physical layout mapping. Keep the upstream pack unchanged.
    private static let rejectedRussianFrequencyTokens: Set<String> = ["сфе"]
    private let russian: PackagedSpeller?
    private let russianModern: PackagedSpeller?
    private let english: PackagedSpeller?
    private let englishBritish: PackagedSpeller?
    private let russianFrequency: Set<String>
    private let englishFrequency: Set<String>
    private let forbiddenRussian: Set<String>
    private let shortPunctuationSpellings: [String: Bool]
    private let russianCompounds: Set<String>
    private let englishCompounds: Set<String>
    private let russianShape: LexicalShape
    private let englishShape: LexicalShape
    private let system: SystemDictionary?
    public let resourceDirectory: URL?
    public var bundledAvailable: Bool { russian != nil && russianModern != nil && english != nil && englishBritish != nil }
    public var available: Bool { bundledAvailable || system?.available == true }
    public var frequencyCounts: (russian: Int, english: Int) {
        (russianFrequency.count, englishFrequency.count)
    }
    public var status: String {
        bundledAvailable ? "RU + расширенный RU / EN US+GB · частотные списки \(russianFrequency.count)/\(englishFrequency.count)" :
            (system?.available == true ? "macOS · встроенные словари не загрузились" : "словари недоступны")
    }

    public init(includeSystem: Bool = false, directory: URL? = nil) {
        // An application must be self-contained, never silently use build-tree data.
        let appBundle = Bundle.main.bundleURL.pathExtension == "app"
        let dataDirectory = directory ?? (appBundle ? Bundle.main.resourceURL?.appendingPathComponent("Dictionaries") :
            Bundle.module.url(forResource: "Dictionaries", withExtension: nil))
        resourceDirectory = dataDirectory
        russian = PackagedSpeller(directory: dataDirectory, name: "ru_RU", probe: "привет")
        russianModern = PackagedSpeller(directory: dataDirectory, name: "ru_modern", probe: "привет")
        english = PackagedSpeller(directory: dataDirectory, name: "en_US", probe: "hello")
        englishBritish = PackagedSpeller(directory: dataDirectory, name: "en_GB", probe: "colour")
        func frequency(_ name: String) -> Set<String> {
            guard let url = dataDirectory?.appendingPathComponent(name + "_frequency.txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            return Set(text.split(separator: "\n").map(String.init))
        }
        russianFrequency = frequency("ru")
        englishFrequency = frequency("en")
        let koi8 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.KOI8_R.rawValue)))
        let russianEntries = CompoundWords.load(directory: dataDirectory, name: "ru_modern", encoding: koi8, layout: .russian)
        forbiddenRussian = russianEntries.forbidden
        // Some Hunspell affix searches are surprisingly expensive even on
        // three letters. Resolve the bounded set of short words plus a dot
        // or comma key once from the loaded dictionary. No user input is kept.
        var shortSpellings = [String: Bool]()
        if let russianModern {
            for word in AutoCorrection.shortRussian {
                for ending in ["ю", "б"] {
                    let candidate = word + ending
                    shortSpellings[candidate] = Self.rawSpelling(candidate, in: russianModern)
                }
            }
        }
        shortPunctuationSpellings = shortSpellings
        russianCompounds = russianEntries.words.union(CompoundWords.commonRussian).subtracting(forbiddenRussian)
        let englishEntries = CompoundWords.load(directory: dataDirectory, name: "en_GB", encoding: .utf8, layout: .english)
        englishCompounds = englishEntries.words.union(["co-worker", "re-enter"]).subtracting(englishEntries.forbidden)
        russianShape = LexicalShape(words: russianFrequency)
        englishShape = LexicalShape(words: englishFrequency)
        system = includeSystem ? SystemDictionary() : nil
    }

    /// Avoid normalizing the same word twice (or invoking Foundation for
    /// already lowercase keyboard input). Other scripts, typographic quotes
    /// and decomposed accents still use the full Unicode normalization path.
    private static func normalized(_ word: String) -> String? {
        guard !word.isEmpty else { return nil }
        var length = 0, uppercase = false
        for scalar in word.unicodeScalars {
            switch scalar.value {
            case 97...122, 0x430...0x44f, 0x451, 39: break
            case 65...90, 0x410...0x42f, 0x401: uppercase = true
            default:
                guard word.count <= 48, word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) else { return nil }
                return word.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "’", with: "'")
            }
            length += 1
            if length > 48 { return nil }
        }
        return uppercase ? word.lowercased() : word
    }

    public func recognizes(_ word: String, _ layout: Layout) -> Bool {
        guard let normalized = Self.normalized(word) else {
            return word.contains(where: LexicalNormalization.hyphenCharacters.contains) && recognizesCompound(word, layout)
        }
        if layout == .russian && Self.rejectedRussianFrequencyTokens.contains(normalized) { return false }
        if common(normalized, layout) { return true }
        // Short entries include abbreviations such as ФКУ, which would mask "are".
        if layout == .russian && normalized.count < 5 { return false }
        let supplementary = layout == .russian ? russianModern : englishBritish
        let shape = layout == .russian ? russianShape : englishShape
        return (shape.permits(normalized) || shape.permitsBackoff(normalized)) && supplementary?.recognizes(normalized) == true
    }

    /// Stronger evidence for a fragment obtained by stripping a potential б/ю/ж.
    public func recognizesCommon(_ word: String, _ layout: Layout) -> Bool {
        guard let normalized = Self.normalized(word) else {
            return word.contains(where: LexicalNormalization.hyphenCharacters.contains) && recognizesCompound(word, layout)
        }
        if layout == .russian && Self.rejectedRussianFrequencyTokens.contains(normalized) { return false }
        return common(normalized, layout)
    }

    private func common(_ normalized: String, _ layout: Layout) -> Bool {
        let frequency = layout == .russian ? russianFrequency : englishFrequency
        if frequency.contains(normalized) || CommonNames.recognizes(normalized, layout) ||
            SupplementalWords.recognizes(normalized, layout) { return true }
        // Do not capitalize every candidate to make Hunspell accept it.
        if (layout == .russian ? russian : english)?.recognizes(normalized) == true { return true }
        return system?.recognizes(normalized, layout) == true
    }

    /// Secondary evidence only in a recognized Russian phrase with Russian
    /// priority. Keep English frequency words, technical names and initialisms
    /// eligible. A dictionary abbreviation must never become a positive target.
    public func prefersRussianSpelling(_ original: String, _ english: String) -> Bool {
        let target = english.lowercased()
        guard (3...8).contains(original.count), !englishFrequency.contains(target),
              !CommonNames.recognizes(target, .english), !SupplementalWords.recognizes(target, .english),
              !forbiddenRussian.contains(original.lowercased()) else { return false }
        return russianModern?.recognizes(original) == true
    }

    /// Identify only the newly admitted backoff tier. Existing strict/common
    /// words keep their established punctuation policy. This tier may veto an
    /// ambiguous split, but never authorize a partial-word correction.
    public func recognizesBackoff(_ word: String, _ layout: Layout) -> Bool {
        guard (8...48).contains(word.count), word.allSatisfy(\.isLetter) else { return false }
        let normalized = word.precomposedStringWithCanonicalMapping.lowercased()
        let shape = layout == .russian ? russianShape : englishShape
        guard !shape.permits(normalized), shape.permitsBackoff(normalized),
              !recognizesCommon(normalized, layout) else { return false }
        return (layout == .russian ? russianModern : englishBritish)?.recognizes(normalized) == true
    }

    /// Negative evidence only. A rare spelling may prevent the invention of
    /// a domain or a split without becoming a new automatic replacement.
    public func protectsSpelling(_ word: String, _ layout: Layout) -> Bool {
        guard (2...48).contains(word.count), word.allSatisfy(\.isLetter) else { return false }
        if layout == .russian {
            if forbiddenRussian.contains(word.lowercased()) { return true }
            if word.utf8.count <= 6, let cached = shortPunctuationSpellings[word] { return cached }
        }
        return Self.rawSpelling(word, in: layout == .russian ? russianModern : englishBritish)
    }

    private static func rawSpelling(_ word: String, in speller: PackagedSpeller?) -> Bool {
        return speller?.recognizes(word) == true ||
            (word.first?.isLowercase == true && speller?.recognizes(word.prefix(1).uppercased() + word.dropFirst()) == true)
    }

    private func recognizesCompound(_ word: String, _ layout: Layout) -> Bool {
        let normalized = LexicalNormalization.hyphens(word).precomposedStringWithCanonicalMapping.lowercased()
        guard CompoundWords.valid(normalized, layout: layout) else { return false }
        return (layout == .russian ? russianCompounds : englishCompounds).contains(normalized)
    }
}
