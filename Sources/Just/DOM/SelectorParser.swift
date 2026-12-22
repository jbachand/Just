// SelectorParser.swift
// Just DOM-03: CSS selector parser + compile cache.
//
// Logic source: JeffJS DOM/CSSSelector.swift 1-480 (types, specificity) and
// 1391-2455 (CSSSelectorParser, CSSSelector.isSupported/specificity). Not ported:
// the matcher, DOMAncestorChain, CSSQueryPlan (DOM-04).
//
// OUTPUT: a selector list compiles to ONE flat `UInt32` word buffer (plus a
// `UInt16` string pool) owned by a `JustSelectorProgram`. No enums with payloads,
// no strings and no arrays survive parsing: the matcher (DOM-04) walks raw
// pointers, right to left, comparing atoms (UInt32) and never allocates.
//
// ATOMS: tag, id, class, attribute-name, part-name atoms come from a
// `JustSelectorAtomSink` hook (contract gap: Just's atom table lands with the
// DOM arena; the matcher compares the node's own atoms against these).
// Tag and attribute names are ASCII-lowercased before interning (HTML
// semantics); ids, classes and part names keep case.
//
// ---- WORD LAYOUT (all offsets are in 32-bit words) ----
//
// LIST BLOCK (top level at words[0], and every nested :is/:not/:where/:has/
// :host/:nth-child(of)/::slotted argument; offsets are relative to the block start):
//   [0] selector count N
//   [1] flags: bit0 = valid (every group parsed), bit1 = every component supported
//   [2 ..< 2+N] word offset of each complex selector
//   ...selectors
//
// COMPLEX SELECTOR:
//   [0] total length in words
//   [1] pseudoElement (bits 0-7, JustPseudoElement raw, 0 = none) | supported << 8 | compoundCount << 16
//   [2] specificity ids
//   [3] specificity classes << 16 | elements   (each saturated)
//   compounds follow, SUBJECT FIRST (right to left = forward walk)
//
// COMPOUND:
//   [0] total length in words
//   [1] combinator linking this compound to the one on its LEFT (the next one
//       in the buffer): 0 none (leftmost), 1 descendant, 2 child, 3 adjacent
//       sibling, 4 general sibling   |  bit 8 = pure-descendant prefix
//       (JeffJS pureDescendantPrefix: every combinator left of this compound
//       is descendant, so only the nearest matching ancestor need be tried)
//       |  key count << 16
//   [2] op count
//   [3 ..< 3+keyCount] ancestor Bloom keys (`justSelectorKeyHash`): hashes of the
//       tag/id/class/lang ids this compound requires of an element
//   ops follow
//
// OP: word0 = kind (bits 0-7, JSelOp) | payloadWordCount << 8 (bits 8-23) | flags << 24
//   tag/id/class        [atom]
//   attribute           flags = op (JSelAttrOp) | caseSensitivity << 4;
//                       [nameAtom, valueAtom (`=` only, else 0), poolOffset, poolLength]
//   is/where/not/has    [list block]   (:has holds the ANCHORED selectors: an explicit
//                       leading :scope compound, ready for the ordinary matcher)
//   nthChild/LastChild  [a, b (Int32 bits), ofBlockLength (0 = none), of block...]
//   nthOfType/LastOfType [a, b]
//   lang                [n, (poolOffset, poolLength) * n, primarySubtagAtom (0 = no common key)]
//   dir                 flags = 1 for rtl
//   pseudoElementMarker flags = JustPseudoElement raw (only inside non-subject compounds)
//   host                flags = 1 when it has an argument; [list block] if so
//   hostContext/slotted [list block];   part [atom...]
//   every argument-less pseudo-class: no payload; universal `*` emits no op
//   unsupported         no payload (the selector reports isSupported == false)
//
// All declarations are `nonisolated`; none of this is thread-safe per cache
// (one cache per realm/runtime, D97).

import Foundation

// MARK: - Atom hook

/// Interns code units (UTF-16) and returns a stable non-zero id. The engine's atom
/// table conforms; tests use `JustSelectorLocalAtoms`.
nonisolated protocol JustSelectorAtomSink {
    mutating func atom(_ units: UnsafeBufferPointer<UInt16>) -> UInt32
}

/// Self-contained sink (tests, host-side tools).
nonisolated struct JustSelectorLocalAtoms: JustSelectorAtomSink {
    private(set) var names: [String] = [""]
    private var table: [String: UInt32] = [:]
    init() {}
    mutating func atom(_ units: UnsafeBufferPointer<UInt16>) -> UInt32 {
        let s = String(decoding: units, as: UTF16.self)
        if let a = table[s] { return a }
        let a = UInt32(names.count)
        names.append(s); table[s] = a
        return a
    }
    mutating func atom(_ s: String) -> UInt32 { Array(s.utf16).withUnsafeBufferPointer { atom($0) } }
    func name(_ a: UInt32) -> String { Int(a) < names.count ? names[Int(a)] : "#\(a)" }
}

// MARK: - Public constants

nonisolated enum JustPseudoElement: UInt8 {
    case before = 1, after, placeholder, marker, selection, firstLine, firstLetter, backdrop,
         fileSelectorButton, slotted, part
    static func named(_ s: String) -> JustPseudoElement? {
        switch s {
        case "before": return .before
        case "after": return .after
        case "placeholder": return .placeholder
        case "marker": return .marker
        case "selection": return .selection
        case "first-line": return .firstLine
        case "first-letter": return .firstLetter
        case "backdrop": return .backdrop
        case "file-selector-button": return .fileSelectorButton
        case "slotted": return .slotted
        case "part": return .part
        default: return nil
        }
    }
}

nonisolated enum JSelCombinator {
    static let none: UInt32 = 0, descendant: UInt32 = 1, child: UInt32 = 2, adjacent: UInt32 = 3, general: UInt32 = 4
}

nonisolated enum JSelAttrOp {
    static let exists: UInt32 = 0, equals: UInt32 = 1, containsWord: UInt32 = 2, startsWithOrDash: UInt32 = 3,
               prefix: UInt32 = 4, suffix: UInt32 = 5, substring: UInt32 = 6
    /// case sensitivity (flags bits 4-5)
    static let csAuto: UInt32 = 0, csInsensitive: UInt32 = 1, csSensitive: UInt32 = 2
}

