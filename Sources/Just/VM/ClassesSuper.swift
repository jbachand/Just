// ClassesSuper.swift — PARSE-19: SuperCall, the runtime half of `super(...)` (the rest of the class runtime:
// Classes.swift, one `classOp` op, `justClassOp` out of line).

/// SuperCall (ES 13.3.7.1) from the active function F with new.target nt: construct the selected parent,
/// bind `this` when a ref is present, and initialize instance elements from F's element list.
nonisolated func justSuperCall(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ locs: UnsafeMutablePointer<JustValue>,
                               _ sub: Int32, argc n: Int, ref: Int32,
                               _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    let nOps = sub == JustClassSub.superCall ? n : sub == JustClassSub.superCallArr ? 1 : 0
    let forwarded = sub == JustClassSub.superCallFwd
    let base = sp - (forwarded ? 2 : 3) - nOps
    let fv = base.pointee, nt = (base + 1).pointee
    // Explicit calls keep the parent on the stack across argument evaluation. The default derived
    // constructor forwards its frame arguments without evaluating argument expressions.
    let parent = forwarded ? justGetPrototypeOf(h, fv.objPtr) : (base + 2).pointee
    if parent.isException { return (sp, 0) }
    defer { if forwarded { justFree(h, parent) } }
    guard justIsConstructor(h, parent) else {
        _ = justThrow(h, .typeError, parent.isNull ? "function is not a constructor" : justJscNotAConstructorBase(h, parent))
        return (sp, 0)
    }
    let r: JustValue
    switch sub {
    case JustClassSub.superCall: r = justConstruct(h, parent, newTarget: nt, UnsafePointer(base + 3), n)
    case JustClassSub.superCallArr:
        let arr = (base + 3).pointee.objPtr
        let c = Int(arr.pointee.u32)
        r = justConstruct(h, parent, newTarget: nt, c == 0 ? nil : UnsafePointer(justElemBase(arr)), c)
    default: r = justConstruct(h, parent, newTarget: nt, UnsafePointer(fp.pointee.argv), Int(fp.pointee.nArgs))
    }
    if r.isException { return (sp, 0) }
    if ref != JustClassSub.noRef {
        let p = justClassRef(fp, locs, ref)
        guard p.pointee.isUninitialized else { justFree(h, r); _ = justThrow(h, .referenceError, JustClassText.superTwice); return (sp, 0) }
        justDup(r)
        p.pointee = r
    }
    // F's instance elements: its last closure variable (the compiler's convention for class constructors).
    let f = fv.objPtr
    let code = justFnCode(f)
    let nc = Int(code.pointee.closureVarCount)
    if nc > 0 {
        let l = justFnVarRefs(f)[nc - 1].pointee.pvalue.pointee
        if l.isObj && r.isObj && !justInitElements(h, r.objPtr, l.objPtr) { justFree(h, r); return (sp, 0) }
    }
    var q = base
    while q < sp { justFree(h, q.pointee); q += 1 }
    base.pointee = r
    return (base + 1, 4)
}
