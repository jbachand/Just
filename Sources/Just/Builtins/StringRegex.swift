// StringRegex.swift — BLT-20: String.prototype match / matchAll / search / replace / replaceAll / split
// (ES 22.1.3.13 / .14 / .21 / .19 / .20 / .23). Logic ported from JeffJSBuiltinString.swift 979–1332, reordered to
// the spec (RequireObjectCoercible, then the Symbol method, then ToString(this)); GetSubstitution is in
// StringRegexSubst.swift, the RegExp side in RegExpSymbols.swift (BLT-31).
//
// jsc facts (Tools/blt20/capture.js): the Symbol methods are looked up on OBJECT arguments only (a primitive's
// prototype is never consulted: `String.prototype[Symbol.match]` does not affect 'a'.match('x')); a non-callable
// method is "<v> is not a function" (GetMethod's text), except replace / replaceAll's "@@replace method is not
// callable"; matchAll / replaceAll test IsRegExp then ToString(flags) for "g" (undefined flags -> "undefined",
// no RequireObjectCoercible). When the created RegExp's Symbol method is still the built-in, it is called directly.
// String-pattern replace / replaceAll / split run on the code units (memchr search for Latin-1).

import Foundation

// MARK: - Helpers

/// RequireObjectCoercible(this) with jsc's text for `name` ("String.prototype.<name> requires that |this| not be
/// null or undefined", or the given message). false = TypeError pending.
@inline(__always) nonisolated func justStrCoercible(_ h: JustHeapPtr, _ this: UInt64, _ name: StaticString, _ msg: JustMsg? = nil) -> Bool {
    if !JustValue(bits: this).isUndefinedOrNull { return true }
    if let m = msg { _ = justThrow(h, .typeError, m) }
    else { _ = justThrow(h, .typeError, "String.prototype." + name.description + " requires that |this| not be null or undefined") }
    return false
}

/// GetMethod(v, sym) for an object `v`: owned callable, .undefined when absent (undefined / null), or .exception
/// ("<f> is not a function", or `notCallable` when given).
nonisolated func justStrGetMethod(_ h: JustHeapPtr, _ v: JustValue, _ sym: JustAtom, notCallable: JustMsg? = nil) -> JustValue {
    let f = justGet(h, v.objPtr, sym)
    if f.isException { return f }
    if f.isUndefinedOrNull { return .undefined }
    if justIsCallable(h, f) { return f }
    let e = notCallable.map { justThrow(h, .typeError, $0) } ?? justThrowNotCallable(h, f)
    justFree(h, f)
    return e
}

/// RegExpCreate(P, F) (ES 22.2.3.1) with %RegExp.prototype%: owned object or .exception.
nonisolated func justRegExpCreate(_ h: JustHeapPtr, _ p: JustValue, _ f: JustValue) -> JustValue {
    let o = justRegExpAlloc(h, proto: justIntrinsicObject(h, .regexpProto))
    if !justRegExpInitialize(h, o, p, f) { justFree(h, .obj(o)); return .exception }
    return .obj(o)
}

/// Invoke(rx, sym, «s, extra») where the built-in is called in place when rx still answers it with `native`.
nonisolated func justStrInvokeRegExp(_ h: JustHeapPtr, _ rx: JustValue, _ sym: JustAtom, _ native: JustNativeFn,
                                     _ s: JustValue, _ builtin: () -> JustValue) -> JustValue {
    let f = justGet(h, rx.objPtr, sym)
    if f.isException { return f }
    defer { justFree(h, f) }
    if justIsNativeFn(f, native) && f.objPtr.pointee.realm == rx.objPtr.pointee.realm { return builtin() }
    return justCall1(h, f, rx, s)
}

// MARK: - match / matchAll / search

/// String.prototype.match(regexp).
nonisolated let justStringMatch: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    if !justStrCoercible(h, this, "match") { return JustValue.exception.bits }
    let re = justArg(argv, argc, 0)
    if re.isObj {
        let m = justStrGetMethod(h, re, JA.symMatch)
        if m.isException { return m.bits }
        if !m.isUndefined { defer { justFree(h, m) }; return justCall1(h, m, re, JustValue(bits: this)).bits }
    }
    let s = justToString(h, JustValue(bits: this))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    let rx = justRegExpCreate(h, re, .undefined)
    if rx.isException { return rx.bits }
    defer { justFree(h, rx) }
    return justStrInvokeRegExp(h, rx, JA.symMatch, justRegExpSymbolMatch, s) { justRegExpMatchImpl(h, rx.objPtr, s) }.bits
}

