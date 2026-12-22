// StringRegexIter.swift — BLT-20: String.prototype[@@iterator] (ES 22.1.3.36) and %StringIteratorPrototype%
// (22.1.5). Logic ported from JeffJSBuiltinString.swift 1805–1875. Instances: class `.stringIterator`, word a = the
// iterated string (owned; .undefined once exhausted, so the string is released early), word b = next index.
// Texts: rt.str.iteratorThis (null/undefined `this`: jsc's generic "Type error"), rt.str.iterNextThis.
// The engine's own for-of / spread over a primitive string (VM/Iteration.swift fast path) is taken while
// String.prototype[@@iterator] is this native (`justStringIterFast`).

import Foundation

/// String.prototype[@@iterator]().
nonisolated let justStringIteratorFn: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    return justNewWithPayload(h, proto: justIntrinsicObject(h, .stringIteratorProto), class: JustClass.stringIterator.rawValue,
                              a: s.bits, b: 0).bits
}

/// %StringIteratorPrototype%.next(): one code point (a surrogate pair together, a lone surrogate alone).
nonisolated let justStringIteratorNext: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    guard t.isObj, t.objPtr.pointee.classID == JustClass.stringIterator.rawValue else {
        return justThrow(h, .typeError, .stringIterNextThis).bits
    }
    let o = t.objPtr
    let s = JustValue(bits: o.pointee.a)
    if !s.isString { return justIterResult(h, .undefined, done: true).bits }
    let u = justStringCellUnits(s.strPtr)
    let i = Int(o.pointee.b)
    if i >= u.count {
        o.pointee.a = JustValue.undefined.bits
        justFree(h, s)
        return justIterResult(h, .undefined, done: true).bits
    }
    let c = u[i]
    if c & 0xFC00 == 0xD800 && i + 1 < u.count && u[i + 1] & 0xFC00 == 0xDC00 {
        o.pointee.b = UInt64(i + 2)
        return justIterResult(h, justSubstring(h, s, i, i + 2), done: false).bits
    }
    o.pointee.b = UInt64(i + 1)
    return justIterResult(h, justCharString(h, c), done: false).bits
}

nonisolated let justStringIteratorFamily = JustFamily(
    protoSlot: .stringIteratorProto, ctorSlot: nil, protoProto: .iteratorProto, ctorProto: .functionProto,
    instanceClass: .stringIterator, ctor: nil, globalName: nil, statics: [],
    protoMembers: [.method(.name("next"), len: 0, justStringIteratorNext),
                   .constant(.atom(JA.symToStringTag), .string("String Iterator"), attrs: [.c])], species: false)
