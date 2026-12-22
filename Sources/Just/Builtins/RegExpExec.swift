// RegExpExec.swift — BLT-30: RegExpBuiltinExec (ES 22.2.7.2) over regExpExec (MISC-04), the match array
// (index, input, groups, indices for /d), RegExp.prototype.exec / test, RegExpExec (user `exec`, 22.2.7.1), and
// the lastIndex access every caller (BLT-31 too) goes through.
//
// Fast paths: lastIndex is an own data property (slot found by the shape; RegExpAlloc defines it first) read and
// written in place when it holds an int / is writable; `test` and RegExpExec with the original `exec` skip the
// Get+Call and (for test) never build the match array; the matcher scratch is the realm's (no malloc per exec once
// warm); capture pairs live in a stack buffer. Legacy statics are recorded on every successful match (jsc does so for
// subclass instances too: probe `class R extends RegExp{}; new R('a').exec('a'); RegExp.lastMatch` = "a").

import Foundation

// MARK: - lastIndex

/// The own data slot of `lastIndex` (nil when it is not a plain own data property).
@inline(__always) nonisolated func justRegExpLastIndexSlot(_ o: UnsafeMutablePointer<JustObject>, writable: Bool)
    -> UnsafeMutablePointer<JustValue>? {
    let s = o.pointee.shape
    let i = justShapeFind(s, JA.lastIndex)
    if i < 0 { return nil }
    let f = UInt32(justShapePropFlags(s, i))
    if f & JP.kindMask != JP.kindData || (writable && f & JP.writable == 0) { return nil }
    return justSlot(o, Int(i))
}