nonisolated enum JSelOp {
    static let tag: UInt32 = 1, id: UInt32 = 2, cls: UInt32 = 3, attribute: UInt32 = 4
    static let matchesAny: UInt32 = 5, where_: UInt32 = 6, not: UInt32 = 7, has: UInt32 = 8
    static let root: UInt32 = 9, scope: UInt32 = 10
    static let firstChild: UInt32 = 11, lastChild: UInt32 = 12, onlyChild: UInt32 = 13
    static let nthChild: UInt32 = 14, nthLastChild: UInt32 = 15
    static let firstOfType: UInt32 = 16, lastOfType: UInt32 = 17, onlyOfType: UInt32 = 18
    static let nthOfType: UInt32 = 19, nthLastOfType: UInt32 = 20, empty: UInt32 = 21
    static let link: UInt32 = 22, anyLink: UInt32 = 23
    static let hover: UInt32 = 24, active: UInt32 = 25, focus: UInt32 = 26, focusVisible: UInt32 = 27
    static let focusWithin: UInt32 = 28, target: UInt32 = 29, targetWithin: UInt32 = 30
    static let checked: UInt32 = 31, disabled: UInt32 = 32, enabled: UInt32 = 33, required: UInt32 = 34
    static let optional: UInt32 = 35, placeholderShown: UInt32 = 36, readOnly: UInt32 = 37
    static let readWrite: UInt32 = 38, indeterminate: UInt32 = 39, default_: UInt32 = 40, defined: UInt32 = 41
    static let lang: UInt32 = 42, dir: UInt32 = 43, pseudoElementMarker: UInt32 = 44, neverMatches: UInt32 = 45
    static let host: UInt32 = 46, hostContext: UInt32 = 47, slotted: UInt32 = 48, part: UInt32 = 49
    static let unsupported: UInt32 = 50

    @inline(__always) static func kind(_ w: UInt32) -> UInt32 { w & 0xFF }
    @inline(__always) static func payloadCount(_ w: UInt32) -> Int { Int((w >> 8) & 0xFFFF) }
    @inline(__always) static func flags(_ w: UInt32) -> UInt32 { w >> 24 }
}

/// Ancestor Bloom-key kinds.
nonisolated enum JSelKey {
    static let tag: UInt32 = 0x74, id: UInt32 = 0x69, cls: UInt32 = 0x63, lang: UInt32 = 0x6C, attribute: UInt32 = 0x61
}

/// Hash of an atom under a key kind: "the atom id mixed" (no FNV over bytes). The
/// element side computes the same function over its own tag/id/class atoms.
@inline(__always)
nonisolated func justSelectorKeyHash(_ kind: UInt32, _ atom: UInt32) -> UInt32 {
    var h = (atom &+ kind &* 0x0100_0000) &* 0x9E37_79B1
    h ^= h >> 15
    h = h &* 0x85EB_CA6B
    h ^= h >> 13
    return h
}

nonisolated struct JustSpecificity: Comparable {
    var ids: Int, classes: Int, elements: Int
    static let zero = JustSpecificity(ids: 0, classes: 0, elements: 0)
    static func < (l: JustSpecificity, r: JustSpecificity) -> Bool {
        if l.ids != r.ids { return l.ids < r.ids }
        if l.classes != r.classes { return l.classes < r.classes }
        return l.elements < r.elements
    }
}

// MARK: - Compiled program

/// A parsed, compiled selector list. Immutable after init; shared by the cache.
nonisolated final class JustSelectorProgram {
    let words: UnsafeMutablePointer<UInt32>
    let wordCount: Int
    let pool: UnsafeMutablePointer<UInt16>
    let poolCount: Int

    init(words w: [UInt32], pool p: [UInt16]) {
        wordCount = w.count; poolCount = p.count
        let wp = UnsafeMutablePointer<UInt32>.allocate(capacity: max(1, w.count))
        w.withUnsafeBufferPointer { wp.initialize(from: $0.baseAddress!, count: w.count) }
        let pp = UnsafeMutablePointer<UInt16>.allocate(capacity: max(1, p.count))
        if !p.isEmpty { p.withUnsafeBufferPointer { pp.initialize(from: $0.baseAddress!, count: p.count) } }
        words = wp; pool = pp
    }
    deinit { words.deallocate(); pool.deallocate() }

    /// Number of (valid) complex selectors.
    var count: Int { Int(words[0]) }
    /// False when some group in the list failed to parse.
    var isValid: Bool { words[1] & 1 != 0 }
    /// Valid, non-empty, and every component implemented (`@supports selector()`).
    var isSupported: Bool { isValid && count > 0 && words[1] & 2 != 0 }

    /// Pointer to complex selector `i`.
    @inline(__always) func selector(_ i: Int) -> UnsafePointer<UInt32> { UnsafePointer(words + Int(words[2 + i])) }

    @inline(__always) static func pseudoElement(_ sel: UnsafePointer<UInt32>) -> JustPseudoElement? { JustPseudoElement(rawValue: UInt8(truncatingIfNeeded: sel[1])) }
    @inline(__always) static func compoundCount(_ sel: UnsafePointer<UInt32>) -> Int { Int(sel[1] >> 16) }
    @inline(__always) static func firstCompound(_ sel: UnsafePointer<UInt32>) -> UnsafePointer<UInt32> { sel + 4 }
    @inline(__always) static func nextCompound(_ c: UnsafePointer<UInt32>) -> UnsafePointer<UInt32> { c + Int(c[0]) }
    @inline(__always) static func specificity(_ sel: UnsafePointer<UInt32>) -> JustSpecificity {
        JustSpecificity(ids: Int(sel[2]), classes: Int(sel[3] >> 16), elements: Int(sel[3] & 0xFFFF))
    }

    /// Highest specificity in the list; nil when the list has no selector.
    var maxSpecificity: JustSpecificity? {
        var best: JustSpecificity?
        for i in 0..<count {
            let s = Self.specificity(selector(i))
            if best == nil || s > best! { best = s }
        }
        return best
    }
}

// MARK: - IR (parse-time only)

nonisolated private struct SelPart { var comb: UInt32; var comps: [SelComp] }
nonisolated private struct SelCx { var parts: [SelPart]; var pe: UInt8 }
nonisolated private struct SelList { var selectors: [SelCx]; var valid: Bool }

nonisolated private indirect enum SelComp {
    case element(UInt32), className(UInt32), id(UInt32)
    case attribute(name: UInt32, op: UInt32, value: [UInt16]?, valueAtom: UInt32, cs: UInt32)
    case matchesAny([SelCx]), whereList([SelCx]), not([SelCx]), has([SelCx])
    case universal
    case simple(UInt32)                       // argument-less pseudo-class (JSelOp kind), neverMatches
    case nthChild(Int32, Int32, [SelCx]?), nthLastChild(Int32, Int32, [SelCx]?)
    case nthOfType(Int32, Int32), nthLastOfType(Int32, Int32)
    case lang([[UInt16]], primary: UInt32)
    case dir(rtl: Bool)
    case pseudoElementMarker(JustPseudoElement)
    case host([SelCx]?), hostContext([SelCx]), slotted([SelCx]), part([UInt32])
    case unsupported
}

// MARK: - Parser tables

nonisolated private let selLegacyPseudoElements: [String: JustPseudoElement] =
    ["before": .before, "after": .after, "first-line": .firstLine, "first-letter": .firstLetter]

