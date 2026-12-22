// JSONParseReviver.swift — BLT-23: JSON Parse Records and InternalizeJSONProperty (ES §25.5.1.1 with the
// JSON.parse source text access proposal, which jsc ships: the reviver gets (key, value, context), context.source =
// the raw text of an UNCHANGED primitive (SameValue with the parsed value), {} otherwise — probed: a value the
// reviver replaced, or anything under a replaced container, gets no source).
// Records are flat: rec = (value dup, source span, children range in `kidIdx`, key). The builder pushes a child's
// record id on `kidStack` while its container is open and moves the run into `kidIdx` at close; a duplicate key
// replaces the earlier child in place (property order = first occurrence, value = last, as in the object).
// The walk is iterative (explicit frame stack): depth is bounded by memory (jsc's walker overflows near 50k levels).

import Foundation

nonisolated struct JustJSONRec {
    var value: JustValue        // owned
    var start: Int32            // primitive source span (units), -1 for containers
    var end: Int32
    var kids: Int32             // children: kidIdx[kids ..< kids + nkids]
    var nkids: Int32
    var key: JustAtom           // key in the parent object (0 in arrays / root)
}

nonisolated struct JustJSONRecs {
    var recs = JustJSONVec<JustJSONRec>()
    var kidIdx = JustJSONVec<Int32>()
    var kidStack = JustJSONVec<Int32>()

    mutating func primitive(_ v: JustValue, _ s: Int, _ e: Int) -> Int32 {
        justDup(v)
        recs.push(JustJSONRec(value: v, start: Int32(truncatingIfNeeded: s), end: Int32(truncatingIfNeeded: e), kids: 0, nkids: 0, key: 0))
        return Int32(truncatingIfNeeded: recs.count &- 1)
    }
    mutating func container(_ v: JustValue, kidBase: Int) -> Int32 {
        let k = kidIdx.count
        var i = kidBase
        while i < kidStack.count { kidIdx.push(kidStack[i]); i &+= 1 }
        let nk = kidStack.count &- kidBase
        kidStack.count = kidBase
        justDup(v)
        recs.push(JustJSONRec(value: v, start: -1, end: -1, kids: Int32(truncatingIfNeeded: k), nkids: Int32(truncatingIfNeeded: nk), key: 0))
        return Int32(truncatingIfNeeded: recs.count &- 1)
    }
    mutating func kid(_ rid: Int32, key: JustAtom, kidBase: Int, mayDup: Bool) {
        recs.p.unsafelyUnwrapped[Int(rid)].key = key
        if mayDup {
            var j = kidStack.count &- 1
            while j >= kidBase {
                if recs[Int(kidStack[j])].key == key { kidStack[j] = rid; return }
                j &-= 1
            }
        }
        kidStack.push(rid)
    }
    /// The child record of object record `r` with key `a`, trying position `cursor` first (parse order usually
    /// equals enumeration order). -1 when absent.
    func objectKid(_ r: Int32, _ a: JustAtom, _ cursor: inout Int) -> Int32 {
        let rec = recs[Int(r)]
        let n = Int(rec.nkids), base = Int(rec.kids)
        if cursor < n, recs[Int(kidIdx[base &+ cursor])].key == a { cursor &+= 1; return kidIdx[base &+ cursor &- 1] }
        var i = 0
        while i < n {
            let k = kidIdx[base &+ i]
            if recs[Int(k)].key == a { cursor = i &+ 1; return k }
            i &+= 1
        }
        return -1
    }
    mutating func destroy(_ h: JustHeapPtr) {
        var i = 0
        while i < recs.count { justFree(h, recs[i].value); i &+= 1 }
        recs.destroy(); kidIdx.destroy(); kidStack.destroy()
    }
}

/// One object/array being walked.
nonisolated private struct JustJSONWalk {
    var holder: UnsafeMutablePointer<JustObject>   // borrowed (the parent frame's value, or the root wrapper)
    var name: JustAtom
    var val: JustValue                             // owned object
    var rec: Int32                                 // matched record, -1 none
    var isArray: Bool
    var len: Int64
    var idx: Int64
    var keys: JustValueList                        // objects: EnumerableOwnProperties(val, key), owned
    var cursor: Int
    var childKey: JustAtom
}

