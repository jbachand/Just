// InlineStyle.swift (DOM-10)
//
// `element.style` over a parsed declaration block kept in the node's ext record (`JustNodeExt.inlineStyle`),
// synced with the `style` attribute.
//
// MODEL
//  * One `JustStyleBlock` per element that has been touched through `element.style` (malloc'd, opaque to the
//    arena). It holds the ordered declarations (name string, value string, important bit) and the attribute
//    cell it stands for (`synced`, retained). The block is valid while the attribute's current text equals
//    `synced` (pointer-equal cell, else content-equal); any other writer of `style` (setAttribute, the parser,
//    innerHTML) makes the next access re-parse. A write edits the block, serialises it and stores the text as
//    the `style` attribute: one parse per element across any number of property writes.
//  * CSSOM semantics without a property table (the style system owns grammars): names are ASCII-lowercased
//    unless custom (`--*`), shorthands pass through as written (no expansion), a value is accepted when it is
//    non-empty after trimming, has balanced brackets/strings/comments, and no top-level `;` or `!`.
//    Priority must be "" or ASCII-case-insensitive "important", else the call is ignored.
//  * Order: `setProperty` of an existing name updates in place (CSSOM, WebKit); parsing text with a repeated
//    name keeps the last occurrence at its last position (WebKit's filterProperties).
//  * Serialisation (WebKit `cssText`): `name: value[ !important];` joined by one space; empty block -> "".
//
// OWNERSHIP
//  * Strings (`JustDOMStr`) returned by getters are +1 owned by the caller. Arguments are borrowed.
//  * The block is freed by `JustInlineStyleStore.destroy(_:)`, which the arena's `willFree` hook (or the
//    wrapper layer) must call for every dying node; it is a no-op when the node has no block.
//  * Attribute writes go through `arena.setAttr` unless the host installs a writer (DOM-06's mutation path:
//    observer records, reactions). The writer receives a borrowed value and must store (retain) it.
//
// Not hot-path-free: parse and serialise use scratch Swift arrays (one allocation per write), the lookups
// and getters are allocation-free apart from the +1 result strings.

import Foundation

/// Stores `value` (a JustDOMStrHeader*, borrowed; retain it) as attribute `name` of `node` (a JustNode*), running whatever mutation machinery the
/// host wires (observer records, reactions). `ctx` is the pointer given at store creation.
typealias JustAttrWriter = @convention(c)
    (UnsafeMutableRawPointer?, UnsafeMutableRawPointer, UInt32, UnsafeMutableRawPointer) -> Void

nonisolated struct JustStyleDecl {
    var name: UnsafeMutablePointer<JustDOMStrHeader>     // owned; lowercased unless custom property
    var value: UnsafeMutablePointer<JustDOMStrHeader>    // owned
    var important: Bool
}

nonisolated struct JustStyleBlock {
    var decls: UnsafeMutablePointer<JustStyleDecl>?
    var count: UInt32
    var cap: UInt32
    var valid: Bool
    var synced: UnsafeMutablePointer<JustDOMStrHeader>?  // owned; nil = attribute was absent
}

nonisolated enum JustCSSChar {
    @inline(__always) static func isWS(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0C || u == 0x0D }
    @inline(__always) static func lower(_ u: UInt16) -> UInt16 { u >= 0x41 && u <= 0x5A ? u + 32 : u }
    @inline(__always) static func isNameChar(_ u: UInt16) -> Bool {
        (u >= 0x61 && u <= 0x7A) || (u >= 0x41 && u <= 0x5A) || (u >= 0x30 && u <= 0x39) || u == 0x2D || u == 0x5F || u >= 0x80
    }
}

