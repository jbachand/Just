// Classes.swift — PARSE-19: the runtime half of classes (ClassDefinitionEvaluation, fields, private names, super).
//
// ONE op (`JOp.classOp sub a b`), ONE VM arm, this out-of-line helper (the PERF-1 rule, as PARSE-18's `pattern`).
// The sub-op says what to do; `a` / `b` are its operands ("ref" = a this reference: >= 0 a local slot of the running
// frame, < 0 the var ref -ref-1 of the running function, JustClassSub.noRef none):
//
//   ctorCheck name        [] -> []                [[Call]] of a class constructor: TypeError unless constructing
//   defineClass derived   [parent? F] -> [F proto] heritage checks, F.[[Prototype]], F.prototype, proto.constructor
//   method flags atom     [obj (key) fn] -> []    DefineMethodProperty / accessor half (flags: kind 0..2 | 4 computed
//                                                 | 8 enumerable: an object-literal member, PARSE-23)
//   privMethod kind atom  [list sym fn] -> []     a private method / getter / setter into an element list
//   field flags atom      [list (key) fn] -> []   a field (fn = initializer or undefined) / static block into a list
//   initElems             [obj list] -> [obj]     InitializeInstanceElements: private methods first, then fields
//   newPrivate atom       [] -> [sym]             a new Private Name ("#x")
//   privGet isMethod      [o sym] -> [v]          PrivateGet          privGetKeep: [o sym] -> [o sym v]
//   privSet               [o sym v] -> [v]        PrivateSet
//   privIn                [o sym] -> [bool]       `#x in o`
//   superBase             [home] -> [base]
//   superGet atom c       [this (key) base] -> [v]           (c bit 0: computed key; c >> 1: cache index + 1, plain
//                                                            superGet with a name only)   superGetKeep retains the reference
//   superSet atom c       [this (key) base v] -> [v]
//   superDelete           [this (key) base] -> (throws)
//   superConstructor      [F nt] -> [F nt base]       read F.[[Prototype]] before evaluating arguments
//   superCall argc ref    [F nt base args…] -> [this] Construct(base, args, nt), bind this, fields of F
//   superCallArr ref      [F nt base array] -> [this] (spread arguments)
//   superCallFwd          [F nt] -> [this]        the default derived constructor: the frame's own arguments
//   thisGet ref           [] -> [this]            a derived constructor's `this` (ReferenceError before super())
//   derivedRet slot name  [v] -> [v']             a derived constructor's return value rule
//   newTarget             [] -> [nt]
//   defineNamed           [obj key v] -> [obj]    `{[k]: function(){}}` (PARSE-23): ToPropertyKey(key), SetFunctionName
//                                                 of the anonymous function v, CreateDataPropertyOrThrow
//
// An element list is a plain array of 4-value entries (kind, key, a, b), reachable only from compiled code: a class
// constructor's LAST closure variable holds its instance list (superCall reads it from the active function).
// Private names are private-symbol atoms (Runtime/Symbol.swift kind 1): private elements are own properties under
// those atoms, invisible to every key enumeration (justOrdinaryOwnKeys filters them); a private method is a
// read-only own data property, a private accessor an accessor cell.

import Foundation

nonisolated enum JustClassSub {
    static let ctorCheck: Int32 = 0, defineClass: Int32 = 1, method: Int32 = 2, privMethod: Int32 = 3, field: Int32 = 4
    static let initElems: Int32 = 5, newPrivate: Int32 = 6, privGet: Int32 = 7, privGetKeep: Int32 = 8, privSet: Int32 = 9
    static let privIn: Int32 = 10, superGet: Int32 = 11, superGetKeep: Int32 = 12, superSet: Int32 = 13
    static let superCall: Int32 = 14, superCallArr: Int32 = 15, superCallFwd: Int32 = 16, thisGet: Int32 = 17
    static let derivedRet: Int32 = 18, newTarget: Int32 = 19
    /// [fn] -> [fn]: a generator / async / async-generator closure's [[Prototype]] (a = JustFnKind). Emitted right after
    /// its `fclosure`, so creating an ordinary closure pays nothing for it (a test in `justClosure` cost +1.5 % on closure).
    static let fnProto: Int32 = 20
    static let defineNamed: Int32 = 21
    /// PERF-STRCAT: `locals[a] = locals[a] + <string atom b>` (`justStrAppendLocal`, VM/Ops16.swift). Rides classOp:
    /// a new op word in justLoop's cold-arm list moved the hot arms' register allocation (+6.5 % propgetset).
    static let strAppend: Int32 = 22
    static let nameFromKey: Int32 = 23    // [function key] -> [function]
    static let superBase: Int32 = 24, superDelete: Int32 = 25
    static let superConstructor: Int32 = 26
    /// `field` flags.
    static let fPrivate: Int32 = 1, fComputed: Int32 = 2, fBlock: Int32 = 4
    static let fNameKey: Int32 = 8
    /// `method` flags: kind 0 method, 1 getter, 2 setter; | mComputed.
    static let mComputed: Int32 = 4, mEnumerable: Int32 = 8
    static let noRef: Int32 = Int32.min
}

