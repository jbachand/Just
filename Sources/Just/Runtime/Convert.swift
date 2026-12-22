// Convert.swift — JUST_PORT.md §2.11 (Core v2 contract; CORE-10).
// Abstract-operation conversions (ES §7.1), equality (§7.2), relational comparison (§7.2.13), SpeciesConstructor,
// OrdinaryHasInstance / InstanceofOperator. All may run JS; nil / .exception / -1 = h.exception set.
// Ownership: args borrowed, results owned (D52). Error texts are JavaScriptCore's (probed).

import Foundation

// MARK: ToPrimitive

nonisolated enum JustHint: UInt8 { case `default`, number, string }

/// OrdinaryToPrimitive (§7.1.1.1) on object `o`: toString/valueOf in hint order. Owned primitive or .exception.
@inline(never) nonisolated private func justOrdinaryToPrimitive(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, stringFirst: Bool) -> JustValue {
    var i = 0
    while i < 2 {
        let a = (i == 0) == stringFirst ? JA.toStringAtom : JA.valueOf
        i += 1
        let m = justGet(h, o, a)
        if m.isException { return m }
        if justIsCallable(h, m) {
            let r = justCall(h, m, .obj(o), nil, 0)
            justFree(h, m)
            if r.isException || !r.isObj { return r }
            justFree(h, r)
        } else {
            justFree(h, m)
        }
    }
    return justThrow(h, .typeError, "No default value")
}

/// ToPrimitive (§7.1.1). Primitives are returned dup'd; objects consult @@toPrimitive, then OrdinaryToPrimitive.
nonisolated func justToPrimitive(_ h: JustHeapPtr, _ v: JustValue, _ hint: JustHint) -> JustValue {
    if !v.isObj { return justDupped(v) }
    let o = v.objPtr
    let ex = justGet(h, o, JA.symToPrimitive)
    if ex.isException { return ex }
    if ex.isUndefinedOrNull { return justOrdinaryToPrimitive(h, o, stringFirst: hint == .string) }
    if !justIsCallable(h, ex) {
        justFree(h, ex)
        return justThrow(h, .typeError, "Symbol.toPrimitive is not a function, undefined, or null")
    }
    let hs: JustValue
    switch hint {
    case .default: hs = justNewStringASCII(h, "default")
    case .number: hs = justNewStringASCII(h, "number")
    case .string: hs = justNewStringASCII(h, "string")
    }
    var arg = hs
    let r = withUnsafePointer(to: &arg) { justCall(h, ex, v, $0, 1) }
    justFree(h, hs)
    justFree(h, ex)
    if r.isException || !r.isObj { return r }
    justFree(h, r)
    return justThrow(h, .typeError, "Symbol.toPrimitive returned an object")
}

// MARK: ToNumber / ToNumeric

/// StringToNumber over the raw code units (JustDtoa).
@inline(__always) nonisolated func justStringToDouble(_ v: JustValue) -> Double {
    let u = justStringCellUnits(v.strPtr)
    if u.count == 0 { return 0 }
    if let l = u.latin1 { return JustDtoa.stringToNumber(l, u.count) }
    return JustDtoa.stringToNumber(u.utf16.unsafelyUnwrapped, u.count)
}

@inline(never) nonisolated private func justToNumberSlow(_ h: JustHeapPtr, _ v: JustValue) -> Double? {
    if v.isString { return justStringToDouble(v) }
    if v.isSymbol { _ = justThrow(h, .typeError, .symbolToNumber); return nil }
    if v.isBigInt { _ = justThrow(h, .typeError, .bigintUnaryPlus); return nil }
    // object
    let p = justToPrimitive(h, v, .number)
    if p.isException { return nil }
    defer { justFree(h, p) }
    return justToNumber(h, p)           // p is not an object: no unbounded recursion
}

