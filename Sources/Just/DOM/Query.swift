// Query.swift
// Just DOM-04: querySelector / querySelectorAll / matches / closest on top of JustSelectorMatcher.
//
// Logic source: JeffJS DOM/CSSSelector.swift 2260-2455 (CSSQueryPlan: pseudo-element selectors dropped,
// rightmost-compound buckets for lists of >= 4 selectors, bounded plan cache) and DOMNode.swift 770-880
// (runQuery / closestMatching / matchesSelector / walkDescendantElements).
//
// PLANS. A `JustQueryPlan` is built once per compiled program (cached per matcher, keyed by program
// identity, bounded) and picks the cheapest correct strategy:
//   1. ID path     one selector whose subject compound requires `#id`, and the tree root is a Document or
//                  ShadowRoot (its id map exists): candidates come from the id map (sorted into tree order,
//                  filtered to strict descendants of the query root) and are verified with the full matcher.
//   2. Simple scan one compound made only of type / `#id` / `.class` (or `*`): a tight pre-order loop that
//                  decodes the ops once; no context, memo or Bloom machinery.
//   3. General     pre-order walk through raw node links. With >= 4 selectors the selectors are bucketed by
//                  the id / class / attribute / tag their subject requires, so an element tests only the
//                  selectors whose bucket key it carries. When any selector has ancestor keys the walk keeps a
//                  counting Bloom filter of the ancestors on a STACK (push when descending, pop when climbing).
// Results are borrowed `JustNodePtr`s in tree order (a `JustNodeList` the caller frees); `querySelector`
// stops at the first match. A subject can never be the query root itself (WebKit), but the root is `:scope`.
//
// Per-tag lists (D91) are NOT built here: the arena does not maintain them and a version-keyed lazy
// index only pays off for repeated queries between mutations, where the plan's tight scan is already
// ~1-2 ns per node; see the DOM-04 report.

import Foundation

// MARK: - Result list

/// A growable list of borrowed node pointers. Call `free()` when done.
nonisolated struct JustNodeList {
    private(set) var base: UnsafeMutablePointer<JustNodePtr>?
    private(set) var count = 0
    private var cap = 0
    init() {}
    mutating func append(_ p: JustNodePtr) {
        if count == cap {
            let nc = max(16, cap * 2)
            let nb = UnsafeMutablePointer<JustNodePtr>.allocate(capacity: nc)
            if let b = base { nb.update(from: b, count: count); b.deallocate() }
            base = nb; cap = nc
        }
        base![count] = p; count += 1
    }
    mutating func removeAll() { count = 0 }
    @inline(__always) subscript(i: Int) -> JustNodePtr { base![i] }
    mutating func swapAt(_ i: Int, _ j: Int) { let t = base![i]; base![i] = base![j]; base![j] = t }
    mutating func free() { base?.deallocate(); base = nil; count = 0; cap = 0 }
    var refs: [JustNodeRef] { (0..<count).map { JustNodeRef(base![$0]) } }
}

// MARK: - Atom buckets

/// atom -> list of selector indices (CSR layout, open addressing). Immutable after init.
nonisolated final class JustAtomBuckets {
    private let keys: UnsafeMutablePointer<UInt32>
    private let start: UnsafeMutablePointer<Int32>
    private let cnt: UnsafeMutablePointer<Int32>
    private let items: UnsafeMutablePointer<Int32>
    private let cap: Int
    let isEmpty: Bool

    init(_ pairs: [(UInt32, Int32)]) {
        isEmpty = pairs.isEmpty
        var groups: [UInt32: [Int32]] = [:]
        for (a, i) in pairs { groups[a, default: []].append(i) }
        var c = 4
        while c < groups.count * 2 + 2 { c *= 2 }
        cap = c
        keys = .allocate(capacity: c); keys.initialize(repeating: 0, count: c)
        start = .allocate(capacity: c); start.initialize(repeating: 0, count: c)
        cnt = .allocate(capacity: c); cnt.initialize(repeating: 0, count: c)
        items = .allocate(capacity: max(pairs.count, 1))
        var pos = 0
        for (a, list) in groups {
            var i = Int((a &* 0x9E37_79B1) >> 7) & (c - 1)
            while keys[i] != 0 { i = (i + 1) & (c - 1) }
            keys[i] = a; start[i] = Int32(pos); cnt[i] = Int32(list.count)
            for v in list { items[pos] = v; pos += 1 }
        }
    }
    deinit { keys.deallocate(); start.deallocate(); cnt.deallocate(); items.deallocate() }

    @inline(__always) func lookup(_ a: UInt32) -> (UnsafePointer<Int32>, Int)? {
        var i = Int((a &* 0x9E37_79B1) >> 7) & (cap - 1)
        while keys[i] != 0 {
            if keys[i] == a { return (UnsafePointer(items + Int(start[i])), Int(cnt[i])) }
            i = (i + 1) & (cap - 1)
        }
        return nil
    }
}

