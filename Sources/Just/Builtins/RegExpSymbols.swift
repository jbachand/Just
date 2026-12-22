// RegExpSymbols.swift — BLT-31: RegExp.prototype[@@match] / [@@matchAll] / [@@replace] / [@@search] / [@@split]
// (ES 22.2.6.8 / .9 / .11 / .12 / .14) and %RegExpStringIteratorPrototype% (22.2.9). Logic ported from
// JeffJSBuiltinRegExp (RegExp.swift 867–1700, 1927–1980, 2180–2360, 2405–2446) and checked against jsc's
// RegExpPrototype.js order (Tools/blt20/capture.js: getter / exec logs).
//
// The spec path works on any object: Get(rx, "flags") + ToString, RegExpExec (user `exec` honoured, the built-in
// short-circuits in justRegExpExec), result arrays read with Get. Fast paths are taken only when the receiver is
// PRISTINE (`justRegExpIsPristine`: a RegExp whose only own property is a writable numeric `lastIndex`, inheriting
// an unmodified %RegExp.prototype% — original exec, flags and flag getters), where nothing the spec path does is
// observable: the flags come from the record, matches are read from the capture pairs (no match arrays), and
// @@split with the default species runs the matcher on the receiver's program without building the sticky splitter
// (a search from q finds the same leftmost position the spec's per-position sticky attempts reach; lastIndex of the
// receiver is untouched, as the splitter is private in the spec). Legacy statics are recorded for every successful
// match either way.
//
// Texts: tmpl.reSymbolThis.* (non-object this), rt.re.symExecResult (exec result of @@match / @@matchAll /
// @@split, "a RegExp" wording), rt.re.replaceExecResult / searchExecResult (@@replace / @@search: jsc's "RegExp" wording), the species
// texts shared with Promise (rt.re.speciesCtorNotObject / rt.re.speciesNotCtor), rt.re.strIter*.

import Foundation

// MARK: - Texts

/// "RegExp.prototype.@@<name> requires that |this| be an Object" (tmpl.reSymbolThis.*).
nonisolated func justJscRegExpSymbolThisText(_ name: String) -> String {
    "RegExp.prototype.@@\(name) requires that |this| be an Object"
}

// MARK: - Pristine receivers

/// The own data property `a` of `o` is the built-in `fn` (accessor: its getter).
@inline(__always) nonisolated private func justOwnIsNative(_ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ fn: JustNativeFn,
                                                           accessor: Bool) -> Bool {
    let s = o.pointee.shape
    let i = justShapeFind(s, a)
    if i < 0 { return false }
    let k = UInt32(justShapePropFlags(s, i)) & JP.kindMask
    let v = justSlot(o, Int(i)).pointee
    if accessor { return k == JP.kindAccessor && justIsNativeFn(justAccessorCell(v).pointee.getter, fn) }
    return k == JP.kindData && justIsNativeFn(v, fn)
}

/// %RegExp.prototype% still answers exec / flags / the eight flag getters with the built-ins.
nonisolated func justRegExpProtoPristine(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustObject>) -> Bool {
    if !justOwnIsNative(p, JA.exec, justRegExpExecFn, accessor: false) { return false }
    if !justOwnIsNative(p, JA.flags, justRegExpFlagsGetter, accessor: true) { return false }
    let atoms: (JustAtom, JustAtom, JustAtom, JustAtom, JustAtom, JustAtom, JustAtom, JustAtom) =
        (JA.hasIndices, JA.global, JA.ignoreCase, JA.multiline, JA.dotAll, JA.unicode, JA.unicodeSets, JA.sticky)
    return withUnsafeBytes(of: atoms) { raw in
        for a in raw.bindMemory(to: JustAtom.self) where !justOwnIsNative(p, a, justRegExpFlagGetter, accessor: true) { return false }
        return true
    }
}

/// `o` is a RegExp the Symbol methods may treat without observable Gets (see the header).
nonisolated func justRegExpIsPristine(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    guard o.pointee.classID == JustClass.regexp.rawValue else { return false }
    let s = o.pointee.shape
    guard s.pointee.count == 1, s.pointee.flags & JustShapeFlags.isDict == 0, let proto = s.pointee.proto,
          proto == justIntrinsicObject(h, .regexpProto) else { return false }
    guard let li = justRegExpLastIndexSlot(o, writable: true), li.pointee.isNumber else { return false }
    return justRegExpProtoPristine(h, proto)
}

/// SpeciesConstructor(rx, %RegExp%) would answer %RegExp% without running code: the inherited `constructor` is
/// %RegExp% and its @@species is the original getter (rx pristine: nothing own shadows `constructor`).
nonisolated func justRegExpSpeciesIsDefault(_ h: JustHeapPtr, _ proto: UnsafeMutablePointer<JustObject>) -> Bool {
    guard let ctor = justIntrinsicObject(h, .regexpCtor) else { return false }
    let s = proto.pointee.shape
    let i = justShapeFind(s, JA.constructor)
    if i < 0 || UInt32(justShapePropFlags(s, i)) & JP.kindMask != JP.kindData { return false }
    let v = justSlot(proto, Int(i)).pointee
    guard v.isObj, v.objPtr == ctor else { return false }
    return justOwnIsNative(ctor, JA.symSpecies, justSpeciesGetter, accessor: true)
}