nonisolated func justToNumber(_ h: JustHeapPtr, _ v: JustValue) -> Double? {
    if v.isNumber { return v.number }
    switch v.bits {
    case JustValue.undefined.bits: return .nan
    case JustValue.null.bits, JustValue.falseValue.bits: return 0
    case JustValue.trueValue.bits: return 1
    default: return justToNumberSlow(h, v)
    }
}

/// number or bigint, owned
nonisolated func justToNumeric(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isNumber { return v }
    if v.isBigInt { return justDupped(v) }
    if v.isObj {
        let p = justToPrimitive(h, v, .number)
        if p.isException { return p }
        if p.isBigInt { return p }
        defer { justFree(h, p) }
        guard let d = justToNumber(h, p) else { return .exception }
        return justNumber(d)
    }
    guard let d = justToNumber(h, v) else { return .exception }
    return justNumber(d)
}

nonisolated func justToInt32(_ h: JustHeapPtr, _ v: JustValue) -> Int32? {
    if v.isInt { return v.int32 }
    guard let d = justToNumber(h, v) else { return nil }
    return justDoubleToInt32(d)
}
nonisolated func justToUint32(_ h: JustHeapPtr, _ v: JustValue) -> UInt32? {
    guard let i = justToInt32(h, v) else { return nil }
    return UInt32(bitPattern: i)
}
nonisolated func justToIntegerOrInfinity(_ h: JustHeapPtr, _ v: JustValue) -> Double? {
    if v.isInt { return Double(v.int32) }
    guard let d = justToNumber(h, v) else { return nil }
    if d.isNaN || d == 0 { return 0 }
    if d.isInfinite { return d }
    return d.rounded(.towardZero)
}
nonisolated func justToLength(_ h: JustHeapPtr, _ v: JustValue) -> Int64? {
    guard let d = justToIntegerOrInfinity(h, v) else { return nil }
    if d <= 0 { return 0 }
    return d >= 9007199254740991 ? 9007199254740991 : Int64(d)
}
/// ToIndex (§7.1.22). RangeError text: JSC has no generic one (each caller names its own), callers that need
/// their text test `v` first or use `justToIntegerOrInfinity`.
nonisolated func justToIndex(_ h: JustHeapPtr, _ v: JustValue) -> Int? {
    if v.isUndefined { return 0 }
    guard let d = justToIntegerOrInfinity(h, v) else { return nil }
    // Int(exactly:): on arm64_32 (32-bit Int) an index past Int.max cannot address memory either.
    guard d >= 0, d <= 9007199254740991, let i = Int(exactly: d) else { _ = justThrow(h, .rangeError, "Index is out of range"); return nil }
    return i
}
nonisolated func justRelativeIndex(_ h: JustHeapPtr, _ v: JustValue, length: Int64, default d: Int64) -> Int64? {
    if v.isUndefined { return d }
    guard let r = justToIntegerOrInfinity(h, v) else { return nil }
    if r < 0 { let x = Double(length) + r; return x < 0 ? 0 : Int64(x) }
    return r > Double(length) ? length : Int64(r)
}

// MARK: ToString / ToObject / ToPropertyKey

@inline(never) nonisolated private func justToStringSlow(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isSymbol { return justThrow(h, .typeError, .symbolToString) }
    if v.isBigInt { return justBigIntToString(h, v, radix: 10) }
    let p = justToPrimitive(h, v, .string)
    if p.isException { return p }
    defer { justFree(h, p) }
    return justToString(h, p)
}

/// owned string
nonisolated func justToString(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isString { return justDupped(v) }
    if v.isNumber { return justNumberString(h, v) }
    switch v.bits {
    case JustValue.undefined.bits: return justNewStringASCII(h, "undefined")
    case JustValue.null.bits: return justNewStringASCII(h, "null")
    case JustValue.trueValue.bits: return justNewStringASCII(h, "true")
    case JustValue.falseValue.bits: return justNewStringASCII(h, "false")
    default: return justToStringSlow(h, v)
    }
}