nonisolated struct JustInlineStyleStore {
    let arena: JustArena
    let styleAtom: UInt32
    let writer: JustAttrWriter?
    let writerCtx: UnsafeMutableRawPointer?

    nonisolated(unsafe) static var liveBlocks = 0

    init(arena: JustArena, writer: JustAttrWriter? = nil, writerCtx: UnsafeMutableRawPointer? = nil) {
        self.arena = arena
        self.styleAtom = arena.atom("style")
        self.writer = writer
        self.writerCtx = writerCtx
    }

    // MARK: block lifecycle

    @inline(__always) private func blockPtr(_ node: JustNodeRef) -> UnsafeMutablePointer<JustStyleBlock>? {
        node.ext?.pointee.inlineStyle?.assumingMemoryBound(to: JustStyleBlock.self)
    }

    private func ensureBlock(_ node: JustNodeRef) -> UnsafeMutablePointer<JustStyleBlock> {
        if let b = blockPtr(node) { return b }
        let b = UnsafeMutablePointer<JustStyleBlock>.allocate(capacity: 1)
        b.initialize(to: JustStyleBlock(decls: nil, count: 0, cap: 0, valid: false, synced: nil))
        node.ensureExt().pointee.inlineStyle = UnsafeMutableRawPointer(b)
        JustInlineStyleStore.liveBlocks += 1
        return b
    }

    private static func clear(_ b: UnsafeMutablePointer<JustStyleBlock>) {
        if let d = b.pointee.decls {
            for i in 0..<Int(b.pointee.count) { JustDOMStr(h: d[i].name).release(); JustDOMStr(h: d[i].value).release() }
        }
        b.pointee.count = 0
    }

    /// Frees the node's block (call from the arena's `willFree`). No-op without one.
    static func destroy(_ node: JustNodePtr) {
        guard let e = node.pointee.ext, let raw = e.pointee.inlineStyle else { return }
        let b = raw.assumingMemoryBound(to: JustStyleBlock.self)
        clear(b)
        b.pointee.decls?.deallocate()
        if let s = b.pointee.synced { JustDOMStr(h: s).release() }
        b.deallocate()
        e.pointee.inlineStyle = nil
        liveBlocks -= 1
    }

    /// Number of declarations in the node's block (parses if stale). 0 without a style attribute.
    func length(_ node: JustNodeRef) -> Int {
        guard let b = syncedBlock(node) else { return 0 }
        return Int(b.pointee.count)
    }

    /// True when the block currently stands for the attribute (no re-parse needed). For tests.
    func isInSync(_ node: JustNodeRef) -> Bool {
        guard let b = blockPtr(node), b.pointee.valid else { return false }
        return Self.same(b.pointee.synced, node.attribute(styleAtom))
    }

    @inline(__always) private static func same(_ a: UnsafeMutablePointer<JustDOMStrHeader>?, _ b: JustDOMStr?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let x?, let y?): return JustDOMStr(h: x).equals(y)
        default: return false
        }
    }

    /// The block for reading: nil when the element has no `style` attribute and no block (empty).
    private func syncedBlock(_ node: JustNodeRef) -> UnsafeMutablePointer<JustStyleBlock>? {
        let attr = node.attribute(styleAtom)
        if blockPtr(node) == nil && attr == nil { return nil }
        return sync(node, attr)
    }

    private func sync(_ node: JustNodeRef, _ attr: JustDOMStr?) -> UnsafeMutablePointer<JustStyleBlock> {
        let b = ensureBlock(node)
        if b.pointee.valid, Self.same(b.pointee.synced, attr) { return b }
        Self.clear(b)
        if let old = b.pointee.synced { JustDOMStr(h: old).release() }
        b.pointee.synced = attr.map { $0.retain().h }
        b.pointee.valid = true
        if let a = attr { parse(a, into: b) }
        return b
    }

    // MARK: declaration list editing

    private func find(_ b: UnsafeMutablePointer<JustStyleBlock>, _ name: JustDOMStr, custom: Bool) -> Int? {
        guard let d = b.pointee.decls else { return nil }
        for i in 0..<Int(b.pointee.count) where Self.nameEquals(JustDOMStr(h: d[i].name), name, custom: custom) { return i }
        return nil
    }

    private static func nameEquals(_ stored: JustDOMStr, _ q: JustDOMStr, custom: Bool) -> Bool {
        let n = stored.count
        guard n == q.count else { return false }
        if custom { for i in 0..<n where stored.unit(i) != q.unit(i) { return false } }
        else { for i in 0..<n where stored.unit(i) != JustCSSChar.lower(q.unit(i)) { return false } }
        return true
    }

    private func append(_ b: UnsafeMutablePointer<JustStyleBlock>, name: JustDOMStr, value: JustDOMStr, important: Bool, custom: Bool) {
        if b.pointee.count == b.pointee.cap {
            let ncap = max(4, b.pointee.cap * 2)
            let nd = UnsafeMutablePointer<JustStyleDecl>.allocate(capacity: Int(ncap))
            if let od = b.pointee.decls { nd.moveInitialize(from: od, count: Int(b.pointee.count)); od.deallocate() }
            b.pointee.decls = nd
            b.pointee.cap = ncap
        }
        let stored: JustDOMStr
        if custom { stored = name.retain() } else { stored = lowered(name) }
        b.pointee.decls![Int(b.pointee.count)] = JustStyleDecl(name: stored.h, value: value.retain().h, important: important)
        b.pointee.count += 1
    }

    private func lowered(_ s: JustDOMStr) -> JustDOMStr {
        var needs = false
        let n = s.count
        for i in 0..<n { let u = s.unit(i); if u >= 0x41 && u <= 0x5A { needs = true; break } }
        if !needs { return s.retain() }
        var u = [UInt16](); u.reserveCapacity(n)
        for i in 0..<n { u.append(JustCSSChar.lower(s.unit(i))) }
        return u.withUnsafeBufferPointer { arena.string(utf16: $0) }
    }

    private func remove(_ b: UnsafeMutablePointer<JustStyleBlock>, at i: Int) {
        let d = b.pointee.decls!
        JustDOMStr(h: d[i].name).release(); JustDOMStr(h: d[i].value).release()
        let n = Int(b.pointee.count)
        if i + 1 < n { (d + i).moveInitialize(from: d + i + 1, count: n - i - 1) }
        b.pointee.count -= 1
    }

    // MARK: validation

    /// A declaration name this store accepts: a non-empty identifier-ish run (no table of known properties).
    private static func validName(_ s: JustDOMStr) -> Bool {
        let n = s.count
        guard n > 0 else { return false }
        for i in 0..<n where !JustCSSChar.isNameChar(s.unit(i)) { return false }
        let u0 = s.unit(0)
        if u0 >= 0x30 && u0 <= 0x39 { return false }
        if u0 == 0x2D, n >= 2, s.unit(1) >= 0x30 && s.unit(1) <= 0x39 { return false }
        if n == 1 && u0 == 0x2D { return false }
        return true
    }
    private static func isCustom(_ s: JustDOMStr) -> Bool { s.count >= 2 && s.unit(0) == 0x2D && s.unit(1) == 0x2D }

    /// Scans a declaration value. Returns the cleaned units (comments removed, trimmed) and the position of a
    /// top-level `!` (or nil); `ok` false for unbalanced/terminated input when `strict`.
    private struct Scan { var units: [UInt16]; var bang: Int?; var bangCount: Int; var ok: Bool; var end: Int }

    /// Scans units from `from`, stopping at a top-level `;` (not consumed). `strict`: a top-level `;` is not
    /// the end but invalidates (setProperty); an unterminated construct invalidates.
    private static func scanValue(_ s: JustDOMStr, from: Int, strict: Bool) -> Scan {
        let n = s.count
        var out = [UInt16](); out.reserveCapacity(n - from)
        var stack = [UInt16]()
        var i = from
        var bang: Int? = nil, bangs = 0
        var ok = true
        while i < n {
            let u = s.unit(i)
            if u == 0x2F, i + 1 < n, s.unit(i + 1) == 0x2A {                     // comment
                var j = i + 2
                var closed = false
                while j < n { if s.unit(j) == 0x2A, j + 1 < n, s.unit(j + 1) == 0x2F { j += 2; closed = true; break }; j += 1 }
                if !closed { j = n; if strict { ok = false } }
                if let l = out.last, !JustCSSChar.isWS(l), j < n { out.append(0x20) }
                i = j; continue
            }
            if u == 0x5C {                                                        // escape
                out.append(u); i += 1
                if i < n { out.append(s.unit(i)); i += 1 }
                continue
            }
            if u == 0x22 || u == 0x27 {                                           // string
                out.append(u); i += 1
                var closed = false
                while i < n {
                    let c = s.unit(i)
                    if c == 0x5C { out.append(c); i += 1; if i < n { out.append(s.unit(i)); i += 1 }; continue }
                    if c == 0x0A { break }                                        // bad string
                    out.append(c); i += 1
                    if c == u { closed = true; break }
                }
                if !closed { if i < n || strict { ok = false }; if i >= n { break } }
                continue
            }
            if u == 0x28 || u == 0x5B || u == 0x7B { stack.append(u == 0x28 ? 0x29 : u == 0x5B ? 0x5D : 0x7D); out.append(u); i += 1; continue }
            if u == 0x29 || u == 0x5D || u == 0x7D {
                if let top = stack.last, top == u { stack.removeLast(); out.append(u); i += 1; continue }
                ok = false; out.append(u); i += 1; continue                       // stray closer
            }
            if stack.isEmpty {
                if u == 0x3B { if strict { ok = false; out.append(u); i += 1; continue }; break }
                if u == 0x21 { bangs += 1; if bang == nil { bang = out.count } }
            }
            out.append(u); i += 1
        }
        if strict && !stack.isEmpty { ok = false }
        return Scan(units: out, bang: bang, bangCount: bangs, ok: ok, end: i)
    }

    private static func trimmed(_ u: ArraySlice<UInt16>) -> ArraySlice<UInt16> {
        var a = u.startIndex, b = u.endIndex
        while a < b, JustCSSChar.isWS(u[a]) { a += 1 }
        while b > a, JustCSSChar.isWS(u[b - 1]) { b -= 1 }
        return u[a..<b]
    }

    private static func isImportant(_ u: ArraySlice<UInt16>) -> Bool {
        let t = trimmed(u)
        let word: [UInt16] = Array("important".utf16)
        guard t.count == word.count else { return false }
        for (k, c) in t.enumerated() where JustCSSChar.lower(c) != word[k] { return false }
        return true
    }

    // MARK: parse

    private func parse(_ text: JustDOMStr, into b: UnsafeMutablePointer<JustStyleBlock>) {
        let n = text.count
        var i = 0
        while i < n {
            while i < n {
                let u = text.unit(i)
                if JustCSSChar.isWS(u) || u == 0x3B { i += 1 }
                else if u == 0x2F, i + 1 < n, text.unit(i + 1) == 0x2A {            // comment between declarations
                    i += 2
                    while i < n, !(text.unit(i) == 0x2A && i + 1 < n && text.unit(i + 1) == 0x2F) { i += 1 }
                    i = min(n, i + 2)
                } else { break }
            }
            if i >= n { break }
            // name
            let ns = i
            var j = i
            while j < n, text.unit(j) != 0x3A, text.unit(j) != 0x3B { j += 1 }
            if j >= n || text.unit(j) == 0x3B {              // no colon: skip this declaration
                // skip to the end of the (balanced) declaration
                let sc = Self.scanValue(text, from: ns, strict: false)
                i = max(sc.end, ns + 1)
                continue
            }
            var ne = j
            while ne > ns, JustCSSChar.isWS(text.unit(ne - 1)) { ne -= 1 }
            let nameStr = Self.slice(arena, text, ns, ne)
            let valid = Self.validName(nameStr)
            let custom = Self.isCustom(nameStr)
            let sc = Self.scanValue(text, from: j + 1, strict: false)
            i = sc.end
            defer { nameStr.release() }
            guard valid else { continue }
            var body = Self.trimmed(sc.units[...])
            var important = false
            if sc.bangCount > 0 {
                guard sc.bangCount == 1, let bp = sc.bang else { continue }
                let after = sc.units[(bp + 1)...]
                guard Self.isImportant(after) else { continue }
                important = true
                body = Self.trimmed(sc.units[..<bp])
            }
            if !sc.ok { continue }
            if body.isEmpty && !custom { continue }
            let v = body.withUnsafeBufferPointer { arena.string(utf16: $0) }
            if let k = find(b, nameStr, custom: custom) { remove(b, at: k) }
            append(b, name: nameStr, value: v, important: important, custom: custom)
            v.release()
        }
    }

    private static func slice(_ arena: JustArena, _ s: JustDOMStr, _ a: Int, _ b: Int) -> JustDOMStr {
        var u = [UInt16](); u.reserveCapacity(b - a)
        for i in a..<b { u.append(s.unit(i)) }
        return u.withUnsafeBufferPointer { arena.string(utf16: $0) }
    }

    // MARK: serialise and commit

    private func serialize(_ b: UnsafeMutablePointer<JustStyleBlock>) -> JustDOMStr {
        var u = [UInt16]()
        let n = Int(b.pointee.count)
        if let d = b.pointee.decls {
            for i in 0..<n {
                if i > 0 { u.append(0x20) }
                let nm = JustDOMStr(h: d[i].name), v = JustDOMStr(h: d[i].value)
                for k in 0..<nm.count { u.append(nm.unit(k)) }
                u.append(0x3A); u.append(0x20)
                for k in 0..<v.count { u.append(v.unit(k)) }
                if d[i].important { u.append(contentsOf: Array(" !important".utf16)) }
                u.append(0x3B)
            }
        }
        return u.withUnsafeBufferPointer { arena.string(utf16: $0) }
    }

    /// Writes the serialisation as the `style` attribute and records it as the synced text.
    private func commit(_ node: JustNodeRef, _ b: UnsafeMutablePointer<JustStyleBlock>) {
        let text = serialize(b)
        write(node, text)
        if let old = b.pointee.synced { JustDOMStr(h: old).release() }
        b.pointee.synced = node.attribute(styleAtom).map { $0.retain().h } ?? text.retain().h
        b.pointee.valid = true
        text.release()
    }

    private func write(_ node: JustNodeRef, _ text: JustDOMStr) {
        if let w = writer { w(writerCtx, UnsafeMutableRawPointer(node.p), styleAtom, UnsafeMutableRawPointer(text.h)) }
        else { arena.setAttr(node, name: styleAtom, value: text) }
    }

    // MARK: CSSStyleDeclaration operations

    /// `getPropertyValue(name)`: +1 string ("" when absent).
    func propertyValue(_ node: JustNodeRef, _ name: JustDOMStr) -> JustDOMStr {
        if let b = syncedBlock(node) {
            let custom = Self.isCustom(name)
            if let i = find(b, name, custom: custom) { return JustDOMStr(h: b.pointee.decls![i].value).retain() }
        }
        return arena.string("")
    }

    /// `getPropertyPriority(name)`: "important" or "" (+1).
    func propertyPriority(_ node: JustNodeRef, _ name: JustDOMStr) -> JustDOMStr {
        if let b = syncedBlock(node), let i = find(b, name, custom: Self.isCustom(name)), b.pointee.decls![i].important {
            return arena.string("important")
        }
        return arena.string("")
    }

    /// `setProperty(name, value, priority)`. An empty value removes. True when the attribute was written;
    /// false when the call is ignored (invalid name/value/priority) or removed nothing.
    @discardableResult
    func setProperty(_ node: JustNodeRef, name: JustDOMStr, value: JustDOMStr, priority: JustDOMStr) -> Bool {
        guard node.isElement, Self.validName(name) else { return false }
        let custom = Self.isCustom(name)
        if value.count == 0 { return removeProperty(node, name, discardOld: true) }
        var important = false
        if priority.count > 0 {
            guard Self.isImportant(unitsOf(priority)) else { return false }
            important = true
        }
        let sc = Self.scanValue(value, from: 0, strict: true)
        guard sc.ok, sc.bangCount == 0 else { return false }
        let body = Self.trimmed(sc.units[...])
        if body.isEmpty { return removeProperty(node, name, discardOld: true) }
        let v: JustDOMStr
        if body.count == value.count { v = value.retain() }          // nothing was trimmed or stripped
        else { v = body.withUnsafeBufferPointer { arena.string(utf16: $0) } }
        defer { v.release() }
        let b = sync(node, node.attribute(styleAtom))
        if let i = find(b, name, custom: custom) {
            let d = b.pointee.decls!
            JustDOMStr(h: d[i].value).release()
            d[i].value = v.retain().h
            d[i].important = important
        } else {
            append(b, name: name, value: v, important: important, custom: custom)
        }
        commit(node, b)
        return true
    }

    private func unitsOf(_ s: JustDOMStr) -> ArraySlice<UInt16> {
        var u = [UInt16](); u.reserveCapacity(s.count)
        for i in 0..<s.count { u.append(s.unit(i)) }
        return u[...]
    }

    @discardableResult
    private func removeProperty(_ node: JustNodeRef, _ name: JustDOMStr, discardOld: Bool) -> Bool {
        guard let b = syncedBlock(node), let i = find(b, name, custom: Self.isCustom(name)) else { return false }
        remove(b, at: i)
        commit(node, b)
        return true
    }

    /// `removeProperty(name)`: returns the old value (+1, "" when absent) and removes it.
    func removeProperty(_ node: JustNodeRef, _ name: JustDOMStr) -> JustDOMStr {
        let old = propertyValue(node, name)
        removeProperty(node, name, discardOld: true)
        return old
    }

    /// `cssText` getter: the serialised block (+1). Equals the attribute after any write through this store.
    func cssText(_ node: JustNodeRef) -> JustDOMStr {
        guard let b = syncedBlock(node) else { return arena.string("") }
        return serialize(b)
    }

    /// `cssText` setter: parse `text`, store the serialisation as the attribute (even when empty).
    func setCssText(_ node: JustNodeRef, _ text: JustDOMStr) {
        guard node.isElement else { return }
        let b = ensureBlock(node)
        Self.clear(b)
        parse(text, into: b)
        commit(node, b)
    }

    /// `item(i)` / `style[i]`: the i-th property name (+1) or nil.
    func item(_ node: JustNodeRef, _ index: Int) -> JustDOMStr? {
        guard index >= 0, let b = syncedBlock(node), index < Int(b.pointee.count) else { return nil }
        return JustDOMStr(h: b.pointee.decls![index].name).retain()
    }

    // MARK: String conveniences (tests and host glue; not hot)

    func propertyValue(_ node: JustNodeRef, _ name: String) -> String { str(name) { propertyValue(node, $0) } }
    func propertyPriority(_ node: JustNodeRef, _ name: String) -> String { str(name) { propertyPriority(node, $0) } }
    func removeProperty(_ node: JustNodeRef, _ name: String) -> String { str(name) { removeProperty(node, $0) } }
    func cssText(_ node: JustNodeRef) -> String { let s = cssText(node) as JustDOMStr; defer { s.release() }; return s.toString() }
    @discardableResult
    func setProperty(_ node: JustNodeRef, _ name: String, _ value: String, _ priority: String = "") -> Bool {
        let n = arena.string(name), v = arena.string(value), p = arena.string(priority)
        defer { n.release(); v.release(); p.release() }
        return setProperty(node, name: n, value: v, priority: p)
    }
    func setCssText(_ node: JustNodeRef, _ text: String) {
        let t = arena.string(text); defer { t.release() }
        setCssText(node, t)
    }
    private func str(_ name: String, _ f: (JustDOMStr) -> JustDOMStr) -> String {
        let n = arena.string(name); defer { n.release() }
        let r = f(n); defer { r.release() }
        return r.toString()
    }
}