nonisolated private let selSimplePseudo: [String: UInt32] = [
    "root": JSelOp.root, "scope": JSelOp.scope,
    "first-child": JSelOp.firstChild, "last-child": JSelOp.lastChild, "only-child": JSelOp.onlyChild,
    "first-of-type": JSelOp.firstOfType, "last-of-type": JSelOp.lastOfType, "only-of-type": JSelOp.onlyOfType,
    "empty": JSelOp.empty, "link": JSelOp.link, "any-link": JSelOp.anyLink,
    "visited": JSelOp.neverMatches, "local-link": JSelOp.neverMatches,   // :visited never matches (privacy)
    "hover": JSelOp.hover, "active": JSelOp.active, "focus": JSelOp.focus, "focus-visible": JSelOp.focusVisible,
    "focus-within": JSelOp.focusWithin, "target": JSelOp.target, "target-within": JSelOp.targetWithin,
    "checked": JSelOp.checked, "disabled": JSelOp.disabled, "enabled": JSelOp.enabled,
    "required": JSelOp.required, "optional": JSelOp.optional, "placeholder-shown": JSelOp.placeholderShown,
    "read-only": JSelOp.readOnly, "read-write": JSelOp.readWrite, "indeterminate": JSelOp.indeterminate,
    "default": JSelOp.default_, "defined": JSelOp.defined,
]


// MARK: - Parser

