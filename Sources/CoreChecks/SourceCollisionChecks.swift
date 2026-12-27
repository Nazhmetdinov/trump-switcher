import Foundation
import SwitcherCore

func sourceCollisionChecks(dictionary: LocalDictionary) -> Int {
    var count = 0
    for (input, space, expected) in [("5", true, true), ("123", true, true), ("5", false, false),
                                      ("5g", true, false), ("a5", true, false), ("", true, false)] {
        var buffer = TypingBuffer()
        for character in input { buffer.append(String(character)) }
        _ = buffer.finishWord(endingInSpace: space)
        precondition(buffer.followsQuantity == expected && buffer.token.isEmpty)
        var copy = buffer
        copy.clearQuantityHint()
        precondition(!copy.followsQuantity)
        copy = buffer
        copy.beginAtMovedCaret()
        precondition(!copy.followsQuantity)
        buffer.append("ш")
        buffer.append("т")
        precondition(buffer.followsQuantity == expected)
        _ = buffer.finishWord(endingInSpace: true)
        precondition(!buffer.followsQuantity)
        count += 5
    }
    for englishID in InputSources.englishIDs {
        let en = KeyboardLayoutTable(id: englishID)!
        for russianID in ["com.apple.keylayout.Russian", "com.apple.keylayout.RussianWin"] {
            let ru = KeyboardLayoutTable(id: russianID)!
            let convert: (String, Layout) -> String = { text, target in
                target == .english ? ru.convert(text, to: en) : en.convert(text, to: ru)
            }
            var settings = CorrectionSettings()
            var secondaryReads = 0
            func check(_ input: String, _ language: Layout?, _ expected: String?, afterNumber: Bool = false) {
                let previous = secondaryReads
                let actual = AutoCorrection.detect(input, recognizes: dictionary.recognizes,
                    recognizesFragment: dictionary.recognizesCommon, recognizesBackoff: dictionary.recognizesBackoff,
                    protectsSpelling: dictionary.protectsSpelling, prefersRussianSpelling: { source, target in
                        secondaryReads += 1
                        return dictionary.prefersRussianSpelling(source, target)
                    }, settings: settings, establishedLanguage: language, followsQuantity: afterNumber, convert: convert)?.text
                guard actual == expected else {
                    fputs("Collision \(russianID) \(englishID): \(input), \(String(describing: language)) got \(actual.debugDescription), expected \(expected.debugDescription)\n", stderr)
                    exit(1)
                }
                if language != .russian || !settings.prefersRussian {
                    precondition(previous == secondaryReads, "secondary lookup outside Russian prose")
                }
                count += 1
            }
            for priority in [false, true] {
                settings.russianPriority = priority
                for token in ["хэш", "хэша", "хин", "хафи", "дицэ", "фэб", "фэю", "фишберн", "вудберн",
                              "Хэш", "ХЭШ", "Эш", "ЭШ", "ФЭ", "ШЭ"] {
                    check(token, nil, nil)
                    check(token, .russian, nil)
                    check(token, .english, convert(token, .english))
                }
                for token in ["мгу", "мск", "вуфер", "фигею", "тулы", "агея"] {
                    let english = convert(token, .english)
                    check(token, .russian, priority ? nil : english)
                    check(token, nil, english)
                    check(token, .english, english)
                }
                for language: Layout? in [nil, .russian, .english] {
                    for word in ["a", "i", "are", "to", "if", "of", "in", "us", "cat", "hello", "we.", "if,", "'a'", "e'er"] {
                        check(convert(word, .russian), language, word)
                    }
                    check("шт", language, language == .english ? "in" : nil, afterNumber: true)
                    if language != .english { check("шт.", language, nil, afterNumber: true) }
                    check("b[.", language, "их.")
                    check("lkz", language, "для")
                    check("ghbdtn", language, "привет")
                    check("«хэш»", language, language == .english ? "«['i»" : nil)
                }
            }
            precondition(secondaryReads > 0)
            settings.rules = [CorrectionRule(input: "шт", output: "in", russian: false)]
            check("шт", .russian, "in", afterNumber: true)
            settings.rules = [CorrectionRule(input: "хэш", output: "hash", russian: false)]
            check("хэш", .russian, "hash")
            settings.excludedWords = ["HASH"]
            check("хэш", .russian, nil)
            settings.rules = []
            settings.excludedWords = ["are", "привет"]
            check("«фку»", .english, nil)
            check("(ghbdtn)", .russian, nil)
        }
    }
    return count
}
