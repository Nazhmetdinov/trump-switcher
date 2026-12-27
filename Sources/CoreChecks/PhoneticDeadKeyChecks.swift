import Carbon
import Foundation
import SwitcherCore

/// Independent oracle for words containing ё in Apple's phonetic layout.
/// Uses the actual dead-key state machine, including the final Space. No
/// keyboard events, editor access or input-source changes are involved.
struct PhoneticSpellingAudit {
    private struct Translator {
        let data: CFData
        let type = UInt32(LMGetKbdType())

        init(_ id: String) {
            guard let source = InputSources.sources(matching: id, includeDisabled: true).first,
                  let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
                fatalError("Missing keyboard data for \(id)")
            }
            data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        }

        func emit(_ key: PhysicalKey, state: inout UInt32) -> String {
            let layout = UnsafeRawPointer(CFDataGetBytePtr(data)!).assumingMemoryBound(to: UCKeyboardLayout.self)
            let modifiers: UInt32 = (key.shift ? 2 : 0) | (key.capsLock ? 4 : 0) | (key.option ? 8 : 0)
            var length = 0, units = [UniChar](repeating: 0, count: 32)
            let status = UCKeyTranslate(layout, key.code, UInt16(kUCKeyActionDown), modifiers,
                                        type, 0, &state, units.count, &length, &units)
            precondition(status == noErr)
            return String(decoding: units.prefix(length), as: UTF16.self)
        }
    }

    private let source: KeyboardLayoutTable, target: KeyboardLayoutTable
    private let sourceTranslator: Translator, targetTranslator: Translator
    init(source: KeyboardLayoutTable, target: KeyboardLayoutTable) {
        self.source = source; self.target = target
        sourceTranslator = Translator(source.id); targetTranslator = Translator(target.id)
    }

    func project(_ word: String, dictionary: LocalDictionary, settings: CorrectionSettings = CorrectionSettings())
        -> (wrong: String, pending: Bool, output: String?) {
        var buffer = TypingBuffer()
        var visible = "", expected = "", sourceState: UInt32 = 0, targetState: UInt32 = 0
        for char in word {
            guard let k = target.replacement(String(char)) else { fatalError("No physical key for \(char)") }
            let key = PhysicalKey(code: k.code, shift: k.shift, option: k.option, capsLock: k.capsLock)
            let emitted = sourceTranslator.emit(key, state: &sourceState)
            visible += emitted
            expected += targetTranslator.emit(key, state: &targetState)
            let payload = emitted.isEmpty ? source.characters[key] : emitted
            if !buffer.capturePhoneticKey(key, payload: payload, source: source, target: target) {
                buffer.append(payload ?? "")
            }
        }
        let space = PhysicalKey(code: UInt16(kVK_Space), shift: false)
        let pending = sourceState != 0
        let boundary = sourceTranslator.emit(space, state: &sourceState)
        expected += targetTranslator.emit(space, state: &targetState)
        // The source translator can keep a nonzero state even after emitting
        // a visible accent on Space. Never treat its numeric value as text.
        precondition(expected == word + " " && targetState == 0)
        if pending {
            // Apple can also leave a composition pending after producing a
            // combining acute (e.g. ...ёй → ...j + U+0301), then emit Space.
            precondition(boundary == "´" || boundary == " ")
            _ = buffer.capturePhoneticKey(space, payload: " ", source: source, target: target)
            precondition(!buffer.isAccepting && buffer.finishWord() == nil)
            return (visible + (boundary == " " ? "" : boundary), true, nil)
        }
        precondition(boundary == " ")
        guard let accent = buffer.phoneticAccent, !accent.pending, buffer.requiresVerifiedText,
              let original = buffer.finishWord(), original == visible,
              ReplacementContext.matches(original: original, beforeCaret: visible, afterCaret: "",
                                         selectionLength: 0, insertingSpace: true) else { return (visible, false, nil) }
        let output = AutoCorrection.detect(original, recognizes: dictionary.recognizes,
            recognizesFragment: dictionary.recognizesCommon, recognizesBackoff: dictionary.recognizesBackoff, protectsSpelling: dictionary.protectsSpelling,
            settings: settings, convert: { value, layout in
                layout == .russian ? source.convert(value, to: target, phoneticAccent: accent) :
                    target.convert(value, to: source)
            })?.text
        return (visible, false, output)
    }
}