/// Element-list entry kinds.
nonisolated enum JustClassElem {
    static let field: Int32 = 0, privField: Int32 = 1, privMethod: Int32 = 2, privAccessor: Int32 = 3, block: Int32 = 4
    static let namedField: Int32 = 5
}

nonisolated enum JustClassText {
    static let thisBeforeSuper = "'super()' must be called in derived constructor before accessing |this| or returning non-object."
    static let superTwice = "'super()' can't be called more than once in a constructor."
    static let notCtorHeritage = "The superclass is not a constructor."
    static let badProtoHeritage = "The value of the superclass's prototype property is not an object or null."
    static let invalidField = "Cannot access invalid private field"
    static let invalidMethod = "Cannot access private method or acessor"
    static let noGetter = "Trying to access an undefined private getter"
    static let noSetter = "Trying to access an undefined private setter"
    static let fieldTwice = "Cannot redefine existing private field"
    static let methodsTwice = "Cannot install same private methods on object more than once"
}

/// The VM's classOp arm calls this: PERF-STRCAT's `strAppend` (hot inside loops) leaves before justClassOp's big
/// switch frame (its prologue + stack guard cost ~40 instructions a call); everything else goes on to justClassOp.
@inline(never) nonisolated func justClassOpEntry(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                                                 _ locs: UnsafeMutablePointer<JustValue>,
                                                 _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    if ip[1] == JustClassSub.strAppend {
        if justStrAppendFast(h, locs, ip[2], ip[3]) { return (sp, 4) }
        h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1      // the generic `+` may run JS
        return justStrAppendLocal(h, locs, ip[2], ip[3]) ? (sp, 4) : (sp, 0)
    }
    return justClassOpQuick(h, fp, ip, locs, sp)
}

/// PERF-CLASS: the class subs that run once per `this` / `super.m()` / return of a constructor or method are
/// answered here in their plain case; every other case (and every throw) is justClassOp's, unchanged. Its own
/// function (a tail call from the entry): inlined there, its frame was paid by every strAppend (+2.6 % strcat).
@inline(never)
nonisolated func justClassOpQuick(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                                  _ locs: UnsafeMutablePointer<JustValue>,
                                  _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    switch ip[1] {
    case JustClassSub.ctorCheck:
        if fp.pointee.flags & JustCallFlags.ctor != 0 { return (sp, 4) }
    case JustClassSub.thisGet:
        // a derived constructor's own `this` local, already bound by super()
        if ip[2] >= 0 {
            let v = locs[Int(ip[2])]
            if !v.isUninitialized { justDup(v); sp.pointee = v; return (sp + 1, 4) }
        }
    case JustClassSub.derivedRet:
        let v = (sp - 1).pointee
        if v.isObj { return (sp, 4) }
        let t = locs[Int(ip[2])]
        if v.isUndefined && !t.isUninitialized { justDup(t); (sp - 1).pointee = t; return (sp, 4) }
    case JustClassSub.superBase:
        // GetSuperBase: the home object's [[Prototype]], ordinary unless its class traps getPrototypeOf
        let home = (sp - 1).pointee
        if home.isObj, h.pointee.classes[Int(home.objPtr.pointee.classID)].exotic?.pointee.getPrototypeOf == nil {
            var base = JustValue.null
            if let p = home.objPtr.pointee.shape.pointee.proto { base = .obj(p); justDup(base) }
            (sp - 1).pointee = base
            justFree(h, home)
            return (sp, 4)
        }
    case JustClassSub.superGet:
        // `super.name` (not computed: b = (cache index + 1) << 1) ending at a data property of an ordinary chain:
        // the value does not depend on the receiver, so the site's cache answers it (justICPeekData runs no JS).
        let b = ip[3]
        if b > 1 {
            let pv = (sp - 1).pointee
            if pv.isObj, let v = justICPeekData(h, pv.objPtr, UInt32(bitPattern: ip[2]), fp.pointee.code.pointee.ics + Int(b >> 1) - 1) {
                justDup(v)
                let thisV = (sp - 2).pointee
                (sp - 2).pointee = v
                justFree(h, thisV); justFree(h, pv)
                return (sp - 1, 4)
            }
        }
    default: break
    }
    return justClassOp(h, fp, ip, locs, sp)
}