/// ToLength(Get(R, "lastIndex")); nil = exception.
nonisolated func justRegExpGetLastIndex(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int64? {
    var v: JustValue
    if let p = justRegExpLastIndexSlot(o, writable: false) {
        v = p.pointee
        if v.isInt { return v.int32 > 0 ? Int64(v.int32) : 0 }
        justDup(v)
    } else {
        v = justGet(h, o, JA.lastIndex)
        if v.isException { return nil }
    }
    let r = justToLength(h, v)
    justFree(h, v)
    return r
}

/// Set(R, "lastIndex", n, true); false = exception (a read-only lastIndex: "Attempted to assign to readonly property.").
nonisolated func justRegExpSetLastIndex(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ n: Int) -> Bool {
    let v: JustValue = n <= Int(Int32.max) ? .int(Int32(n)) : justNumber(Double(n))
    if let p = justRegExpLastIndexSlot(o, writable: true) { justStore(p, v, h); return true }
    return justSet(h, o, JA.lastIndex, v, flags: JP.throwFlag) >= 0
}

// MARK: - Group names (stored after the program, NUL-terminated UTF-8, one per capture incl. group 0)

/// Calls `body(i, name)` for every named capture i (1-based), in capture order.
@inline(__always) nonisolated func justRegExpForEachGroupName(_ code: UnsafeBufferPointer<UInt8>,
                                                             _ body: (Int, UnsafeBufferPointer<UInt8>) -> Void) {
    guard code.count > regExpHeaderSize, code[1] & 1 != 0 /* .named (bit 8) */ else { return }
    let n = Int(code[2])
    var off = regExpHeaderSize + (Int(code[3]) | Int(code[4]) << 8)
    var i = 0
    while i < n && off < code.count {
        let start = off
        while off < code.count && code[off] != 0 { off += 1 }
        if off > start && i > 0 { body(i, UnsafeBufferPointer(rebasing: code[start..<off])) }
        off += 1; i += 1
    }
}

// MARK: - RegExpBuiltinExec

/// The compiled program of `rec` (empty when there is none).
@inline(__always) nonisolated func justRegExpCode(_ rec: UnsafeMutablePointer<JustRegExpRecord>) -> UnsafeBufferPointer<UInt8> {
    guard let c = rec.pointee.compiled else { return UnsafeBufferPointer(start: nil, count: 0) }
    return UnsafeBufferPointer(start: c.assumingMemoryBound(to: UInt8.self), count: Int(rec.pointee.compiledBytes))
}

/// RegExpBuiltinExec(R, S): `o` a RegExp, `s` a string (both borrowed). `array` false (test) returns true instead of
/// the match array. Owned result: array / true / null, or .exception.
nonisolated func justRegExpBuiltinExec(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ s: JustValue, array: Bool) -> JustValue {
    justRegExpBuiltinMatch(h, o, s) { rec, caps, nCap in
        array ? justRegExpMatchArray(h, rec, s, caps, nCap, index: Int(caps[0])) : .trueValue
    }
}

/// RegExpBuiltinExec up to the match array (BLT-31's fast paths read the capture pairs directly): lastIndex read and
/// written, legacy statics recorded, then `onMatch(record, caps, nCap)` with the (start, end) pairs (valid during the
/// call only; -1 = did not participate). Returns onMatch's result, .null for no match, or .exception.
@inline(__always) nonisolated func justRegExpBuiltinMatch(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ s: JustValue,
    _ onMatch: (UnsafeMutablePointer<JustRegExpRecord>, UnsafeMutablePointer<Int32>, Int) -> JustValue) -> JustValue {
    guard let li = justRegExpGetLastIndex(h, o) else { return .exception }
    let rec = justRegExpRecord(o)                       // after ToLength: a valueOf may have recompiled R
    let bits = rec.pointee.flagBits
    let gy = bits & (JustRegExpFlag.global | JustRegExpFlag.sticky) != 0
    let units = justStringCellUnits(s.strPtr)
    let length = units.count
    var start = gy ? Int(li) : 0
    // u / v and a lastIndex inside a surrogate pair: jsc tries that position, but a match there may not consume the
    // trail half (/(?:)/gu at 1 of "\u{1F600}" matches at 1, /./gu there is null); see `retry` below.
    var midPair = false
    if bits & (JustRegExpFlag.unicode | JustRegExpFlag.unicodeSets) != 0, let w = units.utf16, start > 0, start < length,
       w[start] & 0xFC00 == 0xDC00, w[start - 1] & 0xFC00 == 0xD800 { midPair = true }
    if start > length {
        if gy && !justRegExpSetLastIndex(h, o, 0) { return .exception }
        return .null
    }
    let code = justRegExpCode(rec)
    let nCap = max(1, regExpCaptureCount(code))
    func match(_ caps: UnsafeMutablePointer<Int32>) -> JustValue {
        let state = justRegExpRealmState(h)
        let input: UnsafeRawPointer = units.latin1.map { UnsafeRawPointer($0) } ?? UnsafeRawPointer(units.utf16.unsafelyUnwrapped)
        var st: RegExpExecStatus = .noMatch
        while true {
            if code.count <= regExpHeaderSize { st = .noMatch }
            else if !state.pointee.scratch.inUse {
                st = regExpExec(code: code, input: input, isLatin1: units.latin1 != nil, length: length, start: start, prefilter: rec.pointee.prefilter,
                                scratch: &state.pointee.scratch, captures: caps)
            } else {
                var sc = RegExpScratch()
                st = regExpExec(code: code, input: input, isLatin1: units.latin1 != nil, length: length, start: start, prefilter: rec.pointee.prefilter,
                                scratch: &sc, captures: caps)
                sc.free()
            }
            if midPair && st == .match && Int(caps[0]) == start && caps[1] > caps[0] {
                midPair = false
                if bits & JustRegExpFlag.sticky != 0 { st = .noMatch; break }
                start += 1
                continue
            }
            break
        }
        switch st {
        case .match: break
        case .noMatch:
            if gy && !justRegExpSetLastIndex(h, o, 0) { return .exception }
            return .null
        case .error: return justThrow(h, .rangeError, .outOfMemory)     // step limit (D76): catchable
        case .outOfMemory: return justThrowOutOfMemory(h)
        }
        let mEnd = Int(caps[1])
        if gy && !justRegExpSetLastIndex(h, o, mEnd) { return .exception }
        justRegExpRecordLegacy(h, state, s, caps, nCap)
        return onMatch(rec, caps, nCap)
    }
    if nCap == 1 {
        var pair = (Int32(0), Int32(0))
        return withUnsafeMutableBytes(of: &pair) { match($0.bindMemory(to: Int32.self).baseAddress!) }
    }
    return withUnsafeTemporaryAllocation(of: Int32.self, capacity: nCap * 2) { match($0.baseAddress!) }
}

/// The match array (ES 22.2.7.2 steps 20-35): elements, then index, input, groups, indices. Owned.
nonisolated func justRegExpMatchArray(_ h: JustHeapPtr, _ rec: UnsafeMutablePointer<JustRegExpRecord>, _ s: JustValue,
                                      _ caps: UnsafeMutablePointer<Int32>, _ n: Int, index: Int) -> JustValue {
    let state = justRegExpRealmState(h)
    let shape: UnsafeMutablePointer<JustShape>
    if let cached = state.pointee.matchShape {
        shape = cached
    } else {
        let indexShape = justShapeChild(h, h.pointee.realm.pointee.arrayShape, JA.index)
        let inputShape = justShapeChild(h, indexShape, JA.input)
        shape = justShapeChild(h, inputShape, JA.groups)
        state.pointee.matchShape = shape
    }
    let ao = justNewObjectOnShape(h, shape, classID: JustClass.array.rawValue)
    let slots = justSlot(ao, 0)
    slots[0] = .int(Int32(index))
    slots[1] = justDupped(s)
    slots[2] = .undefined
    justFillDenseElements(h, ao, n) { elements in
        for i in 0..<n {
            let cs = Int(caps[2 * i]), ce = Int(caps[2 * i + 1])
            elements[i] = cs < 0 || ce < 0 ? .undefined : justSubstring(h, s, cs, ce)
        }
        return JustElemKind.values
    }
    let code = justRegExpCode(rec)
    if code.count > 1 && code[1] & 1 != 0 {
        let g = justNewObject(h, proto: nil)
        justRegExpForEachGroupName(code, { i, name in
            let atom = justAtomFromUTF8(h, name)
            let matched = caps[2 * i] >= 0 && caps[2 * i + 1] >= 0
            if justShapeFind(g.pointee.shape, atom) >= 0 && !matched { return }       // duplicate name: keep the participant
            let el = justGetIndex(h, ao, UInt32(i))
            _ = justDefineValue(h, g, atom, el, flags: JP.cwe)
        })
        slots[2] = .obj(g)
    }
    if rec.pointee.flagBits & JustRegExpFlag.hasIndices != 0 {
        _ = justDefineValue(h, ao, JA.indices, justRegExpIndicesArray(h, code, caps, n), flags: JP.cwe)
    }
    return .obj(ao)
}

/// MakeMatchIndicesIndexPairArray: [[s, e] | undefined ...] plus `groups` (pair arrays shared with the elements).
nonisolated func justRegExpIndicesArray(_ h: JustHeapPtr, _ code: UnsafeBufferPointer<UInt8>,
                                        _ caps: UnsafeMutablePointer<Int32>, _ n: Int) -> JustValue {
    let a = withUnsafeTemporaryAllocation(of: JustValue.self, capacity: n) { vb -> JustValue in
        let v = vb.baseAddress!
        for i in 0..<n {
            let cs = caps[2 * i], ce = caps[2 * i + 1]
            if cs < 0 || ce < 0 { v[i] = .undefined; continue }
            var pair: (JustValue, JustValue) = (.int(cs), .int(ce))
            v[i] = withUnsafeBytes(of: &pair) { justNewArrayFrom(h, $0.baseAddress!.assumingMemoryBound(to: JustValue.self), 2, consume: true) }
        }
        return justNewArrayFrom(h, v, n, consume: true)
    }
    var groups = JustValue.undefined
    if code.count > 1 && code[1] & 1 != 0 {
        let g = justNewObject(h, proto: nil)
        justRegExpForEachGroupName(code, { i, name in
            let atom = justAtomFromUTF8(h, name)
            let matched = caps[2 * i] >= 0 && caps[2 * i + 1] >= 0
            if justShapeFind(g.pointee.shape, atom) >= 0 && !matched { return }
            _ = justDefineValue(h, g, atom, justGetIndex(h, a.objPtr, UInt32(i)), flags: JP.cwe)
        })
        groups = .obj(g)
    }
    _ = justDefineValue(h, a.objPtr, JA.groups, groups, flags: JP.cwe)
    return a
}

// MARK: - exec / test / RegExpExec

/// RegExp.prototype.exec(string) (ES 22.2.6.2).
nonisolated let justRegExpExecFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justRegExpObject(JustValue(bits: this)) else { return justThrow(h, .typeError, .regexpExecThis).bits }
    let s = justToString(h, justArg(argv, argc, 0))
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    return justRegExpBuiltinExec(h, o, s, array: true).bits
}

