import Foundation

public struct AutoCorrection {
    public let text: String
    public let layout: Layout
    /// User rules specify their output spelling explicitly (for example iPhone).
    public let preservesExactCase: Bool

    private init(text: String, layout: Layout, preservesExactCase: Bool = false) {
        self.text = text
        self.layout = layout
        self.preservesExactCase = preservesExactCase
    }
    public static let shortRussian: Set<String> = [
        "а", "я", "и", "в", "к", "с", "у", "о", "не", "на", "да", "но",
        "он", "мы", "вы", "ты", "то", "до", "за", "из", "по", "от", "об",
        "же", "бы", "ли", "ну", "уж", "во", "со", "ко", "ее", "её", "ни", "та", "те", "ту",
        "их", "им", "ей", "ах", "ох", "эх", "ой", "ай", "ха", "хи", "фу", "ух",
        "ёж", "ум", "ус", "яд", "юг", "ад", "ил", "ас", "ок"
    ]
    private static let shortEnglish: Set<String> = [
        "a", "i", "to", "of", "in", "is", "it", "he", "we", "be", "by", "at", "an", "as", "am",
        "on", "or", "so", "if", "do", "no", "up", "us", "me", "my", "go", "oh", "ok", "hi"
    ]
    // Subtitle entries include these clipped stems. As bare source text they
    // remain protected. With a final period key the complete inflection wins
    // only over its own clipped stem, with no third candidate.
    private static let reviewedFinalYu: Set<String> = ["отношению", "рождению", "свиданию"]
    private static let opening = Set("([{'\"«“‘„‚")
    private static let closing = Set("“‘.,!?;:)]}'\"»”’…—–")
    private static let matchingClosers: [Character: Character] = ["(": ")", "[": "]", "{": "}", "'": "'", "\"": "\"", "«": "»", "“": "”", "‘": "’", "„": "“", "‚": "‘"]
    public static func isWordSeparator(_ text: String) -> Bool {
        text.unicodeScalars.count == 1 && text.unicodeScalars.first?.properties.generalCategory == .spaceSeparator
    }
    private static func knownShort(_ word: String, _ layout: Layout) -> Bool {
        (layout == .russian ? shortRussian : shortEnglish).contains(word.lowercased())
    }
    /// Only a language hint crosses word boundaries. A product name inside
    /// Russian prose is not evidence that the author switched to English.
    public static func followingLanguage(_ language: Layout, for token: String,
                                         previous: Layout?, newFieldOrLine: Bool = false) -> Layout? {
        guard !newFieldOrLine else { return nil }
        let end = token.reversed().first { !")]}'\"»”’".contains($0) }
        if let end, ".!?…".contains(end) { return nil }
        if language == .english && previous != .english {
            let name = token.trimmingCharacters(in: .punctuationCharacters)
            if CommonNames.recognizes(name, .english) { return previous }
        }
        return language
    }