// MARK: - Shared steps

/// SpeciesConstructor(o, %RegExp%) with jsc's texts. Owned constructor or .exception.
nonisolated func justRegExpSpeciesConstructor(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let c = justGet(h, o, JA.constructor)
    if c.isException { return c }
    if c.isUndefined { return justDupped(justIntrinsic(h, .regexpCtor)) }
    guard c.isObj else { justFree(h, c); return justThrow(h, .typeError, .promiseConstructorNotObject) }
    let s = justGet(h, c.objPtr, JA.symSpecies)
    justFree(h, c)
    if s.isException { return s }
    if s.isUndefinedOrNull { return justDupped(justIntrinsic(h, .regexpCtor)) }
    if justIsConstructor(h, s) { return s }
    justFree(h, s)
    return justThrow(h, .typeError, .promiseSpeciesNotConstructor)
}

/// ToString(Get(rx, "flags")): owned string or .exception (the record's canonical text when pristine).
nonisolated func justRegExpFlagsText(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, pristine: Bool) -> JustValue {
    if pristine { return justDupped(justRegExpRecord(rx).pointee.flagsText) }
    let f = justGet(h, rx, JA.flags)
    if f.isException { return f }
    let s = justToString(h, f)
    justFree(h, f)
    return s
}

/// JustRegExpFlag bits of the letters present in a flags string (unknown letters ignored).
nonisolated func justRegExpFlagLettersBits(_ s: JustValue) -> UInt32 {
    let u = justStringCellUnits(s.strPtr)
    var bits: UInt32 = 0
    for i in 0..<u.count { bits |= justRegExpFlagBit(u[i]) }
    return bits
}

/// Flag bits as read through Get(rx, "flags") (nil = exception).
nonisolated func justRegExpFlagBitsOf(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, pristine: Bool) -> UInt32? {
    if pristine { return justRegExpRecord(rx).pointee.flagBits }
    let t = justRegExpFlagsText(h, rx, pristine: false)
    if t.isException { return nil }
    let b = justRegExpFlagLettersBits(t)
    justFree(h, t)
    return b
}

@inline(__always) nonisolated func justRegExpIsFullUnicode(_ bits: UInt32) -> Bool {
    bits & (JustRegExpFlag.unicode | JustRegExpFlag.unicodeSets) != 0
}

/// The empty-match step of the global loops: Set(rx, "lastIndex", AdvanceStringIndex(S, ToLength(Get(rx,
/// "lastIndex")), fullUnicode), true). false = exception.
nonisolated func justRegExpAdvanceLastIndex(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, _ s: JustValue, unicode: Bool) -> Bool {
    guard let li = justRegExpGetLastIndex(h, rx) else { return false }
    let next = justAdvanceStringIndex(justStringCellUnits(s.strPtr), li, unicode: unicode)
    if next <= Int64(Int.max) { return justRegExpSetLastIndex(h, rx, Int(next)) }
    return justSet(h, rx, JA.lastIndex, justNumber(Double(next)), flags: JP.throwFlag) >= 0
}

/// ToString(Get(o, i)) (owned string or .exception).
@inline(__always) nonisolated func justGetIndexString(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    let v = justGetIndex(h, o, i)
    if v.isException || v.isString { return v }
    let s = justToString(h, v)
    justFree(h, v)
    return s
}

/// LengthOfArrayLike(o) (nil = exception).
nonisolated func justLengthOfArrayLike(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int64? {
    if o.pointee.classID == JustClass.array.rawValue { return Int64(o.pointee.u32) }
    let v = justGet(h, o, JA.length)
    if v.isException { return nil }
    let r = justToLength(h, v)
    justFree(h, v)
    return r
}

/// One run of `code` over `s` from `start` (no lastIndex, no legacy statics): the split fast path's matcher.
nonisolated func justRegExpRawExec(_ h: JustHeapPtr, _ code: UnsafeBufferPointer<UInt8>, _ units: JustCodeUnits, _ start: Int,
                                   _ caps: UnsafeMutablePointer<Int32>) -> RegExpExecStatus {
    if code.count <= regExpHeaderSize { return .noMatch }
    let state = justRegExpRealmState(h)
    let input: UnsafeRawPointer = units.latin1.map { UnsafeRawPointer($0) } ?? UnsafeRawPointer(units.utf16.unsafelyUnwrapped)
    if !state.pointee.scratch.inUse {
        return regExpExec(code: code, input: input, isLatin1: units.latin1 != nil, length: units.count, start: start,
                          scratch: &state.pointee.scratch, captures: caps)
    }
    var sc = RegExpScratch()
    let st = regExpExec(code: code, input: input, isLatin1: units.latin1 != nil, length: units.count, start: start,
                        scratch: &sc, captures: caps)
    sc.free()
    return st
}

/// The matcher's failure statuses as exceptions (RegExpBuiltinExec's mapping).
@inline(never) nonisolated func justRegExpStatusThrow(_ h: JustHeapPtr, _ st: RegExpExecStatus) -> JustValue {
    if st == .error { return justThrow(h, .rangeError, .outOfMemory) }
    return justThrowOutOfMemory(h)
}

/// The `this` check of the five methods: a borrowed object pointer, or nil with the TypeError pending.
@inline(__always) nonisolated func justRegExpSymbolThis(_ h: JustHeapPtr, _ this: UInt64, _ name: String) -> UnsafeMutablePointer<JustObject>? {
    let t = JustValue(bits: this)
    if t.isObj { return t.objPtr }
    _ = justThrow(h, .typeError, justJscRegExpSymbolThisText(name))
    return nil
}

// MARK: - @@match

/// RegExp.prototype[@@match](string).
nonisolated let justRegExpSymbolMatch: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rx = justRegExpSymbolThis(h, this, "match") else { return JustValue.exception.bits }
    let s = justToString(h, justArg(argv, argc, 0))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    return justRegExpMatchImpl(h, rx, s).bits
}