nonisolated struct JustSelectorParser<S: JustSelectorAtomSink> {
    private var s: [UInt32] = []          // input as code points
    private var sink: S

    private init(sink: S) { self.sink = sink }

    // MARK: Entry points

    /// Parse UTF-16 code units (a JS string). `atoms` interns names as it goes.
    static func parse(_ units: UnsafeBufferPointer<UInt16>, atoms: inout S) -> JustSelectorProgram {
        var cps: [UInt32] = []; cps.reserveCapacity(units.count)
        var i = 0
        while i < units.count {
            let u = UInt32(units[i]); i += 1
            if u >= 0xD800, u < 0xDC00, i < units.count, units[i] >= 0xDC00, units[i] < 0xE000 {
                cps.append(0x10000 + ((u - 0xD800) << 10) + (UInt32(units[i]) - 0xDC00)); i += 1
            } else { cps.append(u) }
        }
        return run(cps, &atoms)
    }

    /// Parse Latin-1 / ASCII bytes (an 8-bit JS string).
    static func parse(latin1 bytes: UnsafeBufferPointer<UInt8>, atoms: inout S) -> JustSelectorProgram {
        run(bytes.map { UInt32($0) }, &atoms)
    }

    static func parse(_ string: String, atoms: inout S) -> JustSelectorProgram {
        Array(string.utf16).withUnsafeBufferPointer { parse($0, atoms: &atoms) }
    }

    private static func run(_ cps: [UInt32], _ atoms: inout S) -> JustSelectorProgram {
        var p = JustSelectorParser(sink: atoms)
        p.s = cps
        let list = p.parseList(0, cps.count, allowLeading: false)
        var pool: [UInt16] = []
        let words = JustSelectorParser.encodeList(list, &pool)
        atoms = p.sink
        return JustSelectorProgram(words: words, pool: pool)
    }

    // MARK: Characters

    @inline(__always) private static func isWS(_ c: UInt32) -> Bool { c == 0x20 || c == 9 || c == 10 || c == 12 || c == 13 }
    @inline(__always) private static func isHex(_ c: UInt32) -> Bool { (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) }
    @inline(__always) private static func isIdent(_ c: UInt32) -> Bool {
        (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 0x5F || c == 0x2D || c >= 0x80
    }

    private static func units(_ cps: [UInt32], lower: Bool) -> [UInt16] {
        var out: [UInt16] = []; out.reserveCapacity(cps.count)
        for var c in cps {
            if lower, c >= 65, c <= 90 { c |= 0x20 }
            if c >= 0x10000 { let v = c - 0x10000; out.append(UInt16(0xD800 + (v >> 10))); out.append(UInt16(0xDC00 + (v & 0x3FF))) }
            else { out.append(UInt16(truncatingIfNeeded: c)) }
        }
        return out
    }
    private mutating func intern(_ cps: [UInt32], lower: Bool) -> UInt32 {
        Self.units(cps, lower: lower).withUnsafeBufferPointer { sink.atom($0) }
    }
    private mutating func intern(units u: [UInt16]) -> UInt32 { u.withUnsafeBufferPointer { sink.atom($0) } }
    private func string(_ a: Int, _ b: Int) -> String { String(decoding: Self.units(Array(s[a..<b]), lower: false), as: UTF16.self) }

    @discardableResult private func skipWS(_ i: inout Int, _ end: Int) -> Bool {
        let st = i
        while i < end, Self.isWS(s[i]) { i += 1 }
        return i > st
    }

    /// One escape; `i` points after the backslash. `\3130 ` -> U+3130, `\:` -> ':'. nil at end of input.
    private func consumeEscape(_ i: inout Int, _ end: Int) -> UInt32? {
        guard i < end else { return nil }
        let c = s[i]
        if Self.isHex(c) {
            var v: UInt32 = 0, n = 0
            while i < end, n < 6, Self.isHex(s[i]) {
                let d = s[i]
                v = v * 16 + (d <= 57 ? d - 48 : (d | 0x20) - 87)
                n += 1; i += 1
            }
            if i < end, Self.isWS(s[i]) { i += 1 }     // a single trailing whitespace terminates the escape
            if v == 0 || v > 0x10FFFF || (v >= 0xD800 && v < 0xE000) { return 0xFFFD }
            return v
        }
        i += 1
        return c
    }

    private func consumeIdent(_ i: inout Int, _ end: Int) -> [UInt32]? {
        var out: [UInt32] = []
        while i < end {
            let c = s[i]
            if c == 0x5C { i += 1; if let e = consumeEscape(&i, end) { out.append(e) }; continue }
            if Self.isIdent(c) { out.append(c); i += 1; continue }
            break
        }
        return out.isEmpty ? nil : out
    }

    private func skipTo(_ i: inout Int, _ end: Int, _ ch: UInt32) { while i < end, s[i] != ch { i += 1 } }

    // MARK: Lists

    /// Top-level comma split over [a, b): escapes, quotes, () and [] respected.
    /// Unlike JeffJS a trailing empty segment ("a,") is kept so it invalidates the list.
    private func splitTopLevel(_ a: Int, _ b: Int, sep: UInt32) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        var start = a, paren = 0, bracket = 0
        var quote: UInt32 = 0, escaped = false
        var i = a
        while i < b {
            let c = s[i]
            if escaped { escaped = false; i += 1; continue }
            if c == 0x5C { escaped = true; i += 1; continue }
            if quote != 0 { if c == quote { quote = 0 }; i += 1; continue }
            if c == 0x22 || c == 0x27 { quote = c; i += 1; continue }
            if c == 0x28 { paren += 1 }
            if c == 0x29 { paren = max(0, paren - 1) }
            if c == 0x5B { bracket += 1 }
            if c == 0x5D { bracket = max(0, bracket - 1) }
            if c == sep, paren == 0, bracket == 0 { out.append((start, i)); start = i + 1 }
            i += 1
        }
        if b > a { out.append((start, b)) }
        return out
    }

    private mutating func parseList(_ a: Int, _ b: Int, allowLeading: Bool) -> SelList {
        let groups = splitTopLevel(a, b, sep: 0x2C)
        var sels: [SelCx] = []
        var valid = !groups.isEmpty
        for (ga, gb) in groups {
            var ok = true
            if let c = parseComplex(ga, gb, allowLeading: allowLeading, &ok), ok { sels.append(c) } else { valid = false }
        }
        if sels.isEmpty { valid = false }
        return SelList(selectors: sels, valid: valid)
    }

    private mutating func parseComplex(_ a0: Int, _ b0: Int, allowLeading: Bool, _ valid: inout Bool) -> SelCx? {
        var a = a0, b = b0
        while a < b, Self.isWS(s[a]) { a += 1 }
        while b > a, Self.isWS(s[b - 1]) { b -= 1 }
        guard a < b else { valid = false; return nil }

        var parts: [SelPart] = []
        var cur: UInt32 = 0           // pending combinator
        var i = a
        var hasPrev = false
        while i < b {
            let ws = skipWS(&i, b)
            if ws, hasPrev, cur == 0 { cur = JSelCombinator.descendant }
            guard i < b else { break }
            var comb: UInt32 = 0
            switch s[i] { case 0x3E: comb = JSelCombinator.child; case 0x2B: comb = JSelCombinator.adjacent; case 0x7E: comb = JSelCombinator.general; default: break }
            if comb != 0 {
                i += 1
                if cur != 0, cur != JSelCombinator.descendant, hasPrev { valid = false }   // "a > > b"
                if !hasPrev, !allowLeading { valid = false }                                   // leading combinator: :has() only
                cur = comb
                skipWS(&i, b)
                continue
            }
            guard let comps = parseCompound(&i, b, &valid) else { valid = false; break }
            parts.append(SelPart(comb: cur, comps: comps))
            cur = 0
            hasPrev = true
        }
        if cur != 0, cur != JSelCombinator.descendant { valid = false }    // dangling combinator
        guard !parts.isEmpty else { valid = false; return nil }

        var pe: UInt8 = 0
        var last = parts[parts.count - 1].comps
        var changed = false
        last = last.filter { c in
            switch c {
            case .pseudoElementMarker(let p): pe = p.rawValue; changed = true; return false
            case .slotted: pe = JustPseudoElement.slotted.rawValue; changed = true; return true
            case .part: pe = JustPseudoElement.part.rawValue; changed = true; return true
            default: return true
            }
        }
        if changed { parts[parts.count - 1].comps = last }
        return SelCx(parts: parts, pe: pe)
    }

    private mutating func parseCompound(_ i: inout Int, _ end: Int, _ valid: inout Bool) -> [SelComp]? {
        var comps: [SelComp] = []
        let start = i
        if i < end, let t = parseType(&i, end) { comps.append(t) }
        loop: while i < end {
            let c = s[i]
            if Self.isWS(c) || c == 0x3E || c == 0x2B || c == 0x7E || c == 0x2C || c == 0x29 { break }
            switch c {
            case 0x2E:   // .
                i += 1
                if let n = consumeIdent(&i, end) { comps.append(.className(intern(n, lower: false))) } else { valid = false; break loop }
            case 0x23:   // #
                i += 1
                if let n = consumeIdent(&i, end) { comps.append(.id(intern(n, lower: false))) } else { valid = false; break loop }
            case 0x5B:   // [
                if let at = parseAttribute(&i, end, &valid) { comps.append(at) } else { valid = false; break loop }
            case 0x3A:   // :
                if let p = parsePseudo(&i, end, &valid) { comps.append(p) } else { valid = false; break loop }
            default:
                valid = false; i += 1; break loop
            }
        }
        if comps.isEmpty && i == start { return nil }
        return comps
    }

    private func isNsBar(_ at: Int, _ end: Int) -> Bool {
        at < end && s[at] == 0x7C && !(at + 1 < end && s[at + 1] == 0x3D)
    }

    /// `div`, `*`, `*|div`, `|div`; a real namespace prefix can never match (unsupported).
    private mutating func parseType(_ i: inout Int, _ end: Int) -> SelComp? {
        guard i < end else { return nil }
        func afterBar(_ p: inout JustSelectorParser, _ i: inout Int) -> SelComp {
            if i < end, p.s[i] == 0x2A { i += 1; return .universal }
            if let n = p.consumeIdent(&i, end) { return .element(p.intern(n, lower: true)) }
            return .universal
        }
        if isNsBar(i, end) { i += 1; return afterBar(&self, &i) }
        if s[i] == 0x2A {
            i += 1
            if isNsBar(i, end) { i += 1; return afterBar(&self, &i) }
            return .universal
        }
        let save = i
        guard let name = consumeIdent(&i, end) else { i = save; return nil }
        if isNsBar(i, end) {
            i += 1
            if i < end, s[i] == 0x2A { i += 1; return .unsupported }
            guard consumeIdent(&i, end) != nil else { return .unsupported }
            return .unsupported
        }
        return .element(intern(name, lower: true))
    }

    private mutating func parseAttribute(_ i: inout Int, _ end: Int, _ valid: inout Bool) -> SelComp? {
        guard i < end, s[i] == 0x5B else { return nil }
        i += 1
        skipWS(&i, end)
        if i < end, s[i] == 0x7C, !(i + 1 < end && s[i + 1] == 0x3D) { i += 1 }
        else if i < end, s[i] == 0x2A, i + 1 < end, s[i + 1] == 0x7C { i += 2 }

        func recover(_ p: JustSelectorParser, _ i: inout Int) {
            p.skipTo(&i, end, 0x5D); if i < end, p.s[i] == 0x5D { i += 1 }
        }
        guard let nm = consumeIdent(&i, end) else { recover(self, &i); valid = false; return nil }
        let name = intern(nm, lower: true)
        skipWS(&i, end)
        var op = JSelAttrOp.exists, cs = JSelAttrOp.csAuto
        var value: [UInt16]?, valueAtom: UInt32 = 0

        if i < end, s[i] != 0x5D {
            guard let o = parseAttrOp(&i, end) else { recover(self, &i); valid = false; return nil }
            op = o
            skipWS(&i, end)
            value = parseAttrValue(&i, end)
            if value == nil { valid = false }
            skipWS(&i, end)
            if let f = consumeIdent(&i, end) {
                if f.count == 1, f[0] | 0x20 == 0x69 { cs = JSelAttrOp.csInsensitive }
                else if f.count == 1, f[0] | 0x20 == 0x73 { cs = JSelAttrOp.csSensitive }
                else { valid = false }
            }
            skipWS(&i, end)
        }
        if i < end, s[i] == 0x5D { i += 1 } else { recover(self, &i); valid = false }
        if op == JSelAttrOp.equals, let v = value { valueAtom = intern(units: v) }
        return .attribute(name: name, op: value == nil && op != JSelAttrOp.exists ? JSelAttrOp.exists : op, value: value, valueAtom: valueAtom, cs: cs)
    }

    private func parseAttrOp(_ i: inout Int, _ end: Int) -> UInt32? {
        guard i < end else { return nil }
        if s[i] == 0x3D { i += 1; return JSelAttrOp.equals }
        guard i + 1 < end, s[i + 1] == 0x3D else { return nil }
        let o: UInt32
        switch s[i] {
        case 0x7E: o = JSelAttrOp.containsWord
        case 0x7C: o = JSelAttrOp.startsWithOrDash
        case 0x5E: o = JSelAttrOp.prefix
        case 0x24: o = JSelAttrOp.suffix
        case 0x2A: o = JSelAttrOp.substring
        default: return nil
        }
        i += 2
        return o
    }

    private func parseAttrValue(_ i: inout Int, _ end: Int) -> [UInt16]? {
        guard i < end else { return nil }
        if s[i] == 0x22 || s[i] == 0x27 {
            let q = s[i]; i += 1
            var out: [UInt32] = []
            while i < end, s[i] != q {
                if s[i] == 0x5C, i + 1 < end { i += 1; if let e = consumeEscape(&i, end) { out.append(e) }; continue }
                out.append(s[i]); i += 1
            }
            if i < end, s[i] == q { i += 1 }
            return Self.units(out, lower: false)
        }
        return consumeIdent(&i, end).map { Self.units($0, lower: false) }
    }

    /// Content range of a parenthesized group; `i` at '('. Unterminated: to the end (nil when empty).
    private func parenContent(_ i: inout Int, _ end: Int) -> (Int, Int)? {
        guard i < end, s[i] == 0x28 else { return nil }
        i += 1
        let start = i
        var depth = 1
        var quote: UInt32 = 0
        while i < end {
            let c = s[i]
            if quote != 0 { if c == quote { quote = 0 }; i += 1; continue }
            if c == 0x22 || c == 0x27 { quote = c; i += 1; continue }
            if c == 0x5C, i + 1 < end { i += 2; continue }
            if c == 0x28 { depth += 1 }
            if c == 0x29 { depth -= 1; if depth == 0 { let e = i; i += 1; return (start, e) } }
            i += 1
        }
        return end > start ? (start, end) : nil
    }

    private func trim(_ r: (Int, Int)) -> (Int, Int) {
        var (a, b) = r
        while a < b, Self.isWS(s[a]) { a += 1 }
        while b > a, Self.isWS(s[b - 1]) { b -= 1 }
        return (a, b)
    }

    private func unquote(_ a: Int, _ b: Int) -> (Int, Int) {
        if b - a >= 2, s[a] == 0x22 || s[a] == 0x27, s[a] == s[b - 1] { return (a + 1, b - 1) }
        return (a, b)
    }

    private func asciiLower(_ str: String) -> String {
        String(String.UnicodeScalarView(str.unicodeScalars.map { $0.value >= 65 && $0.value <= 90 ? Unicode.Scalar($0.value | 0x20)! : $0 }))
    }

    /// Argument list of ::slotted / :host(...) / :host-context(...): compounds only.
    private mutating func compoundList(_ r: (Int, Int)) -> [SelCx]? {
        let t = trim(r)
        let l = parseList(t.0, t.1, allowLeading: false)
        guard l.valid, !l.selectors.isEmpty, l.selectors.allSatisfy({ $0.parts.count == 1 && $0.pe == 0 }) else { return nil }
        return l.selectors
    }

    private mutating func parsePseudo(_ i: inout Int, _ end: Int, _ valid: inout Bool) -> SelComp? {
        guard i < end, s[i] == 0x3A else { return nil }
        i += 1

        if i < end, s[i] == 0x3A {          // pseudo-element
            i += 1
            let nm = consumeIdent(&i, end).map { asciiLower(String(decoding: Self.units($0, lower: false), as: UTF16.self)) }
            var arg: (Int, Int)?
            if i < end, s[i] == 0x28 { arg = parenContent(&i, end) }
            guard let name = nm else { valid = false; return nil }
            if name == "slotted", let a = arg {
                guard let l = compoundList(a) else { valid = false; return .unsupported }
                return .slotted(l)
            }
            if name == "part", let a = arg {
                var names: [UInt32] = []
                var p = a.0
                while p < a.1 {
                    skipWS(&p, a.1)
                    let st = p
                    while p < a.1, !Self.isWS(s[p]) { p += 1 }
                    if p > st { names.append(intern(Array(s[st..<p]), lower: false)) }
                }
                guard !names.isEmpty else { valid = false; return .unsupported }
                return .part(names)
            }
            if let pe = JustPseudoElement.named(name) { return .pseudoElementMarker(pe) }
            return .unsupported
        }

        guard let nmc = consumeIdent(&i, end) else { valid = false; return nil }
        let name = asciiLower(String(decoding: Self.units(nmc, lower: false), as: UTF16.self))
        let hasParen = i < end && s[i] == 0x28

        if !hasParen, let legacy = selLegacyPseudoElements[name] { return .pseudoElementMarker(legacy) }
        if let k = selSimplePseudo[name] { return k == JSelOp.neverMatches ? .simple(k) : .simple(k) }
        if name == "host", !hasParen { return .host(nil) }

        guard hasParen else { return .unsupported }       // unknown pseudo-class: must not be dropped silently
        guard let a = parenContent(&i, end) else { valid = false; return .unsupported }
        let (ta, tb) = trim(a)

        switch name {
        case "not":
            let l = parseList(ta, tb, allowLeading: false)
            guard !l.selectors.isEmpty else { valid = false; return .unsupported }
            if !l.valid { valid = false }
            return .not(l.selectors)
        case "is", "matches", "-webkit-any", "-moz-any":
            let l = parseList(ta, tb, allowLeading: false)       // forgiving: an unparseable list never matches
            return l.selectors.isEmpty ? .simple(JSelOp.neverMatches) : .matchesAny(l.selectors)
        case "where":
            let l = parseList(ta, tb, allowLeading: false)
            return l.selectors.isEmpty ? .simple(JSelOp.neverMatches) : .whereList(l.selectors)
        case "has":
            let l = parseList(ta, tb, allowLeading: true)
            guard !l.selectors.isEmpty else { valid = false; return .unsupported }
            if !l.valid { valid = false }
            return .has(l.selectors)
        case "nth-child", "nth-last-child":
            let (n, of) = parseNthWithOf(ta, tb, &valid)
            return name == "nth-child" ? .nthChild(n.0, n.1, of) : .nthLastChild(n.0, n.1, of)
        case "nth-of-type":
            let n = nth(string(ta, tb), &valid); return .nthOfType(n.0, n.1)
        case "nth-last-of-type":
            let n = nth(string(ta, tb), &valid); return .nthLastOfType(n.0, n.1)
        case "lang":
            var ranges: [[UInt16]] = []
            for seg in splitTopLevel(ta, tb, sep: 0x2C) {
                let t = trim(seg)
                let u = unquote(t.0, t.1)
                let r = Self.units(Array(s[u.0..<u.1]), lower: true)
                if !r.isEmpty { ranges.append(r) }
            }
            guard !ranges.isEmpty else { valid = false; return .unsupported }
            // Primary subtag key (extended filtering compares it exactly unless `*`).
            func primary(_ r: [UInt16]) -> ArraySlice<UInt16> { r.firstIndex(of: 0x2D).map { r[..<$0] } ?? r[...] }
            let p0 = primary(ranges[0])
            var key: UInt32 = 0
            if p0 != [0x2A], ranges.allSatisfy({ primary($0) == p0 }) { key = intern(units: Array(p0)) }
            return .lang(ranges, primary: key)
        case "host", "host-context":
            guard let l = compoundList(a) else { valid = false; return .unsupported }
            return name == "host" ? .host(l) : .hostContext(l)
        case "dir":
            let u = unquote(ta, tb)
            let d = asciiLower(string(u.0, u.1))
            guard d == "ltr" || d == "rtl" else { return .simple(JSelOp.neverMatches) }
            return .dir(rtl: d == "rtl")
        default:
            return .unsupported
        }
    }

    private func nth(_ raw: String, _ valid: inout Bool) -> (Int32, Int32) {
        if let v = parseNth(raw) { return v }
        valid = false
        return (0, 0)
    }

    /// `2n+1 of .highlight` -> an+b and the optional selector list.
    private mutating func parseNthWithOf(_ a: Int, _ b: Int, _ valid: inout Bool) -> ((Int32, Int32), [SelCx]?) {
        var depth = 0, split: Int?
        var i = a
        while i < b {
            let c = s[i]
            if c == 0x28 || c == 0x5B { depth += 1 }
            if c == 0x29 || c == 0x5D { depth = max(0, depth - 1) }
            if depth == 0, i + 2 < b, c | 0x20 == 0x6F, s[i + 1] | 0x20 == 0x66,
               Self.isWS(s[i + 2]), i > a, Self.isWS(s[i - 1]) { split = i; break }
            i += 1
        }
        guard let sp = split else { return (nth(string(a, b), &valid), nil) }
        let t = trim((sp + 2, b))
        let l = parseList(t.0, t.1, allowLeading: false)
        if !l.valid || l.selectors.isEmpty { valid = false }
        return (nth(string(a, sp), &valid), l.selectors.isEmpty ? nil : l.selectors)
    }

    /// `an+b`: "2n+1", "odd", "even", "3", "-n+2". nil when the text is not An+B (the selector is invalid).
    private func parseNth(_ raw: String) -> (Int32, Int32)? {
        let str = asciiLower(raw).trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\u{0C}"))
        if str == "odd" { return (2, 1) }
        if str == "even" { return (2, 0) }
        func clamp(_ v: Int) -> Int32 { Int32(clamping: v) }
        func digits(_ x: Substring) -> Bool { !x.isEmpty && x.allSatisfy { $0 >= "0" && $0 <= "9" } }
        func signed(_ x: Substring) -> Int? {
            var y = x
            var neg = false
            if y.first == "+" || y.first == "-" { neg = y.first == "-"; y = y.dropFirst() }
            guard digits(y) else { return nil }
            let v = Int(y) ?? Int(Int32.max)
            return neg ? -v : v
        }
        if let n = str.firstIndex(of: "n") {
            let aPart = str[str.startIndex..<n]
            let a: Int
            if aPart.isEmpty || aPart == "+" { a = 1 } else if aPart == "-" { a = -1 } else if let v = signed(aPart) { a = v } else { return nil }
            let after = str[str.index(after: n)...].filter { $0 != " " && $0 != "\t" && $0 != "\n" }
            if after.isEmpty { return (clamp(a), 0) }
            guard after.first == "+" || after.first == "-", let b = signed(Substring(after)) else { return nil }
            return (clamp(a), clamp(b))
        }
        if let b = signed(Substring(str)) { return (0, clamp(b)) }
        return nil
    }
}

