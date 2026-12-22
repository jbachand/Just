// EmitClassFunc.swift — PARSE-19: the functions a class makes. Constructors (explicit through `compileChild` with a
// pending `EClassFn`, or synthesized here), methods / accessors / static blocks (compileChild + the prologue below)
// and field-initializer regions (PARSE-11's synthetic function records, compiled here).
//
// Closure-variable layout: PARSE-11's closure variables first, then `extraCVs`: the home object (an outer hidden
// local, when the function or an arrow inside uses `super.x`), then — constructors only, always LAST — the outer
// local holding the class's instance element list (`justSuperCall` reads it from the active function).
// A derived constructor's `this` is a local (PARSE-11's hidden `this` binding when arrows capture it) that starts
// uninitialized; `super()` binds it, every read checks it (`thisGet`), and the function exit runs `derivedRet`.

nonisolated final class EClassFn {
    enum Kind { case baseCtor, derivedCtor, method, staticBlock }
    let kind: Kind
    var className: JustAtom = 0       // the class's own name (error texts)
    var fnName: JustAtom = 0          // the constructor's name (own name, or NamedEvaluation)
    var homeLoc: Int32 = -1           // the enclosing function's local holding the home object
    var elemsLoc: Int32 = -1          // constructors: the local holding the instance element list
    var hasInstanceElems = false
    var srcStart: UInt32 = 0, srcEnd: UInt32 = 0
    init(kind: Kind) { self.kind = kind }
    var isCtor: Bool { kind == .baseCtor || kind == .derivedCtor }
}

