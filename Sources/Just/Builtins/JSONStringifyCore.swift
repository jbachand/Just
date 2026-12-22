// JSONStringifyCore.swift — BLT-24: the one JSON serializer (SerializeJSONProperty/Object/Array, ES §25.5.2).
// Iterative: nested objects/arrays live in an explicit frame stack (no Swift recursion per level, so depth is bounded
// by memory, and the frame stack doubles as the cycle-detection stack). Output goes straight into a JustStringBuilder.
// Plain objects take the CORE-04 enum cache for key order and read data slots directly while their shape is unchanged
// (toJSON / replacer / getters may mutate the object: any shape change falls back to [[Get]] per key, keys stay the
// snapshot the spec takes up front). Ownership: every value read is owned until written or replaced.

import Foundation

/// One open object or array.
nonisolated struct JustJSONFrame {
    var obj: JustValue                                   // owned
    var keys: UnsafeMutablePointer<JustValue>?           // object: key strings (borrowed from keyList / ownList / property list)
    var keyList: UnsafeMutablePointer<JustKeyList>?      // retained shared enum-cache list, released at pop
    var ownList: JustValueList                           // generic ownKeys result, freed at pop
    var shape: UnsafeMutablePointer<JustShape>?          // shape the direct slot reads assume (enum-cache frames)
    var count: Int                                       // keys / array length
    var idx: Int
    var isArray: Bool
    var wrote: Bool
    var direct = false                                   // enum-cache keys are exactly the shape's slots, in order
    var qk: UnsafeMutablePointer<UInt8>? = nil           // pre-quoted `"key":` bytes of keyList (JustJSONKeyText)
    var qo: UnsafeMutablePointer<UInt32>? = nil          // per key: offset << 8 | length (0 = quote it the long way)
}

/// One key list's members as `"key":` text, built once per JSON.stringify call. Holds +1 on the list, so its address
/// cannot be reused for other keys while the entry lives.
nonisolated struct JustJSONKeyText {
    var list: UnsafeMutablePointer<JustKeyList>? = nil
    var bytes: UnsafeMutablePointer<UInt8>? = nil
    var offs: UnsafeMutablePointer<UInt32>? = nil
}

/// A chain known to have no `toJSON`: the object's shape and its (at most two) prototypes' shapes when checked.
/// Tree shapes are immutable, so while every shape on the walk is the recorded one the answer stands.
nonisolated struct JustJSONNoToJSON {
    var s0: UnsafeMutablePointer<JustShape>? = nil
    var p1: UnsafeMutablePointer<JustShape>? = nil
    var p2: UnsafeMutablePointer<JustShape>? = nil
}

