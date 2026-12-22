// JSONParse.swift — BLT-23: JSON.parse (ES §25.5.1) and JSON.rawJSON. One iterative builder over JustJSONScan
// (JSONParseScan.swift): open arrays/objects live on an explicit frame stack (no Swift recursion per nesting level,
// so depth is bounded by memory), array elements gather on a value stack and become one dense array at `]`
// (justNewArrayFrom, moved), object members go straight into a fresh %Object.prototype% object through the cached
// shape transitions (repeated key sequences share one shape chain; a duplicate key replaces the slot in place, index
// keys go through justDefineValue to the elements). Keys are interned from the text slice (or the escape scratch)
// without making a string. The parse state machine and every error text follow JSC's LiteralParser (strict mode);
// the message is lexer error, else parser error, else "Unable to parse JSON string".
// With a callable reviver the builder also records JSON Parse Records (value + source span + children) for the
// source-text-access `context` argument (JSONParseReviver.swift); jsc passes it (probed).

import Foundation

/// Plain growable buffer of trivial values (parse/walk scratch; no ARC).
nonisolated struct JustJSONVec<T> {
    var p: UnsafeMutablePointer<T>? = nil
    var count = 0
    var cap = 0
    @inline(__always) mutating func push(_ v: T) {
        if count == cap { grow() }
        (p.unsafelyUnwrapped + count).initialize(to: v)
        count &+= 1
    }
    @inline(never) mutating func grow() {
        let nc = max(16, cap &* 2)
        let np = UnsafeMutablePointer<T>.allocate(capacity: nc)
        if let o = p { np.moveInitialize(from: o, count: count); o.deallocate() }
        p = np; cap = nc
    }
    @inline(__always) subscript(i: Int) -> T {
        get { p.unsafelyUnwrapped[i] }
        nonmutating set { p.unsafelyUnwrapped[i] = newValue }
    }
    mutating func destroy() {
        if let o = p { o.deinitialize(count: count); o.deallocate() }
        p = nil; count = 0; cap = 0
    }
}

/// Parser error kinds (JSC m_parseErrorMessage).
nonisolated enum JJParseErr {
    static let none: UInt8 = 0, eof: UInt8 = 1, expBrace: UInt8 = 2, expBracket: UInt8 = 3, expColon: UInt8 = 4
    static let propName: UInt8 = 5, trailComma: UInt8 = 6, unexpToken: UInt8 = 7, unexpIdent: UInt8 = 8
    static let couldNotParse: UInt8 = 9, unable: UInt8 = 10, content: UInt8 = 11
}

/// One open container: `obj` nil = array (elements from `base` on the value stack).
nonisolated struct JustJSONOpen {
    var obj: UnsafeMutablePointer<JustObject>?
    var base: Int
    var key: JustAtom
    var kidBase: Int
    /// The add transition of `obj`'s current shape for `key`, when the key was matched against an existing edge
    /// (then `key` is not an own key yet: no find, no duplicate).
    var edge: UnsafeMutablePointer<JustShape>?
}