/// owned object
nonisolated func justToObject(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isObj { return justDupped(v) }
    let cls: JustClass, slot: JustIntrinsic
    if v.isString { cls = .string; slot = .stringProto }
    else if v.isNumber { cls = .number; slot = .numberProto }
    else if v.isBool { cls = .boolean; slot = .booleanProto }
    else if v.isSymbol { cls = .symbol; slot = .symbolProto }
    else if v.isBigInt { cls = .bigint; slot = .bigintProto }
    else { return justThrow(h, .typeError, .cannotConvertToObject) }
    return justNewBoxed(h, proto: justIntrinsicObject(h, slot), class: cls, value: justDupped(v))
}

/// ToPropertyKey for the values `justToPropertyKey` (Atoms.swift) does not take inline: objects (ToPrimitive string)
/// and BigInts. JA.null with h.exception set on throw.
@inline(never) nonisolated func justToPropertyKeySlow(_ h: JustHeapPtr, _ v: JustValue) -> JustAtom {
    if v.isBigInt {
        let s = justBigIntToString(h, v, radix: 10)
        defer { justFree(h, s) }
        return justAtomFromString(h, s.strPtr)
    }
    let p = justToPrimitive(h, v, .string)
    if p.isException { return JA.null }
    defer { justFree(h, p) }
    return justToPropertyKey(h, p)
}

/// ToPropertyKey of a non-index double: its Number::toString spelling, interned.
@inline(never) nonisolated func justToPropertyKeyDouble(_ h: JustHeapPtr, _ d: Double) -> JustAtom {
    let s = justNumberString(h, d)
    defer { justFree(h, s) }
    return justAtomFromString(h, s.strPtr)
}

// MARK: Equality

