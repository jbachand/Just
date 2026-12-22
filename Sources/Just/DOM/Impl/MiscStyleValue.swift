// Lexical validation and serialization shared by parsing style text and CSSOM setters.
import Foundation

nonisolated enum JustCSSValue {
    static func trimWS(_ value: String) -> String {
        let whitespace = CharacterSet(charactersIn: " \t\r\n\u{0C}")
        return value.trimmingCharacters(in: whitespace)
    }

    static func isIdent(_ value: String) -> Bool {
        guard let first = value.utf8.first, first >= 65 || first == 45 else { return false }
        return value != "--" && value.utf8.allSatisfy {
            switch $0 {
            case 45, 48...57, 65...90, 95, 97...122, 128...255: return true
            default: return false
            }
        }
    }

    /// Visits only ASCII delimiter bytes outside strings, comments and balanced CSS blocks.
    private static func scan(_ value: [UInt8], _ topLevel: (Int, UInt8) -> Void) -> Bool {
        var closers: [UInt8] = []
        var quote: UInt8?
        var i = 0
        while i < value.count {
            let c = value[i]
            if c == 92 {
                guard i + 1 < value.count else { return false }
                i += 2
                continue
            }
            if let q = quote {
                if c == q { quote = nil }
                else if c == 10 || c == 13 || c == 12 { return false }
                i += 1
                continue
            }
            if c == 47 && i + 1 < value.count && value[i + 1] == 42 {
                i += 2
                while i + 1 < value.count && (value[i] != 42 || value[i + 1] != 47) { i += 1 }
                guard i + 1 < value.count else { return false }
                i += 2
                continue
            }
            if closers.isEmpty { topLevel(i, c) }
            switch c {
            case 34, 39: quote = c
            case 40: closers.append(41)
            case 91: closers.append(93)
            case 123: closers.append(125)
            case 41, 93, 125:
                guard closers.popLast() == c else { return false }
            default: break
            }
            i += 1
        }
        return closers.isEmpty && quote == nil
    }

    static func splitDeclarations(_ text: String) -> [(String, String)] {
        let bytes = Array(text.utf8)
        var results: [(String, String)] = []
        var start = 0
        var colon: Int?
        func emit(_ end: Int) {
            if let middle = colon {
                results.append((String(decoding: bytes[start..<middle], as: UTF8.self),
                                String(decoding: bytes[(middle + 1)..<end], as: UTF8.self)))
            }
            start = end + 1
            colon = nil
        }
        _ = scan(bytes) { index, byte in
            if byte == 58 && colon == nil { colon = index }
            if byte == 59 { emit(index) }
        }
        emit(bytes.count)
        return results
    }

    static func stripImportant(_ value: String) -> (String, Bool) {
        let bytes = Array(value.utf8)
        var bang: Int?
        _ = scan(bytes) { index, byte in if byte == 33 { bang = index } }
        if let bang, justCSSASCIILower(trimWS(String(decoding: bytes[(bang + 1)...], as: UTF8.self))) == "important" {
            return (String(decoding: bytes[..<bang], as: UTF8.self), true)
        }
        return (value, false)
    }

    static func splitTopLevel(_ value: String) -> [String] {
        let bytes = Array(value.utf8)
        var start = 0
        var parts: [String] = []
        func emit(_ index: Int) {
            if start < index { parts.append(String(decoding: bytes[start..<index], as: UTF8.self)) }
            start = index + 1
        }
        _ = scan(bytes) { index, byte in
            if byte == 47 || byte == 32 || byte == 9 || byte == 10 || byte == 12 || byte == 13 { emit(index) }
            if byte == 47 { parts.append("/") }
        }
        emit(bytes.count)
        return parts
    }

    static func normalizeCustom(_ value: String, allowBang: Bool) -> String? {
        var invalid = false
        guard scan(Array(value.utf8), { _, c in
            if c == 59 || (c == 33 && !allowBang) { invalid = true }
        }), !invalid else { return nil }
        let trimmed = trimWS(value)
        return trimmed.isEmpty ? " " : trimmed
    }

    static func normalize(_ value: String, property: Int, allowBang: Bool) -> String? {
        var invalid = false
        let trimmed = trimWS(value)
        guard !trimmed.isEmpty, scan(Array(trimmed.utf8), { _, c in
            if c == 59 || c == 123 || (c == 33 && !allowBang) { invalid = true }
        }), !invalid else { return nil }
        let lower = justCSSASCIILower(trimmed)
        let name = JustCSSProps.name(property)
        if justCSSWideKeywords.contains(lower) { return lower }
        if lower.hasPrefix("var(") || lower.hasPrefix("env(") { return trimmed }
        if name == "color" || name.hasSuffix("-color") && !JustCSSProps.isShorthand(property) {
            return normalizedColor(trimmed)
        }
        if name == "display" {
            return displayValues.contains(lower) ? lower : nil
        }
        return trimmed
    }

    static func isColor(_ value: String) -> Bool { normalizedColor(value) != nil }

    private static func normalizedColor(_ value: String) -> String? {
        let lower = justCSSASCIILower(value)
        if ["rgb(", "rgba(", "hsl(", "hsla(", "hwb(", "lab(", "lch(", "oklab(", "oklch(", "color(",
            "color-mix(", "light-dark(", "var(", "env("].contains(where: { lower.hasPrefix($0) }),
           lower.hasSuffix(")") { return value }
        if lower.first == "#" {
            let hex = Array(lower.utf8.dropFirst())
            guard [3, 4, 6, 8].contains(hex.count) else { return nil }
            let digits = hex.compactMap { byte -> Int? in
                switch byte {
                case 48...57: return Int(byte - 48)
                case 97...102: return Int(byte - 87)
                default: return nil
                }
            }
            guard digits.count == hex.count else { return nil }
            let colors = digits.count <= 4 ? digits.map { $0 * 17 }
                : stride(from: 0, to: digits.count, by: 2).map { digits[$0] * 16 + digits[$0 + 1] }
            let rgb = "\(colors[0]), \(colors[1]), \(colors[2])"
            if colors.count == 3 || colors[3] == 255 { return "rgb(\(rgb))" }
            return "rgba(\(rgb), \(Double((Double(colors[3]) * 1000 / 255).rounded()) / 1000))"
        }
        // CSS color keywords consist of ASCII letters. The renderer validates the complete keyword set.
        return lower.utf8.allSatisfy { 97...122 ~= $0 } && !lower.isEmpty ? lower : nil
    }

    private static let displayValues: Set<String> = [
        "none", "contents", "block", "inline", "run-in", "flow-root", "inline-block", "list-item",
        "flex", "inline-flex", "grid", "inline-grid", "table", "inline-table", "table-row-group",
        "table-header-group", "table-footer-group", "table-row", "table-cell", "table-column-group",
        "table-column", "table-caption", "ruby", "ruby-base", "ruby-text", "block flow", "block flow-root",
        "inline flow", "inline flow-root", "block flex", "inline flex", "block grid", "inline grid",
        "-webkit-box", "-webkit-inline-box"
    ]
}