/// The body of @@match: `rx` an object, `s` a string (both borrowed). Owned result.
nonisolated func justRegExpMatchImpl(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, _ s: JustValue) -> JustValue {
    var pristine = justRegExpIsPristine(h, rx)
    guard let bits = justRegExpFlagBitsOf(h, rx, pristine: pristine) else { return .exception }
    if bits & JustRegExpFlag.global == 0 {
        if pristine { return justRegExpBuiltinExec(h, rx, s, array: true) }
        return justRegExpExec(h, rx, s, resultMsg: .regexpSymExecResult)
    }
    let unicode = justRegExpIsFullUnicode(bits)
    if !justRegExpSetLastIndex(h, rx, 0) { return .exception }
    pristine = pristine && justRegExpIsPristine(h, rx)
    let a = justNewArrayObject(h, capacity: 0)
    var n = 0
    if pristine {
        // One matcher for every match (RegExpGlobal.swift); `.fallback` continues below from lastIndex.
        // The result array owns these immutable strings. Reuse short recurring tokens
        // without interning them for the lifetime of the realm.
        var recent = JustValue.undefined
        var previous = JustValue.undefined
        let su = justStringCellUnits(s.strPtr)
        let r = justRegExpGlobalEach(h, rx, s, unicode: unicode) { caps, _ in
            let ms = Int(caps[0]), me = Int(caps[1]), length = me - ms
            let v: JustValue
            if recent.isString && justStringLength(recent) == length && justRegExpSameUnits(su, ms, justStringCellUnits(recent.strPtr)) {
                v = justDupped(recent)
            } else if length <= 16 && previous.isString && justStringLength(previous) == length
                        && justRegExpSameUnits(su, ms, justStringCellUnits(previous.strPtr)) {
                v = justDupped(previous)
                previous = recent
                recent = v
            } else {
                v = justSubstring(h, s, ms, me)
                previous = recent
                recent = v
            }
            _ = justArrayPush(h, a, v)
            n += 1
        }
        if r == .exception { justFree(h, .obj(a)); return .exception }
        if r == .done {
            if n == 0 { justFree(h, .obj(a)); return .null }
            return .obj(a)
        }
    }
    while true {
        if pristine {
            var ms = 0, me = 0
            let r = justRegExpBuiltinMatch(h, rx, s) { _, caps, _ in ms = Int(caps[0]); me = Int(caps[1]); return .trueValue }
            if r.isException { justFree(h, .obj(a)); return r }
            if r.isNull { break }
            _ = justArrayPush(h, a, justSubstring(h, s, ms, me))
            n += 1
            if me == ms && !justRegExpSetLastIndex(h, rx, Int(justAdvanceStringIndex(justStringCellUnits(s.strPtr), Int64(me), unicode: unicode))) {
                justFree(h, .obj(a)); return .exception
            }
            continue
        }
        let r = justRegExpExec(h, rx, s, resultMsg: .regexpSymExecResult)
        if r.isException { justFree(h, .obj(a)); return r }
        if r.isNull { break }
        let m = justGetIndexString(h, r.objPtr, 0)
        justFree(h, r)
        if m.isException { justFree(h, .obj(a)); return m }
        let empty = justStringLength(m) == 0
        _ = justArrayPush(h, a, m)
        n += 1
        if empty && !justRegExpAdvanceLastIndex(h, rx, s, unicode: unicode) { justFree(h, .obj(a)); return .exception }
    }
    if n == 0 { justFree(h, .obj(a)); return .null }
    return .obj(a)
}

// MARK: - @@search

/// RegExp.prototype[@@search](string).
nonisolated let justRegExpSymbolSearch: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rx = justRegExpSymbolThis(h, this, "search") else { return JustValue.exception.bits }
    let s = justToString(h, justArg(argv, argc, 0))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    return justRegExpSearchImpl(h, rx, s).bits
}

