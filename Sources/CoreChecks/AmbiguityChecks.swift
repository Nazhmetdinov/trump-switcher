import Foundation
import SwitcherCore

func ambiguityChecks(dictionary: LocalDictionary) -> Int {
    var count = 0
    func expect(_ actual: String?, _ expected: String?, _ note: String) {
        if actual != expected {
            fputs("Ambiguity: \(note) got \(actual.debugDescription), expected \(expected.debugDescription)\n", stderr)
            exit(1)
        }
        count += 1
    }
    for englishID in InputSources.englishIDs {
        let en = KeyboardLayoutTable(id: englishID)!
        for russianID in ["com.apple.keylayout.Russian", "com.apple.keylayout.RussianWin"] {
            let ru = KeyboardLayoutTable(id: russianID)!
            let convert: (String, Layout) -> String = { value, layout in
                layout == .russian ? en.convert(value, to: ru) : ru.convert(value, to: en)
            }
            var settings = CorrectionSettings()
            var language: Layout?
            func type(_ word: String, lineBreak: Bool = false) -> String? {
                let result = AutoCorrection.detect(word, recognizes: dictionary.recognizes,
                    recognizesFragment: dictionary.recognizesCommon, recognizesBackoff: dictionary.recognizesBackoff,
                    protectsSpelling: dictionary.protectsSpelling, prefersRussianSpelling: dictionary.prefersRussianSpelling, settings: settings, establishedLanguage: language,
                    convert: convert, onKnownSource: { source in
                        language = AutoCorrection.followingLanguage(source, for: word, previous: language, newFieldOrLine: lineBreak)
                    })
                if let result {
                    language = AutoCorrection.followingLanguage(result.layout, for: result.text, previous: language, newFieldOrLine: lineBreak)
                }
                if lineBreak { language = nil }
                return result?.text
            }
            for priority in [false, true] {
                settings.russianPriority = priority
                for text in ["press f to continue", "type b and press enter", "drive c", "element r", "use jq csh fc jdb jps atq", "hello Ahern Celt Ghent"] {
                    language = nil
                    for part in text.split(separator: " ") { expect(type(String(part)), nil, text) }
                }
                expect(type("b["), "их", "complete word before English one-key protection")
                for word in ["а","и","в","к","с","у","о","я","фрукт","суде","сыр"] {
                    language = nil
                    let input = convert(word, .english)
                    expect(type(input), word, "standalone " + word)
                    expect(type("Telegram"), nil, "preserve a brand")
                    expect(type(input), word, "Russian prose after brand " + word)
                    expect(type("hello", lineBreak: true), nil, "clear English context")
                    expect(type(input), word, "new line " + word)
                    expect(type("hello!"), nil, "sentence end")
                    expect(type(input), word, "new sentence " + word)
                }
            }
            for previous: Layout? in [nil, .english, .russian] {
                for priority in [false, true] {
                    settings.russianPriority = priority
                    for word in ["при", "При", "ею"] {
                        language = previous
                        expect(type(convert(word, .english)), priority && previous == .russian ? word : nil, "contextual " + word)
                    }
                    language = previous
                    expect(type("GHB"), nil, "preserve acronym")
                }
            }
            settings.russianPriority = true
            language = nil
            for name in ["Люся", "Анюта", "Айгюль", "Аксюта", "валюта", "июль"] {
                expect(type(name), nil, "do not invent address from " + name)
            }
            for word in ["аб-тест", "аб-теста", "из-за", "как-то", "по-прежнему", "кофе-брейк"] {
                expect(type(convert(word, .english)), word, "whole compound " + word)
                expect(type("«" + convert(word, .english) + "»"), "«" + word + "»", "quoted compound " + word)
                expect(type(word), nil, "preserve " + word)
            }
            for word in ["co-worker", "re-enter", "well-known", "yandex.ru", "google.com", "user@example.com"] {
                expect(type(convert(word, .russian)), word, "English recovery " + word)
                expect(type(word), nil, "preserve " + word)
            }
            for word in ["обкрашу", "обпачкаясь", "салю"] {
                let result = type(convert(word, .english))
                if result != nil { expect(result, word, "never split rare spelling " + word) }
                else { count += 1 }
            }
            for word in ["Heriot-Watt", "Bolton-on-Swale", "Pointe-Claire"] {
                expect(type(convert(word, .russian)), word, "retain compound capitals " + word)
            }
            for word in ["москва-ростов-на-дону", "вест-хайленд-уайт-терьер"] {
                expect(type(convert(word, .english)), word, "retain long compound " + word)
            }
            for word in ["чтоба", "крипто-валюты", "тот-кто-обгоняет-теслы", "ха-ха-ха-ха-хаски",
                         "серо-лилово-голубо-сине-розовые"] {
                expect(type(convert(word, .english)), nil, "do not repair fragments of " + word)
            }
            settings.excludedWords = ["аб-тест"]
            expect(type("f,-ntcn"), nil, "exclusion outranks whole compound")
            settings.excludedWords = []
            settings.punctuation = false
            expect(type("f,-ntcn"), nil, "compound obeys punctuation setting")
        }
    }
    print("Passed \(count) ambiguity, compound and language-context checks")
    return count
}