// MARK: - Specificity, support, keys (on the IR)

nonisolated private enum SelAnalysis {
    static func specificity(_ cx: SelCx) -> (Int, Int, Int) {
        var ids = 0, cls = 0, el = 0
        for p in cx.parts { for c in p.comps { add(c, &ids, &cls, &el) } }
        if cx.pe != 0 { el += 1 }
        return (ids, cls, el)
    }
    static func most(_ l: [SelCx]) -> (Int, Int, Int) {
        var best = (0, 0, 0)
        for s in l {
            let v = specificity(s)
            if v.0 != best.0 ? v.0 > best.0 : (v.1 != best.1 ? v.1 > best.1 : v.2 > best.2) { best = v }
        }
        return best
    }
    private static func addList(_ l: [SelCx], _ i: inout Int, _ c: inout Int, _ e: inout Int) {
        let v = most(l); i += v.0; c += v.1; e += v.2
    }
    static func add(_ comp: SelComp, _ ids: inout Int, _ cls: inout Int, _ el: inout Int) {
        switch comp {
        case .id: ids += 1
        case .className, .attribute, .dir, .lang, .nthOfType, .nthLastOfType: cls += 1
        case .simple(let k):
            if k == JSelOp.neverMatches { cls += 1 } else { cls += 1 }    // pseudo-classes (and :visited / unknown) are (0,1,0)
        case .not(let l), .matchesAny(let l): addList(l, &ids, &cls, &el)
        case .has(let l): addList(l, &ids, &cls, &el)
        case .nthChild(_, _, let of), .nthLastChild(_, _, let of):
            cls += 1; if let of { addList(of, &ids, &cls, &el) }
        case .whereList: break
        case .host(let a): cls += 1; if let a { addList(a, &ids, &cls, &el) }
        case .hostContext(let a): cls += 1; addList(a, &ids, &cls, &el)
        case .slotted(let a): addList(a, &ids, &cls, &el)
        case .part: break
        case .element, .pseudoElementMarker: el += 1
        case .universal: break
        case .unsupported: cls += 1
        }
    }

    static func supported(_ cx: SelCx) -> Bool { cx.parts.allSatisfy { $0.comps.allSatisfy(supported) } }
    static func supported(_ c: SelComp) -> Bool {
        switch c {
        case .unsupported: return false
        case .not(let l), .matchesAny(let l), .whereList(let l), .has(let l): return l.allSatisfy(supported)
        case .nthChild(_, _, let of), .nthLastChild(_, _, let of): return of?.allSatisfy(supported) ?? true
        default: return true
        }
    }

    /// Hashes of what an element must carry to match this compound.
    static func keys(_ comps: [SelComp]) -> [UInt32] {
        var out: [UInt32] = []
        for c in comps {
            switch c {
            case .element(let a): out.append(justSelectorKeyHash(JSelKey.tag, a))
            case .id(let a): out.append(justSelectorKeyHash(JSelKey.id, a))
            case .className(let a): out.append(justSelectorKeyHash(JSelKey.cls, a))
            case .lang(_, let p): if p != 0 { out.append(justSelectorKeyHash(JSelKey.lang, p)) }
            case .matchesAny(let alts), .whereList(let alts):
                var common: Set<UInt32>?
                for a in alts {
                    let k = Set(a.parts.last.map { keys($0.comps) } ?? [])
                    common = common.map { $0.intersection(k) } ?? k
                    if common?.isEmpty == true { break }
                }
                if let common { out.append(contentsOf: common.sorted()) }
            default: break
            }
        }
        return out
    }
}