/// IsLooselyEqual (§7.2.14): 1 true, 0 false, -1 exception.
/// (IsHTMLDDA objects are loosely equal to undefined and null.)
nonisolated func justLooseEquals(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> Int32 {
    if a.isNumber && b.isNumber { return a.number == b.number ? 1 : 0 }
    if a.isUndefinedOrNull || b.isUndefinedOrNull {
        if a.isUndefinedOrNull && b.isUndefinedOrNull { return 1 }
        let o = a.isUndefinedOrNull ? b : a
        return o.isObj && justIsHTMLDDA(o.objPtr) ? 1 : 0          // IsHTMLDDA == null / undefined (CORE-24)
    }
    if a.tag == b.tag { return justStrictEquals(a, b) ? 1 : 0 }
    return justLooseEqualsSlow(h, a, b)
}

@inline(never) nonisolated private func justLooseEqualsSlow(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> Int32 {
    // Different types, neither undefined/null.
    if a.isNumber && b.isString { return a.number == justStringToDouble(b) ? 1 : 0 }
    if a.isString && b.isNumber { return justStringToDouble(a) == b.number ? 1 : 0 }
    if a.isBigInt && b.isString { return justBigIntEqString(h, a, b) }
    if a.isString && b.isBigInt { return justBigIntEqString(h, b, a) }
    if a.isBool { return justLooseEquals(h, .int(a.boolValue ? 1 : 0), b) }
    if b.isBool { return justLooseEquals(h, a, .int(b.boolValue ? 1 : 0)) }
    if a.isObj && !b.isObj { return justLooseEqualsObj(h, a, b, objLeft: true) }
    if b.isObj && !a.isObj { return justLooseEqualsObj(h, b, a, objLeft: false) }
    if a.isBigInt && b.isNumber { return justBigIntCompareDouble(a, b.number) == 0 ? 1 : 0 }
    if a.isNumber && b.isBigInt { return justBigIntCompareDouble(b, a.number) == 0 ? 1 : 0 }
    return 0     // symbol vs anything else, string vs symbol, ...
}

nonisolated private func justBigIntEqString(_ h: JustHeapPtr, _ big: JustValue, _ s: JustValue) -> Int32 {
    let n = justStringToBigInt(h, s)
    if n.isException { h.pointee.exception = .undefined; return 0 }     // too big for the engine: not equal to any value we hold
    if n.isUndefined { return 0 }
    defer { justFree(h, n) }
    return justBigIntCompare(big, n) == 0 ? 1 : 0
}

nonisolated private func justLooseEqualsObj(_ h: JustHeapPtr, _ o: JustValue, _ p: JustValue, objLeft: Bool) -> Int32 {
    if !(p.isString || p.isNumber || p.isBigInt || p.isSymbol) { return 0 }
    let prim = justToPrimitive(h, o, .default)
    if prim.isException { return -1 }
    defer { justFree(h, prim) }
    return objLeft ? justLooseEquals(h, prim, p) : justLooseEquals(h, p, prim)
}

// MARK: Relational comparison

/// IsLessThan (§7.2.13): a < b. 1 true, 0 false, 2 undefined (a NaN or an unparsable BigInt string), -1 exception.
/// `leftFirst` orders the ToPrimitive calls (false for `>`/`<=` which swap operands).
/// `a > b` = justLessThan(b, a, leftFirst: false) == 1; `a <= b` = justLessThan(b, a, leftFirst: false) == 0;
/// `a >= b` = justLessThan(a, b, leftFirst: true) == 0 (2 is false in all four).
nonisolated func justLessThan(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue, leftFirst: Bool) -> Int32 {
    if a.isNumber && b.isNumber {
        let x = a.number, y = b.number
        return x < y ? 1 : ((x >= y) ? 0 : 2)
    }
    return justLessThanSlow(h, a, b, leftFirst: leftFirst)
}

@inline(never) nonisolated private func justLessThanSlow(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue, leftFirst: Bool) -> Int32 {
    var px: JustValue, py: JustValue
    if leftFirst {
        px = justToPrimitive(h, a, .number); if px.isException { return -1 }
        py = justToPrimitive(h, b, .number); if py.isException { justFree(h, px); return -1 }
    } else {
        py = justToPrimitive(h, b, .number); if py.isException { return -1 }
        px = justToPrimitive(h, a, .number); if px.isException { justFree(h, py); return -1 }
    }
    defer { justFree(h, px); justFree(h, py) }
    if px.isString && py.isString { return justStringCompare(h, px, py) < 0 ? 1 : 0 }
    if px.isBigInt && py.isString {
        let ny = justStringToBigInt(h, py)
        if ny.isException { return -1 }
        if ny.isUndefined { return 2 }
        defer { justFree(h, ny) }
        return justBigIntCompare(px, ny) < 0 ? 1 : 0
    }
    if px.isString && py.isBigInt {
        let nx = justStringToBigInt(h, px)
        if nx.isException { return -1 }
        if nx.isUndefined { return 2 }
        defer { justFree(h, nx) }
        return justBigIntCompare(nx, py) < 0 ? 1 : 0
    }
    // ToNumeric of primitives: only symbols throw
    if px.isSymbol || py.isSymbol { _ = justThrow(h, .typeError, .symbolToNumber); return -1 }
    if px.isBigInt && py.isBigInt { return justBigIntCompare(px, py) < 0 ? 1 : 0 }
    if px.isBigInt {
        guard let d = justToNumber(h, py) else { return -1 }
        guard let c = justBigIntCompareDouble(px, d) else { return 2 }
        return c < 0 ? 1 : 0
    }
    if py.isBigInt {
        guard let d = justToNumber(h, px) else { return -1 }
        guard let c = justBigIntCompareDouble(py, d) else { return 2 }
        return c > 0 ? 1 : 0
    }
    guard let x = justToNumber(h, px), let y = justToNumber(h, py) else { return -1 }
    return x < y ? 1 : ((x >= y) ? 0 : 2)
}

// MARK: SpeciesConstructor / instanceof

/// SpeciesConstructor (§7.3.22): owned constructor. JSC's text for a bad constructor/species.
nonisolated func justSpeciesConstructor(_ h: JustHeapPtr, _ o: JustValue, default d: JustIntrinsic) -> JustValue {
    let c = justGetV(h, o, JA.constructor)
    if c.isException { return c }
    if c.isUndefined { return justIntrinsic(h, d).dupped }
    if !c.isObj {
        justFree(h, c)
        return justThrow(h, .typeError, "Species construction did not get a valid constructor")
    }
    let s = justGet(h, c.objPtr, JA.symSpecies)
    justFree(h, c)
    if s.isException { return s }
    if s.isUndefinedOrNull { justFree(h, s); return justIntrinsic(h, d).dupped }
    if justIsConstructor(h, s) { return s }
    justFree(h, s)
    return justThrow(h, .typeError, "Species construction did not get a valid constructor")
}

/// OrdinaryHasInstance (§7.3.21): 1 true, 0 false, -1 exception.
nonisolated func justOrdinaryHasInstance(_ h: JustHeapPtr, _ c: JustValue, _ o: JustValue) -> Int32 {
    if !justIsCallable(h, c) { return 0 }
    if c.objPtr.pointee.classID == JustClass.boundFunction.rawValue {
        return justInstanceOf(h, o, justPayload(c.objPtr, JustBoundRecord.self).pointee.target)
    }
    if !o.isObj { return 0 }
    let p = justGet(h, c.objPtr, JA.prototype)
    if p.isException { return -1 }
    if !p.isObj {
        justFree(h, p)
        _ = justThrow(h, .typeError, "instanceof called on an object with an invalid prototype property.")
        return -1
    }
    defer { justFree(h, p) }
    var cur = justDupped(o)
    while true {
        let next = justGetPrototypeOf(h, cur.objPtr)
        justFree(h, cur)
        if next.isException { return -1 }
        if !next.isObj { return 0 }
        if next.bits == p.bits { justFree(h, next); return 1 }
        cur = next
    }
}

/// InstanceofOperator (§13.10.2): `v instanceof target`. 1 / 0 / -1.
nonisolated func justInstanceOf(_ h: JustHeapPtr, _ v: JustValue, _ target: JustValue, appended: Bool = false) -> Int32 {
    if !target.isObj { _ = justThrow(h, .typeError, .instanceofNotObject); return -1 }
    let m = justGet(h, target.objPtr, JA.symHasInstance)
    if m.isException { return -1 }
    if !m.isUndefinedOrNull {
        if !justIsCallable(h, m) {
            // PARSE-24: the `instanceof` operator's text is completed from the source (VM/SourceAppender.swift).
            if appended {
                _ = justThrowAppended(h, .typeError, justJscValueDescription(h, target) + " [Symbol.hasInstance] is not a function, undefined, or null",
                                      JustAppender.instanceofHasInstance, m)
            } else { _ = justThrowNotCallable(h, m) }
            justFree(h, m); return -1
        }
        var arg = v
        let r = withUnsafePointer(to: &arg) { justCall(h, m, target, $0, 1) }
        justFree(h, m)
        if r.isException { return -1 }
        let b = justToBoolean(r)
        justFree(h, r)
        return b ? 1 : 0
    }
    justFree(h, m)
    if !justIsCallable(h, target) {
        if appended {
            _ = justThrowAppended(h, .typeError, justJscValueDescription(h, target) + "  is not a function",
                                  JustAppender.instanceofNotFunction, target)
        } else { _ = justThrowNotCallable(h, target) }
        return -1
    }
    return justOrdinaryHasInstance(h, target, v)
}

nonisolated extension JustValue { @inline(__always) fileprivate var dupped: JustValue { justDup(self); return self } }

/// ECMAScript Number::toString(10) (§6.1.6.1.20): shortest round-trip digits via JustDtoa. Host-boundary / diagnostics
/// form; the engine paths use `justNumberString(h, v)` (buffer API, no Swift String).
nonisolated func justNumberToString(_ d: Double) -> String { JustDtoa.numberToString(d) }
