import Carbon
import Foundation

public struct PhysicalKey: Hashable {
    public let code: UInt16
    public let shift: Bool
    public let option: Bool
    public let capsLock: Bool
    public init(code: UInt16, shift: Bool, option: Bool = false, capsLock: Bool = false) {
        self.code = code; self.shift = shift; self.option = option; self.capsLock = capsLock
    }
}

/// Snapshot of an Apple Unicode keyboard layout; immutable and warmed before
/// monitoring. No preference changes or keyboard events are needed to read it.
public struct KeyboardLayoutTable {
    public let id: String
    public let characters: [PhysicalKey: String]
    private let inverse: [String: PhysicalKey]
    private let typingInverse: [String: PhysicalKey]
    // A compact index for the common single-scalar input. The first 128
    // positions are ASCII, followed by U+0400...U+045F (including Ё/ё).
    // Both maps are derived from the same Apple tables as the general path.
    private let inputSlots: [UInt8]
    private let outputScalars: [Unicode.Scalar?]

    private static func inputIndex(_ value: UInt32) -> Int? {
        if value < 128 { return Int(value) }
        if (0x400...0x45F).contains(value) { return Int(value) - 0x400 + 128 }
        return nil
    }

    // On ABC and U.S. the Option+E combination may be silent until the
    // following key. Only trust combinations checked with dead keys enabled.
    private let acuteKeys: [PhysicalKey: Bool]
    private let separateAcuteFollowers: Set<PhysicalKey>
    public init?(id: String) {
        self.init(id: id, keyboardType: UInt32(LMGetKbdType()))
    }

    public init?(id: String, keyboardType: UInt32) {
        guard let source = InputSources.sources(matching: id, includeDisabled: true).first,
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let table = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var characters: [PhysicalKey: String] = [:]
        var inverse: [String: PhysicalKey] = [:]
        var typingInverse: [String: PhysicalKey] = [:]
        // Prefer ordinary ANSI positions when several physical keys produce
        // the same glyph. For example RussianWin maps ё from key 10 (ISO §)
        // and key 50 (ANSI grave); choosing key 10 would convert ё to § on
        // ABC instead of the expected ` on a standard ANSI keyboard. Still
        // retain ISO/JIS positions for keyboards that actually use them.
        // Navigation/function keys and dead-key composition are omitted.
        for code: UInt16 in Array(0...9) + Array(11...50) + [10, 93, 94, 95, 102] {
            for modifiers: UInt32 in [0, 2, 4, 6, 8, 10, 12, 14] {
                let shifted = modifiers & 2 != 0
                let option = modifiers & 8 != 0
                let capsLock = modifiers & 4 != 0
                var state: UInt32 = 0
                var length = 0
                var units = [UniChar](repeating: 0, count: 8)
                let result = UCKeyTranslate(table, code, UInt16(kUCKeyActionDown), modifiers,
                    keyboardType, OptionBits(1 << kUCKeyTranslateNoDeadKeysBit), &state, units.count, &length, &units)
                guard result == noErr, length == 1, let scalar = UnicodeScalar(Int(units[0])),
                      !CharacterSet.controlCharacters.contains(scalar),
                      (!CharacterSet.whitespacesAndNewlines.contains(scalar) || code == 49) else { continue }
                let value = String(scalar)
                let key = PhysicalKey(code: code, shift: shifted, option: option, capsLock: capsLock)
                characters[key] = value
                if !capsLock {
                    if !option && inverse[value] == nil { inverse[value] = key }
                }
                func cost(_ key: PhysicalKey) -> Int { (key.option ? 4 : 0) + (key.capsLock ? 2 : 0) + (key.shift ? 1 : 0) }
                if typingInverse[value].map({ cost(key) < cost($0) }) ?? true { typingInverse[value] = key }
            }
        }
        guard characters.count > 40 else { return nil }
        var acuteKeys: [PhysicalKey: Bool] = [:]
        var separateFollowers = Set<PhysicalKey>()
        if InputSources.englishIDs.contains(id) {
            func compose(_ key: PhysicalKey, state: inout UInt32) -> String? {
                let modifiers: UInt32 = (key.shift ? 2 : 0) | (key.capsLock ? 4 : 0) | (key.option ? 8 : 0)
                var length = 0, units = [UniChar](repeating: 0, count: 8)
                guard UCKeyTranslate(table, key.code, UInt16(kUCKeyActionDown), modifiers,
                                     keyboardType, 0, &state, units.count, &length, &units) == noErr else { return nil }
                return String(decoding: units.prefix(length), as: UTF16.self)
            }
            var pendingState: UInt32?
            for (key, value) in characters where key.option && key.code == kVK_ANSI_E && value == "´" {
                var state: UInt32 = 0
                let output = compose(key, state: &state)
                if state == 0, output == "´" {
                    acuteKeys[key] = false
                } else if state != 0, output == "", pendingState == nil || pendingState == state {
                    acuteKeys[key] = true
                    pendingState = state
                }
            }
            if let pendingState {
                for (key, value) in characters where !key.option {
                    var state = pendingState
                    if compose(key, state: &state) == "´" + value, state == 0 {
                        separateFollowers.insert(key)
                    }
                }
            }
        }
        var slots = [UInt8](repeating: 0, count: 128 + 96)
        // The layout snapshot above covers key codes 0...102.
        var scalars = [Unicode.Scalar?](repeating: nil, count: 1 + 2 * 103)
        // Slot zero means no source key. The inverse intentionally contains
        // only plain and Shift keys and retains the ANSI/ISO preference.
        for (key, value) in characters where !key.option && !key.capsLock {
            let slot = 1 + Int(key.code) * 2 + (key.shift ? 1 : 0)
            let scalar = value.unicodeScalars.first!
            scalars[slot] = scalar
            if let index = Self.inputIndex(scalar.value), inverse[value] == key {
                slots[index] = UInt8(slot)
            }
        }
        self.inputSlots = slots; self.outputScalars = scalars
        self.acuteKeys = acuteKeys; self.separateAcuteFollowers = separateFollowers
        self.id = id; self.characters = characters; self.inverse = inverse; self.typingInverse = typingInverse
    }