// MARK: - Encoding

nonisolated extension JustSelectorParser {
    fileprivate static func sat(_ v: Int, _ m: UInt32) -> UInt32 { UInt64(v) > UInt64(m) ? m : UInt32(v) }

    fileprivate static func encodeList(_ l: SelList, _ pool: inout [UInt16]) -> [UInt32] {
        var body: [UInt32] = []
        var offsets: [UInt32] = []
        var supported = true
        let header = 2 + l.selectors.count
        for cx in l.selectors {
            offsets.append(UInt32(header + body.count))
            if !SelAnalysis.supported(cx) { supported = false }
            body.append(contentsOf: encodeComplex(cx, &pool))
        }
        var out: [UInt32] = [UInt32(l.selectors.count), (l.valid ? 1 : 0) | (supported ? 2 : 0)]
        out.append(contentsOf: offsets)
        out.append(contentsOf: body)
        return out
    }

    fileprivate static func encodeComplex(_ cx: SelCx, _ pool: inout [UInt16]) -> [UInt32] {
        let spec = SelAnalysis.specificity(cx)
        var out: [UInt32] = [0, UInt32(cx.pe) | (SelAnalysis.supported(cx) ? 0x100 : 0) | UInt32(cx.parts.count) << 16,
                             sat(spec.0, 0xFFFF_FFFF), sat(spec.1, 0xFFFF) << 16 | sat(spec.2, 0xFFFF)]
        // pureDescendantPrefix: pure[i] = every combinator of parts[1..<i] is descendant
        var pure = [Bool](repeating: true, count: cx.parts.count)
        var all = true
        for i in 0..<cx.parts.count {
            pure[i] = all
            if i >= 1, cx.parts[i].comb != 0, cx.parts[i].comb != JSelCombinator.descendant { all = false }
        }
        for i in stride(from: cx.parts.count - 1, through: 0, by: -1) {
            let p = cx.parts[i]
            let comb: UInt32 = i == 0 ? p.comb : (p.comb == 0 ? JSelCombinator.descendant : p.comb)
            out.append(contentsOf: encodeCompound(p.comps, comb: comb, pure: pure[i], &pool))
        }
        out[0] = UInt32(out.count)
        return out
    }

    fileprivate static func encodeCompound(_ comps: [SelComp], comb: UInt32, pure: Bool, _ pool: inout [UInt16]) -> [UInt32] {
        var ops: [UInt32] = []
        var n: UInt32 = 0
        for c in comps { if encodeOp(c, &ops, &pool) { n += 1 } }
        let keys = SelAnalysis.keys(comps)
        var out: [UInt32] = [0, comb | (pure ? 0x100 : 0) | UInt32(keys.count) << 16, n]
        out.append(contentsOf: keys)
        out.append(contentsOf: ops)
        out[0] = UInt32(out.count)
        return out
    }

    private static func head(_ kind: UInt32, _ payload: Int, flags: UInt32 = 0) -> UInt32 { kind | UInt32(payload) << 8 | flags << 24 }

    private static func block(_ l: [SelCx], _ pool: inout [UInt16]) -> [UInt32] {
        encodeList(SelList(selectors: l, valid: true), &pool)
    }

    private static func poolAdd(_ u: [UInt16], _ pool: inout [UInt16]) -> (UInt32, UInt32) {
        let off = pool.count
        pool.append(contentsOf: u)
        return (UInt32(off), UInt32(u.count))
    }

    /// :has() argument with the explicit leading `:scope` compound (the matcher runs it like any selector).
    private static func anchored(_ l: [SelCx]) -> [SelCx] {
        l.map { rel in
            var parts = [SelPart(comb: 0, comps: [.simple(JSelOp.scope)])]
            for (i, p) in rel.parts.enumerated() {
                parts.append(i == 0 ? SelPart(comb: p.comb == 0 ? JSelCombinator.descendant : p.comb, comps: p.comps) : p)
            }
            return SelCx(parts: parts, pe: rel.pe)
        }
    }

    /// Appends the op; false when it emits nothing (universal).
    private static func encodeOp(_ c: SelComp, _ o: inout [UInt32], _ pool: inout [UInt16]) -> Bool {
        switch c {
        case .universal: return false
        case .element(let a): o += [head(JSelOp.tag, 1), a]
        case .id(let a): o += [head(JSelOp.id, 1), a]
        case .className(let a): o += [head(JSelOp.cls, 1), a]
        case .attribute(let name, let op, let value, let va, let cs):
            let (off, len) = poolAdd(value ?? [], &pool)
            o += [head(JSelOp.attribute, 4, flags: op | cs << 4), name, va, off, len]
        case .matchesAny(let l): let b = block(l, &pool); o += [head(JSelOp.matchesAny, b.count)] + b
        case .whereList(let l): let b = block(l, &pool); o += [head(JSelOp.where_, b.count)] + b
        case .not(let l): let b = block(l, &pool); o += [head(JSelOp.not, b.count)] + b
        case .has(let l): let b = block(anchored(l), &pool); o += [head(JSelOp.has, b.count)] + b
        case .simple(let k): o.append(head(k, 0))
        case .nthChild(let a, let b, let of), .nthLastChild(let a, let b, let of):
            var kind = JSelOp.nthChild
            if case .nthLastChild = c { kind = JSelOp.nthLastChild }
            let ob = of.map { block($0, &pool) } ?? []
            o += [head(kind, 3 + ob.count), UInt32(bitPattern: a), UInt32(bitPattern: b), UInt32(ob.count)] + ob
        case .nthOfType(let a, let b): o += [head(JSelOp.nthOfType, 2), UInt32(bitPattern: a), UInt32(bitPattern: b)]
        case .nthLastOfType(let a, let b): o += [head(JSelOp.nthLastOfType, 2), UInt32(bitPattern: a), UInt32(bitPattern: b)]
        case .lang(let ranges, let primary):
            var pl: [UInt32] = [UInt32(ranges.count)]
            for r in ranges { let (off, len) = poolAdd(r, &pool); pl += [off, len] }
            pl.append(primary)
            o += [head(JSelOp.lang, pl.count)] + pl
        case .dir(let rtl): o.append(head(JSelOp.dir, 0, flags: rtl ? 1 : 0))
        case .pseudoElementMarker(let pe): o.append(head(JSelOp.pseudoElementMarker, 0, flags: UInt32(pe.rawValue)))
        case .host(let l):
            if let l { let b = block(l, &pool); o += [head(JSelOp.host, b.count, flags: 1)] + b } else { o.append(head(JSelOp.host, 0)) }
        case .hostContext(let l): let b = block(l, &pool); o += [head(JSelOp.hostContext, b.count)] + b
        case .slotted(let l): let b = block(l, &pool); o += [head(JSelOp.slotted, b.count)] + b
        case .part(let names): o += [head(JSelOp.part, names.count)] + names
        case .unsupported: o.append(head(JSelOp.unsupported, 0))
        }
        return true
    }
}