nonisolated struct JustJSONState {
    var h: JustHeapPtr
    var out: JustStringBuilder
    var replacer: JustValue = .undefined                 // borrowed callable
    var propKeys: UnsafeMutablePointer<JustValue>? = nil // owned key strings (replacer array)
    var propCount = 0
    var hasPropList = false
    var gap: JustValue = .undefined                      // owned string ("" -> .undefined)
    var gapUnits = JustCodeUnits(latin1: nil, utf16: nil, count: 0)
    var hasGap = false
    var frames: UnsafeMutablePointer<JustJSONFrame>
    var depth = 0
    var cap = 16
    // Cycle detection: a linear scan of the frames while shallow, an open-addressing pointer set (tombstones) once deep.
    var tab: UnsafeMutablePointer<UInt>? = nil
    var tabCap = 0
    var tabLive = 0
    var tabUsed = 0
    var nt: UnsafeMutablePointer<JustJSONNoToJSON>        // no-toJSON cache: 16 entries, a shape probes 4 from its hash
    var kt: UnsafeMutablePointer<JustJSONKeyText>         // quoted-key cache: 16 entries, a key list probes 4

    init(_ h: JustHeapPtr) {
        self.h = h
        out = JustStringBuilder(h, capacity: 64)
        frames = UnsafeMutablePointer<JustJSONFrame>.allocate(capacity: 16)
        nt = UnsafeMutablePointer<JustJSONNoToJSON>.allocate(capacity: 16)
        nt.initialize(repeating: JustJSONNoToJSON(), count: 16)
        kt = UnsafeMutablePointer<JustJSONKeyText>.allocate(capacity: 16)
        kt.initialize(repeating: JustJSONKeyText(), count: 16)
    }
    mutating func ktEvict(_ i: Int) {
        let e = kt[i]
        if let l = e.list { justKeyListRelease(h, l) }
        e.bytes?.deallocate(); e.offs?.deallocate()
        kt[i] = JustJSONKeyText()
    }
    /// The quoted text of `l`'s keys (made on a miss).
    mutating func keyText(_ l: UnsafeMutablePointer<JustKeyList>) -> JustJSONKeyText {
        let h0 = JustJSONState.cacheSlot(UnsafeRawPointer(l))
        var i = -1
        for d in 0..<4 {
            let j = (h0 &+ d) & 15
            if kt[j].list == l { return kt[j] }
            if i < 0 && kt[j].list == nil { i = j }
        }
        // Full window: no text (an entry may back an open frame, so nothing is evicted during a call).
        if i < 0 { return JustJSONKeyText() }
        let n = Int(l.pointee.count), keys = justKeyListKeys(l)
        var total = 0
        for j in 0..<n { total &+= justStringLength(keys[j]) &+ 3 }
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: total &+ 24)
        let offs = UnsafeMutablePointer<UInt32>.allocate(capacity: max(n, 1))
        var at = 0
        for j in 0..<n {
            offs[j] = 0
            let u = justStringCellUnits(keys[j].strPtr)
            guard let p = u.latin1, u.count &+ 3 <= 24 else { continue }
            var ok = true
            for q in 0..<u.count where p[q] < 0x20 || p[q] == 0x22 || p[q] == 0x5C { ok = false; break }
            if !ok { continue }
            bytes[at] = 0x22
            (bytes + (at &+ 1)).update(from: p, count: u.count)
            bytes[at &+ u.count &+ 1] = 0x22; bytes[at &+ u.count &+ 2] = 0x3A
            offs[j] = UInt32(at) << 8 | UInt32(u.count &+ 3)
            at &+= u.count &+ 3
        }
        justKeyListRetain(l)
        kt[i] = JustJSONKeyText(list: l, bytes: bytes, offs: offs)
        return kt[i]
    }
    @inline(__always) static func cacheSlot(_ p: UnsafeRawPointer) -> Int {
        Int(truncatingIfNeeded: ((UInt64(UInt(bitPattern: p)) >> 4) &* 0x9E37_79B9_7F4A_7C15) >> 60)
    }

    mutating func setGap(_ g: JustValue /*owned*/) {
        gap = g
        hasGap = justStringLength(g) > 0
        gapUnits = justStringUnits(h, g)
    }

    @inline(__always) static func slot(_ x: UInt, _ mask: Int) -> Int { Int(truncatingIfNeeded: UInt64(x >> 4) &* 0x9E37_79B9_7F4A_7C15 >> 20) & mask }
    mutating func tabInsertRaw(_ x: UInt) {
        let mask = tabCap &- 1
        var i = Self.slot(x, mask)
        while tab![i] != 0 { i = (i &+ 1) & mask }
        tab![i] = x; tabLive &+= 1; tabUsed &+= 1
    }
    mutating func tabRebuild() {
        tab?.deallocate()
        var c = 64
        while c < (depth &+ 2) &* 4 { c <<= 1 }
        tab = UnsafeMutablePointer<UInt>.allocate(capacity: c)
        tab!.initialize(repeating: 0, count: c)
        tabCap = c; tabLive = 0; tabUsed = 0
        var i = 0
        while i < depth { tabInsertRaw(UInt(frames[i].obj.bits)); i &+= 1 }
    }
    mutating func tabInsert(_ x: UInt) {
        if tab == nil || (tabUsed &+ 1) &* 2 > tabCap { tabRebuild() }
        tabInsertRaw(x)
    }
    func tabContains(_ x: UInt) -> Bool {
        let mask = tabCap &- 1
        var i = Self.slot(x, mask)
        while true { let e = tab![i]; if e == 0 { return false }; if e == x { return true }; i = (i &+ 1) & mask }
    }
    mutating func tabRemove(_ x: UInt) {
        let mask = tabCap &- 1
        var i = Self.slot(x, mask)
        while true {
            let e = tab![i]
            if e == 0 { return }
            if e == x { tab![i] = 1; tabLive &-= 1; return }       // tombstone
            i = (i &+ 1) & mask
        }
    }

    mutating func popFrame() {
        depth &-= 1
        let f = frames[depth]
        if tab != nil { tabRemove(UInt(f.obj.bits)) }
        justFree(h, f.obj)
        if let l = f.keyList { justKeyListRelease(h, l) }
        if f.ownList.ptr != nil { var l = f.ownList; justListFree(h, &l) }
    }

    /// Frees everything the state owns (both exits).
    mutating func destroy() {
        while depth > 0 { popFrame() }
        frames.deallocate()
        nt.deallocate()
        for i in 0..<16 { ktEvict(i) }
        kt.deallocate()
        tab?.deallocate()
        out.discard()
        justFree(h, gap)
        if let p = propKeys {
            for i in 0..<propCount { justFree(h, p[i]) }
            p.deallocate()
        }
    }

    @inline(__always) mutating func newline(_ level: Int) {
        out.append(unit: 10)
        var i = 0
        while i < level { out.append(gapUnits); i &+= 1 }
    }
}

