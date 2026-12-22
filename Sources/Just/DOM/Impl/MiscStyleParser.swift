// DOM/Impl/MiscStyleParser.swift — DOM-21: a CSS declaration block (the model behind CSSStyleDeclaration):
// declaration-list parsing (style attribute / cssText), value normalisation, shorthand expansion and WebKit's
// cssText serialisation. Pure Swift over the generated property table (MiscStyleTable.generated.swift); no engine
// dependency, so it is testable on its own (Dom21StyleBlockTests).
//
// MODEL (`JustCSSBlock`): ordered declarations of LONGHANDS (plus custom properties `--x`, and shorthands this file
// cannot expand, kept whole). A shorthand set through `set` is expanded into its longhands (table order); each
// longhand remembers the shorthand it came from (`from`) so serialisation can fold the group back:
//   * expanded kinds: four sides (margin, padding, inset, border-width/-style/-color, scroll-margin/-padding),
//     pairs (gap, overflow, overscroll-behavior, place-*, logical *-block / *-inline pairs, contain-intrinsic-size),
//     border-radius, one border side / outline / column-rule (width style color), border (4 sides + border-image
//     reset), flex; a CSS-wide keyword (inherit, initial, unset, revert, revert-layer) expands ANY shorthand.
//   * other shorthands (font, background, grid, animation, transition, mask, ...) are stored as one declaration
//     under the shorthand's name (their longhands are not readable separately; documented gap).
//   * a value containing var() is stored whole under the shorthand (CSS "pending substitution").
// Values are tokenized structurally (MiscStyleValue.swift). The renderer validates full property grammars.
// Parsing order (WebKit's filterProperties): a repeated property keeps its last occurrence at that position, an
// !important declaration is not replaced by a later normal one, and important declarations serialise last.

import Foundation

/// The generated table as Swift lookups.
nonisolated enum JustCSSProps {
    static let count = justCSSPropNames.count
    /// dashed name -> property id (every name, aliases included).
    static let index: [String: Int] = {
        var d = [String: Int](minimumCapacity: justCSSPropNames.count)
        for (i, n) in justCSSPropNames.enumerated() { d[n.description] = i }
        return d
    }()
    static let names: [String] = justCSSPropNames.map { $0.description }
    @inline(__always) static func name(_ id: Int) -> String { names[id] }
    @inline(__always) static func canonical(_ id: Int) -> Int { Int(justCSSPropCanonical[id]) }
    @inline(__always) static func isShorthand(_ id: Int) -> Bool { justCSSPropKind[id] == 1 }
    @inline(__always) static func isDescriptor(_ id: Int) -> Bool { justCSSPropKind[id] == 2 }
    static func longhands(_ id: Int) -> [Int] {
        let a = Int(justCSSLonghandStart[id]), b = Int(justCSSLonghandStart[id + 1])
        return (a..<b).map { Int(justCSSLonghands[$0]) }
    }
    /// Canonical id for a (non-custom) property name as a script passes it: ASCII-case-insensitive; nil when the
    /// name is not a property the style attribute accepts.
    static func resolve(_ raw: String) -> Int? {
        guard let id = index[raw] ?? index[justCSSASCIILower(raw)] else { return nil }
        let c = canonical(id)
        return isDescriptor(c) ? nil : c
    }
    enum Kind { case box4, pair, radius, side, border, flex, none }
    static let kinds: [Kind] = (0..<justCSSPropNames.count).map { kindOf($0) }
    private static func kindOf(_ s: Int) -> Kind {
        guard isShorthand(s), canonical(s) == s else { return .none }
        let n = name(s), l = longhands(s).map { name($0) }
        if n == "border" { return .border }
        if n == "flex" { return .flex }
        if n == "border-radius" { return .radius }
        if l.count == 4, l.allSatisfy({ !$0.hasSuffix("radius") }),
           ["top", "right", "bottom", "left"].enumerated().allSatisfy({ l[$0.offset].contains($0.element) }) { return .box4 }
        if l.count == 3, l[0].hasSuffix("-width"), l[1].hasSuffix("-style"), l[2].hasSuffix("-color") { return .side }
        if l.count == 2 {
            if n.hasPrefix("grid") || n.contains("position") || n.hasPrefix("animation") || n.contains("origin") { return .none }
            if (l[0].hasSuffix("-start") && l[1].hasSuffix("-end")) || (l[0].hasSuffix("-x") && l[1].hasSuffix("-y"))
                || n == "gap" || n.hasPrefix("place-") || n == "contain-intrinsic-size" { return .pair }
        }
        return .none
    }
}

@inline(__always) nonisolated func justCSSASCIILower(_ s: String) -> String {
    var u = Array(s.utf8), changed = false
    for i in u.indices where u[i] >= 0x41 && u[i] <= 0x5A { u[i] += 32; changed = true }
    return changed ? String(decoding: u, as: UTF8.self) : s
}