// MARK: - Compile cache

/// Selector-string -> compiled program, per realm. Bounded (approximate LRU, JeffJS
/// CSSQueryPlan's policy: drop the least recently used quarter when full). Keyed by
/// the string's code units (hash + verify), never by an atom, so one-off selectors
/// do not pin atoms. Not thread-safe: one per runtime.
nonisolated final class JustSelectorCache {
    private struct Entry { var key: [UInt16]; var program: JustSelectorProgram; var used: UInt64 }
    private var map: [UInt64: Entry] = [:]
    private var clock: UInt64 = 0
    let capacity: Int
    private(set) var hits = 0, misses = 0

    init(capacity: Int = 256) { self.capacity = max(4, capacity) }

    var count: Int { map.count }
    func removeAll() { map.removeAll() }

    @inline(__always)
    private static func hash(_ u: UnsafeBufferPointer<UInt16>) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for x in u { h = (h ^ UInt64(x)) &* 0x0000_0100_0000_01B3 }
        return h ^ UInt64(u.count)
    }

    /// The compiled list for `units`, parsing (and interning atoms through `atoms`) on a miss.
    func program<S: JustSelectorAtomSink>(for units: UnsafeBufferPointer<UInt16>, atoms: inout S) -> JustSelectorProgram {
        clock += 1
        let h = Self.hash(units)
        if var e = map[h], e.key.count == units.count, e.key.elementsEqual(units) {
            e.used = clock; map[h] = e; hits += 1
            return e.program
        }
        misses += 1
        let p = JustSelectorParser<S>.parse(units, atoms: &atoms)
        if map.count >= capacity {
            let victims = map.sorted { $0.value.used < $1.value.used }.prefix(capacity / 4).map(\.key)
            for k in victims { map.removeValue(forKey: k) }
        }
        map[h] = Entry(key: Array(units), program: p, used: clock)
        return p
    }

    func program<S: JustSelectorAtomSink>(for string: String, atoms: inout S) -> JustSelectorProgram {
        var a = atoms
        let r = Array(string.utf16).withUnsafeBufferPointer { program(for: $0, atoms: &a) }
        atoms = a
        return r
    }
}