nonisolated func justRegExpSearchImpl(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, _ s: JustValue) -> JustValue {
    if justRegExpIsPristine(h, rx) {
        // lastIndex is a number: save it, match from 0 (only g/y read it), put the saved value back.
        let slot = justRegExpLastIndexSlot(rx, writable: true)!
        let prev = slot.pointee
        let rec = justRegExpRecord(rx)
        var idx = -1
        let r: JustValue
        if rec.pointee.flagBits & (JustRegExpFlag.global | JustRegExpFlag.sticky) != 0 {
            slot.pointee = .int(0)
            r = justRegExpBuiltinMatch(h, rx, s) { _, caps, _ in idx = Int(caps[0]); return .trueValue }
            if let p = justRegExpLastIndexSlot(rx, writable: true) { justStore(p, prev, h) } else { justFree(h, prev) }
        } else {
            r = justRegExpBuiltinMatch(h, rx, s) { _, caps, _ in idx = Int(caps[0]); return .trueValue }
        }
        if r.isException { return r }
        return .int(Int32(idx))
    }
    let prev = justGet(h, rx, JA.lastIndex)
    if prev.isException { return prev }
    defer { justFree(h, prev) }
    if !justSameValue(prev, .int(0)) {
        if justSet(h, rx, JA.lastIndex, .int(0), flags: JP.throwFlag) < 0 { return .exception }
    }
    let r = justRegExpExec(h, rx, s, resultMsg: .regexpExecResult)
    if r.isException { return r }
    let cur = justGet(h, rx, JA.lastIndex)
    if cur.isException { justFree(h, r); return cur }
    let same = justSameValue(cur, prev)
    justFree(h, cur)
    if !same && justSet(h, rx, JA.lastIndex, justDupped(prev), flags: JP.throwFlag) < 0 { justFree(h, r); return .exception }
    if r.isNull { return .int(-1) }
    let i = justGet(h, r.objPtr, JA.index)
    justFree(h, r)
    return i
}

// MARK: - @@replace

/// RegExp.prototype[@@replace](string, replaceValue).
nonisolated let justRegExpSymbolReplace: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rx = justRegExpSymbolThis(h, this, "replace") else { return JustValue.exception.bits }
    let s = justToString(h, justArg(argv, argc, 0))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    return justRegExpReplaceImpl(h, rx, s, justArg(argv, argc, 1)).bits
}

/// The body of @@replace: `rx` object, `s` string, `rv` the replace value (all borrowed). Owned result.
nonisolated func justRegExpReplaceImpl(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, _ s: JustValue, _ rv: JustValue) -> JustValue {
    let functional = justIsCallable(h, rv)
    var tmpl = JustValue.undefined
    if !functional {
        tmpl = justToString(h, rv)
        if tmpl.isException { return tmpl }
    }
    defer { justFree(h, tmpl) }
    var pristine = justRegExpIsPristine(h, rx)
    guard let bits = justRegExpFlagBitsOf(h, rx, pristine: pristine) else { return .exception }
    let global = bits & JustRegExpFlag.global != 0
    let unicode = justRegExpIsFullUnicode(bits)
    if global && !justRegExpSetLastIndex(h, rx, 0) { return .exception }
    pristine = pristine && !functional && justRegExpIsPristine(h, rx)
    if pristine { return justRegExpReplaceFast(h, rx, s, tmpl, global: global, unicode: unicode) }

    // 1. collect the results (a private array: nothing else sees it)
    let results = justNewArrayObject(h, capacity: 0)
    defer { justFree(h, .obj(results)) }
    while true {
        let r = justRegExpExec(h, rx, s, resultMsg: .regexpExecResult)
        if r.isException { return r }
        if r.isNull { break }
        justDup(r)
        _ = justArrayPush(h, results, r)
        if !global { justFree(h, r); break }
        let m = justGetIndexString(h, r.objPtr, 0)
        justFree(h, r)
        if m.isException { return m }
        let empty = justStringLength(m) == 0
        justFree(h, m)
        if empty && !justRegExpAdvanceLastIndex(h, rx, s, unicode: unicode) { return .exception }
    }
    // 2. build the result
    let su = justStringCellUnits(s.strPtr)
    let lengthS = su.count
    var b = JustStringBuilder(h, capacity: lengthS)
    var next = 0
    let count = Int(results.pointee.u32)
    for k in 0..<count {
        let res = justGetIndex(h, results, UInt32(k))
        defer { justFree(h, res) }
        let ro = res.objPtr
        guard let len = justLengthOfArrayLike(h, ro) else { b.discard(); return .exception }
        let nCaptures = max(len - 1, 0)
        if nCaptures >= 0xFFFF_FFFF { b.discard(); return justThrow(h, .rangeError, .outOfMemory) }
        let matched = justGetIndexString(h, ro, 0)
        if matched.isException { b.discard(); return matched }
        defer { justFree(h, matched) }
        let pv = justGet(h, ro, JA.index)
        if pv.isException { b.discard(); return pv }
        let pd = justToIntegerOrInfinity(h, pv)
        justFree(h, pv)
        guard let pdd = pd else { b.discard(); return .exception }
        let position = pdd <= 0 ? 0 : (pdd >= Double(lengthS) ? lengthS : Int(pdd))
        // captures (owned values in a private array: undefined or strings)
        let caps = justNewArrayObject(h, capacity: Int(min(nCaptures, 64)))
        defer { justFree(h, .obj(caps)) }
        var n: Int64 = 1
        while n <= nCaptures {
            var c = justGetIndex(h, ro, UInt32(n))
            if c.isException { b.discard(); return c }
            if !c.isUndefined && !c.isString {
                let cs = justToString(h, c); justFree(h, c)
                if cs.isException { b.discard(); return cs }
                c = cs
            }
            _ = justArrayPush(h, caps, c)
            n += 1
        }
        var named = justGet(h, ro, JA.groups)
        if named.isException { b.discard(); return named }
        defer { justFree(h, named) }
        let mu = justStringCellUnits(matched.strPtr)
        var replacement = JustValue.undefined
        defer { justFree(h, replacement) }
        if functional {
            let argn = Int(nCaptures) + 3 + (named.isUndefined ? 0 : 1)
            let r = withUnsafeTemporaryAllocation(of: JustValue.self, capacity: argn) { buf -> JustValue in
                let a = buf.baseAddress!
                a[0] = matched
                for i in 0..<Int(nCaptures) { a[1 + i] = (caps.pointee.u32 > UInt32(i)) ? justElemPeek(h, caps, i) : .undefined }
                a[Int(nCaptures) + 1] = .int(Int32(position))
                a[Int(nCaptures) + 2] = s
                if !named.isUndefined { a[Int(nCaptures) + 3] = named }
                return justCall(h, rv, .undefined, a, argn)
            }
            if r.isException { b.discard(); return r }
            replacement = justToString(h, r)
            justFree(h, r)
            if replacement.isException { b.discard(); return .exception }
            if position >= next {
                justAppendUnits(&b, su, next, position)
                b.append(string: replacement)
                next = position + mu.count
            }
            continue
        }
        if !named.isUndefined {
            if !named.isObj {
                let o = named.isUndefinedOrNull ? justThrowNotAnObject(h, named) : justToObject(h, named)
                if o.isException { b.discard(); return o }
                justFree(h, named); named = o
            }
        }
        var rb = JustStringBuilder(h, capacity: 16)
        let namedObj = named
        let ok = justGetSubstitution(&rb, template: justStringCellUnits(tmpl.strPtr), matched: mu, 0, mu.count,
                                     str: su, position: position, m: Int(nCaptures),
                                     capture: { i, bb in
                                         let v = justElemPeek(h, caps, i - 1)
                                         if v.isString { bb.append(string: v) }
                                     },
                                     named: namedObj.isUndefined ? nil : { st, en, bb in
                                         justAppendNamedCapture(h, namedObj.objPtr, justStringCellUnits(tmpl.strPtr), st, en, &bb)
                                     })
        if !ok { rb.discard(); b.discard(); return .exception }
        replacement = rb.finish()
        if replacement.isException { b.discard(); return .exception }
        if position >= next {
            justAppendUnits(&b, su, next, position)
            b.append(string: replacement)
            next = position + mu.count
        }
    }
    if next < lengthS { justAppendUnits(&b, su, next, lengthS) }
    return b.finish()
}