/// A property key as SerializeJSONProperty's callers know it (turned into a string only when user code needs it).
nonisolated struct JustJSONKey {
    var index: Int          // >= 0: array index; -1: string key `str`; -2: root ""
    var str: JustValue
    @inline(__always) static func at(_ i: Int) -> JustJSONKey { JustJSONKey(index: i, str: .undefined) }
    @inline(__always) static func named(_ s: JustValue) -> JustJSONKey { JustJSONKey(index: -1, str: s) }
    static let root = JustJSONKey(index: -2, str: .undefined)
    func make(_ h: JustHeapPtr) -> JustValue {      // owned
        if index == -1 { return justDupped(str) }
        if index == -2 { return justEmptyString(h) }
        return index <= Int(Int32.max) ? justIntString(h, Int32(index)) : justNumberString(h, Double(index))
    }
}

/// SerializeJSONProperty steps 2-4: toJSON, replacer, wrapper unwrapping. `v` owned. Returns owned: the value to write
/// (null / boolean / number / string / object), `.undefined` (skip), or `.exception`.
@inline(__always) nonisolated func justJSONPrepare(_ s: inout JustJSONState, holder: JustValue, key: JustJSONKey,
                                                   _ v: JustValue) -> JustValue {
    if !v.isObj && !v.isBigInt && s.replacer.isUndefined {
        switch v.tag {
        case JustValue.tagInt, JustValue.tagBool: return v
        case JustValue.tagMisc: return v.isNull ? v : .undefined
        case JustValue.tagString: return v
        case JustValue.tagSymbol: return .undefined
        default: return v
        }
    }
    if v.isObj && s.replacer.isUndefined && justJSONNoToJSON(&s, v.objPtr) { return v }
    return justJSONPrepareSlow(&s, holder: holder, key: key, v)
}

@inline(__always) nonisolated private func justJSONChainHolds(_ e: JustJSONNoToJSON, _ sh: UnsafeMutablePointer<JustShape>) -> Bool {
    if e.s0 != sh { return false }
    guard let p = sh.pointee.proto else { return e.p1 == nil }
    guard let s1 = e.p1, p.pointee.shape == s1 else { return false }
    guard let q = s1.pointee.proto else { return e.p2 == nil }
    return e.p2 != nil && q.pointee.shape == e.p2
}

/// One link of a chain the no-toJSON cache may record: a tree shape without `toJSON`, ordinary lookup.
@inline(__always) nonisolated private func justJSONLinkClean(_ h: JustHeapPtr, _ q: UnsafeMutablePointer<JustObject>) -> Bool {
    let sh = q.pointee.shape
    return !justClassIsExotic(h, q.pointee.classID) && q.pointee.flags & JustObjFlags.membersPending == 0
        && sh.pointee.flags & JustShapeFlags.isDict == 0 && justShapeFind(sh, JA.toJSON) < 0
}