/// RegExpExec(R, S) (ES 22.2.7.1): R an object, S a string (borrowed). `array` false: a match from the built-in exec
/// comes back as `true` (callers that only test for null). Owned: object / true / null, or .exception.
/// `resultMsg`: the text for a non-object, non-null `exec` result (jsc words it differently in `test` and in the
/// Symbol methods: rt.re.execResult vs rt.re.symExecResult).
nonisolated func justRegExpExec(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustObject>, _ s: JustValue, array: Bool = true,
                                resultMsg: JustMsg = .regexpExecResult) -> JustValue {
    let exec = justGet(h, r, JA.exec)
    if exec.isException { return exec }
    if justIsNativeFn(exec, justRegExpExecFn), r.pointee.classID == JustClass.regexp.rawValue {
        justFree(h, exec)
        return justRegExpBuiltinExec(h, r, s, array: array)
    }
    if justIsCallable(h, exec) {
        let res = justCall1(h, exec, .obj(r), s)
        justFree(h, exec)
        if res.isException || res.isObj || res.isNull { return res }
        justFree(h, res)
        return justThrow(h, .typeError, resultMsg)
    }
    justFree(h, exec)
    guard r.pointee.classID == JustClass.regexp.rawValue else { return justThrow(h, .typeError, .regexpExecThis) }
    return justRegExpBuiltinExec(h, r, s, array: array)
}

/// RegExp.prototype.test(S) (ES 22.2.6.16).
nonisolated let justRegExpTest: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    guard t.isObj else { return justThrow(h, .typeError, .regexpTestThis).bits }
    let s = justToString(h, justArg(argv, argc, 0))
    if s.isException { return s.bits }
    let m = justRegExpExec(h, t.objPtr, s, array: false)
    justFree(h, s)
    if m.isException { return m.bits }
    let r = !m.isNull
    justFree(h, m)
    return JustValue.bool(r).bits
}