nonisolated let justCSSWideKeywords: Set<String> = ["inherit", "initial", "unset", "revert", "revert-layer"]

/// One declaration of a block.
nonisolated struct JustCSSDecl: Equatable {
    var id: Int            // canonical property id; -1 = custom property
    var name: String       // canonical dashed name, or the custom name as written
    var value: String
    var important: Bool
    var from: Int = -1     // the shorthand that produced this longhand (serialisation grouping)
}

/// A CSS declaration block (CSSOM "CSS declaration block": declarations + serialisation).
nonisolated struct JustCSSBlock: Equatable {
    var decls: [JustCSSDecl] = []

    init() {}
    /// Parses a declaration list (the style attribute's value, or cssText).
    init(parsing text: String) { parse(text) }

    var count: Int { decls.count }

    private func find(_ id: Int, _ name: String) -> Int? {
        id >= 0 ? decls.firstIndex { $0.id == id } : decls.firstIndex { $0.id < 0 && $0.name == name }
    }

    // MARK: CSSOM operations

    /// getPropertyValue(property).
    func value(_ property: String) -> String {
        if property.hasPrefix("--") { return find(-1, property).map { decls[$0].value } ?? "" }
        guard let id = JustCSSProps.resolve(property) else { return "" }
        if let i = find(id, "") { return decls[i].value }
        if JustCSSProps.isShorthand(id) { return shorthandValue(id)?.value ?? "" }
        return ""
    }

    /// getPropertyPriority(property): "important" or "".
    func priority(_ property: String) -> String {
        if property.hasPrefix("--") { return find(-1, property).map { decls[$0].important ? "important" : "" } ?? "" }
        guard let id = JustCSSProps.resolve(property) else { return "" }
        if let i = find(id, "") { return decls[i].important ? "important" : "" }
        if JustCSSProps.isShorthand(id), let s = shorthandValue(id) { return s.important ? "important" : "" }
        return ""
    }

    /// setProperty(property, value, priority). Returns whether the block changed.
    @discardableResult
    mutating func setProperty(_ property: String, _ value: String, _ priority: String) -> Bool {
        let custom = property.hasPrefix("--")
        var id = -1
        if !custom {
            guard let r = JustCSSProps.resolve(property) else { return false }
            id = r
        }
        if value.isEmpty { return removeProperty(property) != nil }
        let important: Bool
        if priority.isEmpty { important = false }
        else if justCSSASCIILower(priority) == "important" { important = true }
        else { return false }
        let before = decls
        if custom {
            guard let v = JustCSSValue.normalizeCustom(value, allowBang: false) else { return false }
            put(JustCSSDecl(id: -1, name: property, value: v, important: important), parse: false)
        } else {
            guard let v = JustCSSValue.normalize(value, property: id, allowBang: false) else { return false }
            if !apply(id, v, important, parse: false) { return false }
        }
        return decls != before
    }

    /// removeProperty(property): the old value ("" when absent), nil when nothing was removed.
    @discardableResult
    mutating func removeProperty(_ property: String) -> String? {
        if property.hasPrefix("--") {
            guard let i = find(-1, property) else { return nil }
            return decls.remove(at: i).value
        }
        guard let id = JustCSSProps.resolve(property) else { return nil }
        let old = value(property)
        var removed = false
        if let i = find(id, "") { decls.remove(at: i); removed = true }
        if JustCSSProps.isShorthand(id) {
            let ls = Set(JustCSSProps.longhands(id))
            let n = decls.count
            decls.removeAll { ls.contains($0.id) }
            removed = removed || decls.count != n
        }
        return removed ? old : nil
    }

    /// item(i): the property name at `i`.
    func item(_ i: Int) -> String? { i >= 0 && i < decls.count ? decls[i].name : nil }

    // MARK: Setting

    /// Stores declaration `d` (in place when present; parse mode: last occurrence wins its position, unless the
    /// existing one is !important and `d` is not).
    private mutating func put(_ d: JustCSSDecl, parse: Bool) {
        if let i = find(d.id, d.name) {
            if parse {
                if decls[i].important && !d.important { return }
                decls.remove(at: i)
                decls.append(d)
            } else {
                decls[i] = d
            }
        } else {
            decls.append(d)
        }
    }

    /// Sets property `id` (canonical) to the normalised value `v`. false = the value is invalid for it.
    private mutating func apply(_ id: Int, _ v: String, _ important: Bool, parse: Bool) -> Bool {
        guard JustCSSProps.isShorthand(id) else {
            put(JustCSSDecl(id: id, name: JustCSSProps.name(id), value: v, important: important), parse: parse)
            return true
        }
        let ls = JustCSSProps.longhands(id)
        var parts: [String]? = nil
        if justCSSWideKeywords.contains(v) { parts = Array(repeating: v, count: ls.count) }
        else if !v.contains("var(") { parts = JustCSSShorthand.expand(id, v, ls.count) }
        guard let parts else {
            if JustCSSProps.kinds[id] != .none && !v.contains("var(") { return false }   // an expandable kind that failed
            // Not expandable here: the shorthand whole; its longhands go (it sets them all).
            let lset = Set(ls)
            if parse { decls.removeAll { lset.contains($0.id) && !($0.important && !important) } }
            else { decls.removeAll { lset.contains($0.id) } }
            put(JustCSSDecl(id: id, name: JustCSSProps.name(id), value: v, important: important), parse: parse)
            return true
        }
        if let i = find(id, "") { decls.remove(at: i) }    // a whole-stored value of the same shorthand
        guard parts.count == ls.count else { return false }
        for (k, l) in ls.enumerated() {
            put(JustCSSDecl(id: l, name: JustCSSProps.name(l), value: parts[k], important: important, from: id), parse: parse)
        }
        return true
    }

    // MARK: Parsing

    /// Replaces the block with the declarations of `text` (CSS "parse a list of declarations", WebKit filtering).
    mutating func parse(_ text: String) {
        decls.removeAll()
        for (rawName, rawValue) in JustCSSValue.splitDeclarations(text) {
            let name = JustCSSValue.trimWS(rawName)
            guard !name.isEmpty, JustCSSValue.isIdent(name) else { continue }
            var (value, important) = JustCSSValue.stripImportant(rawValue)
            if name.hasPrefix("--") {
                guard let v = JustCSSValue.normalizeCustom(value, allowBang: false) else { continue }
                put(JustCSSDecl(id: -1, name: name, value: v, important: important), parse: true)
                continue
            }
            guard let id = JustCSSProps.resolve(name) else { continue }
            value = JustCSSValue.trimWS(value)
            guard !value.isEmpty, let v = JustCSSValue.normalize(value, property: id, allowBang: false) else { continue }
            _ = apply(id, v, important, parse: true)
        }
        // Important declarations serialise after the normal ones (stable).
        decls = decls.filter { !$0.important } + decls.filter { $0.important }
    }

    // MARK: Serialisation

    /// The value of shorthand `s` from its longhands (all present, one importance), nil otherwise.
    func shorthandValue(_ s: Int) -> (value: String, important: Bool)? {
        let ls = JustCSSProps.longhands(s)
        var vals: [String] = [], imp: Bool? = nil
        for l in ls {
            guard let i = find(l, "") else { return nil }
            if let p = imp, p != decls[i].important { return nil }
            imp = decls[i].important
            vals.append(decls[i].value)
        }
        guard let important = imp, let v = JustCSSShorthand.serialize(s, vals) else { return nil }
        return (v, important)
    }

    /// cssText (WebKit: "name: value[ !important];" joined by one space; a complete shorthand group folds back).
    var cssText: String {
        var out: [String] = []
        var done = [Bool](repeating: false, count: decls.count)
        for i in decls.indices where !done[i] {
            let d = decls[i]
            if d.from >= 0, let (v, imp) = shorthandValue(d.from), imp == d.important {
                let ls = Set(JustCSSProps.longhands(d.from))
                for j in decls.indices where ls.contains(decls[j].id) { done[j] = true }
                out.append("\(JustCSSProps.name(d.from)): \(v)\(imp ? " !important" : "");")
                continue
            }
            out.append("\(d.name): \(d.value)\(d.important ? " !important" : "");")
        }
        return out.joined(separator: " ")
    }
}