/// String.prototype.search(regexp).
nonisolated let justStringSearch: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    if !justStrCoercible(h, this, "search") { return JustValue.exception.bits }
    let re = justArg(argv, argc, 0)
    if re.isObj {
        let m = justStrGetMethod(h, re, JA.symSearch)
        if m.isException { return m.bits }
        if !m.isUndefined { defer { justFree(h, m) }; return justCall1(h, m, re, JustValue(bits: this)).bits }
    }
    let s = justToString(h, JustValue(bits: this))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    let rx = justRegExpCreate(h, re, .undefined)
    if rx.isException { return rx.bits }
    defer { justFree(h, rx) }
    return justStrInvokeRegExp(h, rx, JA.symSearch, justRegExpSymbolSearch, s) { justRegExpSearchImpl(h, rx.objPtr, s) }.bits
}

/// IsRegExp(v) and ToString(Get(v, "flags")) lacks "g": the matchAll / replaceAll TypeError. false = exception.
nonisolated func justStrRequireGlobal(_ h: JustHeapPtr, _ v: JustValue, _ msg: JustMsg) -> Bool {
    let isRe = justIsRegExp(h, v)
    if isRe < 0 { return false }
    if isRe == 0 { return true }
    let f = justGet(h, v.objPtr, JA.flags)
    if f.isException { return false }
    let fs = justToString(h, f)
    justFree(h, f)
    if fs.isException { return false }
    let u = justStringCellUnits(fs.strPtr)
    var g = false
    for i in 0..<u.count where u[i] == 0x67 { g = true; break }
    justFree(h, fs)
    if !g { _ = justThrow(h, .typeError, msg); return false }
    return true
}

/// String.prototype.matchAll(regexp).
nonisolated let justStringMatchAll: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    if !justStrCoercible(h, this, "matchAll", .stringMatchAllThis) { return JustValue.exception.bits }
    let re = justArg(argv, argc, 0)
    if re.isObj {
        if !justStrRequireGlobal(h, re, .stringMatchAllNonGlobal) { return JustValue.exception.bits }
        let m = justStrGetMethod(h, re, JA.symMatchAll)
        if m.isException { return m.bits }
        if !m.isUndefined { defer { justFree(h, m) }; return justCall1(h, m, re, JustValue(bits: this)).bits }
    }
    let s = justToString(h, JustValue(bits: this))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    let g = justCharString(h, 0x67)
    let rx = justRegExpCreate(h, re, g)
    justFree(h, g)
    if rx.isException { return rx.bits }
    defer { justFree(h, rx) }
    return justStrInvokeRegExp(h, rx, JA.symMatchAll, justRegExpSymbolMatchAll, s) { justRegExpMatchAllImpl(h, rx.objPtr, s) }.bits
}

// MARK: - replace / replaceAll

/// The replacement for one string-pattern match at `pos` (owned string or .exception).
@inline(__always) nonisolated func justStrReplacement(_ h: JustHeapPtr, _ rv: JustValue, functional: Bool, _ tmpl: JustValue,
                                                     _ s: JustValue, _ search: JustValue, _ pos: Int) -> JustValue {
    if functional {
        let r = justCall3(h, rv, .undefined, search, .int(Int32(pos)), s)
        if r.isException { return r }
        let rs = justToString(h, r)
        justFree(h, r)
        return rs
    }
    let tu = justStringCellUnits(tmpl.strPtr)
    if justTemplateIsPlain(tu) { return justDupped(tmpl) }
    var b = JustStringBuilder(h, capacity: tu.count)
    let su = justStringCellUnits(s.strPtr), pu = justStringCellUnits(search.strPtr)
    _ = justGetSubstitution(&b, template: tu, matched: pu, 0, pu.count, str: su, position: pos, m: 0,
                            capture: { _, _ in }, named: nil)
    return b.finish()
}

/// String.prototype.replace (magic 0) / replaceAll (magic 1).
nonisolated let justStringReplace: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let all = justMagic(callee) == 1
    if all ? !justStrCoercible(h, this, "replaceAll", .stringReplaceAllThis) : !justStrCoercible(h, this, "replace") {
        return JustValue.exception.bits
    }
    let sv = justArg(argv, argc, 0), rv = justArg(argv, argc, 1)
    if sv.isObj {
        if all && !justStrRequireGlobal(h, sv, .stringReplaceAllNonGlobal) { return JustValue.exception.bits }
        let m = justStrGetMethod(h, sv, JA.symReplace, notCallable: .stringReplacerNotCallable)
        if m.isException { return m.bits }
        if !m.isUndefined {
            defer { justFree(h, m) }
            return justCall2(h, m, sv, JustValue(bits: this), rv).bits
        }
    }
    let s = justToString(h, JustValue(bits: this))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    let search = justToString(h, sv)
    if search.isException { return search.bits }
    defer { justFree(h, search) }
    let functional = justIsCallable(h, rv)
    var tmpl = JustValue.undefined
    if !functional {
        tmpl = justToString(h, rv)
        if tmpl.isException { return tmpl.bits }
    }
    defer { justFree(h, tmpl) }
    let su = justStringCellUnits(s.strPtr), pu = justStringCellUnits(search.strPtr)
    var pos = justUnitsIndexOf(su, pu, from: 0)
    if pos < 0 { return justDupped(s).bits }
    let plen = pu.count
    var b = JustStringBuilder(h, capacity: su.count)
    var end = 0
    while pos >= 0 {
        let r = justStrReplacement(h, rv, functional: functional, tmpl, s, search, pos)
        if r.isException { b.discard(); return r.bits }
        let su2 = justStringCellUnits(s.strPtr)          // a callback may have flattened ropes: re-read
        justAppendUnits(&b, su2, end, pos)
        b.append(string: r)
        justFree(h, r)
        end = pos + plen
        if !all { break }
        pos = justUnitsIndexOf(justStringCellUnits(s.strPtr), justStringCellUnits(search.strPtr), from: pos + max(plen, 1))
    }
    let su3 = justStringCellUnits(s.strPtr)
    justAppendUnits(&b, su3, end, su3.count)
    return b.finish().bits
}