/// InternalizeJSONProperty from the {"": result} root. `result` consumed. Returns the reviver's final value, or .exception.
nonisolated func justJSONInternalize(_ h: JustHeapPtr, _ result: JustValue, _ reviver: JustValue,
                                     _ recs: inout JustJSONRecs, _ text: JustCodeUnits) -> JustValue {
    let objProto = justIntrinsicObject(h, .objectProto)
    let root = justNewObject(h, proto: objProto)
    _ = justDefineValue(h, root, JA.emptyString, result, flags: JP.cwe)
    let sourceAtom = justAtom(h, "source")
    var stack: [JustJSONWalk] = []
    var holder = root
    var name = JA.emptyString
    var rec = Int32(truncatingIfNeeded: recs.recs.count &- 1)       // the root value's record is the last one made
    var out: JustValue = .exception

    func callReviver(_ holder: UnsafeMutablePointer<JustObject>, _ name: JustAtom, _ val: JustValue, _ src: Int32) -> JustValue {
        let ctx = justNewObject(h, proto: objProto)
        if src >= 0 {
            let r = recs.recs[Int(src)]
            let s = Int(r.start), n = Int(r.end &- r.start)
            let sv = text.latin1.map { justNewStringLatin1(h, $0 + s, n) }
                ?? justNewStringUnitsNarrowing(h, text.utf16.unsafelyUnwrapped + s, n)
            _ = justDefineValue(h, ctx, sourceAtom, sv, flags: JP.cwe)
        }
        var args = (justAtomToValue(h, name), val, JustValue.obj(ctx))
        let r = withUnsafePointer(to: &args) {
            $0.withMemoryRebound(to: JustValue.self, capacity: 3) { justCall(h, reviver, .obj(holder), $0, 3) }
        }
        justFree(h, args.0); justFree(h, args.2)
        return r
    }

    walk: while true {
        // ENTER: val = Get(holder, name)
        var produced: JustValue
        let val = justGet(h, holder, name)
        if val.isException { break walk }
        let matched = rec >= 0 && justSameValue(recs.recs[Int(rec)].value, val)
        if val.isObj {
            let ia = justIsArray(h, val)
            if ia < 0 { justFree(h, val); break walk }
            var f = JustJSONWalk(holder: holder, name: name, val: val, rec: matched ? rec : -1, isArray: ia == 1, len: 0, idx: 0,
                                 keys: JustValueList(ptr: nil, count: 0, cap: 0), cursor: 0, childKey: 0)
            if ia == 1 {
                let lv = justGet(h, val.objPtr, JA.length)
                if lv.isException { justFree(h, val); break walk }
                let l = justToLength(h, lv); justFree(h, lv)
                guard let len = l else { justFree(h, val); break walk }
                f.len = len
            } else {
                if !justOwnKeys(h, val.objPtr, [.strings, .enumerableOnly], &f.keys) { justFree(h, val); justListFree(h, &f.keys); break walk }
                f.len = Int64(f.keys.count)
            }
            stack.append(f)
        } else {
            produced = callReviver(holder, name, val, matched ? rec : -1)
            justFree(h, val)
            if produced.isException { break walk }
            // DELIVER
            if stack.isEmpty { out = produced; break walk }
            let t = stack[stack.count - 1]
            let r = produced.isUndefined ? justDelete(h, t.val.objPtr, t.childKey) : justDefineValue(h, t.val.objPtr, t.childKey, produced, flags: JP.cwe)
            if r < 0 { break walk }
        }
        // STEP: next child of the top frame, or finish it (possibly several levels)
        while true {
            let ti = stack.count - 1
            var t = stack[ti]
            if t.idx < t.len {
                var childRec: Int32 = -1
                let a: JustAtom
                if t.isArray {
                    a = t.idx < 0x7FFF_FFFF ? justIndexAtom(h, UInt32(t.idx)) : justAtom(h, String(t.idx))
                    if t.rec >= 0, t.idx < Int64(recs.recs[Int(t.rec)].nkids) { childRec = recs.kidIdx[Int(recs.recs[Int(t.rec)].kids) + Int(t.idx)] }
                } else {
                    a = justToPropertyKey(h, t.keys.ptr.unsafelyUnwrapped[Int(t.idx)])
                    if t.rec >= 0 { childRec = recs.objectKid(t.rec, a, &t.cursor) }
                }
                t.idx += 1; t.childKey = a
                stack[ti] = t
                holder = t.val.objPtr; name = a; rec = childRec
                continue walk
            }
            stack.removeLast()
            produced = callReviver(t.holder, t.name, t.val, -1)
            justFree(h, t.val); justListFree(h, &t.keys)
            if produced.isException { break walk }
            if stack.isEmpty { out = produced; break walk }
            let p = stack[stack.count - 1]
            let r = produced.isUndefined ? justDelete(h, p.val.objPtr, p.childKey) : justDefineValue(h, p.val.objPtr, p.childKey, produced, flags: JP.cwe)
            if produced.isUndefined { justFree(h, produced) }
            if r < 0 { break walk }
        }
    }
    while var t = stack.popLast() { justFree(h, t.val); justListFree(h, &t.keys) }
    justFree(h, .obj(root))
    return out
}