// MARK: - Shorthands

nonisolated enum JustCSSShorthand {
    static let borderStyles: Set<String> = ["none", "hidden", "dotted", "dashed", "solid", "double", "groove", "ridge", "inset", "outset", "auto"]

    static func isWidth(_ t: String) -> Bool {
        if t == "thin" || t == "medium" || t == "thick" { return true }
        if t.hasPrefix("calc(") || t.hasPrefix("min(") || t.hasPrefix("max(") || t.hasPrefix("clamp(") { return true }
        guard let f = t.unicodeScalars.first else { return false }
        return (f >= "0" && f <= "9") || f == "." || f == "-" || f == "+"
    }

    /// Longhand values of shorthand `s` for the normalised value `v`, nil when this file does not expand it (or the
    /// value does not fit the shorthand's shape).
    static func expand(_ s: Int, _ v: String, _ n: Int) -> [String]? {
        let t = JustCSSValue.splitTopLevel(v)
        switch JustCSSProps.kinds[s] {
        case .box4:
            guard (1...4).contains(t.count), !t.contains("/") else { return nil }
            let top = t[0], right = t.count > 1 ? t[1] : top, bottom = t.count > 2 ? t[2] : top, left = t.count > 3 ? t[3] : right
            return [top, right, bottom, left]
        case .pair:
            guard (1...2).contains(t.count), !t.contains("/") else { return nil }
            return [t[0], t.count > 1 ? t[1] : t[0]]
        case .radius:
            let slash = t.firstIndex(of: "/")
            let hs = Array(t[..<(slash ?? t.count)]), vs = slash.map { Array(t[($0 + 1)...]) } ?? []
            guard (1...4).contains(hs.count), slash == nil || (1...4).contains(vs.count) else { return nil }
            func four(_ a: [String]) -> [String] {
                let tl = a[0], tr = a.count > 1 ? a[1] : tl, br = a.count > 2 ? a[2] : tl, bl = a.count > 3 ? a[3] : tr
                return [tl, tr, br, bl]
            }
            let h = four(hs), w = vs.isEmpty ? h : four(vs)
            return (0..<4).map { h[$0] == w[$0] ? h[$0] : "\(h[$0]) \(w[$0])" }
        case .side:
            guard let (w, st, c) = side(t) else { return nil }
            return [w, st, c]
        case .border:
            guard let (w, st, c) = side(t) else { return nil }
            return [w, w, w, w, st, st, st, st, c, c, c, c] + Array(repeating: "initial", count: max(0, n - 12))
        case .flex:
            if t == ["none"] { return ["0", "0", "auto"] }
            if t == ["auto"] { return ["1", "1", "auto"] }
            guard (1...3).contains(t.count) else { return nil }
            func isNum(_ x: String) -> Bool { Double(x) != nil }
            var grow: String? = nil, shrink: String? = nil, basis: String? = nil
            for x in t {
                if isNum(x) && grow == nil && basis == nil { grow = x }
                else if isNum(x) && grow != nil && shrink == nil && basis == nil { shrink = x }
                else if basis == nil { basis = x } else { return nil }
            }
            return [grow ?? "1", shrink ?? "1", basis ?? "0%"]
        case .none:
            return nil
        }
    }

    private static func side(_ t: [String]) -> (String, String, String)? {
        guard (1...3).contains(t.count) else { return nil }
        var w: String? = nil, s: String? = nil, c: String? = nil
        for x in t {
            if borderStyles.contains(x), s == nil { s = x }
            else if isWidth(x), w == nil { w = x }
            else if c == nil, JustCSSValue.isColor(x) { c = x }
            else { return nil }
        }
        return (w ?? "medium", s ?? "none", c ?? "currentcolor")
    }

    /// Shorthand `s`'s value from its longhand values (table order), nil when they cannot be folded.
    static func serialize(_ s: Int, _ v: [String]) -> String? {
        if let f = v.first, justCSSWideKeywords.contains(f) { return v.allSatisfy { $0 == f } ? f : nil }
        if v.contains(where: { justCSSWideKeywords.contains($0) && $0 != "initial" }) { return nil }
        switch JustCSSProps.kinds[s] {
        case .box4:
            if v[1] == v[3] {
                if v[0] == v[2] { return v[0] == v[1] ? v[0] : "\(v[0]) \(v[1])" }
                return "\(v[0]) \(v[1]) \(v[2])"
            }
            return v.joined(separator: " ")
        case .pair:
            return v[0] == v[1] ? v[0] : "\(v[0]) \(v[1])"
        case .radius:
            let parts = v.map { JustCSSValue.splitTopLevel($0) }
            guard parts.allSatisfy({ (1...2).contains($0.count) }) else { return nil }
            let h = parts.map { $0[0] }, w = parts.map { $0.count > 1 ? $0[1] : $0[0] }
            func fold(_ a: [String]) -> String {
                if a[1] == a[3] { if a[0] == a[2] { return a[0] == a[1] ? a[0] : "\(a[0]) \(a[1])" }; return "\(a[0]) \(a[1]) \(a[2])" }
                return a.joined(separator: " ")
            }
            return h == w ? fold(h) : "\(fold(h)) / \(fold(w))"
        case .side:
            return sideText(v[0], v[1], v[2])
        case .border:
            guard v.count >= 12, Set(v[0..<4]).count == 1, Set(v[4..<8]).count == 1, Set(v[8..<12]).count == 1,
                  v[12...].allSatisfy({ $0 == "initial" }) else { return nil }
            return sideText(v[0], v[4], v[8])
        case .flex:
            return v.joined(separator: " ")
        case .none:
            return nil
        }
    }

    private static func sideText(_ w: String, _ s: String, _ c: String) -> String {
        var out: [String] = []
        if w != "medium" { out.append(w) }
        if s != "none" { out.append(s) }
        if c != "currentcolor" { out.append(c) }
        return out.isEmpty ? "none" : out.joined(separator: " ")
    }
}
