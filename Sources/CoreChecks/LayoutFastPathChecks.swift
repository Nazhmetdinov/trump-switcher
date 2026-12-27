import Foundation
import SwitcherCore

func layoutFastPathChecks(dictionary: LocalDictionary) -> Int {
    var count = 0
    func expect(_ success: Bool, _ message: @autoclosure () -> String) {
        guard success else { fputs("Layout conversion: " + message() + "\n", stderr); exit(1) }
        count += 1
    }
    let ids = InputSources.englishIDs + InputSources.russianIDs
    for type: UInt32 in [34, 35] {
        let tables = ids.compactMap { KeyboardLayoutTable(id: $0, keyboardType: type) }
        expect(tables.count == ids.count, "missing layout for keyboard \(type)")
        for source in tables {
            let inputs = Set(source.characters.values).union([
                "", "Ghbdtn", "A\r\nя", "привtn!", "привет, Ёж!", "и\u{306}од", "Е\u{308}лка",
                "a\u{301}", "Cafe\u{301}", "акт´р", "x1\u{FE0F}\u{20E3}", "👩🏼‍💻", "a\u{200D}b",
                String((0...127).compactMap { Unicode.Scalar($0).map(Character.init) }),
                String((0x400...0x45F).compactMap { Unicode.Scalar($0).map(Character.init) })
            ])
            for target in tables {
                for input in inputs {
                    // Reference the unmodified physical key maps, with the old
                    // grapheme boundary and byte spelling, even for accents.
                    let reference = String(input.map { char -> Character in
                        guard let key = source.key(for: String(char)),
                              let result = target.characters[key], result.count == 1 else { return char }
                        return result.first!
                    })
                    let actual = source.convert(input, to: target)
                    expect(actual.utf8.elementsEqual(reference.utf8), "\(source.id) → \(target.id) / \(type) / \(input.debugDescription)")
                }
            }
        }
    }
    let addresses = AddressRecognizer(directory: dictionary.resourceDirectory)
    for valid in ["EXAMPLE.COM.", "user@test.com", "127.0.0.1", "http://localhost", "https://example.com/a/../b", "mailto:test+tag@example.org", "example.com/abc%20def"] {
        expect(addresses.recognizes(valid), "host rejected \(valid)")
    }
    for invalid in ["слово.", "word...", "t.", "abc..", "user@host.", "e.\u{301}net", "foo..com", "example.org/%GG", "http://example.org/\u{0}"] {
        expect(!addresses.recognizes(invalid), "invalid host admitted \(invalid)")
    }
    print("Passed \(count) physical layout and address equivalence checks")
    return count
}
