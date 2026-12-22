// EmitModuleCells.swift — PARSE-20: the three runtime constructors a module function needs, for CORE-22 (the module
// runtime) and the compiler tests. A module environment cell is a DETACHED var ref from birth (no frame owns it);
// an import cell is the exporter's var ref itself (one more count), so bindings are live by construction.

/// A detached var ref holding `value` (consumed): a module environment cell (EmitModule.swift header for the kinds).
nonisolated func justNewModuleCell(_ h: JustHeapPtr, _ value: JustValue) -> UnsafeMutablePointer<JustVarRef> {
    let r = justNewVarRef(h, -1, UnsafeMutablePointer(bitPattern: 8)!)
    r.pointee.value = value
    r.pointee.detached = true
    r.pointee.pvalue = (UnsafeMutableRawPointer(r) + MemoryLayout<JustVarRef>.offset(of: \JustVarRef.value)!).assumingMemoryBound(to: JustValue.self)
    return r
}

/// The module function object over `code` (JustModuleCode.code) with its cells: `cells` (count =
/// code.closureVarCount) are BORROWED (each gets one more count). Returned owned; call it with `this` undefined and
/// no arguments to evaluate the body (a promise when the module has top-level await).
nonisolated func justNewModuleFunction(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>,
                                       _ cells: [UnsafeMutablePointer<JustVarRef>]) -> UnsafeMutablePointer<JustObject> {
    precondition(cells.count == Int(code.pointee.closureVarCount), "module cells")
    let fn = justNewObjectOnShape(h, h.pointee.realm.pointee.functionRoot, classID: JustClass.bytecodeFunction.rawValue,
                                  flags: 0)
    fn.pointee.a = UInt64(UInt(bitPattern: code))
    if !cells.isEmpty {
        let refs = justAllocRefArray(h, cells.count)
        for (k, c) in cells.enumerated() { c.pointee.rc &+= 1; refs[k] = c }
        fn.pointee.b = UInt64(UInt(bitPattern: refs))
    }
    return fn
}

/// InitializeEnvironment for a `.function` cell: the closure of the module code's child `child` over the module
/// function's cells (its closure variables are all non-local: EmitModule.swift). Returned owned; store it in the cell.
nonisolated func justNewModuleHoistedFunction(_ h: JustHeapPtr, _ moduleFn: UnsafeMutablePointer<JustObject>,
                                              _ child: Int32) -> UnsafeMutablePointer<JustObject> {
    let code = justFnCode(moduleFn).pointee.children[Int(child)].unsafelyUnwrapped
    let fn = justNewObjectOnShape(h, h.pointee.realm.pointee.functionRoot, classID: JustClass.bytecodeFunction.rawValue,
                                  flags: JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength)
    fn.pointee.a = UInt64(UInt(bitPattern: code))
    let n = Int(code.pointee.closureVarCount)
    if n > 0 {
        let refs = justAllocRefArray(h, n)
        let parent = justFnVarRefs(moduleFn)
        for k in 0..<n {
            let cv = code.pointee.closureVars[k]
            precondition(!cv.isLocal, "a hoisted module function captures a module cell only")
            let r = parent[Int(cv.index)]
            r.pointee.rc &+= 1
            refs[k] = r
        }
        fn.pointee.b = UInt64(UInt(bitPattern: refs))
    }
    return fn
}