    func phoneticAccent(_ key: PhysicalKey, target: KeyboardLayoutTable) -> TypingBuffer.PhoneticAccent? {
        guard target.id == "com.apple.keylayout.Russian-Phonetic",
              let pending = acuteKeys[key], let value = target.characters[key],
              value == "ё" || value == "Ё" else { return nil }
        return .init(source: id, letter: value, pending: pending)
    }

    func separateFollower(_ key: PhysicalKey, target: KeyboardLayoutTable) -> String? {
        guard target.id == "com.apple.keylayout.Russian-Phonetic", separateAcuteFollowers.contains(key),
              let text = characters[key], let position = inverse[text],
              let letter = target.characters[key], letter.first?.isLetter == true,
              target.characters[position] == letter else { return nil }
        return text
    }
    public func key(for character: String) -> PhysicalKey? { inverse[character] }
    public func character(code: UInt16, shift: Bool, capsLock: Bool, option: Bool = false) -> String? {
        // macOS does NOT cancel Caps Lock with Shift. Option/Caps combinations
        // also differ between Russian, Russian-PC and ABC: use Apple's data.
        characters[PhysicalKey(code: code, shift: shift, option: option, capsLock: capsLock)]
    }
    public func convert(_ text: String, to target: KeyboardLayoutTable,
                        phoneticAccent: TypingBuffer.PhoneticAccent? = nil) -> String {
        // Fall back for the entire string on a combining mark or any other
        // non-indexed scalar. A prefix may form part of the same grapheme.
        var converted = ""
        converted.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            guard let index = Self.inputIndex(scalar.value) else {
                return convertGraphemes(text, to: target, phoneticAccent: phoneticAccent)
            }
            converted.unicodeScalars.append(target.outputScalars[Int(inputSlots[index])] ?? scalar)
        }
        return converted
    }

    private func convertGraphemes(_ text: String, to target: KeyboardLayoutTable,
                                  phoneticAccent: TypingBuffer.PhoneticAccent?) -> String {
        String(text.map { char in
            // A plain acute, pasted text or manual conversion is never proof
            // of the physical key. Only the verified input path supplies it.
            if char == "´", let accent = phoneticAccent, !accent.pending, accent.source == id,
               target.id == "com.apple.keylayout.Russian-Phonetic" { return Character(accent.letter) }
            guard let key = inverse[String(char)], let result = target.characters[key], result.count == 1 else { return char }
            return result.first!
        })
    }
    public func replacement(_ character: String) -> ReplacementKey? {
        if character == " " { return ReplacementKey(code: 49, shift: false, text: " ") }
        guard let key = typingInverse[character] else { return nil }
        return ReplacementKey(code: key.code, shift: key.shift, text: character, option: key.option, capsLock: key.capsLock)
    }
}

public final class KeyboardLayouts {
    private var tables: [String: KeyboardLayoutTable] = [:]
    public init() {
        let keyboardType = UInt32(LMGetKbdType())
        for id in InputSources.russianIDs + InputSources.englishIDs {
            tables[id] = KeyboardLayoutTable(id: id, keyboardType: keyboardType)
        }
    }
    public func table(_ id: String) -> KeyboardLayoutTable? { tables[id] }
    public func table(for layout: Layout) -> KeyboardLayoutTable? {
        InputSources.sourceID(for: layout).flatMap { tables[$0] }
    }
    public func convert(_ text: String, to target: Layout) -> String {
        let source: Layout = target == .russian ? .english : .russian
        guard let from = table(for: source), let to = table(for: target) else { return text }
        return from.convert(text, to: to)
    }
    public func replacement(_ text: String, layout: Layout) -> ReplacementKey? { table(for: layout)?.replacement(text) }
}
