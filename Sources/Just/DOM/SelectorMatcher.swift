// SelectorMatcher.swift
// Just DOM-04: the selector matcher.
//
// Logic source: JeffJS DOM/CSSSelector.swift 483-1390 (CSSSelectorMatcher, :has, structural/form/
// link/lang/dir helpers, DOMAncestorChain) and DOMNode+SelectorCache.swift (the ancestor Bloom filter,
// as logic only: nothing is cached per node here).
//
// INPUT: the compiled word program of SelectorParser.swift (see its header for the layout). Matching is
// right to left over RAW WORDS: the subject compound comes first in the buffer, `nextCompound` steps
// left, `compound[1] & 0xFF` is the combinator toward that left neighbour, bit 8 is the pure-descendant
// prefix (greedy nearest-ancestor, no backtracking). No allocation on the hot path.
//
// STATE (all on `JustSelectorMatcher`, one per arena, single thread, D83/D97):
//  * `ctx` (`JustMatchContext`): `:scope` element and the shadow host of the rule's tree. Set by the
//    API entry points (Query.swift) or by the style system before `matchSelector`.
//  * `interaction` (`JustInteractionState`): hover/active/focus/target and two C hooks (custom element
//    definedness, form control state). Host-owned plain data; assigning it bumps the memo stamp.
//  * ancestor filter (`JustAncestorFilter`): a counting Bloom filter of the tag/id/class/lang hashes
//    of the subject's ancestors, kept on a STACK by the scan (push when descending, pop when
//    climbing), never stored on nodes. Honoured only while `filter.subject == node` and no shadow-host
//    context is active (a host rule reaches across the shadow boundary). Rejection only: a Bloom miss
//    proves no ancestor carries a required key. Callers build the initial stack with SHADOW-INCLUDING
//    ancestors (`JustSelectorMatcher.pushAncestors`) because `:lang()` inherits through hosts.
//  * memos: the `:has()` result per (anchor node, block offset) and the per-call failure memo of the
//    backtracking combinators (descendant / general sibling) keyed (node, compound offset), which keeps
//    deep chains O(compounds x nodes). Both die on any arena.version change; the `:has` memo also on
//    a program, shadow-host or interaction change (`invalidateCaches()` for state the arena cannot see).
//  * nth caches: direct-mapped table keyed (parent, tag filter) holding a cursor (last node and its
//    index) and the sibling count, valid for one `arena.version`; sequential scans are O(1) per node.
//
// DELIBERATE DIFFERENCES FROM JeffJS (all spec-directed):
//  * ASCII case folding (not full Unicode lowercasing) for `i` attributes; "auto" case-insensitivity
//    (the HTML attribute list) applies only to HTML-namespace elements.
//  * `[a|=""]` matches "" and any value starting with "-" (WebKit); JeffJS matched only "".
//  * `:empty` ignores comments AND processing instructions.
//  * `shadowRoot.querySelectorAll(":scope > x")` works: a shadow root that is the `:scope` is a valid
//    parent step (JeffJS had it end the chain).
//  * Quirks-mode case-insensitive id/class matching is not implemented (JeffJS did not either).
//  * Foreign-content attribute names: a selector `[viewbox]` finds `viewBox` through a folded scan.
//
// All declarations are `nonisolated`.

import Foundation

// MARK: - Context

nonisolated struct JustMatchContext {
    /// The `:scope` element (may be a document / fragment / shadow root for querySelectorAll on those).
    var scope: JustNodePtr?
    /// The shadow host of the tree whose rules are matched (CSS Scoping 1 section 3).
    var shadowHost: JustNodePtr?
    init(scope: JustNodePtr? = nil, shadowHost: JustNodePtr? = nil) { self.scope = scope; self.shadowHost = shadowHost }
    init(scope: JustNodeRef?, shadowHost: JustNodeRef? = nil) { self.scope = scope?.p; self.shadowHost = shadowHost?.p }
    static let none = JustMatchContext()
}

/// Which form fact the `formState` hook is asked for.
nonisolated enum JustFormQuery {
    static let checked: UInt32 = 1       // checkedness (input checkbox/radio) or selectedness (option)
    static let valueEmpty: UInt32 = 2    // the control's current value is empty (textarea/input)
    static let indeterminate: UInt32 = 3 // checkbox indeterminate IDL flag
}

/// Host-owned interaction state read by `:hover`, `:active`, `:focus*`, `:target*`, `:defined` and the
/// form pseudo-classes. Plain data; the hooks are C functions with an opaque context.
nonisolated struct JustInteractionState {
    var hovered: JustNodePtr?
    var active: JustNodePtr?
    var focused: JustNodePtr?
    var focusVisible = true
    /// Atom of the URL fragment (matched against `id`, and `<a name>`); 0 = none.
    var targetFragment: UInt32 = 0
    var hookContext: UnsafeMutableRawPointer?
    /// Is the custom element with this (lowercase) tag atom defined? nil = nothing is defined.
    var isDefinedCustom: (@convention(c) (UnsafeMutableRawPointer?, UInt32) -> Bool)?
    /// Form control state: returns 1 / 0, or -1 to fall back to the content attribute.
    var formState: (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer, UInt32) -> Int32)?
    init() {}
}

// MARK: - Ancestor Bloom filter (stack)

/// A counting Bloom filter (512 counters, two probes per key) of the identifiers of the elements on a
/// stack: push on descent, pop on ascent. "May contain" can be a false positive, never a false negative.
nonisolated final class JustAncestorFilter {
    private let counters: UnsafeMutablePointer<UInt16>
    private var hashes: UnsafeMutablePointer<UInt32>
    private var hashCap: Int
    private var hashCount = 0
    private var levels: UnsafeMutablePointer<Int32>
    private var levelCap: Int
    private(set) var depth = 0
    /// The element whose ancestors the stack describes (set by the scan before each test).
    var subject: JustNodePtr?
    /// Also hash attribute NAMES (`JSelKey.attribute`) so ancestor compounds like `[data-x] a` can be rejected.
    /// Costs a hash per attribute per pushed element: the query plan turns it on only when a selector needs it.
    var attrKeys = false

    init() {
        counters = .allocate(capacity: 512); counters.initialize(repeating: 0, count: 512)
        hashCap = 256; hashes = .allocate(capacity: hashCap)
        levelCap = 64; levels = .allocate(capacity: levelCap)
    }
    deinit { counters.deallocate(); hashes.deallocate(); levels.deallocate() }

    func reset() {
        counters.update(repeating: 0, count: 512)
        hashCount = 0; depth = 0; subject = nil
    }

    @inline(__always) func beginLevel() {
        if depth == levelCap {
            let n = UnsafeMutablePointer<Int32>.allocate(capacity: levelCap * 2)
            n.update(from: levels, count: depth); levels.deallocate(); levels = n; levelCap *= 2
        }
        levels[depth] = Int32(hashCount); depth += 1
    }
    @inline(__always) func add(_ h: UInt32) {
        if hashCount == hashCap {
            let n = UnsafeMutablePointer<UInt32>.allocate(capacity: hashCap * 2)
            n.update(from: hashes, count: hashCount); hashes.deallocate(); hashes = n; hashCap *= 2
        }
        hashes[hashCount] = h; hashCount += 1
        counters[Int(h & 511)] &+= 1
        counters[Int((h >> 9) & 511)] &+= 1
    }
    @inline(__always) func pop() {
        depth -= 1
        let start = Int(levels[depth])
        var i = hashCount
        while i > start {
            i -= 1
            let h = hashes[i]
            counters[Int(h & 511)] &-= 1
            counters[Int((h >> 9) & 511)] &-= 1
        }
        hashCount = start
    }
    @inline(__always) func mayContain(_ h: UInt32) -> Bool {
        counters[Int(h & 511)] > 0 && counters[Int((h >> 9) & 511)] > 0
    }
}