/// Element `i` of a private dense array built by push (borrowed).
@inline(__always) nonisolated func justElemPeek(_ h: JustHeapPtr, _ a: UnsafeMutablePointer<JustObject>, _ i: Int) -> JustValue {
    let v = justGetIndex(h, a, UInt32(i))
    justFree(h, v)                         // the array keeps its reference
    return v
}

/// "$<name>" over a namedCaptures object: ToString(Get(groups, name)) appended ("" when undefined). false = exception.
nonisolated func justAppendNamedCapture(_ h: JustHeapPtr, _ groups: UnsafeMutablePointer<JustObject>, _ t: JustCodeUnits,
                                        _ st: Int, _ en: Int, _ b: inout JustStringBuilder) -> Bool {
    let atom: JustAtom
    if let l = t.latin1 { atom = justAtomFromLatin1(h, UnsafeBufferPointer(start: l + st, count: en - st)) }
    else { atom = justAtomFromUTF16(h, UnsafeBufferPointer(start: t.utf16.unsafelyUnwrapped + st, count: en - st)) }
    let v = justGet(h, groups, atom)
    if v.isException { return false }
    if v.isUndefined { return true }
    let s = justToString(h, v)
    justFree(h, v)
    if s.isException { return false }
    b.append(string: s)
    justFree(h, s)
    return true
}

/// @@replace on a pristine RegExp with a string replacement: one pass, matches read from the capture pairs.
nonisolated func justRegExpReplaceFast(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, _ s: JustValue, _ tmpl: JustValue,
                                       global: Bool, unicode: Bool) -> JustValue {
    let su = justStringCellUnits(s.strPtr)
    let tu = justStringCellUnits(tmpl.strPtr)
    let plain = justTemplateIsPlain(tu)
    var b = JustStringBuilder(h, capacity: su.count)
    var next = 0
    var failed = false
    if global {
        // One matcher for every match (RegExpGlobal.swift); `.fallback` continues below from lastIndex.
        let r = justRegExpGlobalEach(h, rx, s, unicode: unicode) { caps, nCap in
            let ms = Int(caps[0]), me = Int(caps[1])
            justAppendUnits(&b, su, next, ms)
            if plain { b.append(tu) }
            else { justRegExpAppendSubstitution(h, rx, &b, su, tu, caps, nCap) }
            next = me
        }
        if r == .exception { b.discard(); return .exception }
        if r == .done {
            justAppendUnits(&b, su, next, su.count)
            return b.finish()
        }
    }
    while true {
        var ms = 0, me = 0
        let r = justRegExpBuiltinMatch(h, rx, s) { rec, caps, nCap in
            ms = Int(caps[0]); me = Int(caps[1])
            justAppendUnits(&b, su, next, ms)
            if plain { b.append(tu) }
            else {
                let code = justRegExpCode(rec)
                let hasNames = code.count > 1 && code[1] & 1 != 0
                _ = justGetSubstitution(&b, template: tu, matched: su, ms, me - ms, str: su, position: ms, m: nCap - 1,
                    capture: { i, bb in
                        let cs = Int(caps[2 * i]), ce = Int(caps[2 * i + 1])
                        if cs >= 0 && ce >= 0 { justAppendUnits(&bb, su, cs, ce) }
                    },
                    named: hasNames ? { st, en, bb in
                        justAppendGroupByName(h, code, caps, su, tu, st, en, &bb); return true
                    } : nil)
            }
            next = me
            return .trueValue
        }
        if r.isException { failed = true; break }
        if r.isNull || !global { break }
        if me == ms && !justRegExpSetLastIndex(h, rx, Int(justAdvanceStringIndex(su, Int64(me), unicode: unicode))) { failed = true; break }
    }
    if failed { b.discard(); return .exception }
    justAppendUnits(&b, su, next, su.count)
    return b.finish()
}