nonisolated struct JustJSONParser<C: FixedWidthInteger & UnsignedInteger> {
    let h: JustHeapPtr
    var sc: JustJSONScan<C>
    var perr: UInt8 = JJParseErr.none
    var perrPos = 0, perrEnd = 0
    let raw: Bool                                   // JSON.rawJSON: primitives only, its own trailing-content text
    let atoms: JustAtomTable

    init(_ h: JustHeapPtr, _ p: UnsafePointer<C>, _ n: Int, raw: Bool) {
        self.h = h; sc = JustJSONScan<C>(p, n); self.raw = raw; atoms = justAtomTable(h)
    }

    /// The key token for an object whose shape is `s`: an add edge of `s` whose key has the same text (the first 8
    /// children are tried; repeated JSON records follow one shape chain), else the interned atom and no edge.
    @inline(__always) func keyAndEdge(_ s: UnsafeMutablePointer<JustShape>) -> (JustAtom, UnsafeMutablePointer<JustShape>?) {
        if !sc.esc && s.pointee.flags & JustShapeFlags.isDict == 0 && s.pointee.count < justShapeDictCount {
            let a = sc.p + sc.strStart, n = sc.strEnd &- sc.strStart
            var c = s.pointee.firstChild
            var tries = 0
            while let ch = c, tries < 8 {
                if ch.pointee.edgeOp == JustShapeOp.add.rawValue && ch.pointee.edgeFlags == UInt8(JP.cwe),
                   let e = atoms.entry(ch.pointee.edgeAtom), e.pointee.kind == 0, Int(e.pointee.len) == n,
                   e.pointee.flags & JustAtomFlags.wide == 0 {
                    let k = e.pointee.chars.unsafelyUnwrapped.assumingMemoryBound(to: UInt8.self)
                    var i = 0
                    while i < n && UInt32(k[i]) == UInt32(truncatingIfNeeded: a[i]) { i &+= 1 }
                    if i == n { return (ch.pointee.edgeAtom, ch) }
                }
                c = ch.pointee.nextSibling
                tries &+= 1
            }
        }
        return (keyAtom(), nil)
    }

    @inline(__always) func keyAtom() -> JustAtom {
        if sc.esc { return justAtomFromUTF16(h, UnsafeBufferPointer(start: sc.scratch, count: sc.slen)) }
        let a = sc.p + sc.strStart, n = sc.strEnd &- sc.strStart
        if C.self == UInt8.self {
            return justAtomFromLatin1(h, UnsafeBufferPointer(start: UnsafeRawPointer(a).assumingMemoryBound(to: UInt8.self), count: n))
        }
        return justAtomFromUTF16(h, UnsafeBufferPointer(start: UnsafeRawPointer(a).assumingMemoryBound(to: UInt16.self), count: n))
    }
    @inline(__always) func stringValue() -> JustValue {
        if sc.esc { return justNewStringUnitsNarrowing(h, sc.scratch, sc.slen) }
        let a = sc.p + sc.strStart, n = sc.strEnd &- sc.strStart
        if C.self == UInt8.self { return justNewStringLatin1(h, UnsafeRawPointer(a).assumingMemoryBound(to: UInt8.self), n) }
        return justNewStringUnitsNarrowing(h, UnsafeRawPointer(a).assumingMemoryBound(to: UInt16.self), n)
    }

    @inline(__always) mutating func fail(_ k: UInt8, _ a: Int = 0, _ b: Int = 0) { perr = k; perrPos = a; perrEnd = b }

    /// The value, or nil after a syntax error (`message()` says which). `recs` non-nil = record parse records.
    mutating func parse(_ recs: UnsafeMutablePointer<JustJSONRecs>?) -> JustValue? {
        var open = JustJSONVec<JustJSONOpen>()
        var vals = JustJSONVec<JustValue>()
        defer { open.destroy(); vals.destroy() }
        let objProto = justIntrinsicObject(h, .objectProto)
        let objRoot = justRootShape(h, proto: objProto)
        var value: JustValue = .undefined
        var rid: Int32 = -1
        var ok = false
        sc.next()
        outer: while true {
            // ---- a value starts at the current token ----
            let ts = sc.tokStart
            switch sc.tok {
            case JJT.lbracket where !raw:
                let kb = recs?.pointee.kidStack.count ?? 0
                if sc.next() == JJT.rbracket {
                    sc.next()
                    value = justNewArray(h, capacity: 0)
                    rid = recs?.pointee.container(value, kidBase: kb) ?? -1
                } else {
                    open.push(JustJSONOpen(obj: nil, base: vals.count, key: 0, kidBase: kb))
                    continue outer
                }
            case JJT.lbrace where !raw:
                let kb = recs?.pointee.kidStack.count ?? 0
                let t = sc.next()
                if t == JJT.string {
                    let o = justNewObjectOnShape(h, objRoot, classID: JustClass.object.rawValue)
                    let (k, edge) = keyAndEdge(objRoot)
                    if sc.next() != JJT.colon { justFree(h, .obj(o)); fail(JJParseErr.expColon); break outer }
                    sc.next()
                    open.push(JustJSONOpen(obj: o, base: 0, key: k, kidBase: kb, edge: edge))
                    continue outer
                }
                if t != JJT.rbrace { fail(JJParseErr.expBrace); break outer }
                sc.next()
                value = .obj(justNewObjectOnShape(h, objRoot, classID: JustClass.object.rawValue))
                rid = recs?.pointee.container(value, kidBase: kb) ?? -1
            case JJT.string:
                value = stringValue()
                rid = recs?.pointee.primitive(value, ts, sc.pos) ?? -1
                sc.next()
            case JJT.number:
                value = sc.num
                rid = recs?.pointee.primitive(value, ts, sc.pos) ?? -1
                sc.next()
            case JJT.true_, JJT.false_, JJT.null_:
                value = sc.tok == JJT.null_ ? .null : .bool(sc.tok == JJT.true_)
                rid = recs?.pointee.primitive(value, ts, sc.pos) ?? -1
                sc.next()
            case JJT.end: fail(JJParseErr.eof); break outer
            case JJT.ident: fail(JJParseErr.unexpIdent, ts, sc.pos); break outer
            case JJT.rbrace, JJT.rbracket, JJT.comma, JJT.colon, JJT.punct: fail(JJParseErr.unexpToken, ts); break outer
            default: fail(JJParseErr.couldNotParse); break outer
            }
            // ---- attach `value` to the open containers, closing as many as end here ----
            while true {
                if open.count == 0 {
                    if sc.tok != JJT.end { fail(raw ? JJParseErr.content : JJParseErr.unable); break outer }
                    ok = true
                    break outer
                }
                let f = open[open.count &- 1]
                if let o = f.obj {
                    let a = f.key
                    var mayDup = justAtomIsIndex(a)
                    if let edge = f.edge { justAppendSlot(h, o, edge, value) }
                    else if mayDup { _ = justDefineValue(h, o, a, value, flags: JP.cwe) }
                    else {
                        let i = justShapeFind(o.pointee.shape, a)
                        if i >= 0 { let s = justSlot(o, Int(i)); let old = s.pointee; s.pointee = value; justFree(h, old); mayDup = true }
                        else { justShapeAddOwn(h, o, a, UInt8(JP.cwe), value) }
                    }
                    value = .undefined
                    recs?.pointee.kid(rid, key: a, kidBase: f.kidBase, mayDup: mayDup)
                    if sc.tok == JJT.comma {
                        if sc.next() != JJT.string { fail(JJParseErr.propName); break outer }
                        let (k, edge) = keyAndEdge(o.pointee.shape)
                        open[open.count &- 1].key = k
                        open[open.count &- 1].edge = edge
                        if sc.next() != JJT.colon { fail(JJParseErr.expColon); break outer }
                        sc.next()
                        continue outer
                    }
                    if sc.tok != JJT.rbrace { fail(JJParseErr.expBrace); break outer }
                    sc.next()
                    value = .obj(o)
                } else {
                    vals.push(value)
                    value = .undefined
                    recs?.pointee.kid(rid, key: 0, kidBase: f.kidBase, mayDup: false)
                    if sc.tok == JJT.comma {
                        if sc.next() == JJT.rbracket { fail(JJParseErr.trailComma); break outer }
                        continue outer
                    }
                    if sc.tok != JJT.rbracket { fail(JJParseErr.expBracket); break outer }
                    sc.next()
                    value = justNewArrayFrom(h, UnsafePointer(vals.p.unsafelyUnwrapped + f.base), vals.count &- f.base, consume: true)
                    vals.count = f.base
                }
                open.count &-= 1
                rid = recs?.pointee.container(value, kidBase: f.kidBase) ?? -1
            }
        }
        if ok { return value }
        justFree(h, value)
        var i = 0
        while i < vals.count { justFree(h, vals[i]); i &+= 1 }
        vals.count = 0
        i = 0
        while i < open.count { if let o = open[i].obj { justFree(h, .obj(o)) }; i &+= 1 }
        return nil
    }

    /// "JSON Parse error: <detail>" (texts captured from jsc: probes tmpl.jsonP.*, rt.jsonParse, tmpl.jsonParse*).
    func message() -> String {
        if sc.lexErr != JJLexErr.none { return justJscJSONParseText(sc.lexDetail()) }
        let d: String
        switch perr {
        case JJParseErr.eof: d = "Unexpected EOF"                                                   // tmpl.jsonParseEnd
        case JJParseErr.expBrace: d = "Expected '}'"                                                // rt.jsonParse
        case JJParseErr.expBracket: d = "Expected ']'"                                              // tmpl.jsonP.expBracket
        case JJParseErr.expColon: d = "Expected ':' before value in object property definition"     // tmpl.jsonP.expColon
        case JJParseErr.propName: d = "Property name must be a string literal"                      // tmpl.jsonP.propName
        case JJParseErr.trailComma: d = "Unexpected comma at the end of array expression"           // tmpl.jsonP.trailComma
        case JJParseErr.unexpToken: d = "Unexpected token '" + sc.char(perrPos) + "'"               // tmpl.jsonP.unexp*
        case JJParseErr.unexpIdent: d = "Unexpected identifier \"" + sc.slice(perrPos, perrEnd) + "\"" // tmpl.jsonParseTok
        case JJParseErr.couldNotParse: d = "Could not parse value expression"                       // tmpl.jsonP.rawObject
        case JJParseErr.content: d = "Unexpected content at end of JSON literal"                    // tmpl.jsonP.rawTrailing
        default: d = "Unable to parse JSON string"                                                  // tmpl.jsonP.trailing
        }
        return justJscJSONParseText(d)
    }
}