nonisolated extension JustEmitter {

    /// Compile a method / accessor / static block (`fnNode`) whose home object lives in outer local `home`.
    func compileClassMember(_ fnNode: NodeID, _ kind: EClassFn.Kind, home: Int32) throws -> Int {
        let ctx = EClassFn(kind: kind)
        ctx.homeLoc = home
        classPending = ctx
        return try compileChild(fnNode)
    }

    private func outerCV(_ slot: Int32) -> JustClosureVar { JustClosureVar(isLocal: true, isArg: false, index: slot) }

    /// The entry of a class function, before its parameters (compileChild calls it with the function's top scope).
    func classPrologue(_ f: ASTFunc, _ s: EScope) throws {
        let c = fn!, cls = c.cls!
        let rec = sc.fns[Int(f.scope)]
        c.noPrototype = !cls.isCtor
        if cls.homeLoc >= 0 && (f.flags & FF.usesSuperProperty != 0 || rec.homeB >= 0) {
            c.homeCV = rec.cvCount + Int32(c.extraCVs.count)
            c.extraCVs.append(outerCV(cls.homeLoc))
        }
        var elemsCV: Int32 = -1
        if cls.isCtor {
            elemsCV = rec.cvCount + Int32(c.extraCVs.count)
            c.extraCVs.append(outerCV(cls.elemsLoc))
            clsOp(JustClassSub.ctorCheck, Int32(bitPattern: cls.className))
        }
        if cls.kind == .derivedCtor {
            let slot = rec.thisB >= 0 ? declare(rec.thisB, in: s) : c.newLocal()
            writeLoc(.setLocUninit, slot, pops: 0, pushes: 0)
            c.derivedThis = slot
        }
        if rec.newTargetB >= 0 { declare(rec.newTargetB, in: s); clsOp(JustClassSub.newTarget, pushes: 1); emitInit(rec.newTargetB) }
        if rec.activeB >= 0 { declare(rec.activeB, in: s); pat(JustPatSub.callee, pushes: 1); emitInit(rec.activeB) }
        if rec.homeB >= 0 {
            guard c.homeCV >= 0 else { throw unsupported("super without a home object") }
            declare(rec.homeB, in: s)
            op(.getVarRef, JustLOps(c.homeCV), pushes: 1)
            emitInit(rec.homeB)
        }
        if cls.kind == .baseCtor && cls.hasInstanceElems {
            pushThis()
            op(.getVarRef, JustLOps(elemsCV), pushes: 1)
            clsOp(JustClassSub.initElems, pops: 2, pushes: 1)
            drop()
        }
    }

    /// The function info of a class function (compileChild, after `fillInfo`).
    func classInfo(_ info: inout JustFunctionInfo, _ c: EFn) {
        guard let cls = c.cls else { return }
        switch cls.kind {
        case .baseCtor, .derivedCtor:
            info.kind = cls.kind == .baseCtor ? JustFnKind.classCtor : JustFnKind.derivedCtor
            info.srcStart = cls.srcStart; info.srcEnd = cls.srcEnd          // toString: the whole class (PARSE-21)
            info.nameAtom = cls.fnName
        case .staticBlock: info.kind = JustFnKind.staticBlock
        case .method:
            if info.kind == JustFnKind.normal { info.kind = JustFnKind.method }
        }
    }

    /// A derived constructor's return value rule (Emit.swift `ret`): [v] -> [object].
    func derivedReturnCheck() {
        clsOp(JustClassSub.derivedRet, fn.derivedThis, Int32(bitPattern: fn.cls?.className ?? 0), pops: 1, pushes: 1)
    }

    /// The default constructor (ES 15.7.14 step 14.a): `constructor() {}` or `constructor(...args) { super(...args) }`
    /// without observable iteration; its source text is the class's.
    func compileDefaultCtor(_ cls: EClassFn) throws -> Int {
        let parent = fn!
        let c = EFn(funcIndex: -1, rec: -1, parent: parent, isArrow: false, isGlobal: false, isStrict: true,
                    name: cls.fnName != 0 ? atomName(cls.fnName) : "?")
        c.cls = cls
        c.extraCVs = [outerCV(cls.elemsLoc)]
        fn = c
        defer { fn = parent }
        clsOp(JustClassSub.ctorCheck, Int32(bitPattern: cls.className))
        if cls.kind == .derivedCtor {
            pat(JustPatSub.callee, pushes: 1)
            clsOp(JustClassSub.newTarget, pushes: 1)
            clsOp(JustClassSub.superCallFwd, JustClassSub.noRef, pops: 2, pushes: 1)
            rawRet()
        } else {
            if cls.hasInstanceElems {
                pushThis()
                op(.getVarRef, JustLOps(0), pushes: 1)
                clsOp(JustClassSub.initElems, pops: 2, pushes: 1)
                drop()
            }
            retUndef()
        }
        var info = JustFunctionInfo(kind: cls.kind == .baseCtor ? JustFnKind.classCtor : JustFnKind.derivedCtor,
                                    flags: JustFnFlags.strict | JustFnFlags.simpleParams)
        info.srcStart = cls.srcStart; info.srcEnd = cls.srcEnd
        info.nameAtom = cls.fnName
        if let source { info.source = justSourceRetain(source) }
        let code = try finish(c, info: info)
        parent.children.append(code)
        return parent.children.count - 1
    }

    /// A field initializer: PARSE-11 region `r` compiled as a method-like function returning the initializer's value
    /// (`this` = the instance or the class, home object in outer local `home`). `name`: NamedEvaluation.
    func compileRegion(_ e: NodeID, _ r: Int32, home: Int32, name: JustAtom, namedByKey: Bool) throws -> Int {
        let parent = fn!
        let rec = sc.fns[Int(r)]
        let c = EFn(funcIndex: -1, rec: r, parent: parent, isArrow: false, isGlobal: false, isStrict: true, name: "?")
        c.noPrototype = true
        if namedByKey { c.argCount = 1 }
        if rec.flags & SFF.usesSuperProperty != 0 || rec.homeB >= 0 {
            c.homeCV = rec.cvCount
            c.extraCVs = [outerCV(home)]
        }
        fn = c
        defer { fn = parent }
        let s = enterScope()
        if rec.thisB >= 0 { declare(rec.thisB, in: s); pushThis(); emitInit(rec.thisB) }
        if rec.newTargetB >= 0 { declare(rec.newTargetB, in: s); pushUndef(); emitInit(rec.newTargetB) }
        if rec.homeB >= 0 { declare(rec.homeB, in: s); op(.getVarRef, JustLOps(c.homeCV), pushes: 1); emitInit(rec.homeB) }
        if namedByKey && kind(e) == .classNode {
            let key = c.newLocal()
            loadArgSlot(0, borrowable: false); putLocal(key)
            try classValue(e, nameAtom: 0, nameKey: key)
        } else {
            try expr(e, value: true, name: name)
            if namedByKey {
                loadArgSlot(0, borrowable: false)
                clsOp(JustClassSub.nameFromKey, pops: 2, pushes: 1)
            }
        }
        ret()
        var info = JustFunctionInfo(kind: JustFnKind.classFieldInit, flags: JustFnFlags.strict | JustFnFlags.simpleParams)
        info.srcStart = node(e).start; info.srcEnd = node(e).end
        if let source { info.source = justSourceRetain(source) }
        let code = try finish(c, info: info)
        parent.children.append(code)
        return parent.children.count - 1
    }
}