/// Units su[at ..< at + t.count] equal t's units (same width only; a mixed pair compares false: just no reuse).
@inline(__always) nonisolated func justRegExpSameUnits(_ su: JustCodeUnits, _ at: Int, _ t: JustCodeUnits) -> Bool {
    if let a = su.latin1, let b = t.latin1 { return memcmp(a + at, b, t.count) == 0 }
    if let a = su.utf16, let b = t.utf16 { return memcmp(a + at, b, t.count * 2) == 0 }
    return false
}

/// GetSubstitution for one match of `rx` read from its capture pairs (the non-plain template arm of the fast replace).
nonisolated func justRegExpAppendSubstitution(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, _ b: inout JustStringBuilder,
                                              _ su: JustCodeUnits, _ tu: JustCodeUnits, _ caps: UnsafeMutablePointer<Int32>, _ nCap: Int) {
    let ms = Int(caps[0]), me = Int(caps[1])
    let code = justRegExpCode(justRegExpRecord(rx))
    let hasNames = code.count > 1 && code[1] & 1 != 0
    _ = justGetSubstitution(&b, template: tu, matched: su, ms, me - ms, str: su, position: ms, m: nCap - 1,
        capture: { i, bb in
            let cs = Int(caps[2 * i]), ce = Int(caps[2 * i + 1])
            if cs >= 0 && ce >= 0 { justAppendUnits(&bb, su, cs, ce) }
        },
        named: hasNames ? { st, en, bb in
            justAppendGroupByName(h, code, caps, su, tu, st, en, &bb); return true
        } : nil)
}

/// "$<name>" against the compiled group names: the participating group of that name ("" when none / no such name).
nonisolated func justAppendGroupByName(_ h: JustHeapPtr, _ code: UnsafeBufferPointer<UInt8>, _ caps: UnsafeMutablePointer<Int32>,
                                       _ su: JustCodeUnits, _ t: JustCodeUnits, _ st: Int, _ en: Int, _ b: inout JustStringBuilder) {
    let want: JustAtom
    if let l = t.latin1 { want = justAtomFromLatin1(h, UnsafeBufferPointer(start: l + st, count: en - st)) }
    else { want = justAtomFromUTF16(h, UnsafeBufferPointer(start: t.utf16.unsafelyUnwrapped + st, count: en - st)) }
    var hit = -1
    justRegExpForEachGroupName(code) { i, name in
        if hit >= 0 { return }
        if justAtomFromUTF8(h, name) == want && caps[2 * i] >= 0 && caps[2 * i + 1] >= 0 { hit = i }
    }
    if hit >= 0 { justAppendUnits(&b, su, Int(caps[2 * hit]), Int(caps[2 * hit + 1])) }
}

// MARK: - @@split

/// RegExp.prototype[@@split](string, limit).
nonisolated let justRegExpSymbolSplit: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rx = justRegExpSymbolThis(h, this, "split") else { return JustValue.exception.bits }
    let s = justToString(h, justArg(argv, argc, 0))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    return justRegExpSplitImpl(h, rx, s, justArg(argv, argc, 1)).bits
}

/// ToUint32(limit), undefined = 2^32 - 1 (nil = exception).
@inline(__always) nonisolated func justSplitLimit(_ h: JustHeapPtr, _ limit: JustValue) -> UInt32? {
    if limit.isUndefined { return UInt32.max }
    return justToUint32(h, limit)
}