/// Parses `text` (a flat string's units). Returns the value, or .exception with a SyntaxError thrown.
nonisolated func justJSONParseUnits(_ h: JustHeapPtr, _ u: JustCodeUnits, raw: Bool,
                                    _ recs: UnsafeMutablePointer<JustJSONRecs>?) -> JustValue {
    if let l = u.latin1 {
        var ps = JustJSONParser<UInt8>(h, l, u.count, raw: raw)
        defer { ps.sc.destroy() }
        if let v = ps.parse(recs) { return v }
        return justThrow(h, .syntaxError, ps.message())
    }
    var ps = JustJSONParser<UInt16>(h, u.utf16 ?? UnsafePointer(bitPattern: 2)!, u.count, raw: raw)
    defer { ps.sc.destroy() }
    if let v = ps.parse(recs) { return v }
    return justThrow(h, .syntaxError, ps.message())
}

// MARK: - natives

nonisolated let justJSONParse: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let text = justToString(h, justArg(argv, argc, 0))
    if text.isException { return JustValue.exception.bits }
    let reviver = justArg(argv, argc, 1)
    let u = justStringUnits(h, text)
    if !justIsCallable(h, reviver) {
        let r = justJSONParseUnits(h, u, raw: false, nil)
        justFree(h, text)
        return r.bits
    }
    var recs = JustJSONRecs()
    let r = withUnsafeMutablePointer(to: &recs) { justJSONParseUnits(h, u, raw: false, $0) }
    var out = r
    if !r.isException { out = justJSONInternalize(h, r, reviver, &recs, u) }
    recs.destroy(h)
    justFree(h, text)
    return out.bits
}

