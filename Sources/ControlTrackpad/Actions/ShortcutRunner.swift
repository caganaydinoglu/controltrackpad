//
//  ShortcutRunner.swift
//
//  Synthesizes keyboard shortcuts (e.g. "cmd+shift+4") as CGEvents so a
//  trackpad gesture can trigger any system or app shortcut. Events are
//  posted to the session event tap through a `.combinedSessionState`
//  event source, which is the standard public CoreGraphics input-synthesis
//  path (no private APIs).
//
//  Requires Accessibility permission (AXIsProcessTrusted) at runtime for
//  the events to be accepted by other applications.
//

import CoreGraphics
import Foundation

/// Parses shortcut strings and posts the corresponding key events.
///
/// Accepted format: one or more modifiers and exactly one non-modifier key,
/// joined with `+`, case-insensitive. Examples:
/// `"cmd+shift+4"`, `"ctrl+up"`, `"opt+space"`, `"cmd+shift+[`.
enum ShortcutRunner {

    // MARK: - Parsed combo

    /// A fully parsed shortcut: modifier flags plus one key code.
    struct KeyCombo {
        var flags: CGEventFlags
        var keyCode: CGKeyCode
    }

    // MARK: - Public API

    /// Parses and fires a shortcut string.
    /// - Returns: `true` if the string parsed successfully and the key event
    ///   was posted; `false` if the combo is empty, ambiguous, or contains an
    ///   unknown token.
    @discardableResult
    static func trigger(_ combo: String) -> Bool {
        guard let parsed = parse(combo) else { return false }
        post(keyCode: parsed.keyCode, flags: parsed.flags)
        return true
    }

    /// Posts a single key down+up pair with the given modifier flags.
    ///
    /// A short delay between down and up keeps slow event consumers
    /// (accessibility bridges, some apps) from missing the pair.
    static func post(keyCode: CGKeyCode, flags: CGEventFlags = []) {
        postKeySequence([
            KeyEvent(keyCode: keyCode, kind: .down, flags: flags),
            KeyEvent(keyCode: keyCode, kind: .up, flags: flags),
        ])
    }

    /// The direction of a synthesized key event.
    enum KeyKind {
        case down
        case up
    }

    /// One key event in a sequence.
    struct KeyEvent {
        var keyCode: CGKeyCode
        var kind: KeyKind
        var flags: CGEventFlags = []
    }

    /// Posts an arbitrary sequence of key down/up events, in order,
    /// through a `.combinedSessionState` source to the session event tap.
    static func postKeySequence(_ sequence: [KeyEvent]) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for event in sequence {
            let type: CGEventType = event.kind == .down ? .keyDown : .keyUp
            guard let cgEvent = CGEvent(
                keyboardEventSource: source,
                virtualKey: event.keyCode,
                keyDown: event.kind == .down
            ) else { continue }
            if !event.flags.isEmpty {
                cgEvent.flags = event.flags
            }
            cgEvent.type = type
            cgEvent.post(tap: .cgSessionEventTap)
            // Let the consumer observe down before up.
            usleep(10_000)
        }
    }

    // MARK: - Parsing

    /// Parses `"cmd+shift+4"`-style strings. Returns `nil` when the string is
    /// malformed, names an unknown token, or does not contain exactly one
    /// non-modifier key.
    static func parse(_ combo: String) -> KeyCombo? {
        let tokens = combo.lowercased()
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard !tokens.isEmpty else { return nil }

        var flags: CGEventFlags = []
        var keyCode: CGKeyCode?

        for token in tokens {
            if let flag = Self.modifierFlag(for: token) {
                flags.insert(flag)
            } else if let code = Self.keyCode(for: token) {
                // Exactly one non-modifier key is allowed.
                guard keyCode == nil else { return nil }
                keyCode = code
            } else {
                return nil
            }
        }

        guard let code = keyCode else { return nil }
        return KeyCombo(flags: flags, keyCode: code)
    }

    private static func modifierFlag(for token: String) -> CGEventFlags? {
        switch token {
        case "cmd", "command", "cmdorctrl", "super": return .maskCommand
        case "ctrl", "control":                      return .maskControl
        case "opt", "option", "alt":                 return .maskAlternate
        case "shift":                                return .maskShift
        case "fn":                                   return .maskSecondaryFn
        default:                                     return nil
        }
    }

    // MARK: - Key map (US ANSI virtual key codes)

    /// Maps a key token (name or literal character) to its macOS virtual key
    /// code using the standard US-ANSI layout.
    static func keyCode(for token: String) -> CGKeyCode? {
        if let code = specialKeys[token] { return code }
        // Literal characters (letters, digits, punctuation) resolve directly.
        if token.count == 1, let code = characterKeys[token] { return code }
        return nil
    }

    /// Multi-character key names and aliases.
    private static let specialKeys: [String: CGKeyCode] = {
        var map: [String: CGKeyCode] = [
            "space": 49,
            "enter": 36, "return": 36,
            "keypadenter": 76,
            "tab": 48,
            "esc": 53, "escape": 53,
            "delete": 51, "backspace": 51,
            "forwarddelete": 117, "del": 117,
            "left": 123, "leftarrow": 123,
            "right": 124, "rightarrow": 124,
            "up": 125, "uparrow": 125,
            "down": 126, "downarrow": 126,
            "home": 115, "end": 119,
            "pageup": 116, "pagedown": 121,
            "period": 47, "comma": 43, "slash": 44,
            "minus": 27, "hyphen": 27, "equal": 24,
            "leftbracket": 33, "rightbracket": 34,
            "semicolon": 41, "quote": 39,
            "backslash": 42, "backtick": 50, "grave": 50,
            // Function row
            "f1": 122, "f2": 120, "f3": 99, "f4": 118,
            "f5": 96, "f6": 97, "f7": 98, "f8": 100,
            "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        ]
        // Letters a–z
        let letters: [(String, CGKeyCode)] = [
            ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5),
            ("z", 6), ("x", 7), ("c", 8), ("v", 9), ("b", 11), ("q", 12),
            ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17),
            ("o", 31), ("u", 32), ("i", 34), ("p", 35),
            ("l", 37), ("j", 38), ("k", 40), ("n", 45), ("m", 46),
        ]
        for (name, code) in letters { map[name] = code }
        // Digits 0–9 (main row)
        let digits: [(String, CGKeyCode)] = [
            ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("6", 22),
            ("5", 23), ("0", 29), ("9", 25), ("8", 28), ("7", 26),
        ]
        for (name, code) in digits { map[name] = code }
        return map
    }()

    /// Single-symbol literals that differ from or supplement `specialKeys`.
    private static let characterKeys: [String: CGKeyCode] = [
        ".": 47, ",": 43, "/": 44, "-": 27, "=": 24,
        "[": 33, "]": 34, ";": 41, "'": 39, "\\": 42, "`": 50,
    ]
}