/// Is `o` (class object or array) known to have no `toJSON` anywhere on its chain? Fills the cache on a miss.
@inline(never) nonisolated func justJSONNoToJSONSlow(_ s: inout JustJSONState, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let h = s.h
    let sh = o.pointee.shape
    if sh.pointee.flags & JustShapeFlags.isDict != 0 || o.pointee.flags & JustObjFlags.membersPending != 0
        || justShapeFind(sh, JA.toJSON) >= 0 { return false }
    var e = JustJSONNoToJSON(s0: sh)
    if let p = sh.pointee.proto {
        if !justJSONLinkClean(h, p) { return false }
        e.p1 = p.pointee.shape
        if let q = p.pointee.shape.pointee.proto {
            if !justJSONLinkClean(h, q) || q.pointee.shape.pointee.proto != nil { return false }
            e.p2 = q.pointee.shape
        }
    }
    let h0 = JustJSONState.cacheSlot(UnsafeRawPointer(sh))
    var i = h0
    for d in 0..<4 where s.nt[(h0 &+ d) & 15].s0 == nil { i = (h0 &+ d) & 15; break }
    s.nt[i] = e
    return true
}

@inline(__always) nonisolated func justJSONNoToJSON(_ s: inout JustJSONState, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let c = o.pointee.classID
    if c != JustClass.object.rawValue && c != JustClass.array.rawValue { return false }
    let sh = o.pointee.shape
    let h0 = JustJSONState.cacheSlot(UnsafeRawPointer(sh))
    if justJSONChainHolds(s.nt[h0], sh) || justJSONChainHolds(s.nt[(h0 &+ 1) & 15], sh)
        || justJSONChainHolds(s.nt[(h0 &+ 2) & 15], sh) || justJSONChainHolds(s.nt[(h0 &+ 3) & 15], sh) { return true }
    return justJSONNoToJSONSlow(&s, o)
}

@inline(never) nonisolated func justJSONPrepareSlow(_ s: inout JustJSONState, holder: JustValue, key: JustJSONKey,
                                                    _ v0: JustValue) -> JustValue {
    let h = s.h
    var v = v0
    if v.isObj || v.isBigInt {
        let f = justGetV(h, v, JA.toJSON)
        if f.isException { justFree(h, v); return .exception }
        if justIsCallable(h, f) {
            let k = key.make(h)
            let r = justCall1(h, f, v, k)
            justFree(h, k); justFree(h, f); justFree(h, v)
            if r.isException { return r }
            v = r
        } else { justFree(h, f) }
    }
    if !s.replacer.isUndefined {
        let k = key.make(h)
        let r = justCall2(h, s.replacer, holder, k, v)
        justFree(h, k); justFree(h, v)
        if r.isException { return r }
        v = r
    }
    if v.isObj {
        let o = v.objPtr
        switch o.pointee.classID {
        case JustClass.rawJSON.rawValue: return v
        case JustClass.number.rawValue:
            guard let d = justToNumber(h, v) else { justFree(h, v); return .exception }
            justFree(h, v); return justNumber(d)
        case JustClass.string.rawValue:
            let r = justToString(h, v)
            justFree(h, v); return r
        case JustClass.boolean.rawValue:
            let b = JustValue(bits: o.pointee.a); justFree(h, v); return b
        case JustClass.bigint.rawValue:
            let b = JustValue(bits: o.pointee.a); justDup(b); justFree(h, v); v = b
        default:
            if justIsCallable(h, v) { justFree(h, v); return .undefined }
            return v
        }
    }
    if v.isBigInt { justFree(h, v); return justThrow(h, .typeError, .jsonBigInt) }
    if v.isSymbol { justFree(h, v); return .undefined }
    return v.isUndefined ? .undefined : v
}

@inline(__always) nonisolated func justJSONLiteral(_ out: inout JustStringBuilder, _ t: StaticString) {
    out.appendShortLatin1(t.utf8Start, t.utf8CodeUnitCount)
}

/// Writes a prepared non-undefined value. 0 = written, 1 = a frame was opened, -1 = exception. Consumes `r`.
nonisolated func justJSONEmit(_ s: inout JustJSONState, _ r: JustValue) -> Int {
    switch r.tag {
    case JustValue.tagInt:
        let i = r.int32
        if !s.out.appendLatin1Direct(max: 12, { justWriteInt32(i, $0) }) { s.out.append(int: i) }
        return 0
    case JustValue.tagBool: justJSONLiteral(&s.out, r.boolValue ? "true" : "false"); return 0
    case JustValue.tagMisc: justJSONLiteral(&s.out, "null"); return 0
    case JustValue.tagString:
        justJSONQuote(&s.out, justStringCellUnits(r.strPtr)); justFree(s.h, r); return 0
    case JustValue.tagObj: return justJSONOpen(&s, r)
    default:
        let d = r.dbl
        if !d.isFinite { justJSONLiteral(&s.out, "null") }
        else if !s.out.appendLatin1Direct(max: 32, { JustDtoa.numberToString(d, into: $0) }) { s.out.append(number: d) }
        return 0
    }
}

