// JSONStringify.swift — BLT-24: JSON.stringify (ES §25.5.2): argument processing (replacer function / property list,
// space) on top of the iterative serializer in JSONStringifyCore.swift. One serializer for every case; the plain-object
// fast path (enum cache + direct slot reads) lives in the core.

import Foundation

/// Builds the replacer array's property list (ES 25.5.2 step 4.b): strings, numbers, String/Number wrappers, deduplicated.
/// Returns false with the exception set.
nonisolated private func justJSONPropertyList(_ s: inout JustJSONState, _ arr: UnsafeMutablePointer<JustObject>) -> Bool {
    let h = s.h
    let lv = justGet(h, arr, JA.length)
    if lv.isException { return false }
    let ln = justToLength(h, lv); justFree(h, lv)
    guard let len = ln else { return false }
    var keys: [JustValue] = []                     // argument processing, not the value path
    var atoms: [JustAtom] = []
    var ok = true
    var k: Int64 = 0
    while k < len {
        let item = justGetIndex(h, arr, UInt32(truncatingIfNeeded: k))
        k += 1
        if item.isException { ok = false; break }
        var str: JustValue = .undefined
        if item.isString { str = item }
        else if item.isNumber { str = justNumberString(h, item) }
        else if item.isObj, item.objPtr.pointee.classID == JustClass.string.rawValue
                    || item.objPtr.pointee.classID == JustClass.number.rawValue {
            str = justToString(h, item); justFree(h, item)
            if str.isException { ok = false; break }
        } else { justFree(h, item); continue }
        let a = justToPropertyKey(h, str)
        if atoms.contains(a) { justFree(h, str); continue }
        atoms.append(a); keys.append(str)
    }
    if !ok { for v in keys { justFree(h, v) }; return false }
    let p = UnsafeMutablePointer<JustValue>.allocate(capacity: max(keys.count, 1))
    for (i, v) in keys.enumerated() { (p + i).initialize(to: v) }
    s.propKeys = p; s.propCount = keys.count; s.hasPropList = true
    return true
}

/// The `space` argument (ES 25.5.2 steps 5-8). False with the exception set.
nonisolated private func justJSONGap(_ s: inout JustJSONState, _ space: JustValue) -> Bool {
    let h = s.h
    var sp = space
    var owned = false
    if sp.isObj {
        let c = sp.objPtr.pointee.classID
        if c == JustClass.number.rawValue {
            guard let d = justToNumber(h, sp) else { return false }
            sp = justNumber(d)
        } else if c == JustClass.string.rawValue {
            sp = justToString(h, sp)
            if sp.isException { return false }
            owned = true
        }
    }
    defer { if owned { justFree(h, sp) } }
    if sp.isNumber {
        let d = sp.number
        let n = d.isNaN ? 0 : Int(min(10, max(0, d.rounded(.towardZero))))
        if n >= 1 {
            var b = JustStringBuilder(h, capacity: n)
            b.append(unit: 0x20, repeating: n)
            s.setGap(b.finish())
        }
    } else if sp.isString {
        let n = min(10, justStringLength(sp))
        if n >= 1 { s.setGap(justSubstring(h, sp, 0, n)) }
    }
    return true
}

nonisolated let justJSONStringify: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let value = justArg(argv, argc, 0), replacer = justArg(argv, argc, 1), space = justArg(argv, argc, 2)
    var s = JustJSONState(h)
    if replacer.isObj {
        if justIsCallable(h, replacer) { s.replacer = replacer }
        else {
            let r = justIsArray(h, replacer)
            if r < 0 { s.destroy(); return justThrow(h, .typeError, .genericTypeError).bits }
            if r == 1, !justJSONPropertyList(&s, replacer.objPtr) { s.destroy(); return JustValue.exception.bits }
        }
    }
    if !justJSONGap(&s, space) { s.destroy(); return JustValue.exception.bits }
    // The wrapper {"": value} exists only to be the replacer's `this` (nothing else can observe it).
    var holder: JustValue = .undefined
    if !s.replacer.isUndefined {
        let w = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
        holder = .obj(w)
        _ = justDefineValue(h, w, JA.emptyString, justDupped(value), flags: JP.cwe)
    }
    let st = justJSONSerialize(&s, holder: holder, root: justDupped(value))
    justFree(h, holder)
    if st < 0 { s.destroy(); return JustValue.exception.bits }
    if st == 0 { s.destroy(); return JustValue.undefined.bits }
    let r = s.out.finish()
    s.out = JustStringBuilder(h, capacity: 1)
    s.destroy()
    return r.bits
}