nonisolated func justRegExpSplitImpl(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, _ s: JustValue, _ limit: JustValue) -> JustValue {
    let c = justRegExpSpeciesConstructor(h, rx)
    if c.isException { return c }
    defer { justFree(h, c) }
    let isDefault = c.bits == justIntrinsic(h, .regexpCtor).bits
    // Default species, pristine receiver, a limit whose conversion runs no code: match on rx's own program.
    if isDefault && (limit.isUndefined || limit.isNumber) && justRegExpIsPristine(h, rx) {
        guard let lim = justSplitLimit(h, limit) else { return .exception }
        let rec = justRegExpRecord(rx)
        return justRegExpSplitFast(h, rec, s, lim, unicode: justRegExpIsFullUnicode(rec.pointee.flagBits))
    }
    let flags = justRegExpFlagsText(h, rx, pristine: false)
    if flags.isException { return flags }
    let fb = justRegExpFlagLettersBits(flags)
    let unicode = justRegExpIsFullUnicode(fb)
    var newFlags = flags
    if fb & JustRegExpFlag.sticky == 0 {
        var nb = JustStringBuilder(h, capacity: justStringLength(flags) + 1)
        nb.append(string: flags); nb.append(unit: 0x79)
        newFlags = nb.finish()
        justFree(h, flags)
        if newFlags.isException { return newFlags }
    }
    let splitterV = justConstruct2(h, c, .obj(rx), newFlags)
    justFree(h, newFlags)
    if splitterV.isException { return splitterV }
    defer { justFree(h, splitterV) }
    let splitter = splitterV.objPtr
    guard let lim = justSplitLimit(h, limit) else { return .exception }
    // %RegExp% made the splitter: nobody else holds it, so its lastIndex is private.
    if isDefault && justRegExpIsPristine(h, splitter) {
        return justRegExpSplitFast(h, justRegExpRecord(splitter), s, lim, unicode: unicode)
    }
    let a = justNewArrayObject(h, capacity: 0)
    if lim == 0 { return .obj(a) }
    let su = justStringCellUnits(s.strPtr)
    let size = su.count
    if size == 0 {
        let z = justRegExpExec(h, splitter, s, resultMsg: .regexpSymExecResult)
        if z.isException { justFree(h, .obj(a)); return z }
        if !z.isNull { justFree(h, z); return .obj(a) }
        _ = justArrayPush(h, a, justDupped(s))
        return .obj(a)
    }
    var lengthA: UInt32 = 0
    var p = 0, q = 0
    while q < size {
        if !justRegExpSetLastIndex(h, splitter, q) { justFree(h, .obj(a)); return .exception }
        let z = justRegExpExec(h, splitter, s, resultMsg: .regexpSymExecResult)
        if z.isException { justFree(h, .obj(a)); return z }
        if z.isNull { q = Int(justAdvanceStringIndex(justStringCellUnits(s.strPtr), Int64(q), unicode: unicode)); continue }
        defer { justFree(h, z) }
        guard let eRaw = justRegExpGetLastIndex(h, splitter) else { justFree(h, .obj(a)); return .exception }
        let e = Int(min(eRaw, Int64(size)))
        if e == p { q = Int(justAdvanceStringIndex(justStringCellUnits(s.strPtr), Int64(q), unicode: unicode)); continue }
        _ = justArrayPush(h, a, justSubstring(h, s, p, q))
        lengthA += 1
        if lengthA == lim { return .obj(a) }
        p = e
        guard let zl = justLengthOfArrayLike(h, z.objPtr) else { justFree(h, .obj(a)); return .exception }
        let nCaps = max(zl - 1, 0)
        var i: Int64 = 1
        while i <= nCaps {
            let v = justGetIndex(h, z.objPtr, UInt32(truncatingIfNeeded: i))
            if v.isException { justFree(h, .obj(a)); return v }
            _ = justArrayPush(h, a, v)
            lengthA += 1
            if lengthA == lim { return .obj(a) }
            i += 1
        }
        q = p
    }
    _ = justArrayPush(h, a, justSubstring(h, s, p, size))
    return .obj(a)
}

/// Construct(c, «a0, a1») (borrowed args, owned result).
nonisolated func justConstruct2(_ h: JustHeapPtr, _ c: JustValue, _ a0: JustValue, _ a1: JustValue) -> JustValue {
    var args = (a0, a1)
    return withUnsafeBytes(of: &args) { justConstruct(h, c, newTarget: c, $0.baseAddress!.assumingMemoryBound(to: JustValue.self), 2) }
}

/// @@split's loop on a compiled program, with the spec splitter's results (see the header): a non-sticky program
/// searches from q (the leftmost position the sticky attempts would reach), a sticky one is tried at q and q
/// advances on failure. Legacy statics recorded per successful match at q' < size.
nonisolated func justRegExpSplitFast(_ h: JustHeapPtr, _ rec: UnsafeMutablePointer<JustRegExpRecord>, _ s: JustValue, _ lim: UInt32,
                                     unicode: Bool) -> JustValue {
    let a = justNewArrayObject(h, capacity: 0)
    if lim == 0 { return .obj(a) }
    let code = justRegExpCode(rec)
    let su = justStringCellUnits(s.strPtr)
    let size = su.count
    let sticky = rec.pointee.flagBits & JustRegExpFlag.sticky != 0
    let nCap = max(1, regExpCaptureCount(code))
    let state = justRegExpRealmState(h)
    return withUnsafeTemporaryAllocation(of: Int32.self, capacity: nCap * 2) { buf -> JustValue in
        let caps = buf.baseAddress!
        if size == 0 {
            let st = justRegExpRawExec(h, code, su, 0, caps)
            if st == .match {
                if !sticky || caps[0] == 0 { justRegExpRecordLegacy(h, state, s, caps, nCap); return .obj(a) }
            } else if st != .noMatch { justFree(h, .obj(a)); return justRegExpStatusThrow(h, st) }
            _ = justArrayPush(h, a, justDupped(s))
            return .obj(a)
        }
        var p = 0, at = 0
        var lengthA: UInt32 = 0
        let input = su.latin1.map { UnsafeRawPointer($0) } ?? UnsafeRawPointer(su.utf16.unsafelyUnwrapped)
        var temporary = RegExpScratch()
        defer { temporary.free() }
        let st = withUnsafeMutablePointer(to: &temporary) { tmp in
            let scratch = state.pointee.scratch.inUse ? tmp
                : (UnsafeMutableRawPointer(state) + MemoryLayout<JustRegExpRealmState>.offset(of: \.scratch)!)
                    .assumingMemoryBound(to: RegExpScratch.self)
            return regExpExecLoop(code: code, input: input, isLatin1: su.latin1 != nil, length: size, start: 0, prefilter: rec.pointee.prefilter,
                                  scratch: scratch, captures: caps, at: &at, split: true) { c in
                let m = Int(c[0]), e = min(Int(c[1]), size)
                if m >= size { return -1 }
                justRegExpRecordLegacy(h, state, s, c, nCap)
                if e == p { return Int(justAdvanceStringIndex(su, Int64(m), unicode: unicode)) }
                _ = justArrayPush(h, a, justSubstring(h, s, p, m))
                lengthA += 1
                if lengthA == lim { return -1 }
                p = e
                for i in 1..<nCap {
                    let cs = Int(c[2 * i]), ce = Int(c[2 * i + 1])
                    _ = justArrayPush(h, a, cs < 0 || ce < 0 ? .undefined : justSubstring(h, s, cs, ce))
                    lengthA += 1
                    if lengthA == lim { return -1 }
                }
                return p
            }
        }
        if st != .match && st != .noMatch { justFree(h, .obj(a)); return justRegExpStatusThrow(h, st) }
        if lengthA == lim { return .obj(a) }
        _ = justArrayPush(h, a, justSubstring(h, s, p, size))
        return .obj(a)
    }
}

