// ABOUTME: Scans Sources for literal localization keys and checks each is in Localizable.strings.
// ABOUTME: Also refuses duplicate keys in the strings file, which a dictionary parse cannot see.

import Foundation
import XCTest

/// A missing key is not a broken UI today: SwiftUI and `NSLocalizedString` both
/// fall back to showing the key itself, and with English the only locale the
/// key *is* the text. What it breaks is the rule in CLAUDE.md that every
/// user-facing string is in `Localizable.strings`, which is what makes adding a
/// locale a data-only change — so a red test here means "the table is
/// incomplete", not "the user sees garbage".
///
/// The strings file is parsed with `PropertyListSerialization`, the parser
/// `Bundle` itself uses, so its escapes are honoured exactly as the app reads
/// them. That is what caught `"Find File (\u2318P)"`: a lowercase `\u` is not an
/// escape in that format, so the key was the literal `u2318P` and never matched.
///
/// What is scanned is deliberately narrow — single-line, non-interpolated
/// literals passed straight to the initialisers that localize them. An
/// interpolated literal becomes a format key (`%@`) that this cannot rebuild,
/// and the Monaco bundle under `editor/` is the documented carve-out.
final class LocalizationKeysTests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let stringsURL = repoRoot
        .appendingPathComponent("Localization/en.lproj/Localizable.strings")

    /// Calls whose first unlabelled string literal is a `LocalizedStringKey`
    /// (or, for `NSLocalizedString`, the key).
    private static let localizingCalls = [
        "Text", "Button", "Label", "Toggle", "TextField", "SecureField", "Link",
        "Picker", "Menu", "Section", "LabeledContent", "GroupBox", "NSLocalizedString",
        ".help", ".alert", ".confirmationDialog", ".navigationTitle", ".accessibilityLabel", ".accessibilityHint",
    ]

    func testEveryLiteralKeyInSourcesIsInTheStringsFile() throws {
        let table = try Self.loadTable()
        var missing: [String] = []
        for (file, line, key) in try Self.literalKeys() where table[key] == nil {
            missing.append("\(file):\(line): \(key.debugDescription)")
        }
        XCTAssertTrue(
            missing.isEmpty,
            "Keys used in Sources but absent from Localizable.strings:\n" + missing.joined(separator: "\n")
        )
    }

    /// Duplicates are invisible to a dictionary parse — the last one silently
    /// wins — so they are found line by line. Keys compare as Swift strings,
    /// not through a locale collation, which would call "Stop…" and "Stop" one
    /// key.
    func testStringsFileHasNoDuplicateKeys() throws {
        let text = try String(contentsOf: Self.stringsURL, encoding: .utf8)
        let keyPattern = try NSRegularExpression(pattern: #"^\s*"((?:[^"\\]|\\.)*)"\s*="#, options: .anchorsMatchLines)
        var seen: [String: Int] = [:]
        var duplicates: [String] = []
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            let range = NSRange(line.startIndex..., in: line)
            guard let match = keyPattern.firstMatch(in: line, range: range),
                  let keyRange = Range(match.range(at: 1), in: line) else { continue }
            let key = String(line[keyRange])
            if let first = seen[key] {
                duplicates.append("lines \(first) and \(index + 1): \(key.debugDescription)")
            } else {
                seen[key] = index + 1
            }
        }
        XCTAssertTrue(duplicates.isEmpty, "Duplicate keys:\n" + duplicates.joined(separator: "\n"))
        // Two spellings of one key — `"\U2318P"` and `"⌘P"` — are different
        // lines but one key once parsed, so the comparison above misses them.
        // The parse is the oracle: as many key lines as parsed keys, or
        // something collapsed. A quoted `"key" =` line inside a `/* */` block
        // would also trip this; write such a comment some other way.
        let parsed = try Self.loadTable()
        XCTAssertEqual(
            seen.count, parsed.count,
            "\(seen.count) key lines parse to \(parsed.count) keys: two spellings name the same key"
        )
    }

    // MARK: - Helpers

    private static func loadTable() throws -> [String: String] {
        let data = try Data(contentsOf: stringsURL)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try XCTUnwrap(plist as? [String: String])
    }

    private static func literalKeys() throws -> [(String, Int, String)] {
        let calls = localizingCalls
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
        // The call name must not be the tail of a longer identifier
        // (`MenuBarExtra`, `myText`), and the literal must be the first argument.
        let pattern = #"(?<![A-Za-z0-9_])(?:"# + calls + #")\(\s*"((?:[^"\\\n]|\\.)*)""#
        let regex = try NSRegularExpression(pattern: pattern)

        let sources = repoRoot.appendingPathComponent("Sources")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var found: [(String, Int, String)] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            // The whole file, not line by line: `NSLocalizedString(` is often
            // followed by its key on the next line.
            let text = try String(contentsOf: url, encoding: .utf8)
            let ns = text as NSString
            let relative = url.path.replacingOccurrences(of: repoRoot.path + "/", with: "")
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let lineRange = ns.lineRange(for: NSRange(location: match.range.location, length: 0))
                let lineText = ns.substring(with: lineRange).trimmingCharacters(in: .whitespaces)
                guard !lineText.hasPrefix("//") else { continue }
                let literal = ns.substring(with: match.range(at: 1))
                // Interpolation makes a format key this cannot rebuild.
                guard !literal.contains(#"\("#), !literal.isEmpty,
                      let key = unescapeSwiftLiteral(literal) else { continue }
                let line = ns.substring(to: match.range(at: 1).location).components(separatedBy: "\n").count
                found.append((relative, line, key))
            }
        }
        return found
    }

    /// The body of a single-line Swift string literal, unescaped. Nil for an
    /// escape this does not understand, so an unknown form is skipped rather
    /// than reported under a wrong spelling.
    private static func unescapeSwiftLiteral(_ literal: String) -> String? {
        var result = ""
        var iterator = Array(literal).makeIterator()
        while let character = iterator.next() {
            guard character == "\\" else {
                result.append(character)
                continue
            }
            switch iterator.next() {
            case "n": result.append("\n")
            case "t": result.append("\t")
            case "r": result.append("\r")
            case "0": result.append("\0")
            case "\"": result.append("\"")
            case "'": result.append("'")
            case "\\": result.append("\\")
            case "u":
                guard iterator.next() == "{" else { return nil }
                var hex = ""
                while let digit = iterator.next(), digit != "}" {
                    hex.append(digit)
                }
                guard let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value) else { return nil }
                result.unicodeScalars.append(scalar)
            default:
                return nil
            }
        }
        return result
    }
}