@inline(__always) nonisolated private func justJSONIsWS(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }

/// JSON.rawJSON(text): ToString, refuse empty / leading or trailing JSON whitespace, parse as a primitive JSON text.
nonisolated let justJSONRawJSON: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let s = justToString(h, justArg(argv, argc, 0))
    if s.isException { return JustValue.exception.bits }
    let u = justStringUnits(h, s)
    var err: String? = nil
    if u.count == 0 { err = "JSON.rawJSON cannot accept empty string" }                                    // tmpl.jsonP.rawEmpty
    else if justJSONIsWS(u[0]) { err = "JSON.rawJSON cannot accept string starting with '" + String(UnicodeScalar(UInt8(u[0]))) + "'" } // tmpl.jsonP.rawStartSp
    else if justJSONIsWS(u[u.count - 1]) { err = "JSON.rawJSON cannot accept string ending with '" + String(UnicodeScalar(UInt8(u[u.count - 1]))) + "'" } // tmpl.jsonP.rawEndNl
    if let e = err { justFree(h, s); return justThrow(h, .syntaxError, e).bits }
    let v = justJSONParseUnits(h, u, raw: true, nil)
    if v.isException { justFree(h, s); return JustValue.exception.bits }
    justFree(h, v)
    return justJSONNewRaw(h, s).bits
}