    /// Exact exclusions win over explicit rules, which win over the dictionary.
    /// Physical conversion is injected by the macOS app; the default is the PC
    /// fixture used by portable/manual conversion checks.
    public static func detect(_ token: String, recognizes rawRecognizes: (String, Layout) -> Bool,
                              recognizesFragment rawRecognizesFragment: ((String, Layout) -> Bool)? = nil,
                              recognizesBackoff: ((String, Layout) -> Bool)? = nil,
                              protectsSpelling: ((String, Layout) -> Bool)? = nil,
                              prefersRussianSpelling: ((String, String) -> Bool)? = nil,
                              isAddress: (String) -> Bool = AddressRecognizer.shared.recognizes,
                              settings: CorrectionSettings = CorrectionSettings(),
                              establishedLanguage: Layout? = nil,
                              followsQuantity: Bool = false,
                              exclusions compiledExclusions: CompiledExclusions? = nil,
                              rules compiledRules: CompiledCorrectionRules? = nil,
                              convert: (String, Layout) -> String = { Conversion.convert($0, to: $1) },
                              onKnownSource: ((Layout) -> Void)? = nil) -> AutoCorrection? {
        guard (1...128).contains(token.utf16.count) else { return nil }
        let exclusions = compiledExclusions ?? CompiledExclusions(settings.excludedWords, rules: settings.wordExclusionRules ?? [])
        guard !exclusions.contains(token) else { return nil }
        // Punctuation variants often ask Hunspell about the same spelling.
        // Cache only inside this decision: no typed-word history or shared state.
        var wordCache: [String: Bool] = [:], fragmentCache: [String: Bool] = [:], backoffCache: [String: Bool] = [:]
        func usesBackoff(_ word: String, _ layout: Layout) -> Bool {
            guard let recognizesBackoff else { return false }
            let key = (layout == .russian ? "r:" : "e:") + word
            if let result = backoffCache[key] { return result }
            let result = recognizesBackoff(word, layout); backoffCache[key] = result
            return result
        }
        func recognizes(_ word: String, _ layout: Layout) -> Bool {
            let key = (layout == .russian ? "r:" : "e:") + word
            if let result = wordCache[key] { return result }
            let result = rawRecognizes(word, layout); wordCache[key] = result
            return result
        }
        let recognizesFragment: ((String, Layout) -> Bool)? = rawRecognizesFragment.map { raw in
            { word, layout in
                let key = (layout == .russian ? "r:" : "e:") + word
                if let result = fragmentCache[key] { return result }
                let result = raw(word, layout); fragmentCache[key] = result
                return result
            }
        }
        func split(_ value: String) -> (String, String, String) {
            var body = value[...]
            while let char = body.first, opening.contains(char) { body.removeFirst() }
            while let char = body.last, closing.contains(char) { body.removeLast() }
            if body.startIndex == value.startIndex && body.endIndex == value.endIndex { return ("", value, "") }
            return (String(value[..<body.startIndex]), String(body), String(value[body.endIndex...]))
        }
        // Adapt RuSwitcher's two-sided never-convert policy: an exclusion
        // entered in its intended spelling also protects a wrong-layout token.
        // Apply only after choosing a result; filtering competing candidates
        // earlier could turn an ambiguity into an incorrect partial correction.
        func makeResult(_ text: String, _ layout: Layout, exactCase: Bool = false) -> AutoCorrection? {
            if !exclusions.isEmpty {
                guard !exclusions.contains(text) else { return nil }
                let core = split(text).1
                guard core == text || !exclusions.contains(core) else { return nil }
            }
            let output = exactCase ? text : LexicalNormalization.hyphens(text)
            return AutoCorrection(text: output, layout: layout, preservesExactCase: exactCase)
        }
        let (prefix, stem, suffix) = split(token)
        guard stem == token || !exclusions.contains(stem) else { return nil }
        var variants = settings.punctuation && stem != token ? [("", token, ""), (prefix, stem, suffix)] : [("", token, "")]
        if settings.punctuation, !prefix.isEmpty, !suffix.isEmpty {
            // Opening quote/bracket keys can be э/х while the final sign really
            // is punctuation. Parse the two edges independently.
            variants.append(("", String(token.dropLast(suffix.count)), suffix))
            variants.append((prefix, String(token.dropFirst(prefix.count)), ""))
        }
        if settings.punctuation, stem != token, prefix.count + suffix.count <= 12 {
            let head = prefix.count, tail = suffix.count
            for leading in 0...head {
                let before = String(prefix.prefix(leading))
                for trailing in 0...tail {
                    // The corners above have priority for exact user rules.
                    // All remaining (leading, trailing) offsets are unique.
                    if (leading == 0 || leading == head) && (trailing == 0 || trailing == tail) { continue }
                    let input = token.dropFirst(leading).dropLast(trailing)
                    if !input.isEmpty { variants.append((before, String(input), String(suffix.suffix(trailing)))) }
                }
            }
        }
        func permitsLiteralPreference<S: Sequence>(_ values: S) -> Bool where S.Element == String {
            // A longer literal suffix is not evidence for a shorter word:
            // dfkthb.! can be валерию! or валери.!. Wrappers do not remove
            // that ambiguity. Preserve the input if the letter sequences differ.
            let spellings = Set(values.map { String($0.filter(\.isLetter)) })
            if spellings.count <= 1 { return true }
            // Retain the existing, explicit ellipsis convention (three or more
            // literal periods), including a closing wrapper before the run.
            let tail = suffix.drop(while: { matchingClosers.values.contains($0) })
            return tail.count >= 3 && tail.allSatisfy { $0 == "." }
        }
        for (before, input, after) in variants {
            let rule: CorrectionRule?
            if let compiledRules { rule = compiledRules.rule(for: input) }
            else { rule = settings.rules.first(where: { $0.valid && $0.input == input }) }
            if let rule, settings.permits(rule.layout) {
                return makeResult(before + rule.output + after, rule.layout, exactCase: true)
            }
        }
        // A Russian language hint alone cannot distinguish шт from in.
        // A number directly before the unit supplies additional evidence.
        // Explicit user rules above still win. Never propagate the hint to
        // a component of a compound or a compact phrase.
        if followsQuantity, establishedLanguage != .english, stem.lowercased() == "шт" {
            onKnownSource?(.russian)
            return nil
        }
        func compound(_ word: String) -> Bool {
            guard word.contains(where: LexicalNormalization.hyphenCharacters.contains) else { return false }
            let parts = LexicalNormalization.hyphens(word).split(separator: "-", omittingEmptySubsequences: false)
            return (2...3).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isLetter) }
        }
        func known(_ word: String, layout: Layout) -> Bool {
            guard !word.isEmpty, word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) || compound(word) else { return false }
            return word.count <= 2 ? knownShort(word, layout) : recognizes(word.lowercased(), layout)
        }
        func preserveRussianSource(_ answer: String) -> Bool {
            let mapped: String
            if token == stem { mapped = answer }
            else {
                guard answer.hasPrefix(prefix), answer.hasSuffix(suffix) else { return false }
                mapped = String(answer.dropFirst(prefix.count).dropLast(suffix.count))
            }
            return ShortSourceProtection.preservesRussian(stem, mapped: mapped, language: establishedLanguage,
                priority: settings.prefersRussian, spelling: protectsSpelling, uncommon: prefersRussianSpelling)
        }
        let tokenDirection = Conversion.direction(token)
        if let direction = tokenDirection {
            let source: Layout = direction == .russian ? .english : .russian
            if known(token, layout: source) || (stem != token && known(stem, layout: source)) {
                // "ghb" is in the English subtitle list, but is also the
                // physical spelling of при. Keep acronyms, unknown context,
                // other layouts and normal priority conservative.
                let contextualPreposition = source == .english && settings.prefersRussian &&
                    establishedLanguage == .russian && (stem == "ghb" || stem == "Ghb") &&
                    convert(stem, .russian).lowercased() == "при"
                if !contextualPreposition { onKnownSource?(source); return nil }
            }
            if ShortSourceProtection.recognizes(token, source, establishedLanguage: establishedLanguage) { return nil }
            if stem != token, ShortSourceProtection.recognizes(stem, source, establishedLanguage: establishedLanguage) {
                // Do not let a stripped short-token guard hide a proved whole
                // word whose letter lives on a punctuation key: 'dj = эво.
                // Retain the existing complete-word/punctuation policy here.
                let full = convert(token, direction)
                if !full.allSatisfy(\.isLetter) || !known(full, layout: direction) { return nil }
            }
        }
        // The layout tables are immutable for this decision. Reuse complete
        // conversions across address, mixed and ordinary recognition.
        lazy var russianCandidate = convert(token, .russian)
        lazy var englishCandidate = convert(token, .english)
        let literalAddress = isAddress(token) || (settings.punctuation && stem != token && isAddress(stem))
        if literalAddress {
            // Bare ASCII "domains" can themselves be a Russian word typed on
            // ABC (dfk.nf). Explicit URL/email syntax is always preserved.
            let mapped = russianCandidate
            guard !token.contains(where: { ":/@\\_=?#0123456789".contains($0) }),
                  mapped.allSatisfy(\.isLetter), mapped.count >= 3,
                  known(mapped, layout: .russian) else { return nil }
        }
        // валюта -> dfk.nf and июль -> b.km must not invent domains.
        let completeRussianWord = russianCandidate != token && russianCandidate.allSatisfy(\.isLetter) &&
            russianCandidate.count >= 3 && known(russianCandidate, layout: .russian)
        if settings.addresses && settings.permits(.english) && !completeRussianWord {
            for (before, input, after) in variants {
                let candidate = input == token ? englishCandidate : convert(input, .english)
                if candidate != input, isAddress(candidate) {
                    // A plain Cyrillic name can encode a convincing bare host.
                    // Preserve the actual spelling even if it is too rare to
                    // serve as a positive correction. Explicit URLs still work.
                    if Conversion.direction(input) == .english, input.allSatisfy(\.isLetter),
                       protectsSpelling?(input, .russian) == true { return nil }
                    return makeResult(before + candidate + after, .english)
                }
            }
        }
        let cyrillic = stem.unicodeScalars.contains { (0x410...0x44f).contains($0.value) || $0.value == 0x401 || $0.value == 0x451 }
        let latin = stem.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
        let letterKeys = "[];'.,`{}:\"<>\\|§±~"
        // A Cyrillic token can end in a letter still encoded on an EN
        // punctuation key (таймве, → таймвеб). Inspect the full token: split()
        // has already removed that comma from stem. Valid source words were
        // protected above, so ordinary punctuation on them stays unchanged.
        let phoneticSoftSign = cyrillic && token.contains("-") && convert("-", .russian) == "ь"
        let partialLayout = cyrillic && (latin || phoneticSoftSign || token.contains(where: { letterKeys.contains($0) }))
        // эх / ёж consist entirely of symbol keys on ABC (including § for the
        // PC ё position). Check the same bounded wrapper variants as words,
        // so punctuation around such a word cannot hide its alphabet entirely.
        let punctuationWord = variants.contains { _, input, _ in
            guard input.allSatisfy({ !$0.isLetter && !$0.isNumber }) else { return false }
            let candidate = convert(input, .russian)
            let word = settings.punctuation ? split(candidate).1 : candidate
            return word.count == 2 && knownShort(word, .russian)
        }
        let direction = tokenDirection ?? (punctuationWord ? Layout.russian : nil)
        if direction == nil || partialLayout {
            // Recover a complete mixed-alphabet word only when exactly one
            // complete dictionary/name spelling results. Never guess fragments,
            // identifiers, addresses or a manually truncated token.
            guard (settings.punctuation || (prefix.isEmpty && suffix.isEmpty)),
                  (2...48).contains(stem.count),
                  stem.allSatisfy({ $0.isLetter || letterKeys.contains($0) || $0 == "’" || LexicalNormalization.hyphenCharacters.contains($0) }), partialLayout else { return nil }
            var candidates: [String: AutoCorrection] = [:]
            var wholeWordCandidates = Set<String>()
            var literalCandidates: [String: Int] = [:]
            var protectedMixedSpellings = Set<String>()
            for destination in [Layout.russian, .english] where settings.permits(destination) {
                let opposite: Layout = destination == .russian ? .english : .russian
                for (before, input, after) in variants {
                    let candidate = input == token ? (destination == .russian ? russianCandidate : englishCandidate) : convert(input, destination)
                    let (mappedPrefix, word, mappedSuffix) = split(candidate)
                    // Mixed input may include a genuine English apostrophe;
                    // it remains eligible only when the complete contraction
                    // is recognized, under the same case/ambiguity policy.
                    guard candidate != input, (2...48).contains(word.count),
                          word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) || compound(word),
                          Conversion.direction(word) == opposite else { continue }
                    if compound(word) {
                        // The dictionary must recognize this exact compound.
                        // Independently known pieces cannot license a new pair.
                        guard settings.punctuation, recognizes(word.lowercased(), destination) else { continue }
                    } else if word.count <= 2 {
                        guard settings.shortWords, knownShort(word, destination) else { continue }
                    } else if !recognizes(word.lowercased(), destination) { continue }
                    if (!before.isEmpty || !after.isEmpty || !mappedPrefix.isEmpty || !mappedSuffix.isEmpty),
                       word.count > 2, let recognizesFragment, !recognizesFragment(word.lowercased(), destination) {
                        if usesBackoff(word.lowercased(), destination) { protectedMixedSpellings.insert(word.lowercased()) }
                        continue
                    }
                    let capitals = word.filter(\.isLetter)
                    guard !capitals.dropFirst().contains(where: \.isUppercase) ||
                          (settings.allowAllCaps && capitals.allSatisfy(\.isUppercase)) ||
                          (!capitals.allSatisfy(\.isUppercase) && CommonNames.allowsInternalCapitals(word, destination)) else { continue }
                    let result = before + candidate + after
                    candidates[result] = AutoCorrection(text: result, layout: destination)
                    if before.isEmpty && after.isEmpty && mappedPrefix.isEmpty && mappedSuffix.isEmpty {
                        wholeWordCandidates.insert(result)
                    }
                    if !before.isEmpty || !after.isEmpty {
                        literalCandidates[result] = max(literalCandidates[result] ?? 0, before.count + after.count)
                    }
                }
            }
            // Use the same literal-punctuation policy as an unmixed token.
            // A complete competing word or a second destination stays ambiguous.
            if candidates.count > 1, wholeWordCandidates.isEmpty,
               permitsLiteralPreference(candidates.keys),
               let first = candidates.values.first,
               candidates.values.allSatisfy({ $0.layout == first.layout }),
               let longest = literalCandidates.values.max() {
                let preferred = literalCandidates.filter { $0.value == longest }
                if preferred.count == 1, let text = preferred.keys.first, let candidate = candidates[text] {
                        guard protectedMixedSpellings.allSatisfy({ $0 == String(candidate.text.filter(\.isLetter)).lowercased() }) else { return nil }
                    if candidate.layout == .english && preserveRussianSource(candidate.text) { return nil }
                    return makeResult(candidate.text, candidate.layout)
                }
            }
            guard candidates.count == 1, let candidate = candidates.values.first else { return nil }
            guard protectedMixedSpellings.allSatisfy({ $0 == String(candidate.text.filter(\.isLetter)).lowercased() }) else { return nil }
            if candidate.layout == .english && preserveRussianSource(candidate.text) { return nil }
            return makeResult(candidate.text, candidate.layout)
        }
        guard let target = direction else { return nil }
        guard settings.permits(target) else { return nil }
        let encodedPrefixIndex = prefix.enumerated().first { _, opener in
            convert(String(opener), target).allSatisfy(\.isLetter) &&
            (matchingClosers[opener].map { !suffix.contains($0) } ?? false)
        }?.offset
        let source: Layout = target == .russian ? .english : .russian
        guard token.count <= 48, !token.contains(where: { $0.isNumber || $0.isWhitespace }) else { return nil }
        // Validate the converted word, not punctuation encoded as source letters:
        // EN ':' / '"' are RU 'Ж' / 'Э'; Mac RU '"' is EN '@', and 'ё' is '\\'.
        // A blanket symbol/capital ban discarded valid words before parsing them.
        // A correctly spelled dotted abbreviation/word pair is not a mistake.
        var answers = Set<String>()
        var wholeWordAnswers = Set<String>()
        var answersWithConvertedPrefix = Set<String>()
        var literalAnswers: [String: Int] = [:]
        var wrappedAnswer: String?
        var protectedRareSpellings = Set<String>()
        func record(_ answer: String, before: String) {
            answers.insert(answer)
            if before.count <= (encodedPrefixIndex ?? 0) { answersWithConvertedPrefix.insert(answer) }
        }
        func accept(_ word: String, partial: Bool = false) -> Bool {
            guard !word.isEmpty else { return false }
            if !word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) {
                // Check the whole compound before interpreting comma/semicolon
                // keys as separators. Two individually known pieces alone do
                // not qualify as a dictionary entry.
                guard settings.punctuation, compound(word),
                      recognizes(word.lowercased(), target) else { return false }
                let letters = word.filter(\.isLetter)
                return !letters.dropFirst().contains(where: \.isUppercase) ||
                    (settings.allowAllCaps && letters.allSatisfy(\.isUppercase))
            }
            let capitals = word.filter(\.isLetter)
            if capitals.dropFirst().contains(where: \.isUppercase) &&
                !(settings.allowAllCaps && capitals.count > 1 && capitals.allSatisfy(\.isUppercase)) &&
                !(!capitals.allSatisfy(\.isUppercase) && CommonNames.allowsInternalCapitals(word, target)) { return false }
            if word.count <= 2 {
                let contextualPronoun = target == .russian && settings.prefersRussian &&
                    establishedLanguage == .russian && word.lowercased() == "ею"
                guard settings.shortWords, contextualPronoun || knownShort(word, target) else { return false }
                if word.count == 1 {
                    // In Russian-priority mode an isolated Latin capital can
                    // be a Russian function word. A known English context still
                    // protects initials; real a/I were preserved above.
                    if source == .english {
                        guard capitals == capitals.lowercased() ||
                              (settings.prefersRussian && establishedLanguage != .english) else { return false }
                    } else {
                        guard ["a", "i"].contains(word.lowercased()) else { return false }
                    }
                }
                return true // Do not rely on spelling services for one letter.
            }
            if partial, let recognizesFragment {
                if recognizesFragment(word.lowercased(), target) { return true }
                // A rare complete word is insufficient to authorize stripping
                // punctuation, but it must veto a competing split which loses
                // one of its letters (f,vfqrbyf. must not become а,майкина.).
                if usesBackoff(word.lowercased(), target) { protectedRareSpellings.insert(word.lowercased()) }
                return false
            }
            return recognizes(word.lowercased(), target)
        }
        // If both sides are letters there are no competing edges or
        // separators. Avoid materializing the same word as a split fragment.
        let mappedToken = target == .russian ? russianCandidate : englishCandidate
        if stem.allSatisfy(\.isLetter) {
            if stem == token, mappedToken.allSatisfy(\.isLetter) {
                guard mappedToken != token, accept(mappedToken) else { return nil }
                if target == .english && preserveRussianSource(mappedToken) { return nil }
                return makeResult(mappedToken, target)
            }
            // Inert wrappers cannot encode a letter. Their variants have
            // already been checked for explicit rules and address syntax.
            if stem != token, settings.punctuation, !stem.isEmpty,
               mappedToken.hasPrefix(prefix), mappedToken.hasSuffix(suffix),
               mappedToken.count == token.count {
                let inner = String(mappedToken.dropFirst(prefix.count).dropLast(suffix.count))
                if inner.allSatisfy(\.isLetter) {
                    guard mappedToken != token, accept(inner, partial: true) else { return nil }
                    if target == .english && preserveRussianSource(mappedToken) { return nil }
                    return makeResult(mappedToken, target)
                }
            }
        }
        let parts = stem.split(whereSeparator: { ".,…!?;:-‐‑—–".contains($0) }).map(String.init)
        if parts.count > 1 && parts.allSatisfy({ known($0, layout: source) }) { return nil }
        for (before, input, after) in variants {
            let candidate = input == token ? mappedToken : convert(input, target)
            if accept(candidate, partial: !before.isEmpty || !after.isEmpty) {
                let answer = before + candidate + after; record(answer, before: before)
                if before.isEmpty && after.isEmpty { wholeWordAnswers.insert(answer) }
                else {
                    // Iteration order must not let a later shorter suffix eat
                    // punctuation: rjytxyj... is конечно..., not конечною..
                    literalAnswers[answer] = max(literalAnswers[answer] ?? 0, before.count + after.count)
                    let closingPair = String(prefix.reversed().compactMap { matchingClosers[$0] })
                    if before == prefix, after == suffix, !closingPair.isEmpty,
                       closingPair.count == prefix.count, suffix.hasPrefix(closingPair) { wrappedAnswer = answer }
                }
                continue
            }
            if settings.punctuation {
                let (mappedPrefix, mappedStem, mappedSuffix) = split(candidate)
                if accept(mappedStem, partial: true) { record(before + mappedPrefix + mappedStem + mappedSuffix + after, before: before) }
                // Compact phrases/abbreviations without spaces. Both pieces
                // must be known in the target; letters such as б/ю are kept
                // inside whole words if the whole converted word is known.
                let components = candidate.split(whereSeparator: { ".,…!?;:-‐‑—–".contains($0) }).map(String.init)
                if components.count > 1 && components.allSatisfy({ accept($0, partial: true) }) { record(before + candidate + after, before: before) }
            }
        }
        if answers.isEmpty && settings.punctuation && parts.count > 1 {
            // Literal punctuation may separate two mistyped words without a
            // space. Do not split comma/period inside a recognized whole word.
            var result = prefix; var current = ""; var didChange = false; var valid = true
            func flush() {
                guard !current.isEmpty else { return }
                if known(current, layout: source) { valid = false }
                else if let correction = detect(current, recognizes: recognizes, recognizesFragment: recognizesFragment, recognizesBackoff: recognizesBackoff, protectsSpelling: protectsSpelling, prefersRussianSpelling: prefersRussianSpelling, isAddress: isAddress, settings: settings,
                                                establishedLanguage: establishedLanguage, exclusions: exclusions, rules: compiledRules, convert: convert), correction.layout == target {
                    result += correction.text; didChange = true
                } else { valid = false }
                current = ""
            }
            for char in stem {
                if ".,…!?;:-‐‑—–".contains(char) { flush(); result.append(char) }
                else { current.append(char) }
            }
            flush()
            if valid && didChange {
                // A long or title-cased compound can be recognized by
                // parts. Never accept a fragment that silently lost a
                // letter to a comma, opening bracket or phonetic ь key.
                if !stem.contains(where: LexicalNormalization.hyphenCharacters.contains) ||
                    (encodedPrefixIndex == nil && result == prefix + convert(stem, target)) {
                    answers.insert(result + suffix)
                }
            }
        }
        if encodedPrefixIndex != nil, !answersWithConvertedPrefix.isEmpty {
            // 'nj = это, not an unmatched quote followed by то. Keep genuine
            // whole-word vs trailing-letter ambiguity (думаю / дума.) intact.
            answers.formIntersection(answersWithConvertedPrefix)
        }
        // If both versions only disagree on final punctuation, retain the
        // punctuation the user actually typed. A competing *whole word* (ю/б)
        // remains ambiguous and is never silently discarded.
        if answers.count > 1, wholeWordAnswers.isEmpty {
            if let wrappedAnswer, answers.contains(wrappedAnswer) { answers = [wrappedAnswer] }
            else if permitsLiteralPreference(answers) {
                // Filter first: an encoded initial э/х must not let a discarded
                // literal quote/bracket outrank the remaining full-word answer.
                let eligible = literalAnswers.filter { answers.contains($0.key) }
                if let longest = eligible.values.max() {
                    let preferred = eligible.filter { $0.value == longest }
                    if preferred.count == 1, let answer = preferred.keys.first { answers = [answer] }
                }
            }
        }
        if target == .russian, token.last == ".", answers.count == 2,
           reviewedFinalYu.contains(russianCandidate.lowercased()), wholeWordAnswers.contains(russianCandidate),
           answers.contains(String(russianCandidate.dropLast()) + ".") {
            answers = [russianCandidate]
        }
        guard answers.count == 1, let answer = answers.first, answer != token else { return nil }
        lazy var answerLetters = String(answer.filter(\.isLetter)).lowercased()
        guard protectedRareSpellings.allSatisfy({ $0 == answerLetters }) else { return nil }
        if target == .russian, !wholeWordAnswers.contains(answer),
           let protectsSpelling, answer.contains(where: { !$0.isLetter }) {
            // Validate only a proposed split, never every keystroke. A letter
            // on a punctuation key must not disappear from a real rare word.
            let unsplit = stem == token ? russianCandidate : convert(stem, .russian)
            if russianCandidate.count > answerLetters.count && protectsSpelling(russianCandidate, .russian) { return nil }
            if unsplit != russianCandidate && unsplit.count > answerLetters.count && protectsSpelling(unsplit, .russian) { return nil }
        }
        if target == .english && preserveRussianSource(answer) { return nil }
        return makeResult(answer, target)
    }
}