@inline(never)
nonisolated func justClassOp(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                             _ locs: UnsafeMutablePointer<JustValue>,
                             _ sp0: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    let sp = sp0
    let a = ip[2], b = ip[3]
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1          // re-entry (initializers, getters, super calls) runs above us
    switch ip[1] {
    case JustClassSub.ctorCheck:
        if fp.pointee.flags & JustCallFlags.ctor != 0 { return (sp, 4) }
        let name = a != 0 ? justAtomToSwiftString(h, UInt32(bitPattern: a)) + " " : ""
        _ = justThrow(h, .typeError, "Cannot call a class constructor \(name)without |new|")
        return (sp, 0)
    case JustClassSub.defineClass:
        return justDefineClass(h, derived: a != 0, sp)
    case JustClassSub.method:
        let computed = a & JustClassSub.mComputed != 0
        let base = sp - (computed ? 3 : 2)
        var atom = UInt32(bitPattern: b)
        if computed {
            atom = justToPropertyKey(h, (base + 1).pointee)
            if atom == JA.null && justHasException(h) { return (sp, 0) }
        }
        let fv = (sp - 1).pointee, fo = fv.objPtr
        let kind = a & 3
        fo.pointee.u32 = kind == 0 ? justFunctionNameAtom(h, atom) : justAccessorNameAtom(h, atom, kind == 1 ? "get " : "set ")
        var d = JustPropDesc()
        if kind == 0 { d.value = fv; d.flags = JP.wc | JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue }
        else if kind == 1 { d.getter = fv; d.flags = JP.configurable | JP.hasConfigurable | JP.hasEnumerable | JP.hasGet }
        else { d.setter = fv; d.flags = JP.configurable | JP.hasConfigurable | JP.hasEnumerable | JP.hasSet }
        if a & JustClassSub.mEnumerable != 0 { d.flags |= JP.enumerable }
        if justDefine(h, base.pointee.objPtr, atom, &d, flags: JP.throwFlag) < 0 { return (sp, 0) }
        var q = base
        while q < sp { justFree(h, q.pointee); q += 1 }
        return (base, 4)
    case JustClassSub.privMethod:
        let list = (sp - 3).pointee.objPtr, sym = (sp - 2).pointee, fv = (sp - 1).pointee
        let name = JustAtom(bitPattern: b)
        fv.objPtr.pointee.u32 = a == 0 ? name : justAccessorNameAtom(h, name, a == 1 ? "get " : "set ")
        if a != 0, let e = justElemFind(list, sym.symPtr.pointee.atom) {  // the other half of an accessor pair
            let p = justElemBase(list) + e + (a == 1 ? 2 : 3)
            let old = p.pointee; p.pointee = fv; justFree(h, old)
            justFree(h, sym); justFree(h, .obj(list))
            return (sp - 3, 4)
        }
        _ = justArrayPush(h, list, .int(a == 0 ? JustClassElem.privMethod : JustClassElem.privAccessor))
        _ = justArrayPush(h, list, sym)
        _ = justArrayPush(h, list, a == 2 ? .undefined : fv)
        _ = justArrayPush(h, list, a == 2 ? fv : .undefined)
        justFree(h, .obj(list))
        return (sp - 3, 4)
    case JustClassSub.field:
        let hasKey = a & (JustClassSub.fPrivate | JustClassSub.fComputed) != 0
        let base = sp - (hasKey ? 3 : 2)
        let list = base.pointee.objPtr
        let kind = a & JustClassSub.fBlock != 0 ? JustClassElem.block
            : a & JustClassSub.fPrivate != 0 ? JustClassElem.privField
            : a & JustClassSub.fNameKey != 0 ? JustClassElem.namedField : JustClassElem.field
        _ = justArrayPush(h, list, .int(kind))
        _ = justArrayPush(h, list, hasKey ? (base + 1).pointee : kind == JustClassElem.block ? .undefined
                                                              : justAtomToValue(h, UInt32(bitPattern: b)))
        _ = justArrayPush(h, list, (sp - 1).pointee)
        _ = justArrayPush(h, list, .undefined)
        justFree(h, .obj(list))
        return (base, 4)
    case JustClassSub.initElems:
        let o = (sp - 2).pointee, l = (sp - 1).pointee
        if l.isObj && o.isObj && !justInitElements(h, o.objPtr, l.objPtr) { return (sp, 0) }
        justFree(h, l)
        return (sp - 1, 4)
    case JustClassSub.newPrivate:
        // No description: a private name's is never observable, and the atom's cached cell must not be one — the atom
        // table's teardown frees entry cells in id order and then reads each symbol's description (use-after-free).
        _ = a
        sp.pointee = justNewSymbol(h, description: .undefined, kind: 1)
        return (sp + 1, 4)
    case JustClassSub.privGet, JustClassSub.privGetKeep:
        let o = (sp - 2).pointee, sym = (sp - 1).pointee
        guard let v = justPrivateGet(h, o, sym.symPtr.pointee.atom, isMethod: a != 0) else { return (sp, 0) }
        if ip[1] == JustClassSub.privGetKeep { sp.pointee = v; return (sp + 1, 4) }
        justFree(h, o); justFree(h, sym)
        (sp - 2).pointee = v
        return (sp - 1, 4)
    case JustClassSub.privSet:
        let o = (sp - 3).pointee, sym = (sp - 2).pointee, v = (sp - 1).pointee
        if !justPrivateSet(h, o, sym.symPtr.pointee.atom, v, isMethod: a != 0) { return (sp, 0) }
        justFree(h, o); justFree(h, sym)
        (sp - 3).pointee = v
        return (sp - 2, 4)
    case JustClassSub.privIn:
        let o = (sp - 2).pointee, sym = (sp - 1).pointee
        guard o.isObj else { _ = justThrow(h, .typeError, justJscValueDescription(h, o) + " is not an Object."); return (sp, 0) }
        let r = justOrdinaryGetOwn(h, o.objPtr, sym.symPtr.pointee.atom, nil) > 0
        justFree(h, o); justFree(h, sym)
        (sp - 2).pointee = r ? .trueValue : .falseValue
        return (sp - 1, 4)
    case JustClassSub.superGet, JustClassSub.superGetKeep, JustClassSub.superSet:
        return justSuperProperty(h, ip[1], atom: UInt32(bitPattern: a), computed: b & 1 != 0, sp)   // b >> 1: superGet's cache (PERF-CLASS)
    case JustClassSub.superBase:
        let top = sp - 1
        let home = top.pointee
        let base = home.isObj ? justGetPrototypeOf(h, home.objPtr) : .undefined
        if base.isException { return (sp, 0) }
        top.pointee = base
        justFree(h, home)
        return (sp, 4)
    case JustClassSub.superDelete:
        _ = justThrow(h, .referenceError, "Cannot delete a super property")
        return (sp, 0)
    case JustClassSub.superConstructor:
        let constructor = justGetPrototypeOf(h, (sp - 2).pointee.objPtr)
        if constructor.isException { return (sp, 0) }
        sp.pointee = constructor
        return (sp + 1, 4)
    case JustClassSub.superCall, JustClassSub.superCallArr, JustClassSub.superCallFwd:
        return justSuperCall(h, fp, locs, ip[1], argc: Int(a), ref: ip[1] == JustClassSub.superCall ? b : a, sp)
    case JustClassSub.thisGet:
        let p = justClassRef(fp, locs, a)
        if p.pointee.isUninitialized { _ = justThrow(h, .referenceError, JustClassText.thisBeforeSuper); return (sp, 0) }
        let v = p.pointee; justDup(v)
        sp.pointee = v
        return (sp + 1, 4)
    case JustClassSub.derivedRet:
        let v = (sp - 1).pointee
        if v.isObj { return (sp, 4) }
        let t = locs[Int(a)]
        if v.isUndefined && !t.isUninitialized {
            justDup(t)
            (sp - 1).pointee = t
            return (sp, 4)
        }
        // [[Construct]] checks the returned value after the callee's execution context
        // has been removed. Explicit exceptions raised inside the constructor keep its realm.
        let saved = h.pointee.realm
        let encoded = fp.pointee.flags >> JustCallFlags.constructRealmShift
        if encoded > 0, let caller = h.pointee.realms[Int(encoded - 1)] { justEnterRealm(h, caller) }
        defer { if h.pointee.realm != saved { justEnterRealm(h, saved) } }
        if !v.isUndefined {
            let name = b != 0 ? " " + justAtomToSwiftString(h, UInt32(bitPattern: b)) : ""
            _ = justThrow(h, .typeError, "Cannot return a non-object type in the constructor of a derived class\(name).")
            return (sp, 0)
        }
        _ = justThrow(h, .referenceError, JustClassText.thisBeforeSuper)
        return (sp, 0)
    case JustClassSub.fnProto:
        let k = UInt8(truncatingIfNeeded: a)
        let slot: JustIntrinsic = k == JustFnKind.generator ? .generatorFunctionProto
            : k == JustFnKind.asyncGenerator ? .asyncGeneratorFunctionProto : .asyncFunctionProto
        if let p = justIntrinsicObject(h, slot) { justObjectSetShape((sp - 1).pointee.objPtr, justRootShape(h, proto: p)) }
        return (sp, 4)
    case JustClassSub.defineNamed:
        let base = sp - 3
        let atom = justToPropertyKey(h, (base + 1).pointee)
        if atom == JA.null && justHasException(h) { return (sp, 0) }
        let v = (sp - 1).pointee
        if v.isObj, v.objPtr.pointee.classID == JustClass.bytecodeFunction.rawValue { v.objPtr.pointee.u32 = justFunctionNameAtom(h, atom) }
        if justDefineValue(h, base.pointee.objPtr, atom, v, flags: JP.cwe | JP.throwFlag) < 0 { (sp - 1).pointee = .undefined; return (sp, 0) }
        justFree(h, (base + 1).pointee)
        return (base + 1, 4)
    case JustClassSub.nameFromKey:
        let key = (sp - 1).pointee
        let atom = justToPropertyKey(h, key)
        if atom == JA.null && justHasException(h) { return (sp, 0) }
        (sp - 2).pointee.objPtr.pointee.u32 = justFunctionNameAtom(h, atom)
        justFree(h, key)
        return (sp - 1, 4)
    case JustClassSub.newTarget:
        var v = JustValue.undefined
        if fp.pointee.flags & JustCallFlags.ctor != 0 { v = (fp.pointee.callee + 1).pointee; justDup(v) }
        sp.pointee = v
        return (sp + 1, 4)
    default:
        if ip[1] >= JustModuleSub.meta { return justModuleOp(h, fp, ip, sp) }   // CORE-22 subs ride classOp
        return (sp, 0)
    }
}