// MARK: - Small memo table

/// Open-addressing (node, key) -> UInt8 table (0 = absent). Used for the `:has()` memo and the
/// per-call failure memo.
nonisolated final class JustPairMemo {
    private struct Entry { var k1: UInt; var k2: UInt32; var v: UInt8 }
    private var t: UnsafeMutablePointer<Entry>
    private var cap: Int
    private var used = 0
    init(capacity: Int = 32) {
        cap = capacity
        t = .allocate(capacity: cap); t.initialize(repeating: Entry(k1: 0, k2: 0, v: 0), count: cap)
    }
    deinit { t.deallocate() }
    var isEmpty: Bool { used == 0 }
    func clear() {
        if used != 0 { t.update(repeating: Entry(k1: 0, k2: 0, v: 0), count: cap); used = 0 }
    }
    @inline(__always) private func slot(_ k1: UInt, _ k2: UInt32) -> Int {
        let h = (UInt64(k1) &* 0x9E37_79B9_7F4A_7C15) ^ (UInt64(k2) &* 0xC2B2_AE3D_27D4_EB4F)
        return Int(truncatingIfNeeded: h >> 32) & (cap - 1)
    }
    func get(_ k1: UInt, _ k2: UInt32) -> UInt8 {
        var i = slot(k1, k2)
        while t[i].v != 0 {
            if t[i].k1 == k1 && t[i].k2 == k2 { return t[i].v }
            i = (i + 1) & (cap - 1)
        }
        return 0
    }
    func set(_ k1: UInt, _ k2: UInt32, _ v: UInt8) {
        if (used + 1) * 2 > cap { grow() }
        var i = slot(k1, k2)
        while t[i].v != 0 {
            if t[i].k1 == k1 && t[i].k2 == k2 { t[i].v = v; return }
            i = (i + 1) & (cap - 1)
        }
        t[i] = Entry(k1: k1, k2: k2, v: v); used += 1
    }
    private func grow() {
        let old = t, oc = cap
        cap *= 2
        t = .allocate(capacity: cap); t.initialize(repeating: Entry(k1: 0, k2: 0, v: 0), count: cap)
        used = 0
        for i in 0..<oc where old[i].v != 0 { set(old[i].k1, old[i].k2, old[i].v) }
        old.deallocate()
    }
}

// MARK: - Matcher

nonisolated struct JustNthEntry {
    var parent: JustNodePtr?
    var cursor: JustNodePtr?
    var version: UInt64
    var tag: UInt32            // 0 = every element; else same-type filter
    var ns: UInt8
    var cursorIndex: Int32
    var count: Int32           // -1 unknown
}