// MARK: - split

/// String.prototype.split(separator, limit).
nonisolated let justStringSplit: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    if !justStrCoercible(h, this, "split") { return JustValue.exception.bits }
    let sep = justArg(argv, argc, 0), limit = justArg(argv, argc, 1)
    if sep.isObj {
        let m = justStrGetMethod(h, sep, JA.symSplit)
        if m.isException { return m.bits }
        if !m.isUndefined { defer { justFree(h, m) }; return justCall2(h, m, sep, JustValue(bits: this), limit).bits }
    }
    let s = justToString(h, JustValue(bits: this))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    guard let lim = justSplitLimit(h, limit) else { return JustValue.exception.bits }
    let r = justToString(h, sep)
    if r.isException { return r.bits }
    defer { justFree(h, r) }
    if lim == 0 { return JustValue.obj(justNewArrayObject(h, capacity: 0)).bits }
    if sep.isUndefined {
        let a = justNewArrayObject(h, capacity: 1)
        _ = justArrayPush(h, a, justDupped(s)); return JustValue.obj(a).bits
    }
    let su = justStringCellUnits(s.strPtr), ru = justStringCellUnits(r.strPtr)
    if ru.count == 0 {
        let n = min(Int(lim), su.count)
        let a = justNewArrayObject(h, capacity: n)
        for i in 0..<n { _ = justArrayPush(h, a, justCharString(h, su[i])) }
        return JustValue.obj(a).bits
    }
    if su.count == 0 {
        let a = justNewArrayObject(h, capacity: 1)
        _ = justArrayPush(h, a, justDupped(s)); return JustValue.obj(a).bits
    }
    // PERF-STRING-METHODS: the first separators are found before the array exists, so a short result (a CSV
    // line's fields) gets one block of its exact size; a longer one starts with room for justSplitProbe * 2 pieces
    // and grows as before. Pieces are cut from the flat view in hand (justUnitsSlice).
    let rn = ru.count
    let total = su.count
    // A one-unit separator in Latin-1 text (`,`, `\n`): the next 16 bytes are compared here (fields are short, a
    // memchr call costs more than they do), the rest of a long piece by memchr.
    let sep8: Int32 = rn == 1 && ru[0] < 256 ? Int32(ru[0]) : -1
    @inline(__always) func next(_ from: Int) -> Int {
        if sep8 >= 0, let sl = su.latin1 {
            var k = from
            let near = min(from &+ 16, total)
            while k < near { if Int32(sl[k]) == sep8 { return k }; k &+= 1 }
            if k == total { return -1 }
            guard let hit = memchr(sl + k, sep8, total &- k) else { return -1 }
            return sl.distance(to: hit.assumingMemoryBound(to: UInt8.self))
        }
        return justUnitsIndexOf(su, ru, from: from)
    }
    return withUnsafeTemporaryAllocation(of: Int.self, capacity: justSplitProbe) { hits -> UInt64 in
        var found = 0
        var j = next(0)
        while j >= 0 {
            hits[found] = j
            found &+= 1
            if found == justSplitProbe || UInt32(found) == lim { break }
            j = next(j + rn)
        }
        let done = j < 0                                    // every separator is in `hits`: found + 1 pieces
        let a = justNewArrayObject(h, capacity: done ? found + 1 : (UInt32(found) == lim ? found : justSplitProbe * 2))
        var i = 0
        for k in 0..<found {
            _ = justArrayPush(h, a, justUnitsSlice(h, s, su, i, hits[k]))
            i = hits[k] + rn
        }
        if UInt32(found) == lim { return JustValue.obj(a).bits }
        if !done {
            var count = UInt32(found)
            j = next(i)
            while j >= 0 {
                _ = justArrayPush(h, a, justUnitsSlice(h, s, su, i, j))
                count += 1
                if count == lim { return JustValue.obj(a).bits }
                i = j + rn
                j = next(i)
            }
        }
        _ = justArrayPush(h, a, justUnitsSlice(h, s, su, i, su.count))
        return JustValue.obj(a).bits
    }
}

/// Separator hits String.prototype.split collects before it sizes the result array.
private nonisolated let justSplitProbe = 8