func phoneticDeadKeyChecks(dictionary: LocalDictionary) -> Int {
    var count = 0
    func expect(_ value: Bool, _ label: String) {
        guard value else { fputs("Phonetic: \(label)\n", stderr); exit(1) }
        count += 1
    }
    let ru = KeyboardLayoutTable(id: "com.apple.keylayout.Russian-Phonetic")!
    let optionE = PhysicalKey(code: UInt16(kVK_ANSI_E), shift: false, option: true)
    for id in InputSources.englishIDs {
        let en = KeyboardLayoutTable(id: id)!
        let audit = PhoneticSpellingAudit(source: en, target: ru)
        for word in ["актёр", "Артём", "ёлка", "Ёлка", "самолёт", "ребёнок", "придёт"] {
            let result = audit.project(word, dictionary: dictionary)
            expect(!result.pending && result.wrong.contains("´") && !result.wrong.lowercased().contains("ё"),
                   "physical spelling of \(word) on \(id)")
            expect(result.output == word, "\(result.wrong) → \(result.output ?? "skip") expected \(word)")
        }
        for word in ["ещё", "её", "всё", "землёй"] {
            let result = audit.project(word, dictionary: dictionary)
            expect(result.pending && result.output == nil, "no deletion before the accent is committed: \(word)")
        }
        var excluded = CorrectionSettings()
        for spelling in ["актёр", "akt´r"] {
            excluded.excludedWords = [spelling]
            expect(audit.project("актёр", dictionary: dictionary, settings: excluded).output == nil,
                   "respect exclusion \(spelling)")
        }
        expect(en.convert("akt´r", to: ru) != "актёр", "no inferred acute from text alone")
        for char in ["a", "e", "i", "o", "u", "A", "E", "I", "O", "U"] {
            var buffer = TypingBuffer()
            "caf".forEach { buffer.append(String($0)) }
            expect(buffer.capturePhoneticKey(optionE, payload: "´", source: en, target: ru),
                   "observed Option+E")
            expect(buffer.requiresVerifiedText && buffer.phoneticAccent?.pending == true,
                   "explicit text proof before any edit")
            expect(buffer.capturePhoneticKey(en.key(for: char)!, payload: char, source: en, target: ru),
                   "resolve accent before ordinary input")
            expect(!buffer.isAccepting && buffer.finishWord() == nil, "preserve composed Latin \(char)")
        }
        for layout in InputSources.russianIDs where layout != ru.id {
            var buffer = TypingBuffer()
            expect(!buffer.capturePhoneticKey(optionE, payload: "´", source: en,
                                               target: KeyboardLayoutTable(id: layout)), "unrelated layout \(layout)")
        }
        var buffer = TypingBuffer()
        buffer.append("´")
        expect(!buffer.isAccepting && buffer.phoneticAccent == nil, "ignore a synthetic standalone acute")
        buffer.reset()
        _ = buffer.capturePhoneticKey(optionE, payload: nil, source: en, target: ru)
        _ = buffer.capturePhoneticKey(en.key(for: "r")!, payload: "r", source: en, target: ru)
        expect(buffer.token == "´r" && buffer.requiresVerifiedText, "single-character event payload")
        expect(!ReplacementContext.matches(original: buffer.token, beforeCaret: "r", afterCaret: "",
                                            selectionLength: 0), "reject missing accent")
        buffer.reset()
        expect(buffer.phoneticAccent == nil && !buffer.requiresVerifiedText, "no stale accent after reset")
    }
    print("Passed \(count) physical Phonetic accent checks")
    return count
}