nonisolated final class JustSelectorMatcher {
    let arena: JustArena
    var ctx = JustMatchContext()
    var interaction = JustInteractionState() { didSet { stamp &+= 1 } }
    /// Compiled-selector cache (one per matcher; Query.swift compiles through it).
    let selectorCache = JustSelectorCache(capacity: 256)

    // Bound program (set by `bind`).
    private(set) var program: JustSelectorProgram?
    private var words: UnsafeMutablePointer<UInt32>      // borrowed from `program`
    private var pool: UnsafeMutablePointer<UInt16>       // borrowed from `program`
    private let nullWords = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    private let nullPool = UnsafeMutablePointer<UInt16>.allocate(capacity: 1)

    // Memos.
    private var stamp: UInt64 = 1
    private var memoVersion: UInt64 = 0
    private var memoStamp: UInt64 = 0
    private var memoProgram: JustSelectorProgram?
    private var memoHost: JustNodePtr?
    private let hasMemo = JustPairMemo(capacity: 64)
    private var memoPool: [JustPairMemo] = []
    private let nth: UnsafeMutablePointer<JustNthEntry>
    private static let nthCap = 256

    // Atoms.
    struct Atoms {
        var href = 0 as UInt32, type = 0 as UInt32, checked = 0 as UInt32, selected = 0 as UInt32, disabled = 0 as UInt32
        var required = 0 as UInt32, readonly = 0 as UInt32, placeholder = 0 as UInt32, value = 0 as UInt32
        var indeterminate = 0 as UInt32, contenteditable = 0 as UInt32, dir = 0 as UInt32, name = 0 as UInt32
        var a = 0 as UInt32, area = 0 as UInt32, link = 0 as UInt32, input = 0 as UInt32, button = 0 as UInt32
        var select = 0 as UInt32, textarea = 0 as UInt32, fieldset = 0 as UInt32, optgroup = 0 as UInt32
        var option = 0 as UInt32, legend = 0 as UInt32, progress = 0 as UInt32, form = 0 as UInt32
    }
    let at: Atoms
    private var autoCI: UnsafeMutablePointer<UInt32>      // open-addressing set of attribute-name atoms (cap 128)
    var planStore: [ObjectIdentifier: JustQueryPlan] = [:]
    let scanFilter = JustAncestorFilter()
    private var lowerCache: [UInt32: UInt32] = [:]
    private var dashCache: [UInt32: Bool] = [:]

    init(arena: JustArena) {
        self.arena = arena
        words = nullWords; pool = nullPool
        nth = .allocate(capacity: Self.nthCap)
        nth.initialize(repeating: JustNthEntry(parent: nil, cursor: nil, version: 0, tag: 0, ns: 0, cursorIndex: 0, count: -1),
                       count: Self.nthCap)
        var a = Atoms()
        a.href = arena.atom("href"); a.type = arena.atom("type"); a.checked = arena.atom("checked")
        a.selected = arena.atom("selected"); a.disabled = arena.atom("disabled"); a.required = arena.atom("required")
        a.readonly = arena.atom("readonly"); a.placeholder = arena.atom("placeholder"); a.value = arena.atom("value")
        a.indeterminate = arena.atom("indeterminate"); a.contenteditable = arena.atom("contenteditable")
        a.dir = arena.atom("dir"); a.name = arena.atom("name")
        a.a = arena.atom("a"); a.area = arena.atom("area"); a.link = arena.atom("link"); a.input = arena.atom("input")
        a.button = arena.atom("button"); a.select = arena.atom("select"); a.textarea = arena.atom("textarea")
        a.fieldset = arena.atom("fieldset"); a.optgroup = arena.atom("optgroup"); a.option = arena.atom("option")
        a.legend = arena.atom("legend"); a.progress = arena.atom("progress"); a.form = arena.atom("form")
        at = a
        autoCI = .allocate(capacity: 128); autoCI.initialize(repeating: 0, count: 128)
        for n in ["accept", "accept-charset", "align", "alink", "axis", "bgcolor", "charset", "checked", "clear",
                  "codetype", "color", "compact", "declare", "defer", "dir", "direction", "disabled", "enctype", "face",
                  "frame", "hreflang", "http-equiv", "lang", "language", "link", "media", "method", "multiple",
                  "nohref", "noresize", "noshade", "nowrap", "readonly", "rel", "rev", "rules", "scope", "scrolling",
                  "selected", "shape", "target", "text", "type", "valign", "valuetype", "vlink"] {
            let atom = arena.atom(n)
            var i = Int((atom &* 0x9E37_79B1) >> 25)
            while autoCI[i] != 0 && autoCI[i] != atom { i = (i + 1) & 127 }
            autoCI[i] = atom
        }
    }
    deinit { nullWords.deallocate(); nullPool.deallocate(); nth.deallocate(); autoCI.deallocate() }

    // MARK: binding

    /// Points the matcher at `p` (pool and word base) and drops memos that no longer apply. Cheap; call
    /// before a batch of `matchSelector` calls. The matcher keeps `p` alive until the next bind.
    @inline(__always)
    func bind(_ p: JustSelectorProgram) {
        if program === p { return }
        program = p; words = p.words; pool = p.pool
    }

    /// Drops every result cache (call when host state the arena cannot see changed: form state, the
    /// custom element registry). Interaction state assignments do this automatically.
    func invalidateCaches() { stamp &+= 1 }

    @inline(__always) func checkMemos() {
        if memoVersion != arena.version || memoStamp != stamp || memoProgram !== program || memoHost != ctx.shadowHost {
            hasMemo.clear()
            memoVersion = arena.version; memoStamp = stamp; memoProgram = program; memoHost = ctx.shadowHost
        }
    }

    // MARK: public matching entry points

    /// Does `sel` (a complex selector of the bound program) match `node`? `filter` (optional) must describe
    /// `node`'s ancestors and have `filter.subject == node`. Pseudo-element markers do not affect the match.
    func matchSelector(_ sel: UnsafePointer<UInt32>, node: JustNodePtr, filter: JustAncestorFilter? = nil) -> Bool {
        checkMemos()
        return matchComplex(sel, node, filter)
    }

    /// Any selector of the bound program without a pseudo-element matches `node`.
    func matchesAny(node: JustNodePtr, filter: JustAncestorFilter? = nil) -> Bool {
        guard let p = program else { return false }
        checkMemos()
        for i in 0..<p.count {
            let s = p.selector(i)
            if JustSelectorProgram.pseudoElement(s) != nil { continue }
            if matchComplex(s, node, filter) { return true }
        }
        return false
    }

    // MARK: hashing for the ancestor filter

    /// Adds `n`'s identifiers to the current filter level (call between `beginLevel` and the pop).
    func addHashes(_ n: JustNodePtr, to f: JustAncestorFilter) {
        guard n.pointee.type == JustNodeType.element else { return }
        f.add(justSelectorKeyHash(JSelKey.tag, lowerTag(n)))
        let fl = n.pointee.flags
        let r = JustNodeRef(n)
        if fl & JustNodeFlag.hasID != 0 { let i = r.idAtom; if i != 0 { f.add(justSelectorKeyHash(JSelKey.id, i)) } }
        if fl & JustNodeFlag.hasClass != 0 {
            for c in r.classTokens() { f.add(justSelectorKeyHash(JSelKey.cls, c)) }
        }
        if attrKeysOn(f), fl & JustNodeFlag.hasAttrs != 0 {
            let foreign = n.pointee.ns != JustNS.html
            for i in 0..<r.attributeCount {
                let a = r.attributeName(at: i)
                f.add(justSelectorKeyHash(JSelKey.attribute, a))
                if foreign, let l = lowerAttrAtom(a), l != a { f.add(justSelectorKeyHash(JSelKey.attribute, l)) }
            }
        }
        if fl & JustNodeFlag.hasLang != 0, let v = declaredLang(n), v.count > 0 {
            var len = 0
            let total = v.count
            while len < total, v.unit(len) != 0x2D { len += 1 }
            let atom: UInt32 = withUnsafeTemporaryAllocation(of: UInt16.self, capacity: max(len, 1)) { buf in
                for k in 0..<len { var u = v.unit(k); if u >= 65 && u <= 90 { u |= 0x20 }; buf[k] = u }
                return arena.s.pointee.sink.atom(utf16: UnsafeBufferPointer(start: buf.baseAddress, count: len))
            }
            f.add(justSelectorKeyHash(JSelKey.lang, atom))
        }
    }

    @inline(__always) private func attrKeysOn(_ f: JustAncestorFilter) -> Bool { f.attrKeys }
    private func lowerAttrAtom(_ a: UInt32) -> UInt32? {
        guard let nm = arena.sink.name(of: a) else { return nil }
        let l = nm.lowercased()
        return l == nm ? a : arena.atom(l)
    }

    /// Pushes one stack level for `n`.
    @inline(__always) func push(_ n: JustNodePtr, on f: JustAncestorFilter) {
        f.beginLevel(); addHashes(n, to: f)
    }

    /// Fills `f` (reset first) with `n` and every ancestor, root-most first, crossing shadow boundaries
    /// (language inherits through hosts). After this `f.depth` levels are on the stack.
    func pushAncestorsAndSelf(_ n: JustNodePtr, on f: JustAncestorFilter) {
        f.reset()
        var chain: [JustNodePtr] = []
        var c: JustNodePtr? = n
        while let x = c { chain.append(x); c = langParent(x) }
        for x in chain.reversed() { push(x, on: f) }
    }

    // MARK: node helpers

    @inline(__always) func lowerTag(_ n: JustNodePtr) -> UInt32 {
        if n.pointee.flags & JustNodeFlag.tagHasUpper == 0 { return n.pointee.tag }
        return lowerTagSlow(n)
    }
    private func lowerTagSlow(_ n: JustNodePtr) -> UInt32 {
        let t = n.pointee.tag
        if let l = lowerCache[t] { return l }
        let l = JustNodeRef(n).lowercasedTag
        lowerCache[t] = l
        return l
    }

    /// Parent step of the combinators (selectors never cross a shadow boundary, except to the host of the
    /// rule's own tree, which is featureless).
    @inline(__always) func selParent(_ n: JustNodePtr) -> JustNodePtr? {
        if n == ctx.shadowHost { return nil }
        guard let p = n.pointee.parent else { return nil }
        if p.pointee.type == JustNodeType.shadowRoot {
            if let h = ctx.shadowHost, p.pointee.ext?.pointee.shadowHost == h { return h }
            if ctx.scope == p { return p }
            return nil
        }
        return p
    }

    /// Shadow-including parent (shadow root -> host); document is the top.
    func langParent(_ n: JustNodePtr) -> JustNodePtr? {
        if let p = n.pointee.parent { return p }
        if n.pointee.type == JustNodeType.shadowRoot { return n.pointee.ext?.pointee.shadowHost }
        return nil
    }

    @inline(__always) func prevElement(_ n: JustNodePtr) -> JustNodePtr? {
        var c = n.pointee.prev
        while let q = c { if q.pointee.type == JustNodeType.element { return q }; c = q.pointee.prev }
        return nil
    }
    @inline(__always) func nextElement(_ n: JustNodePtr) -> JustNodePtr? {
        var c = n.pointee.next
        while let q = c { if q.pointee.type == JustNodeType.element { return q }; c = q.pointee.next }
        return nil
    }

    func declaredLang(_ n: JustNodePtr) -> JustDOMStr? {
        let r = JustNodeRef(n)
        return r.attribute(arena.wk.lang) ?? r.attribute(arena.wk.xmlLang)
    }

    // MARK: complex selector

    @inline(__always) private static func compoundLeft(_ c: UnsafePointer<UInt32>) -> UnsafePointer<UInt32> { c + Int(c[0]) }

    func matchComplex(_ sel: UnsafePointer<UInt32>, _ node: JustNodePtr, _ filter: JustAncestorFilter?) -> Bool {
        matchComplex(sel, node, filter, keys: nil, keyCount: 0)
    }

    /// `keys` (optional) is the plan's precomputed list of ancestor keys for `sel` (parser keys plus attribute
    /// names); without it the parser's keys are read from the compounds.
    func matchComplex(_ sel: UnsafePointer<UInt32>, _ node: JustNodePtr, _ filter: JustAncestorFilter?,
                      keys: UnsafePointer<UInt32>?, keyCount: Int) -> Bool {
        let c0 = sel + 4
        let multi = (c0[1] & 0xFF) != 0
        if multi, let f = filter, f.subject == node, ctx.shadowHost == nil {
            if let k = keys {
                var i = 0
                while i < keyCount { if !f.mayContain(k[i]) { return false }; i += 1 }
            } else if bloomRejects(c0, f) { return false }
        }
        guard matchCompound(c0, node) else { return false }
        if !multi { return true }
        var memo: JustPairMemo?
        let r = stepLeft(c0, node, &memo)
        if let m = memo { m.clear(); memoPool.append(m) }
        return r
    }

    /// True when a compound that must match an ancestor needs a key no ancestor carries.
    @inline(__always)
    private func bloomRejects(_ c0: UnsafePointer<UInt32>, _ f: JustAncestorFilter) -> Bool {
        var c = c0
        var comb = c[1] & 0xFF
        while comb != 0 {
            let left = c + Int(c[0])
            if comb == JSelCombinator.descendant || comb == JSelCombinator.child {
                let kc = Int(left[1] >> 16)
                var j = 0
                while j < kc { if !f.mayContain(left[3 + j]) { return true }; j += 1 }
            }
            c = left
            comb = c[1] & 0xFF
        }
        return false
    }

    /// `c` matched `node`: follow the combinator toward the left neighbour.
    private func stepLeft(_ c: UnsafePointer<UInt32>, _ node: JustNodePtr, _ memo: inout JustPairMemo?) -> Bool {
        let left = Self.compoundLeft(c)
        let leftLast = (left[1] & 0xFF) == 0
        switch c[1] & 0xFF {
        case JSelCombinator.child:
            guard let p = selParent(node) else { return false }
            return matchChain(left, leftLast, p, &memo)
        case JSelCombinator.descendant:
            var cur = selParent(node)
            if c[1] & 0x100 != 0 {
                // Pure descendant prefix: the nearest matching ancestor decides.
                while let a = cur {
                    if matchCompound(left, a) { return leftLast || stepLeft(left, a, &memo) }
                    cur = selParent(a)
                }
                return false
            }
            while let a = cur {
                if matchChainMemo(left, leftLast, a, &memo) { return true }
                cur = selParent(a)
            }
            return false
        case JSelCombinator.adjacent:
            guard let s = prevElement(node) else { return false }
            return matchChain(left, leftLast, s, &memo)
        case JSelCombinator.general:
            var cur = prevElement(node)
            while let s = cur {
                if matchChainMemo(left, leftLast, s, &memo) { return true }
                cur = prevElement(s)
            }
            return false
        default:
            return true
        }
    }

    @inline(__always)
    private func matchChain(_ c: UnsafePointer<UInt32>, _ last: Bool, _ node: JustNodePtr, _ memo: inout JustPairMemo?) -> Bool {
        guard matchCompound(c, node) else { return false }
        return last || stepLeft(c, node, &memo)
    }

    private func matchChainMemo(_ c: UnsafePointer<UInt32>, _ last: Bool, _ node: JustNodePtr, _ memo: inout JustPairMemo?) -> Bool {
        if memo == nil { memo = memoPool.popLast() ?? JustPairMemo(capacity: 32) }
        let k1 = UInt(bitPattern: node)
        let k2 = UInt32(truncatingIfNeeded: (UnsafeRawPointer(c) - UnsafeRawPointer(words)) >> 2)
        if memo.unsafelyUnwrapped.get(k1, k2) != 0 { return false }
        if matchChain(c, last, node, &memo) { return true }
        memo.unsafelyUnwrapped.set(k1, k2, 1)
        return false
    }

    // MARK: lists

    /// Any selector of a nested list block matches `node` (no filter).
    @inline(__always)
    func matchList(_ block: UnsafePointer<UInt32>, _ node: JustNodePtr) -> Bool {
        var i = 0
        let n = Int(block[0])
        while i < n { if matchComplex(block + Int(block[2 + i]), node, nil) { return true }; i += 1 }
        return false
    }

    // MARK: compound

    func matchCompound(_ c: UnsafePointer<UInt32>, _ n: JustNodePtr) -> Bool {
        let isEl = n.pointee.type == JustNodeType.element
        if !isEl && n != ctx.scope { return false }
        if let h = ctx.shadowHost, n == h { return matchFeatureless(c, n) }
        var p = c + 3 + Int(c[1] >> 16)
        var k = c[2]
        while k > 0 {
            let w = p[0]
            let pl = p + 1
            switch w & 0xFF {
            case JSelOp.tag:
                if lowerTag(n) != pl[0] { return false }
            case JSelOp.cls:
                if !JustNodeRef(n).hasClass(pl[0]) { return false }
            case JSelOp.id:
                if JustNodeRef(n).idAtom != pl[0] { return false }
            case JSelOp.attribute:
                if !matchAttribute(n, pl, JSelOp.flags(w)) { return false }
            case JSelOp.matchesAny, JSelOp.where_:
                if !matchList(pl, n) { return false }
            case JSelOp.not:
                if matchList(pl, n) { return false }
            case JSelOp.has:
                if !matchHas(pl, anchor: n) { return false }
            case JSelOp.root:
                if !isRoot(n) { return false }
            case JSelOp.scope:
                if let s = ctx.scope { if n != s { return false } } else if !isRoot(n) { return false }
            case JSelOp.firstChild:
                if !isEl || prevElement(n) != nil { return false }
            case JSelOp.lastChild:
                if !isEl || nextElement(n) != nil { return false }
            case JSelOp.onlyChild:
                if !isEl || prevElement(n) != nil || nextElement(n) != nil { return false }
            case JSelOp.nthChild:
                if !isEl || !matchNthChild(pl, n, fromEnd: false) { return false }
            case JSelOp.nthLastChild:
                if !isEl || !matchNthChild(pl, n, fromEnd: true) { return false }
            case JSelOp.firstOfType:
                if !isEl || hasSameType(n, forward: false) { return false }
            case JSelOp.lastOfType:
                if !isEl || hasSameType(n, forward: true) { return false }
            case JSelOp.onlyOfType:
                if !isEl || hasSameType(n, forward: false) || hasSameType(n, forward: true) { return false }
            case JSelOp.nthOfType:
                if !isEl || !matchesNth(Int(Int32(bitPattern: pl[0])), Int(Int32(bitPattern: pl[1])), elementIndex(n, ofType: true, fromEnd: false)) { return false }
            case JSelOp.nthLastOfType:
                if !isEl || !matchesNth(Int(Int32(bitPattern: pl[0])), Int(Int32(bitPattern: pl[1])), elementIndex(n, ofType: true, fromEnd: true)) { return false }
            case JSelOp.empty:
                if !isEl || !isEmptyNode(n) { return false }
            case JSelOp.link, JSelOp.anyLink:
                if !isLink(n) { return false }
            case JSelOp.hover:
                if !isSelfOrAncestor(n, of: interaction.hovered) { return false }
            case JSelOp.active:
                if !isSelfOrAncestor(n, of: interaction.active) { return false }
            case JSelOp.focus:
                if interaction.focused != n { return false }
            case JSelOp.focusVisible:
                if !interaction.focusVisible || interaction.focused != n { return false }
            case JSelOp.focusWithin:
                if !isSelfOrAncestor(n, of: interaction.focused) { return false }
            case JSelOp.target:
                if !isTarget(n) { return false }
            case JSelOp.targetWithin:
                if !isSelfOrAncestorOfTarget(n) { return false }
            case JSelOp.checked:
                if !matchesChecked(n) { return false }
            case JSelOp.disabled:
                if !matchesDisabled(n) { return false }
            case JSelOp.enabled:
                if !matchesEnabled(n) { return false }
            case JSelOp.required:
                if !isRequirable(n) || !JustNodeRef(n).hasAttribute(at.required) { return false }
            case JSelOp.optional:
                if !isRequirable(n) || JustNodeRef(n).hasAttribute(at.required) { return false }
            case JSelOp.placeholderShown:
                if !matchesPlaceholderShown(n) { return false }
            case JSelOp.readOnly:
                if matchesReadWrite(n) { return false }
            case JSelOp.readWrite:
                if !matchesReadWrite(n) { return false }
            case JSelOp.indeterminate:
                if !matchesIndeterminate(n) { return false }
            case JSelOp.default_:
                if !matchesDefault(n) { return false }
            case JSelOp.defined:
                if !matchesDefined(n) { return false }
            case JSelOp.lang:
                if !matchesLang(n, pl) { return false }
            case JSelOp.dir:
                if resolvedRTL(n) != (JSelOp.flags(w) == 1) { return false }
            case JSelOp.pseudoElementMarker, JSelOp.slotted, JSelOp.part:
                break    // originating-element matching: the pseudo-element itself does not constrain the element
            case JSelOp.host, JSelOp.hostContext:
                return false   // only the context's host (featureless) matches these
            default:       // neverMatches, unsupported
                return false
            }
            p += 1 + JSelOp.payloadCount(w)
            k -= 1
        }
        return true
    }

    /// CSS Scoping 1 section 3.1: in the context of its own shadow tree's rules the host is featureless; only
    /// `:host`, `:host()`, `:host-context()` (alone or with `*`) can match it.
    private func matchFeatureless(_ c: UnsafePointer<UInt32>, _ host: JustNodePtr) -> Bool {
        var p = c + 3 + Int(c[1] >> 16)
        var k = c[2]
        var sawHost = false
        while k > 0 {
            let w = p[0]
            let pl = p + 1
            switch w & 0xFF {
            case JSelOp.host:
                sawHost = true
                if JSelOp.flags(w) == 1 {
                    let saved = ctx; ctx = .none
                    let ok = matchList(pl, host)
                    ctx = saved
                    if !ok { return false }
                }
            case JSelOp.hostContext:
                sawHost = true
                let saved = ctx; ctx = .none
                var cur: JustNodePtr? = host
                var found = false
                while let x = cur, !found {
                    if x.pointee.type == JustNodeType.element, matchList(pl, x) { found = true }
                    cur = langParent(x)
                }
                ctx = saved
                if !found { return false }
            case JSelOp.matchesAny, JSelOp.where_:
                if !matchList(pl, host) { return false }
                sawHost = true
            case JSelOp.not:
                if matchList(pl, host) { return false }
            default:
                return false
            }
            p += 1 + JSelOp.payloadCount(w)
            k -= 1
        }
        return sawHost
    }

    // MARK: :has()

    private func matchHas(_ block: UnsafePointer<UInt32>, anchor: JustNodePtr) -> Bool {
        let k1 = UInt(bitPattern: anchor)
        let k2 = UInt32(truncatingIfNeeded: (UnsafeRawPointer(block) - UnsafeRawPointer(words)) >> 2)
        checkMemos()
        let cached = hasMemo.get(k1, k2)
        if cached != 0 { return cached == 2 }
        let savedScope = ctx.scope
        ctx.scope = anchor
        var result = false
        let n = Int(block[0])
        var i = 0
        while i < n && !result {
            let sel = block + Int(block[2 + i])
            i += 1
            let count = Int(sel[1] >> 16)
            guard count >= 2 else { continue }
            // The compound next to the leading `:scope` carries the relative selector's leading combinator.
            var c = sel + 4
            for _ in 0..<(count - 2) { c += Int(c[0]) }
            let lead = c[1] & 0xFF
            let two = count == 2
            switch lead {
            case JSelCombinator.child where two:
                var ch = anchor.pointee.firstChild
                while let x = ch, !result {
                    if x.pointee.type == JustNodeType.element, matchComplex(sel, x, nil) { result = true }
                    ch = x.pointee.next
                }
            case JSelCombinator.descendant, JSelCombinator.child:
                result = scanSubtree(sel, anchor, includeSelf: false)
            case JSelCombinator.adjacent where two:
                if let s = nextElement(anchor), matchComplex(sel, s, nil) { result = true }
            case JSelCombinator.adjacent:
                if let s = nextElement(anchor) { result = scanSubtree(sel, s, includeSelf: true) }
            case JSelCombinator.general where two:
                var s = nextElement(anchor)
                while let x = s, !result { if matchComplex(sel, x, nil) { result = true }; s = nextElement(x) }
            default:   // general sibling
                var s = nextElement(anchor)
                while let x = s, !result { result = scanSubtree(sel, x, includeSelf: true); s = nextElement(x) }
            }
        }
        ctx.scope = savedScope
        hasMemo.set(k1, k2, result ? 2 : 1)
        return result
    }

    /// Does any element of the subtree of `root` match `sel`? Iterative pre-order; light tree only.
    private func scanSubtree(_ sel: UnsafePointer<UInt32>, _ root: JustNodePtr, includeSelf: Bool) -> Bool {
        if includeSelf, root.pointee.type == JustNodeType.element, matchComplex(sel, root, nil) { return true }
        var n = root.pointee.firstChild
        while let x = n {
            if x.pointee.type == JustNodeType.element, matchComplex(sel, x, nil) { return true }
            if let c = x.pointee.firstChild { n = c; continue }
            var cur = x
            while true {
                if cur == root { return false }
                if let s = cur.pointee.next { n = s; break }
                guard let up = cur.pointee.parent else { return false }
                if up == root { return false }
                cur = up
            }
        }
        return false
    }

    // MARK: structural

    private func isRoot(_ n: JustNodePtr) -> Bool {
        guard n.pointee.type == JustNodeType.element, let p = n.pointee.parent, p.pointee.type == JustNodeType.document else { return false }
        return JustNodeRef(p).firstElementChild()?.p == n
    }

    private func isEmptyNode(_ n: JustNodePtr) -> Bool {
        var c = n.pointee.firstChild
        while let x = c {
            switch x.pointee.type {
            case JustNodeType.element: return false
            case JustNodeType.text: if (JustNodeRef(x).data?.count ?? 0) > 0 { return false }
            default: break
            }
            c = x.pointee.next
        }
        return true
    }

    @inline(__always) private func sameType(_ a: JustNodePtr, _ b: JustNodePtr) -> Bool {
        b.pointee.type == JustNodeType.element && b.pointee.tag == a.pointee.tag && b.pointee.ns == a.pointee.ns
    }
    private func hasSameType(_ n: JustNodePtr, forward: Bool) -> Bool {
        var c = forward ? n.pointee.next : n.pointee.prev
        while let x = c {
            if sameType(n, x) { return true }
            c = forward ? x.pointee.next : x.pointee.prev
        }
        return false
    }

    /// 0-based index among element siblings (or same-type siblings), from the start or the end. Cached.
    func elementIndex(_ n: JustNodePtr, ofType: Bool, fromEnd: Bool) -> Int {
        guard let parent = n.pointee.parent else { return 0 }
        let tag: UInt32 = ofType ? n.pointee.tag : 0
        let ns: UInt8 = ofType ? n.pointee.ns : 0
        let ver = arena.version
        let h = ((UInt64(UInt(bitPattern: parent)) &* 0x9E37_79B9_7F4A_7C15) >> 20) ^ UInt64(tag &* 0x85EB_CA6B)
        let e = nth + (Int(truncatingIfNeeded: h) & (Self.nthCap - 1))
        if e.pointee.version != ver || e.pointee.parent != parent || e.pointee.tag != tag || e.pointee.ns != ns {
            e.pointee = JustNthEntry(parent: parent, cursor: nil, version: ver, tag: tag, ns: ns, cursorIndex: 0, count: -1)
        }
        @inline(__always) func ok(_ x: JustNodePtr) -> Bool {
            x.pointee.type == JustNodeType.element && (!ofType || (x.pointee.tag == tag && x.pointee.ns == ns))
        }
        if e.pointee.cursor == nil {
            var c = parent.pointee.firstChild
            while let x = c, !ok(x) { c = x.pointee.next }
            e.pointee.cursor = c; e.pointee.cursorIndex = 0
        }
        var idx = 0
        if let cur = e.pointee.cursor {
            // Bidirectional walk from the cursor; the target is always found (n is a matching child).
            var f: JustNodePtr? = cur, b: JustNodePtr? = cur
            var df = 0, db = 0
            idx = Int(e.pointee.cursorIndex)
            while true {
                if let x = f {
                    if x == n { idx = Int(e.pointee.cursorIndex) + df; break }
                    var nx = x.pointee.next
                    while let y = nx, !ok(y) { nx = y.pointee.next }
                    f = nx; df += 1
                }
                if let x = b {
                    if x == n { idx = Int(e.pointee.cursorIndex) - db; break }
                    var pv = x.pointee.prev
                    while let y = pv, !ok(y) { pv = y.pointee.prev }
                    b = pv; db += 1
                }
                if f == nil && b == nil { break }
            }
            e.pointee.cursor = n; e.pointee.cursorIndex = Int32(truncatingIfNeeded: idx)
        }
        if !fromEnd { return idx }
        if e.pointee.count < 0 {
            var cnt = 0
            var c = parent.pointee.firstChild
            while let x = c { if ok(x) { cnt += 1 }; c = x.pointee.next }
            e.pointee.count = Int32(truncatingIfNeeded: cnt)
        }
        return Int(e.pointee.count) - 1 - idx
    }

    /// `an+b` against a 0-based index (CSS positions are 1-based).
    @inline(__always) func matchesNth(_ a: Int, _ b: Int, _ index: Int) -> Bool {
        let position = index + 1
        if a == 0 { return position == b }
        let diff = position - b
        return a > 0 ? (diff >= 0 && diff % a == 0) : (diff <= 0 && diff % a == 0)
    }

    private func matchNthChild(_ pl: UnsafePointer<UInt32>, _ n: JustNodePtr, fromEnd: Bool) -> Bool {
        let a = Int(Int32(bitPattern: pl[0])), b = Int(Int32(bitPattern: pl[1]))
        if pl[2] == 0 { return matchesNth(a, b, elementIndex(n, ofType: false, fromEnd: fromEnd)) }
        let of = pl + 3
        guard matchList(of, n) else { return false }
        guard let parent = n.pointee.parent else { return matchesNth(a, b, 0) }
        var index = 0
        var c = fromEnd ? parent.pointee.lastChild : parent.pointee.firstChild
        while let x = c {
            if x == n { return matchesNth(a, b, index) }
            if x.pointee.type == JustNodeType.element, matchList(of, x) { index += 1 }
            c = fromEnd ? x.pointee.prev : x.pointee.next
        }
        return false
    }

    // MARK: attributes

    private func findAttr(_ n: JustNodePtr, _ name: UInt32) -> JustDOMStr? {
        let r = JustNodeRef(n)
        if let v = r.attribute(name) { return v }
        if n.pointee.ns == JustNS.html || n.pointee.flags & JustNodeFlag.hasAttrs == 0 { return nil }
        // Foreign content keeps authored case (`viewBox`); the selector side is lowercased.
        guard let want = arena.sink.name(of: name) else { return nil }
        for i in 0..<r.attributeCount {
            if let nm = arena.sink.name(of: r.attributeName(at: i)), nm.lowercased() == want { return r.attributeValue(at: i) }
        }
        return nil
    }

    @inline(__always) private func autoInsensitive(_ name: UInt32) -> Bool {
        var i = Int((name &* 0x9E37_79B1) >> 25)
        while autoCI[i] != 0 { if autoCI[i] == name { return true }; i = (i + 1) & 127 }
        return false
    }

    private func matchAttribute(_ n: JustNodePtr, _ pl: UnsafePointer<UInt32>, _ flags: UInt32) -> Bool {
        guard let s = findAttr(n, pl[0]) else { return false }
        let op = flags & 15
        if op == JSelAttrOp.exists { return true }
        let cs = (flags >> 4) & 3
        let ci = cs == JSelAttrOp.csInsensitive || (cs == JSelAttrOp.csAuto && n.pointee.ns == JustNS.html && autoInsensitive(pl[0]))
        let v = UnsafePointer(pool + Int(pl[2]))
        let m = Int(pl[3])
        let len = s.count
        @inline(__always) func fold(_ u: UInt16) -> UInt16 { ci && u >= 65 && u <= 90 ? u | 0x20 : u }
        @inline(__always) func eqAt(_ off: Int) -> Bool {
            var i = 0
            while i < m { if fold(s.unit(off + i)) != fold(v[i]) { return false }; i += 1 }
            return true
        }
        switch op {
        case JSelAttrOp.equals: return len == m && eqAt(0)
        case JSelAttrOp.startsWithOrDash:
            if len == m { return eqAt(0) }
            return len > m && s.unit(m) == 0x2D && eqAt(0)
        case JSelAttrOp.prefix: return m > 0 && len >= m && eqAt(0)
        case JSelAttrOp.suffix: return m > 0 && len >= m && eqAt(len - m)
        case JSelAttrOp.substring:
            guard m > 0, len >= m else { return false }
            var off = 0
            while off + m <= len { if eqAt(off) { return true }; off += 1 }
            return false
        case JSelAttrOp.containsWord:
            guard m > 0 else { return false }
            @inline(__always) func ws(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0C || u == 0x0D }
            var i = 0
            while i < len {
                while i < len, ws(s.unit(i)) { i += 1 }
                let st = i
                while i < len, !ws(s.unit(i)) { i += 1 }
                if i - st == m && eqAt(st) { return true }
            }
            return false
        default: return false
        }
    }

    // MARK: link / interaction

    private func isLink(_ n: JustNodePtr) -> Bool {
        let t = lowerTag(n)
        guard t == at.a || t == at.area || t == at.link else { return false }
        return JustNodeRef(n).hasAttribute(at.href)
    }

    private func isSelfOrAncestor(_ n: JustNodePtr, of state: JustNodePtr?) -> Bool {
        var c = state
        while let x = c { if x == n { return true }; c = x.pointee.parent }
        return false
    }

    private func isTarget(_ n: JustNodePtr) -> Bool {
        let frag = interaction.targetFragment
        guard frag != 0 else { return false }
        let r = JustNodeRef(n)
        if r.idAtom == frag { return true }
        if lowerTag(n) == at.a, let nm = r.attribute(at.name) { return atomMatches(nm, frag) }
        return false
    }
    /// Does the attribute value spell the atom's name (code units)? Cold path (`<a name>` targets).
    private func atomMatches(_ s: JustDOMStr, _ atom: UInt32) -> Bool {
        guard let name = arena.sink.name(of: atom) else { return false }
        let u = Array(name.utf16)
        guard u.count == s.count else { return false }
        for i in 0..<u.count where s.unit(i) != u[i] { return false }
        return true
    }
    private func isSelfOrAncestorOfTarget(_ n: JustNodePtr) -> Bool {
        guard interaction.targetFragment != 0 else { return false }
        if isTarget(n) { return true }
        var x = n.pointee.firstChild
        while let c = x {
            if c.pointee.type == JustNodeType.element, isTarget(c) { return true }
            if let d = c.pointee.firstChild { x = d; continue }
            var cur = c
            x = nil
            while cur != n {
                if let s = cur.pointee.next { x = s; break }
                guard let up = cur.pointee.parent else { break }
                cur = up
            }
        }
        return false
    }

    // MARK: form state

    private func attrString(_ n: JustNodePtr, _ name: UInt32) -> String? {
        guard let s = JustNodeRef(n).attribute(name) else { return nil }
        var out = String.UnicodeScalarView()
        for i in 0..<s.count { out.append(Unicode.Scalar(UInt32(s.unit(i))) ?? "\u{FFFD}") }
        return String(out)
    }
    private func inputType(_ n: JustNodePtr) -> String { (attrString(n, at.type) ?? "text").lowercased() }

    private func formFact(_ n: JustNodePtr, _ q: UInt32) -> Int32 {
        if let f = interaction.formState { return f(interaction.hookContext, UnsafeMutableRawPointer(n), q) }
        return -1
    }

    private func matchesChecked(_ n: JustNodePtr) -> Bool {
        let t = lowerTag(n)
        if t == at.input {
            let ty = inputType(n)
            guard ty == "checkbox" || ty == "radio" else { return false }
            let f = formFact(n, JustFormQuery.checked)
            return f >= 0 ? f == 1 : JustNodeRef(n).hasAttribute(at.checked)
        }
        if t == at.option {
            let f = formFact(n, JustFormQuery.checked)
            return f >= 0 ? f == 1 : JustNodeRef(n).hasAttribute(at.selected)
        }
        return false
    }

    private func isDisableable(_ t: UInt32) -> Bool {
        t == at.input || t == at.button || t == at.select || t == at.textarea || t == at.fieldset || t == at.optgroup || t == at.option
    }

    /// Inherited from an ancestor `<fieldset disabled>` (except through its first `<legend>`).
    private func matchesDisabled(_ n: JustNodePtr) -> Bool {
        let t = lowerTag(n)
        guard isDisableable(t) else { return false }
        if JustNodeRef(n).hasAttribute(at.disabled) { return true }
        if t == at.fieldset { return false }
        var child = n
        var cur = n.pointee.parent
        while let a = cur {
            if lowerTag(a) == at.fieldset, a.pointee.type == JustNodeType.element, JustNodeRef(a).hasAttribute(at.disabled) {
                var k = a.pointee.firstChild
                while let x = k {
                    if x.pointee.type == JustNodeType.element, lowerTag(x) == at.legend {
                        if isSelfOrAncestor(x, of: child) { return false }
                        break
                    }
                    k = x.pointee.next
                }
                return true
            }
            child = a
            cur = a.pointee.parent
        }
        return false
    }
    private func matchesEnabled(_ n: JustNodePtr) -> Bool { isDisableable(lowerTag(n)) && !matchesDisabled(n) }

    private func isRequirable(_ n: JustNodePtr) -> Bool {
        let t = lowerTag(n)
        guard t == at.input || t == at.select || t == at.textarea else { return false }
        if t == at.input {
            switch inputType(n) {
            case "hidden", "range", "color", "submit", "reset", "button", "image": return false
            default: return true
            }
        }
        return true
    }

    private static let textual: Set<String> = ["text", "search", "url", "tel", "email", "password", "number", "date", "month", "week", "time", "datetime-local"]

    private func valueIsEmpty(_ n: JustNodePtr) -> Bool {
        let f = formFact(n, JustFormQuery.valueEmpty)
        if f >= 0 { return f == 1 }
        return (JustNodeRef(n).attribute(at.value)?.count ?? 0) == 0
    }

    private func matchesPlaceholderShown(_ n: JustNodePtr) -> Bool {
        let t = lowerTag(n)
        guard JustNodeRef(n).hasAttribute(at.placeholder) else { return false }
        if t == at.textarea {
            // With the host's state: the textarea's value (its text until edited), so a cleared one shows the placeholder.
            let f = formFact(n, JustFormQuery.valueEmpty)
            if f >= 0 { return f == 1 }
            var c = n.pointee.firstChild
            while let x = c { if x.pointee.type == JustNodeType.text, (JustNodeRef(x).data?.count ?? 0) > 0 { return false }; c = x.pointee.next }
            return valueIsEmpty(n)
        }
        guard t == at.input, Self.textual.contains(inputType(n)) else { return false }
        return valueIsEmpty(n)
    }

    private func matchesReadWrite(_ n: JustNodePtr) -> Bool {
        let t = lowerTag(n)
        if t == at.input || t == at.textarea {
            if t == at.input, !Self.textual.contains(inputType(n)) { return false }
            return !JustNodeRef(n).hasAttribute(at.readonly) && !matchesDisabled(n)
        }
        var cur: JustNodePtr? = n
        while let c = cur {
            if c.pointee.type == JustNodeType.element, let v = attrString(c, at.contenteditable)?.lowercased() {
                if v == "false" { return false }
                if v == "" || v == "true" || v == "plaintext-only" { return true }
            }
            cur = c.pointee.parent
        }
        return false
    }

    private func matchesIndeterminate(_ n: JustNodePtr) -> Bool {
        let t = lowerTag(n)
        if t == at.progress { return !JustNodeRef(n).hasAttribute(at.value) }
        guard t == at.input else { return false }
        let ty = inputType(n)
        if ty == "checkbox" {
            let f = formFact(n, JustFormQuery.indeterminate)
            return f >= 0 ? f == 1 : JustNodeRef(n).hasAttribute(at.indeterminate)
        }
        if ty == "radio" {
            let chk: () -> Bool = { [self] in
                let f = formFact(n, JustFormQuery.checked)
                return f >= 0 ? f == 1 : JustNodeRef(n).hasAttribute(at.checked)
            }
            if chk() { return false }
            guard let name = attrString(n, at.name), !name.isEmpty else { return true }
            var root = n
            while let p = langParent(root) { root = p }
            var cur = root.pointee.firstChild
            while let c = cur {
                if c.pointee.type == JustNodeType.element, lowerTag(c) == at.input, inputType(c) == "radio",
                   attrString(c, at.name) == name {
                    let f = formFact(c, JustFormQuery.checked)
                    if f >= 0 ? f == 1 : JustNodeRef(c).hasAttribute(at.checked) { return false }
                }
                if let d = c.pointee.firstChild { cur = d; continue }
                var x = c
                cur = nil
                while x != root {
                    if let s = x.pointee.next { cur = s; break }
                    guard let up = x.pointee.parent else { break }
                    x = up
                }
            }
            return true
        }
        return false
    }

    private func matchesDefault(_ n: JustNodePtr) -> Bool {
        let t = lowerTag(n)
        if t == at.option { return JustNodeRef(n).hasAttribute(at.selected) }
        if t == at.input {
            let ty = inputType(n)
            if ty == "checkbox" || ty == "radio" { return JustNodeRef(n).hasAttribute(at.checked) }
            if ty == "submit" || ty == "image" { return isDefaultSubmit(n) }
            return false
        }
        if t == at.button {
            guard (attrString(n, at.type) ?? "submit").lowercased() == "submit" else { return false }
            return isDefaultSubmit(n)
        }
        return false
    }

    private func isDefaultSubmit(_ n: JustNodePtr) -> Bool {
        var cur = n.pointee.parent
        var form: JustNodePtr?
        while let c = cur { if c.pointee.type == JustNodeType.element, lowerTag(c) == at.form { form = c; break }; cur = c.pointee.parent }
        guard let f = form else { return false }
        var x = f.pointee.firstChild
        while let c = x {
            if c.pointee.type == JustNodeType.element {
                let t = lowerTag(c)
                if t == at.button, (attrString(c, at.type) ?? "submit").lowercased() == "submit" { return c == n }
                if t == at.input { let ty = inputType(c); if ty == "submit" || ty == "image" { return c == n } }
            }
            if let d = c.pointee.firstChild { x = d; continue }
            var y = c
            x = nil
            while y != f {
                if let s = y.pointee.next { x = s; break }
                guard let up = y.pointee.parent else { break }
                y = up
            }
        }
        return false
    }

    private func matchesDefined(_ n: JustNodePtr) -> Bool {
        guard n.pointee.ns == JustNS.html else { return true }
        let t = lowerTag(n)
        let dashed: Bool
        if let d = dashCache[t] { dashed = d } else {
            dashed = arena.sink.name(of: t)?.contains("-") ?? false
            dashCache[t] = dashed
        }
        guard dashed else { return true }
        guard let f = interaction.isDefinedCustom else { return false }
        return f(interaction.hookContext, t)
    }

    // MARK: :lang / :dir

    private func matchesLang(_ n: JustNodePtr, _ pl: UnsafePointer<UInt32>) -> Bool {
        var cur: JustNodePtr? = n
        var lang: JustDOMStr?
        while let c = cur {
            if c.pointee.type == JustNodeType.element, c.pointee.flags & JustNodeFlag.hasLang != 0, let v = declaredLang(c) { lang = v; break }
            cur = langParent(c)
        }
        guard let s = lang, s.count > 0 else { return false }
        let len = s.count
        return withUnsafeTemporaryAllocation(of: UInt16.self, capacity: len) { buf in
            for i in 0..<len { var u = s.unit(i); if u >= 65 && u <= 90 { u |= 0x20 }; buf[i] = u }
            let l = UnsafePointer(buf.baseAddress!)
            let count = Int(pl[0])
            for r in 0..<count {
                let range = UnsafePointer(pool + Int(pl[1 + 2 * r]))
                if Self.extendedFilter(range, Int(pl[2 + 2 * r]), l, len) { return true }
            }
            return false
        }
    }

    /// RFC 4647 section 3.3.2 extended filtering (Selectors 4 section 7.2) over lowercased code units.
    static func extendedFilter(_ r: UnsafePointer<UInt16>, _ rn: Int, _ l: UnsafePointer<UInt16>, _ ln: Int) -> Bool {
        let dash: UInt16 = 0x2D, star: UInt16 = 0x2A
        if rn == 1 && r[0] == star { return true }
        @inline(__always) func end(_ b: UnsafePointer<UInt16>, _ n: Int, _ start: Int) -> Int {
            var i = start
            while i < n && b[i] != dash { i += 1 }
            return i
        }
        @inline(__always) func same(_ rs: Int, _ re: Int, _ ls: Int, _ le: Int) -> Bool {
            guard re - rs == le - ls else { return false }
            var i = 0
            while i < re - rs { if r[rs + i] != l[ls + i] { return false }; i += 1 }
            return true
        }
        let rEnd0 = end(r, rn, 0), lEnd0 = end(l, ln, 0)
        let rangeStar0 = rEnd0 == 1 && r[0] == star
        if !rangeStar0 && !same(0, rEnd0, 0, lEnd0) { return false }
        var rs = rEnd0 + 1, ls = lEnd0 + 1
        while rs <= rn {
            let re = end(r, rn, rs)
            if re - rs == 1 && r[rs] == star { rs = re + 1; continue }
            while true {
                guard ls <= ln else { return false }
                let le = end(l, ln, ls)
                if same(rs, re, ls, le) { ls = le + 1; break }
                if le - ls == 1 { return false }
                ls = le + 1
            }
            rs = re + 1
        }
        return true
    }

    private func resolvedRTL(_ n: JustNodePtr) -> Bool {
        var cur: JustNodePtr? = n
        while let c = cur {
            if c.pointee.type == JustNodeType.element, let v = JustNodeRef(c).attribute(at.dir) {
                let u = (0..<v.count).map { i -> UInt16 in let x = v.unit(i); return x >= 65 && x <= 90 ? x | 0x20 : x }
                if u == [0x72, 0x74, 0x6C] { return true }                 // rtl
                if u == [0x6C, 0x74, 0x72] || u == [0x61, 0x75, 0x74, 0x6F] { return false }   // ltr, auto
            }
            cur = langParent(c)
        }
        return false
    }
}