/// A this reference (see the header): a local slot of the frame, or a var ref of the running function.
@inline(__always) nonisolated func justClassRef(_ fp: UnsafeMutablePointer<JustFrame>, _ locs: UnsafeMutablePointer<JustValue>,
                                                _ ref: Int32) -> UnsafeMutablePointer<JustValue> {
    if ref >= 0 { return locs + Int(ref) }
    return justFnVarRefs(fp.pointee.fn.unsafelyUnwrapped)[Int(-ref - 1)].pointee.pvalue
}

// MARK: - Element lists

@inline(__always) nonisolated func justElemBase(_ l: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustValue> {
    UnsafeMutablePointer<JustValue>(bitPattern: UInt(l.pointee.a)).unsafelyUnwrapped
}
/// The entry (value index) of a private accessor `atom` in list `l`.
nonisolated func justElemFind(_ l: UnsafeMutablePointer<JustObject>, _ atom: JustAtom) -> Int? {
    let n = Int(l.pointee.u32)
    if n == 0 { return nil }
    let e = justElemBase(l)
    var i = 0
    while i + 3 < n {
        if e[i].isInt, e[i].int32 == JustClassElem.privAccessor, e[i + 1].isSymbol, e[i + 1].symPtr.pointee.atom == atom { return i }
        i += 4
    }
    return nil
}

/// InitializeInstanceElements(o, list) (ES 7.3.34): private methods and accessors, then the fields and (static lists)
/// static blocks in order. false = exception.
nonisolated func justInitElements(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ l: UnsafeMutablePointer<JustObject>) -> Bool {
    let n = Int(l.pointee.u32)
    if n == 0 { return true }
    let ov = JustValue.obj(o)
    justDup(.obj(l))                                        // an initializer cannot free the list under us
    defer { justFree(h, .obj(l)) }
    var i = 0
    while i + 3 < n {                                       // pass 1: private methods / accessors
        let e = justElemBase(l) + i
        i += 4
        let k = e[0].int32
        guard k == JustClassElem.privMethod || k == JustClassElem.privAccessor else { continue }
        let atom = e[1].symPtr.pointee.atom
        if justOrdinaryGetOwn(h, o, atom, nil) > 0 { _ = justThrow(h, .typeError, JustClassText.methodsTwice); return false }
        var d = JustPropDesc()
        if k == JustClassElem.privMethod { d.value = e[2]; d.flags = JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue }
        else {
            d.getter = e[2]; d.setter = e[3]
            d.flags = JP.hasConfigurable | JP.hasEnumerable | JP.hasGet | JP.hasSet
        }
        if justOrdinaryDefine(h, o, atom, &d, flags: JP.throwFlag) < 0 { return false }
    }
    i = 0
    while i + 3 < n {                                       // pass 2: fields and static blocks
        let k = justElemBase(l)[i].int32
        let key = justElemBase(l)[i + 1], fn = justElemBase(l)[i + 2]
        i += 4
        if k == JustClassElem.privMethod || k == JustClassElem.privAccessor { continue }
        var v = JustValue.undefined
        if fn.isObj {
            v = k == JustClassElem.namedField ? justCall1(h, fn, ov, key) : justCall(h, fn, ov, nil, 0)
            if v.isException { return false }
        }
        if k == JustClassElem.block { justFree(h, v); continue }
        if k == JustClassElem.privField {
            let atom = key.symPtr.pointee.atom
            if justOrdinaryGetOwn(h, o, atom, nil) > 0 { justFree(h, v); _ = justThrow(h, .typeError, JustClassText.fieldTwice); return false }
            var d = JustPropDesc(value: v, getter: .undefined, setter: .undefined,
                                 flags: JP.writable | JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue)
            let r = justOrdinaryDefine(h, o, atom, &d, flags: JP.throwFlag)
            justFree(h, v)
            if r < 0 { return false }
        } else {
            let atom = justToPropertyKey(h, key)
            if justDefineValue(h, o, atom, v, flags: JP.cwe | JP.throwFlag) < 0 { return false }   // CreateDataPropertyOrThrow
        }
    }
    return true
}

// MARK: - ClassDefinitionEvaluation (the heritage half)

nonisolated func justDefineClass(_ h: JustHeapPtr, derived: Bool,
                                 _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    let f = (sp - 1).pointee.objPtr
    var protoParent: UnsafeMutablePointer<JustObject>? = justIntrinsicObject(h, .objectProto)
    var held = JustValue.undefined                           // an owned prototype-parent value to release
    if derived {
        let parent = (sp - 2).pointee
        if parent.isNull {
            protoParent = nil
        } else {
            guard justIsConstructor(h, parent) else { _ = justThrow(h, .typeError, JustClassText.notCtorHeritage); return (sp, 0) }
            let pp = justGet(h, parent.objPtr, JA.prototype)
            if pp.isException { return (sp, 0) }
            guard pp.isObj || pp.isNull else { justFree(h, pp); _ = justThrow(h, .typeError, JustClassText.badProtoHeritage); return (sp, 0) }
            protoParent = pp.isObj ? pp.objPtr : nil
            held = pp
            if justSetPrototypeOf(h, f, parent, throwOnFail: true) < 0 { justFree(h, pp); return (sp, 0) }
        }
    }
    let proto = justNewObject(h, proto: protoParent, class: .object)
    justFree(h, held)
    justMaterializeNameLength(h, f)                          // length, name, prototype, then the statics (jsc order)
    f.pointee.flags &= ~JustObjFlags.lazyPrototype
    proto.pointee.rc &+= 1                                   // F.prototype + the stack
    justSetOwn(h, f, JA.prototype, .obj(proto), flags: 0)
    f.pointee.rc &+= 1                                       // proto.constructor
    justSetOwn(h, proto, JA.constructor, .obj(f), flags: UInt8(JP.wc))
    if derived {
        justFree(h, (sp - 2).pointee)
        (sp - 2).pointee = .obj(f)
        (sp - 1).pointee = .obj(proto)
        return (sp, 4)
    }
    sp.pointee = .obj(proto)
    return (sp + 1, 4)
}

// MARK: - Private names

nonisolated func justPrivateGet(_ h: JustHeapPtr, _ o: JustValue, _ atom: JustAtom, isMethod: Bool) -> JustValue? {
    var d = JustPropDesc()
    guard o.isObj, justOrdinaryGetOwn(h, o.objPtr, atom, &d) > 0 else {
        _ = justThrow(h, .typeError, isMethod ? JustClassText.invalidMethod : JustClassText.invalidField)
        return nil
    }
    if d.flags & JP.hasValue != 0 { return d.value }
    defer { justFreePropDesc(h, &d) }
    guard d.getter.isObj else { _ = justThrow(h, .typeError, JustClassText.noGetter); return nil }
    let v = justCall(h, d.getter, o, nil, 0)
    return v.isException ? nil : v
}

/// PrivateSet; `v` borrowed.
nonisolated func justPrivateSet(_ h: JustHeapPtr, _ o: JustValue, _ atom: JustAtom, _ v: JustValue, isMethod: Bool) -> Bool {
    var d = JustPropDesc()
    guard o.isObj, justOrdinaryGetOwn(h, o.objPtr, atom, &d) > 0 else {
        _ = justThrow(h, .typeError, isMethod ? JustClassText.invalidMethod : JustClassText.invalidField)
        return false
    }
    defer { justFreePropDesc(h, &d) }
    if d.flags & JP.hasValue != 0 {
        guard d.flags & JP.writable != 0 else { _ = justThrow(h, .typeError, JustClassText.noSetter); return false }
        var nd = JustPropDesc(value: v, getter: .undefined, setter: .undefined, flags: JP.hasValue)
        return justOrdinaryDefine(h, o.objPtr, atom, &nd, flags: JP.throwFlag) >= 0
    }
    guard d.setter.isObj else { _ = justThrow(h, .typeError, JustClassText.noSetter); return false }
    let r = justCall1(h, d.setter, o, v)
    if r.isException { return false }
    justFree(h, r)
    return true
}

// MARK: - super

nonisolated func justSuperProperty(_ h: JustHeapPtr, _ sub: Int32, atom a: JustAtom, computed: Bool,
                                   _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    let isSet = sub == JustClassSub.superSet
    let top = isSet ? sp - 1 : sp                           // [this (key) base] below the value
    let base = top - (computed ? 3 : 2)
    let thisV = base.pointee, pv = (top - 1).pointee
    guard pv.isObj else {
        _ = justThrow(h, .typeError, justJscNotAnObjectBase(h, pv))
        return (sp, 0)
    }
    var atom = a
    if computed {
        let key = base + 1
        atom = justToPropertyKey(h, key.pointee)
        if atom == JA.null && justHasException(h) { return (sp, 0) }
        if sub == JustClassSub.superGetKeep {
            let old = key.pointee
            key.pointee = justAtomToValue(h, atom)
            justFree(h, old)
        }
    }
    if isSet {
        let v = (sp - 1).pointee
        justDup(v)
        if justSetWithReceiver(h, pv.objPtr, atom, v, receiver: thisV, flags: JP.throwFlag) < 0 { return (sp, 0) }
        var q = base
        while q < sp - 1 { justFree(h, q.pointee); q += 1 }
        base.pointee = v
        return (base + 1, 4)
    }
    let v = justGetWithReceiver(h, pv.objPtr, atom, receiver: thisV)
    if v.isException { return (sp, 0) }
    if sub == JustClassSub.superGetKeep { sp.pointee = v; return (sp + 1, 4) }
    var q = base
    while q < sp { justFree(h, q.pointee); q += 1 }
    base.pointee = v
    return (base + 1, 4)
}