// MARK: - Debug dump

nonisolated extension JustSelectorProgram {
    /// Human-readable form for tests: "div.a > p:not(.b)". Subject-last, as written.
    func dump(name: (UInt32) -> String) -> String {
        var parts: [String] = []
        for i in 0..<count { parts.append(Self.dumpComplex(selector(i), words, pool, name)) }
        return parts.joined(separator: ", ")
    }

    private static func dumpBlock(_ b: UnsafePointer<UInt32>, _ w: UnsafeMutablePointer<UInt32>, _ pool: UnsafeMutablePointer<UInt16>, _ name: (UInt32) -> String) -> String {
        (0..<Int(b[0])).map { dumpComplex(b + Int(b[2 + $0]), w, pool, name) }.joined(separator: ", ")
    }

    private static func dumpComplex(_ sel: UnsafePointer<UInt32>, _ w: UnsafeMutablePointer<UInt32>, _ pool: UnsafeMutablePointer<UInt16>, _ name: (UInt32) -> String) -> String {
        var comps: [(String, UInt32)] = []
        var c = firstCompound(sel)
        for _ in 0..<compoundCount(sel) {
            comps.append((dumpCompound(c, pool, name), c[1] & 0xFF))
            c = nextCompound(c)
        }
        var s = ""
        for (i, (txt, _)) in comps.enumerated().reversed() {
            s += txt
            if i > 0 { s += [0: "", 1: " ", 2: " > ", 3: " + ", 4: " ~ "][comps[i - 1].1] ?? "?" }
        }
        if let pe = pseudoElement(sel) { s += "::\(pe)" }
        return s
    }

    private static func dumpCompound(_ c: UnsafePointer<UInt32>, _ pool: UnsafeMutablePointer<UInt16>, _ name: (UInt32) -> String) -> String {
        var s = ""
        var p = c + 3 + Int(c[1] >> 16)
        let attrOps = ["", "=", "~=", "|=", "^=", "$=", "*="]
        let simpleNames: [Int: String] = [9: ":root", 10: ":scope", 11: ":first-child", 12: ":last-child", 13: ":only-child",
            16: ":first-of-type", 17: ":last-of-type", 18: ":only-of-type", 21: ":empty", 22: ":link", 23: ":any-link",
            24: ":hover", 25: ":active", 26: ":focus", 27: ":focus-visible", 28: ":focus-within", 29: ":target",
            30: ":target-within", 31: ":checked", 32: ":disabled", 33: ":enabled", 34: ":required", 35: ":optional",
            36: ":placeholder-shown", 37: ":read-only", 38: ":read-write", 39: ":indeterminate", 40: ":default", 41: ":defined"]
        func blk(_ q: UnsafePointer<UInt32>) -> String { dumpBlock(q, UnsafeMutablePointer(mutating: c), pool, name) }
        for _ in 0..<Int(c[2]) {
            let k = JSelOp.kind(p[0]), n = JSelOp.payloadCount(p[0]), f = JSelOp.flags(p[0])
            let pl = p + 1
            switch k {
            case JSelOp.tag: s += name(pl[0])
            case JSelOp.id: s += "#" + name(pl[0])
            case JSelOp.cls: s += "." + name(pl[0])
            case JSelOp.attribute:
                let op = f & 15, cs = f >> 4
                s += "[" + name(pl[0])
                if op != 0 {
                    let v = String(decoding: UnsafeBufferPointer(start: pool + Int(pl[2]), count: Int(pl[3])), as: UTF16.self)
                    s += attrOps[Int(op)] + "\"" + v + "\"" + (cs == 1 ? " i" : cs == 2 ? " s" : "")
                }
                s += "]"
            case JSelOp.matchesAny: s += ":is(" + blk(pl) + ")"
            case JSelOp.where_: s += ":where(" + blk(pl) + ")"
            case JSelOp.not: s += ":not(" + blk(pl) + ")"
            case JSelOp.has: s += ":has(" + blk(pl) + ")"
            case JSelOp.nthChild, JSelOp.nthLastChild:
                s += (k == JSelOp.nthChild ? ":nth-child(" : ":nth-last-child(") + "\(Int32(bitPattern: pl[0])),\(Int32(bitPattern: pl[1]))"
                if pl[2] != 0 { s += " of " + blk(pl + 3) }
                s += ")"
            case JSelOp.nthOfType: s += ":nth-of-type(\(Int32(bitPattern: pl[0])),\(Int32(bitPattern: pl[1])))"
            case JSelOp.nthLastOfType: s += ":nth-last-of-type(\(Int32(bitPattern: pl[0])),\(Int32(bitPattern: pl[1])))"
            case JSelOp.lang:
                let r = (0..<Int(pl[0])).map { String(decoding: UnsafeBufferPointer(start: pool + Int(pl[1 + 2 * $0]), count: Int(pl[2 + 2 * $0])), as: UTF16.self) }
                s += ":lang(" + r.joined(separator: ",") + ")"
            case JSelOp.dir: s += ":dir(\(f == 1 ? "rtl" : "ltr"))"
            case JSelOp.pseudoElementMarker: s += "::marker#\(f)"
            case JSelOp.host: s += f == 1 ? ":host(" + blk(pl) + ")" : ":host"
            case JSelOp.hostContext: s += ":host-context(" + blk(pl) + ")"
            case JSelOp.slotted: s += "::slotted(" + blk(pl) + ")"
            case JSelOp.part: s += "::part(" + (0..<n).map { name(pl[$0]) }.joined(separator: " ") + ")"
            case JSelOp.unsupported: s += "<unsupported>"
            case JSelOp.neverMatches: s += "<never>"
            default: s += simpleNames[Int(k)] ?? "<op\(k)>"
            }
            p += 1 + n
        }
        return s.isEmpty ? "*" : s
    }
}