/// SerializeJSONObject / Array setup (cycle check, key list or length). Consumes `v` (an object).
nonisolated func justJSONOpen(_ s: inout JustJSONState, _ v: JustValue) -> Int {
    let h = s.h, o = v.objPtr
    if o.pointee.classID == JustClass.rawJSON.rawValue {
        s.out.append(string: justSlot(o, 0).pointee); justFree(h, v); return 0
    }
    var cyclic = false
    if s.depth >= 24 {
        if s.tab == nil { s.tabRebuild() }
        cyclic = s.tabContains(UInt(v.bits))
    } else {
        var i = 0
        while i < s.depth { if s.frames[i].obj.bits == v.bits { cyclic = true; break }; i &+= 1 }
    }
    if cyclic { justFree(h, v); _ = justThrow(h, .typeError, .jsonCyclic); return -1 }
    var f = JustJSONFrame(obj: v, keys: nil, keyList: nil, ownList: JustValueList(ptr: nil, count: 0, cap: 0), shape: nil,
                          count: 0, idx: 0, isArray: false, wrote: false)
    let cls = o.pointee.classID
    var isArr = cls == JustClass.array.rawValue
    if !isArr && cls == JustClass.proxy.rawValue {
        let r = justIsArray(h, v)
        if r < 0 { justFree(h, v); if !justHasException(h) { _ = justThrow(h, .typeError, .genericTypeError) }; return -1 }
        isArr = r == 1
    }
    if isArr {
        f.isArray = true
        if cls == JustClass.array.rawValue { f.count = Int(clamping: o.pointee.u32) } else {   // clamping: arm64_32 Int is 32-bit
            let lv = justGet(h, o, JA.length)
            if lv.isException { justFree(h, v); return -1 }
            let n = justToLength(h, lv); justFree(h, lv)
            guard let len = n else { justFree(h, v); return -1 }
            f.count = Int(clamping: len)
        }
        s.out.appendASCIIByte(0x5B)
    } else {
        if s.hasPropList {
            f.keys = s.propKeys; f.count = s.propCount
        } else if let c = justEnumCache(h, o) {
            let l = justEnumCacheKeys(c)
            justKeyListRetain(l)
            f.keyList = l; f.keys = justKeyListKeys(l); f.count = Int(l.pointee.count); f.shape = o.pointee.shape
            // Only cwe data string keys: the list is the shape's atoms in slot order.
            f.direct = c.assumingMemoryBound(to: JustEnumCache.self).pointee.own == JustEnumOwn.plainData
                && f.count == Int(o.pointee.shape.pointee.count)
            if !s.hasGap && f.count > 0 { let t = s.keyText(l); f.qk = t.bytes; f.qo = t.offs }
        } else {
            var list = JustValueList(ptr: nil, count: 0, cap: 0)
            if !justOwnKeys(h, o, [.strings, .enumerableOnly], &list) { justListFree(h, &list); justFree(h, v); return -1 }
            f.ownList = list; f.keys = list.ptr; f.count = list.count
        }
        s.out.appendASCIIByte(0x7B)
    }
    if s.depth == s.cap {
        let n = UnsafeMutablePointer<JustJSONFrame>.allocate(capacity: s.cap * 2)
        n.moveInitialize(from: s.frames, count: s.depth)
        s.frames.deallocate(); s.frames = n; s.cap *= 2
    }
    (s.frames + s.depth).initialize(to: f)
    if s.tab != nil { s.tabInsert(UInt(v.bits)) }
    s.depth &+= 1
    return 1
}