// MARK: - @@matchAll + %RegExpStringIteratorPrototype%

/// RegExp.prototype[@@matchAll](string).
nonisolated let justRegExpSymbolMatchAll: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rx = justRegExpSymbolThis(h, this, "matchAll") else { return JustValue.exception.bits }
    let s = justToString(h, justArg(argv, argc, 0))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    return justRegExpMatchAllImpl(h, rx, s).bits
}

nonisolated func justRegExpMatchAllImpl(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, _ s: JustValue) -> JustValue {
    let c = justRegExpSpeciesConstructor(h, rx)
    if c.isException { return c }
    defer { justFree(h, c) }
    let flags = justRegExpFlagsText(h, rx, pristine: justRegExpIsPristine(h, rx))
    if flags.isException { return flags }
    let bits = justRegExpFlagLettersBits(flags)
    let matcher = justConstruct2(h, c, .obj(rx), flags)
    justFree(h, flags)
    if matcher.isException { return matcher }
    guard let li = justRegExpGetLastIndex(h, rx) else { justFree(h, matcher); return .exception }
    let ok = li <= Int64(Int.max) ? justRegExpSetLastIndex(h, matcher.objPtr, Int(li))
                                  : justSet(h, matcher.objPtr, JA.lastIndex, justNumber(Double(li)), flags: JP.throwFlag) >= 0
    if !ok { justFree(h, matcher); return .exception }
    return justNewRegExpIterator(h, proto: justIntrinsicObject(h, .regexpStringIteratorProto), regexp: matcher,
                                 string: justDupped(s), global: bits & JustRegExpFlag.global != 0,
                                 unicode: justRegExpIsFullUnicode(bits))
}

/// %RegExpStringIteratorPrototype%.next() (ES 22.2.9.2.1).
nonisolated let justRegExpStringIteratorNext: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    guard t.isObj else { return justThrow(h, .typeError, .regexpStringIterNotObject).bits }
    guard t.objPtr.pointee.classID == JustClass.regexpStringIterator.rawValue else {
        return justThrow(h, .typeError, .regexpStringIterThis).bits
    }
    let rec = justRegExpIterRecord(t.objPtr)
    if rec.pointee.flags & 4 != 0 { return justIterResult(h, .undefined, done: true).bits }
    let r = justDupped(rec.pointee.regexp), s = justDupped(rec.pointee.string)
    let global = rec.pointee.flags & 1 != 0, unicode = rec.pointee.flags & 2 != 0
    defer { justFree(h, r); justFree(h, s) }
    let m = justRegExpExec(h, r.objPtr, s, resultMsg: .regexpSymExecResult)
    if m.isException { return m.bits }
    if m.isNull {
        justRegExpIterRecord(t.objPtr).pointee.flags |= 4
        return justIterResult(h, .undefined, done: true).bits
    }
    if global {
        let ms = justGetIndexString(h, m.objPtr, 0)
        if ms.isException { justFree(h, m); return ms.bits }
        let empty = justStringLength(ms) == 0
        justFree(h, ms)
        if empty && !justRegExpAdvanceLastIndex(h, r.objPtr, s, unicode: unicode) { justFree(h, m); return JustValue.exception.bits }
    } else {
        justRegExpIterRecord(t.objPtr).pointee.flags |= 4
    }
    return justIterResult(h, m, done: false).bits
}

nonisolated let justRegExpStringIteratorFamily = JustFamily(
    protoSlot: .regexpStringIteratorProto, ctorSlot: nil, protoProto: .iteratorProto, ctorProto: .functionProto,
    instanceClass: .regexpStringIterator, ctor: nil, globalName: nil, statics: [],
    protoMembers: [.method(.name("next"), len: 0, justRegExpStringIteratorNext),
                   .constant(.atom(JA.symToStringTag), .string("RegExp String Iterator"), attrs: [.c])], species: false)