// MARK: - Plan

nonisolated final class JustQueryPlan {
    static let bucketThreshold = 4
    let program: JustSelectorProgram
    let sels: UnsafeMutablePointer<UnsafePointer<UInt32>>
    let n: Int
    /// A single compound of only tag / id / class ops (decoded): count (-1 = not simple), kinds and atoms.
    let simpleCount: Int
    let simpleKind: (UInt32, UInt32, UInt32, UInt32)
    let simpleAtom: (UInt32, UInt32, UInt32, UInt32)
    /// The id the single selector's subject requires (0 = none).
    let idKey: UInt32
    let bucketed: Bool
    let wantsFilter: Bool
    let wantsAttrKeys: Bool
    /// Per selector: every identifier an ancestor must carry (parser keys + attribute names), CSR layout.
    let ancKeys: UnsafeMutablePointer<UInt32>
    let ancStart: UnsafeMutablePointer<Int32>
    let unkeyed: [Int32]
    let byID: JustAtomBuckets, byClass: JustAtomBuckets, byAttr: JustAtomBuckets, byTag: JustAtomBuckets

    init(_ p: JustSelectorProgram) {
        program = p
        var list: [UnsafePointer<UInt32>] = []
        for i in 0..<p.count {
            let s = p.selector(i)
            if JustSelectorProgram.pseudoElement(s) == nil { list.append(s) }
        }
        n = list.count
        sels = .allocate(capacity: max(n, 1))
        for (i, s) in list.enumerated() { sels[i] = s }

        func ops(_ c: UnsafePointer<UInt32>) -> [(kind: UInt32, pl: UnsafePointer<UInt32>)] {
            var out: [(UInt32, UnsafePointer<UInt32>)] = []
            var q = c + 3 + Int(c[1] >> 16)
            for _ in 0..<Int(c[2]) {
                out.append((JSelOp.kind(q[0]), q + 1))
                q += 1 + JSelOp.payloadCount(q[0])
            }
            return out
        }
        var sk: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0), sa: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        var sc = -1
        var idk: UInt32 = 0
        if n == 1 {
            let c0 = list[0] + 4
            let o = ops(c0)
            for e in o where e.kind == JSelOp.id { idk = e.pl[0]; break }
            if (c0[1] & 0xFF) == 0, o.count <= 4,
               o.allSatisfy({ $0.kind == JSelOp.tag || $0.kind == JSelOp.id || $0.kind == JSelOp.cls }) {
                sc = o.count
                var ks = [UInt32](repeating: 0, count: 4), as_ = [UInt32](repeating: 0, count: 4)
                for (i, e) in o.enumerated() { ks[i] = e.kind; as_[i] = e.pl[0] }
                sk = (ks[0], ks[1], ks[2], ks[3]); sa = (as_[0], as_[1], as_[2], as_[3])
            }
        }
        simpleCount = sc; simpleKind = sk; simpleAtom = sa; idKey = idk

        var wants = false, wantsAttr = false
        var keyList: [UInt32] = []
        var starts: [Int32] = [0]
        for s in list {
            var c = s + 4
            var comb = c[1] & 0xFF
            while comb != 0 {
                let left = c + Int(c[0])
                if comb == JSelCombinator.descendant || comb == JSelCombinator.child {
                    for j in 0..<Int(left[1] >> 16) { keyList.append(left[3 + j]) }
                    for e in ops(left) where e.kind == JSelOp.attribute {
                        keyList.append(justSelectorKeyHash(JSelKey.attribute, e.pl[0])); wantsAttr = true
                    }
                }
                c = left; comb = c[1] & 0xFF
            }
            starts.append(Int32(keyList.count))
        }
        wants = !keyList.isEmpty
        wantsFilter = wants; wantsAttrKeys = wantsAttr
        ancKeys = .allocate(capacity: max(keyList.count, 1))
        for (i, k) in keyList.enumerated() { ancKeys[i] = k }
        ancStart = .allocate(capacity: starts.count)
        for (i, v) in starts.enumerated() { ancStart[i] = v }

        bucketed = n >= Self.bucketThreshold
        var ids: [(UInt32, Int32)] = [], cls: [(UInt32, Int32)] = [], attrs: [(UInt32, Int32)] = [], tags: [(UInt32, Int32)] = []
        var loose: [Int32] = []
        if bucketed {
            for (i, s) in list.enumerated() {
                var id: UInt32 = 0, cl: UInt32 = 0, tg: UInt32 = 0, at: UInt32 = 0
                for e in ops(s + 4) {
                    switch e.kind {
                    case JSelOp.id: if id == 0 { id = e.pl[0] }
                    case JSelOp.cls: if cl == 0 { cl = e.pl[0] }
                    case JSelOp.tag: if tg == 0 { tg = e.pl[0] }
                    case JSelOp.attribute: if at == 0 { at = e.pl[0] }
                    default: break
                    }
                }
                if id != 0 { ids.append((id, Int32(i))) }
                else if cl != 0 { cls.append((cl, Int32(i))) }
                else if at != 0 { attrs.append((at, Int32(i))) }
                else if tg != 0 { tags.append((tg, Int32(i))) }
                else { loose.append(Int32(i)) }
            }
        }
        unkeyed = loose
        byID = JustAtomBuckets(ids); byClass = JustAtomBuckets(cls); byAttr = JustAtomBuckets(attrs); byTag = JustAtomBuckets(tags)
    }
    deinit { sels.deallocate(); ancKeys.deallocate(); ancStart.deallocate() }
}