/// Reads member `key` of frame object `o` (owned or .exception): a data slot directly while the shape is the cached one.
@inline(__always) nonisolated private func justJSONReadMember(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                              _ shape: UnsafeMutablePointer<JustShape>?, _ key: JustValue) -> JustValue {
    var a = key.strPtr.pointee.atom
    if a == 0 { a = justToPropertyKey(h, key) }
    if let sh = shape, o.pointee.shape == sh {
        let i = justShapeFind(sh, a)
        if i >= 0 && UInt32(justShapePropFlags(sh, i)) & JP.kindMask == JP.kindData {
            let v = justSlot(o, Int(i)).pointee
            if !v.isUninitialized { return justDupped(v) }
        }
    }
    return justGet(h, o, a)
}

/// Serializes `root` (owned) with `holder` as the replacer's `this`. 1 = a string was written, 0 = undefined result,
/// -1 = exception. The caller finishes the builder.
nonisolated func justJSONSerialize(_ s: inout JustJSONState, holder: JustValue, root: JustValue) -> Int {
    let h = s.h
    let r0 = justJSONPrepare(&s, holder: holder, key: .root, root)
    if r0.isException { return -1 }
    if r0.isUndefined { return 0 }
    if justJSONEmit(&s, r0) < 0 { return -1 }
    while s.depth > 0 {
        let fi = s.depth &- 1
        let f = s.frames[fi]
        let o = f.obj.objPtr
        if f.isArray {
            var idx = f.idx
            while true {
                if idx >= f.count {
                    if f.count > 0 && s.hasGap { s.newline(fi) }
                    s.out.appendASCIIByte(0x5D)
                    s.popFrame()
                    break
                }
                let ev = justGetIndex(h, o, UInt32(truncatingIfNeeded: idx))
                if ev.isException { return -1 }
                let r = justJSONPrepare(&s, holder: f.obj, key: .at(idx), ev)
                if r.isException { return -1 }
                if idx > 0 { s.out.appendASCIIByte(0x2C) }
                idx &+= 1
                if s.hasGap { s.newline(fi &+ 1) }
                if r.isUndefined { justJSONLiteral(&s.out, "null"); continue }
                if r.isObj {
                    s.frames[fi].idx = idx
                    if justJSONEmit(&s, r) < 0 { return -1 }
                    break
                }
                if justJSONEmit(&s, r) < 0 { return -1 }
            }
        } else {
            // Members run in one inner loop; the frame's idx / wrote are stored back only when a nested value opens
            // a frame (or the object closes): primitives never reload the frame.
            var idx = f.idx, wrote = f.wrote
            let keys = f.keys, direct = f.direct, shape = f.shape   // keys nil when count == 0
            while true {
                if idx >= f.count {
                    if wrote && s.hasGap { s.newline(fi) }
                    s.out.appendASCIIByte(0x7D)
                    s.popFrame()
                    break
                }
                let k = keys.unsafelyUnwrapped[idx]
                var pv: JustValue
                if direct && o.pointee.shape == shape.unsafelyUnwrapped {
                    pv = justSlot(o, idx).pointee
                    if pv.isUninitialized { pv = justJSONReadMember(h, o, shape, k) } else { justDup(pv) }
                } else { pv = justJSONReadMember(h, o, shape, k) }
                idx &+= 1
                if pv.isException { return -1 }
                let r = justJSONPrepare(&s, holder: f.obj, key: .named(k), pv)
                if r.isException { return -1 }
                if r.isUndefined { continue }
                if let qo = f.qo, case let q = qo[idx &- 1], q != 0,
                   s.out.appendPaddedLatin1(f.qk.unsafelyUnwrapped + Int(q >> 8), Int(q & 0xFF), comma: wrote) {
                    // pre-quoted key
                } else if case let ku = justStringCellUnits(k.strPtr), s.hasGap || !(ku.latin1 != nil && s.out.appendJSONQuotedLatin1(ku.latin1.unsafelyUnwrapped, ku.count, comma: wrote, colon: true)) {
                    if wrote { s.out.appendASCIIByte(0x2C) }
                    if s.hasGap { s.newline(fi &+ 1) }
                    justJSONQuote(&s.out, ku)
                    s.out.appendASCIIByte(0x3A)
                    if s.hasGap { s.out.appendASCIIByte(0x20) }
                }
                wrote = true
                if r.isObj {
                    s.frames[fi].idx = idx; s.frames[fi].wrote = true
                    if justJSONEmit(&s, r) < 0 { return -1 }
                    break
                }
                if justJSONEmit(&s, r) < 0 { return -1 }
            }
        }
    }
    return 1
}
