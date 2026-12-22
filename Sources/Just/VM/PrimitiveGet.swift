//  PrimitiveGet.swift — member reads/writes on primitive bases (`'abc'.length`, `s.charAt(0)`, `(1).toFixed`, `sym.description`).
//  The arms' `guard rv.isObj` else-branch calls these (cold, out of line: no register cost on the object path).
//  undefined/null keep the arms' existing notAnObject failure.

/// getField / getFieldB on a primitive: `[v] -> [v.atom]` (frees v when `owned`). false = a pending throw.
@inline(never) nonisolated func justVMPrimGetField(_ h: JustHeapPtr, _ sp: UnsafeMutablePointer<JustValue>, _ atom: JustAtom,
                                                   owned: Bool) -> Bool {
    let rv = (sp - 1).pointee
    if rv.isString && atom == JA.length {                        // PERF-STRING-METHODS: `s.length`, no lookup
        (sp - 1).pointee = .int(Int32(justStringLength(rv)))
        if owned { justFree(h, rv) }
        return true
    }
    let v = justGetV(h, rv, atom)
    if v.isException { return false }
    (sp - 1).pointee = v
    if owned { justFree(h, rv) }
    return true
}

/// getField2 / getLocField / getArgField on a primitive: push `rv.atom` (rv borrowed; it stays as `this`).
/// PERF-STRING-METHODS: a named key on a string (`s.trim`, `s.charCodeAt`) is read through the site's inline
/// cache as [[Get]] on %String.prototype% would cache it: a data property found there or further up has no use for
/// the receiver, and the prototype's String exotic hooks only answer `length` and index keys, which never come here.
@inline(never) nonisolated func justVMPrimGetPush(_ h: JustHeapPtr, _ sp: UnsafeMutablePointer<JustValue>, _ rv: JustValue,
                                                  _ atom: JustAtom, _ ic: UnsafeMutablePointer<JustIC>) -> Bool {
    if rv.isString && atom == JA.length { sp.pointee = .int(Int32(justStringLength(rv))); return true }
    return justVMPrimGetPushNamed(h, sp, rv, atom, ic)
}
@inline(never) nonisolated private func justVMPrimGetPushNamed(_ h: JustHeapPtr, _ sp: UnsafeMutablePointer<JustValue>, _ rv: JustValue,
                                                               _ atom: JustAtom, _ ic: UnsafeMutablePointer<JustIC>) -> Bool {
    if rv.isString, atom != JA.length, !justAtomIsIndex(atom), let p = justIntrinsicObject(h, .stringProto) {
        if let b = justICRead(p, ic) { justDup(b); sp.pointee = b; return true }
        if let v = justICStringProtoFill(h, p, atom, ic) { sp.pointee = v; return true }
    }
    let v = justGetV(h, rv, atom)
    if v.isException { return false }
    sp.pointee = v
    return true
}

/// putField / putFieldB on a primitive: `[base v] -> []` (base freed when `owned`). Strict mode throws per PutValue.
@inline(never) nonisolated func justVMPrimPutField(_ h: JustHeapPtr, _ sp: UnsafeMutablePointer<JustValue>, _ atom: JustAtom,
                                                   strict: Bool, owned: Bool) -> Bool {
    let base = (sp - 2).pointee, v = (sp - 1).pointee
    justDup(v)
    let r = justSetV(h, base, atom, v, flags: strict ? JP.throwFlag : 0)
    if r < 0 { return false }
    justFree(h, v); if owned { justFree(h, base) }
    return true
}
