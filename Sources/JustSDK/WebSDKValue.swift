// WebSDKValue.swift — values that cross between Swift and a hosted script.
//
// Everything that crosses is JSON-shaped: what `JSON.stringify` keeps of a JS value on the way out (undefined and
// functions become null / are dropped, an Error becomes `{name, message, stack}`), and what `JSON.parse` makes of it
// on the way in.

import Foundation

nonisolated public enum WebSDKValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([WebSDKValue])
    case object([String: WebSDKValue])

    // MARK: Reading

    public var isNull: Bool { if case .null = self { return true }; return false }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var doubleValue: Double? { if case .number(let d) = self { return d }; return nil }
    public var intValue: Int? {
        if case .number(let d) = self, let i = Int(exactly: d.rounded(.towardZero)), Double(i) == d { return i }
        return nil
    }
    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var arrayValue: [WebSDKValue]? { if case .array(let a) = self { return a }; return nil }
    public var objectValue: [String: WebSDKValue]? { if case .object(let o) = self { return o }; return nil }

    /// A member of an object (nil for anything else, or when absent).
    public subscript(key: String) -> WebSDKValue? { objectValue?[key] }
    /// An element of an array (nil for anything else, or out of range).
    public subscript(index: Int) -> WebSDKValue? {
        guard let a = arrayValue, index >= 0, index < a.count else { return nil }
        return a[index]
    }

    // MARK: JSON

    /// Parses JSON text; nil when it is not JSON.
    public init?(json text: String) {
        guard let data = text.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        self = WebSDKValue(jsonObject: any)
    }

    /// From what `JSONSerialization` produces (also accepts plain Swift numbers, strings, arrays and dictionaries).
    public init(jsonObject any: Any) {
        switch any {
        case let v as WebSDKValue: self = v
        case is NSNull: self = .null
        case let n as NSNumber:
            // JSONSerialization hands booleans back as the CFBoolean singletons.
            #if canImport(Darwin)
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) } else { self = .number(n.doubleValue) }
            #else
            // corelibs Foundation: JSONSerialization's booleans are NSNumber(value: Bool), objCType "c".
            if String(cString: n.objCType) == "c" { self = .bool(n.boolValue) } else { self = .number(n.doubleValue) }
            #endif
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map { WebSDKValue(jsonObject: $0) })
        case let d as [String: Any]: self = .object(d.mapValues { WebSDKValue(jsonObject: $0) })
        default: self = .null
        }
    }

    /// For `JSONSerialization` / Foundation consumers: NSNull, Bool, Double, String, [Any], [String: Any].
    public var jsonObject: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map { $0.jsonObject }
        case .object(let o): return o.mapValues { $0.jsonObject }
        }
    }

    /// JSON text (keys sorted, so the output is stable). Non-finite numbers are written as null, as JSON.stringify does.
    public var json: String {
        var out = ""
        write(into: &out)
        return out
    }

    private func write(into out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let d):
            if !d.isFinite { out += "null" }
            else if d == d.rounded(), abs(d) < 1e15 { out += String(Int64(d)) }
            else { out += "\(d)" }
        case .string(let s): WebSDKValue.writeString(s, into: &out)
        case .array(let a):
            out += "["
            for (i, v) in a.enumerated() {
                if i > 0 { out += "," }
                v.write(into: &out)
            }
            out += "]"
        case .object(let o):
            out += "{"
            for (i, k) in o.keys.sorted().enumerated() {
                if i > 0 { out += "," }
                WebSDKValue.writeString(k, into: &out)
                out += ":"
                o[k]!.write(into: &out)
            }
            out += "}"
        }
    }

    private static func writeString(_ s: String, into out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{2028}": out += "\\u2028"
            case "\u{2029}": out += "\\u2029"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        out += "\""
    }
}

nonisolated extension WebSDKValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
                                   ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral,
                                   ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: WebSDKValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, WebSDKValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

nonisolated extension WebSDKValue: CustomStringConvertible {
    public var description: String { json }
}