/// Adapter so the selector parser interns into the arena's atom table.
nonisolated struct JustArenaSelectorAtoms: JustSelectorAtomSink {
    let arena: JustArena
    mutating func atom(_ units: UnsafeBufferPointer<UInt16>) -> UInt32 { arena.s.pointee.sink.atom(utf16: units) }
}

// MARK: - Query API

nonisolated private let justPlanCacheCapacity = 64

nonisolated extension JustSelectorMatcher {

    /// Compiled program for a selector string (cached; interns through the arena's atom table).
    func compile(_ selector: String) -> JustSelectorProgram {
        var a = JustArenaSelectorAtoms(arena: arena)
        return selectorCache.program(for: selector, atoms: &a)
    }
    func compile(units: UnsafeBufferPointer<UInt16>) -> JustSelectorProgram {
        var a = JustArenaSelectorAtoms(arena: arena)
        return selectorCache.program(for: units, atoms: &a)
    }

    func plan(for p: JustSelectorProgram) -> JustQueryPlan {
        let key = ObjectIdentifier(p)
        if let hit = planStore[key] { return hit }
        if planStore.count >= justPlanCacheCapacity { planStore.removeAll() }
        let plan = JustQueryPlan(p)
        planStore[key] = plan   // holds `p` strongly, so the identity cannot be reused
        return plan
    }

    // MARK: matches / closest

    /// `Element.matches`: `:scope` is the element itself unless `scope` is given. Pseudo-element selectors
    /// never match.
    func matches(_ p: JustSelectorProgram, _ node: JustNodeRef, scope: JustNodeRef? = nil) -> Bool {
        guard node.isElement, p.isValid else { return false }
        bind(p)
        ctx = JustMatchContext(scope: (scope ?? node).p, shadowHost: nil)
        return matchesAny(node: node.p)
    }

    /// `Element.closest`: nearest inclusive ancestor element matching; stops at a shadow root.
    func closest(_ p: JustSelectorProgram, from node: JustNodeRef) -> JustNodeRef? {
        guard p.isValid else { return nil }
        bind(p)
        ctx = JustMatchContext(scope: node.p, shadowHost: nil)
        var cur: JustNodePtr? = node.isElement ? node.p : selParent(node.p)
        while let c = cur {
            if c.pointee.type == JustNodeType.element, matchesAny(node: c) { return JustNodeRef(c) }
            cur = selParent(c)
        }
        return nil
    }

    // MARK: querySelector / querySelectorAll

    func querySelector(_ p: JustSelectorProgram, _ root: JustNodeRef) -> JustNodeRef? {
        var out = JustNodeList()
        defer { out.free() }
        run(p, root, limit: 1, &out)
        return out.count > 0 ? JustNodeRef(out[0]) : nil
    }

    /// Appends every match under `root` (excluding `root`) in tree order to `out`.
    func querySelectorAll(_ p: JustSelectorProgram, _ root: JustNodeRef, into out: inout JustNodeList) {
        run(p, root, limit: Int.max, &out)
    }

    func querySelectorAll(_ selector: String, _ root: JustNodeRef) -> [JustNodeRef] {
        var out = JustNodeList()
        defer { out.free() }
        querySelectorAll(compile(selector), root, into: &out)
        return out.refs
    }

    private func run(_ prog: JustSelectorProgram, _ root: JustNodeRef, limit: Int, _ out: inout JustNodeList) {
        guard prog.isValid else { return }
        let plan = self.plan(for: prog)
        guard plan.n > 0 else { return }
        bind(prog)
        ctx = JustMatchContext(scope: root.p, shadowHost: nil)
        checkMemos()
        if plan.idKey != 0, scanByID(plan, root.p, limit, &out) { return }
        if plan.simpleCount >= 0 { scanSimple(plan, root.p, limit, &out); return }
        scanGeneral(plan, root.p, limit, &out)
    }

    // MARK: strategy 1: id map

    private func scanByID(_ plan: JustQueryPlan, _ root: JustNodePtr, _ limit: Int, _ out: inout JustNodeList) -> Bool {
        var top = root
        while let q = top.pointee.parent { top = q }
        guard top.pointee.type == JustNodeType.document || top.pointee.type == JustNodeType.shadowRoot,
              let m = top.pointee.ext?.pointee.idMap else { return false }
        let atom = plan.idKey
        var cands = JustNodeList()
        defer { cands.free() }
        let cap = Int(m.pointee.cap)
        var i = Int((atom &* 0x9E37_79B1) & UInt32(cap - 1))
        while m.pointee.slots[i].atom != 0 {
            if m.pointee.slots[i].atom == atom, let nd = m.pointee.slots[i].node { cands.append(nd) }
            i = (i + 1) & (cap - 1)
        }
        // tree order (insertion sort; ids are nearly always unique)
        var a = 1
        while a < cands.count {
            var b = a
            while b > 0, JustNodeRef(cands[b - 1]).compareTreeOrder(JustNodeRef(cands[b])) > 0 { cands.swapAt(b - 1, b); b -= 1 }
            a += 1
        }
        let sel = plan.sels[0]
        for k in 0..<cands.count {
            let nd = cands[k]
            if nd == root { continue }
            if root != top, !JustNodeRef(nd).isDescendant(of: JustNodeRef(root)) { continue }
            if matchComplex(sel, nd, nil) {
                out.append(nd)
                if out.count >= limit { break }
            }
        }
        return true
    }

    // MARK: strategy 2: one simple compound

    private func scanSimple(_ plan: JustQueryPlan, _ root: JustNodePtr, _ limit: Int, _ out: inout JustNodeList) {
        let cnt = plan.simpleCount
        let k = [plan.simpleKind.0, plan.simpleKind.1, plan.simpleKind.2, plan.simpleKind.3]
        let a = [plan.simpleAtom.0, plan.simpleAtom.1, plan.simpleAtom.2, plan.simpleAtom.3]
        k.withUnsafeBufferPointer { kp in a.withUnsafeBufferPointer { ap in
            var n = root.pointee.firstChild
            while let x = n {
                if x.pointee.type == JustNodeType.element {
                    var ok = true
                    var i = 0
                    while i < cnt {
                        switch kp[i] {
                        case JSelOp.tag: ok = lowerTag(x) == ap[i]
                        case JSelOp.id: ok = x.pointee.flags & JustNodeFlag.hasID != 0 && JustNodeRef(x).idAtom == ap[i]
                        default: ok = JustNodeRef(x).hasClass(ap[i])
                        }
                        if !ok { break }
                        i += 1
                    }
                    if ok { out.append(x); if out.count >= limit { return } }
                }
                if let c = x.pointee.firstChild { n = c; continue }
                var cur = x
                n = nil
                while true {
                    if let s = cur.pointee.next { n = s; break }
                    guard let up = cur.pointee.parent, up != root else { break }
                    cur = up
                }
            }
        } }
    }

    // MARK: strategy 3: general walk

    @inline(__always)
    private func matchPlanned(_ plan: JustQueryPlan, _ i: Int, _ x: JustNodePtr, _ f: JustAncestorFilter?) -> Bool {
        let a = Int(plan.ancStart[i]), b = Int(plan.ancStart[i + 1])
        return matchComplex(plan.sels[i], x, f, keys: UnsafePointer(plan.ancKeys + a), keyCount: b - a)
    }

    @inline(__always)
    private func planMatches(_ plan: JustQueryPlan, _ x: JustNodePtr, _ f: JustAncestorFilter?) -> Bool {
        if !plan.bucketed {
            var i = 0
            while i < plan.n { if matchPlanned(plan, i, x, f) { return true }; i += 1 }
            return false
        }
        @inline(__always) func test(_ l: UnsafePointer<Int32>, _ c: Int) -> Bool {
            var i = 0
            while i < c { if matchPlanned(plan, Int(l[i]), x, f) { return true }; i += 1 }
            return false
        }
        for i in plan.unkeyed { if matchPlanned(plan, Int(i), x, f) { return true } }
        if !plan.byTag.isEmpty, let (l, c) = plan.byTag.lookup(lowerTag(x)), test(l, c) { return true }
        let fl = x.pointee.flags
        if !plan.byID.isEmpty, fl & JustNodeFlag.hasID != 0 {
            let id = JustNodeRef(x).idAtom
            if id != 0, let (l, c) = plan.byID.lookup(id), test(l, c) { return true }
        }
        if !plan.byClass.isEmpty, fl & JustNodeFlag.hasClass != 0 {
            for cl in JustNodeRef(x).classTokens() { if let (l, c) = plan.byClass.lookup(cl), test(l, c) { return true } }
        }
        if !plan.byAttr.isEmpty, fl & JustNodeFlag.hasAttrs != 0 {
            let r = JustNodeRef(x)
            for i in 0..<r.attributeCount { if let (l, c) = plan.byAttr.lookup(r.attributeName(at: i)), test(l, c) { return true } }
        }
        return false
    }

    private func scanGeneral(_ plan: JustQueryPlan, _ root: JustNodePtr, _ limit: Int, _ out: inout JustNodeList) {
        let useFilter = plan.wantsFilter
        let f = scanFilter
        f.attrKeys = plan.wantsAttrKeys
        if useFilter { pushAncestorsAndSelf(root, on: f) }
        defer { f.subject = nil }
        var n = root.pointee.firstChild
        while let x = n {
            if x.pointee.type == JustNodeType.element {
                f.subject = x
                if planMatches(plan, x, useFilter ? f : nil) {
                    out.append(x)
                    if out.count >= limit { return }
                }
            }
            if let c = x.pointee.firstChild {
                if useFilter { push(x, on: f) }
                n = c
                continue
            }
            var cur = x
            n = nil
            while true {
                if let s = cur.pointee.next { n = s; break }
                guard let up = cur.pointee.parent, up != root else { break }
                if useFilter { f.pop() }
                cur = up
            }
        }
    }
}
