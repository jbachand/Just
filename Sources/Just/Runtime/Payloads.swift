// Payloads.swift — CORE-05: the class payload records (JUST_PORT.md §2.3, word `a` = "pointer to its payload record").
//
// Every record is plain malloc'd memory (justAlloc/justDealloc, so h.bytes sees it), owned by exactly one
// object; the class table row's `finalize` frees it and `trace` visits every JustValue it owns. No Swift
// class, array, closure or ARC on any path. Algorithms (Map semantics, Promise jobs, ...) live in the
// BLT packages; this file is the storage + ownership + lifetime layer they build on.
//
// Per-class word use is documented in Object.swift (authoritative list); the records are:
//   boxed primitive classes   a = JustValue bits (owned)                           no record
//   date                      a = time value as double bits                         no record
//   forInIterator             a = JustKeyList* (shared, rc), b = next index
//   proxy                     a = JustProxyRecord*, b = JustProxyFlags
//   promise                   a = JustPromiseRecord*
//   map/set/weakMap/weakSet   a = JustMapTable*
//   mapIterator/setIterator   a = the map object (owned), b = JustMapIterWord
//   arrayIterator/stringIterator   a = iterated value (owned, .undefined once exhausted), b = class word
//   iteratorHelper/wrapForValidIterator/asyncFromSyncIterator   a = JustIterRecord*
//   regexp                    a = JustRegExpRecord*
//   regexpStringIterator      a = JustRegExpIterRecord*
//   arrayBuffer/sharedArrayBuffer   a = JustBufferRecord*   (BLT-12 owns the API on top)
//   dataView/typed arrays     a = JustViewRecord*
//   weakRef                   a = target bits (NOT owned; the weak table clears it, CORE-12)
// Weak holders register each weak reference with justWeakAddValue (kind weakRef / weakMapEntry / weakSetEntry /
// finalization: target and, when present, token) and drop it with justWeakRemoveValue (Weak.swift).
//   finalizationRegistry      a = JustFinRegRecord*
// Left to their owners (no row here): bound/bytecode/native functions (CORE-14), error (CORE-08/09),
// generator/asyncGenerator/asyncFunctionState (VM park/unpark), module/moduleNamespace (BLT module package),
// global, intlObject (BLT-33), wasmObject (MISC-10), mappedArguments elements (CORE-16).

import Foundation

// MARK: Plumbing

/// Live payload allocations (records + key lists), for the leak tests. Single JS thread per heap; tests only.
nonisolated(unsafe) var justPayloadLive: Int = 0

@inline(__always) nonisolated func justPayloadNew<T>(_ h: JustHeapPtr, _: T.Type, extraBytes: Int = 0) -> UnsafeMutablePointer<T> {
    let n = MemoryLayout<T>.stride + extraBytes
    let p = justAlloc(h, bytes: n)
    memset(p, 0, n)
    justPayloadLive &+= 1
    return p.bindMemory(to: T.self, capacity: 1)
}

@inline(__always) nonisolated func justPayloadDelete<T>(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<T>, extraBytes: Int = 0) {
    justPayloadLive &-= 1
    justDealloc(h, UnsafeMutableRawPointer(p), bytes: MemoryLayout<T>.stride + extraBytes)
}

@inline(__always) nonisolated func justHeapOf(_ hp: UnsafeMutableRawPointer) -> JustHeapPtr { hp.assumingMemoryBound(to: JustHeap.self) }
@inline(__always) nonisolated func justObjOf(_ op: UnsafeMutableRawPointer) -> UnsafeMutablePointer<JustObject> { op.assumingMemoryBound(to: JustObject.self) }
@inline(__always) nonisolated func justPayloadPtr<T>(_ o: UnsafeMutablePointer<JustObject>, _: T.Type) -> UnsafeMutablePointer<T>? {
    UnsafeMutablePointer<T>(bitPattern: UInt(o.pointee.a))
}
/// Trace helper: visit `v` if it is a cell.
@inline(__always) nonisolated func justVisitValue(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer, _ v: JustValue) {
    if v.isCell { visit(ctx, v.bits) }
}
@inline(__always) nonisolated func justStore(_ p: UnsafeMutablePointer<JustValue>, _ v: JustValue, _ h: JustHeapPtr) {
    let old = p.pointee
    p.pointee = v
    justFree(h, old)
}

// MARK: Boxed primitives (Number/String/Boolean/Symbol/BigInt wrappers) and Date

/// New wrapper object holding `value` (consumed) in word `a`.
nonisolated func justNewBoxed(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, class cls: JustClass, value: JustValue) -> JustValue {
    justNewWithPayload(h, proto: proto, class: cls.rawValue, a: value.bits, b: 0)
}
/// The wrapped primitive (borrowed).
@inline(__always) nonisolated func justBoxedValue(_ o: UnsafeMutablePointer<JustObject>) -> JustValue { JustValue(bits: o.pointee.a) }

nonisolated func justNewDate(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, time: Double) -> JustValue {
    justNewWithPayload(h, proto: proto, class: JustClass.date.rawValue, a: time.bitPattern, b: 0)
}
@inline(__always) nonisolated func justDateTime(_ o: UnsafeMutablePointer<JustObject>) -> Double { Double(bitPattern: o.pointee.a) }
@inline(__always) nonisolated func justSetDateTime(_ o: UnsafeMutablePointer<JustObject>, _ t: Double) { o.pointee.a = t.bitPattern }

/// Word `a` is one owned JustValue (wrappers, array/string iterators).
nonisolated let justFinalizeValueA: JustFinalizeFn = { hp, op in
    let o = justObjOf(op)
    justFree(justHeapOf(hp), JustValue(bits: o.pointee.a))
}
nonisolated let justTraceValueA: JustTraceFn = { _, op, visit, ctx in
    justVisitValue(visit, ctx, JustValue(bits: justObjOf(op).pointee.a))
}

// MARK: for-in iterator: a shared, refcounted key list

/// The keys one `for (k in obj)` visits, as owned strings; the JustValue keys follow the 8-byte header.
/// Shareable (a list cached on a shape is held by every iterator over that shape).
nonisolated struct JustKeyList { var rc: Int32; var count: Int32 }

@inline(__always) nonisolated func justKeyListKeys(_ l: UnsafeMutablePointer<JustKeyList>) -> UnsafeMutablePointer<JustValue> {
    (UnsafeMutableRawPointer(l) + MemoryLayout<JustKeyList>.stride).assumingMemoryBound(to: JustValue.self)
}

/// rc 1. `consume: true` moves the `n` keys, false dups them.
nonisolated func justNewKeyList(_ h: JustHeapPtr, _ keys: UnsafePointer<JustValue>?, _ n: Int, consume: Bool) -> UnsafeMutablePointer<JustKeyList> {
    let l = justPayloadNew(h, JustKeyList.self, extraBytes: n * 8)
    l.pointee.rc = 1
    l.pointee.count = Int32(n)
    if let keys = keys {
        let dst = justKeyListKeys(l)
        var i = 0
        while i < n { if !consume { justDup(keys[i]) }; dst[i] = keys[i]; i &+= 1 }
    }
    return l
}

@inline(__always) nonisolated func justKeyListRetain(_ l: UnsafeMutablePointer<JustKeyList>) { l.pointee.rc &+= 1 }
nonisolated func justKeyListRelease(_ h: JustHeapPtr, _ l: UnsafeMutablePointer<JustKeyList>) {
    l.pointee.rc &-= 1
    if l.pointee.rc == 0 {
        let n = Int(l.pointee.count)
        let k = justKeyListKeys(l)
        var i = 0
        while i < n { justFree(h, k[i]); i &+= 1 }
        justPayloadDelete(h, l, extraBytes: n * 8)
    }
}

/// New for-in iterator over `list` (its count is retained).
nonisolated func justNewForInIterator(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, list: UnsafeMutablePointer<JustKeyList>) -> JustValue {
    justKeyListRetain(list)
    return justNewWithPayload(h, proto: proto, class: JustClass.forInIterator.rawValue, a: UInt64(UInt(bitPattern: list)), b: 0)
}
/// The next key (owned), or `.uninitialized` when the list is exhausted.
@inline(__always) nonisolated func justForInNext(_ it: UnsafeMutablePointer<JustObject>) -> JustValue {
    let l = justPayload(it, JustKeyList.self)
    let i = Int(it.pointee.b)
    if i >= Int(l.pointee.count) { return .uninitialized }
    it.pointee.b = UInt64(i &+ 1)
    let k = justKeyListKeys(l)[i]
    justDup(k)
    return k
}
nonisolated let justFinalizeForIn: JustFinalizeFn = { hp, op in
    if let l = justPayloadPtr(justObjOf(op), JustKeyList.self) { justKeyListRelease(justHeapOf(hp), l) }
}

// MARK: Proxy

/// `b` flags of a proxy object.
nonisolated enum JustProxyFlags { static let isFunc: UInt64 = 1; static let revoked: UInt64 = 2; static let isConstructor: UInt64 = 4 }
nonisolated struct JustProxyRecord { var target: JustValue; var handler: JustValue }   // both owned; null once revoked

/// ProxyCreate's storage (validation is BLT-08's). `target` and `handler` are borrowed (dup'd here).
nonisolated func justNewProxyObject(_ h: JustHeapPtr, target: JustValue, handler: JustValue, isFunc: Bool, isConstructor: Bool) -> JustValue {
    let r = justPayloadNew(h, JustProxyRecord.self)
    r.pointee.target = justDupped(target)
    r.pointee.handler = justDupped(handler)
    var f: UInt64 = 0
    if isFunc { f |= JustProxyFlags.isFunc }
    if isConstructor { f |= JustProxyFlags.isConstructor }
    return justNewWithPayload(h, proto: nil, class: JustClass.proxy.rawValue, a: UInt64(UInt(bitPattern: r)), b: f)
}
@inline(__always) nonisolated func justProxyRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustProxyRecord> { justPayload(o, JustProxyRecord.self) }
@inline(__always) nonisolated func justProxyRevoked(_ o: UnsafeMutablePointer<JustObject>) -> Bool { o.pointee.b & JustProxyFlags.revoked != 0 }
/// Revoke: drops target and handler (the record keeps null), sets the flag. Idempotent.
nonisolated func justProxyRevoke(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    guard !justProxyRevoked(o) else { return }
    o.pointee.b |= JustProxyFlags.revoked
    let r = justProxyRecord(o)
    justStore(&r.pointee.target, .null, h)
    justStore(&r.pointee.handler, .null, h)
}
nonisolated let justFinalizeProxy: JustFinalizeFn = { hp, op in
    guard let r = justPayloadPtr(justObjOf(op), JustProxyRecord.self) else { return }
    let h = justHeapOf(hp)
    justFree(h, r.pointee.target); justFree(h, r.pointee.handler)
    justPayloadDelete(h, r)
}
nonisolated let justTraceProxy: JustTraceFn = { _, op, visit, ctx in
    guard let r = justPayloadPtr(justObjOf(op), JustProxyRecord.self) else { return }
    justVisitValue(visit, ctx, r.pointee.target); justVisitValue(visit, ctx, r.pointee.handler)
}

// MARK: Promise

/// A promise reaction: ONE record per PerformPromiseThen holding both handlers (PERF-PROMISE). Either JS handlers
/// (`onFulfilled` / `onRejected`, undefined = empty, + optional dependent `resultPromise`) or a native continuation
/// (`cont`, called with the settlement value, whether it was a rejection, and `contData`): `await` resumes an
/// async function through one without allocating resolving functions. The four values are owned.
typealias JustReactionFn = @convention(c) (UnsafeMutableRawPointer /*heap*/, UInt64 /*value*/, Bool /*rejected*/, UInt64 /*contData*/) -> Void
nonisolated struct JustReaction {
    var onFulfilled: JustValue
    var onRejected: JustValue
    var resultPromise: JustValue
    var contData: JustValue
    var cont: JustReactionFn?
}
/// A reaction after a promise's first: 48 bytes (justAlloc size class), linked NEWEST first.
nonisolated struct JustReactionNode { var r: JustReaction; var next: UnsafeMutablePointer<JustReactionNode>? }

@inline(__always) nonisolated func justReactionFree(_ h: JustHeapPtr, _ r: JustReaction) {
    justFree(h, r.onFulfilled); justFree(h, r.onRejected); justFree(h, r.resultPromise); justFree(h, r.contData)
}
@inline(__always) nonisolated func justReactionNodeDelete(_ h: JustHeapPtr, _ n: UnsafeMutablePointer<JustReactionNode>) {
    justDealloc(h, UnsafeMutableRawPointer(n), bytes: MemoryLayout<JustReactionNode>.stride)
}

nonisolated enum JustPromiseState { static let pending: UInt8 = 0; static let fulfilled: UInt8 = 1; static let rejected: UInt8 = 2 }
/// 64 bytes. A pending promise's reactions in PerformPromiseThen order = `first` (when `hasFirst`), then the nodes
/// of `more` in reverse (it is pushed at the head; settling reverses it). Nearly every promise has one reaction:
/// it costs no allocation.
nonisolated struct JustPromiseRecord {
    var result: JustValue            // owned
    var first: JustReaction
    var more: UnsafeMutablePointer<JustReactionNode>?
    var state: UInt8
    var isHandled: Bool
    var hasFirst: Bool
    var rejectionScript: UInt8  // JustRejectionScriptStatus (0 = unattributed)
    var reportedRejection: UInt32  // HTML outstanding rejection realm token (0 = none)
}

/// A new pending promise on `shape` (rc 1, owned): the object record + its JustPromiseRecord (64 B size class).
/// (PERF-PROMISE tried one 160-byte unit for both: one malloc fewer while a chain grows, but the cycle collector's
/// walk over the live list got ~35 % slower, so the full realworld run lost; measured, not kept.)
@inline(__always) nonisolated func justNewPromiseOnShape(_ h: JustHeapPtr, _ shape: UnsafeMutablePointer<JustShape>) -> UnsafeMutablePointer<JustObject> {
    let r = justPayloadNew(h, JustPromiseRecord.self)
    r.pointee.result = .undefined
    let o = justNewObjectOnShape(h, shape, classID: JustClass.promise.rawValue)
    o.pointee.a = UInt64(UInt(bitPattern: r))
    return o
}

nonisolated func justNewPromiseObject(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?) -> JustValue {
    .obj(justNewPromiseOnShape(h, justRootShape(h, proto: proto)))
}
@inline(__always) nonisolated func justPromiseRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustPromiseRecord> { justPayload(o, JustPromiseRecord.self) }

/// Appends a reaction (values consumed) to a pending promise.
@inline(__always) nonisolated func justPromiseAddReaction(_ h: JustHeapPtr, _ rec: UnsafeMutablePointer<JustPromiseRecord>, _ r: JustReaction) {
    if !rec.pointee.hasFirst && rec.pointee.more == nil {
        rec.pointee.first = r; rec.pointee.hasFirst = true
        return
    }
    let n = justAlloc(h, bytes: MemoryLayout<JustReactionNode>.stride).bindMemory(to: JustReactionNode.self, capacity: 1)
    n.initialize(to: JustReactionNode(r: r, next: rec.pointee.more))
    rec.pointee.more = n
}

/// Pending -> fulfilled/rejected: stores `result` (consumed). The caller then takes the reactions with
/// `justPromiseTakeReactions`. false (result freed) when already settled.
@inline(__always) nonisolated func justPromiseSettle(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustPromiseRecord>, rejected: Bool, result: JustValue) -> Bool {
    guard r.pointee.state == JustPromiseState.pending else { justFree(h, result); return false }
    r.pointee.state = rejected ? JustPromiseState.rejected : JustPromiseState.fulfilled
    r.pointee.result = result
    return true
}
/// Moves the reactions out: the first (if any) and the rest in PerformPromiseThen order (reversed in place).
nonisolated func justPromiseTakeReactions(_ r: UnsafeMutablePointer<JustPromiseRecord>) -> (JustReaction?, UnsafeMutablePointer<JustReactionNode>?) {
    let first: JustReaction? = r.pointee.hasFirst ? r.pointee.first : nil
    r.pointee.hasFirst = false
    r.pointee.first = JustReaction(onFulfilled: .undefined, onRejected: .undefined, resultPromise: .undefined, contData: .undefined, cont: nil)
    var n = r.pointee.more, prev: UnsafeMutablePointer<JustReactionNode>? = nil
    r.pointee.more = nil
    while let c = n { n = c.pointee.next; c.pointee.next = prev; prev = c }
    return (first, prev)
}
nonisolated let justFinalizePromise: JustFinalizeFn = { hp, op in
    guard let r = justPayloadPtr(justObjOf(op), JustPromiseRecord.self) else { return }
    let h = justHeapOf(hp)
    justFree(h, r.pointee.result)
    if r.pointee.hasFirst { justReactionFree(h, r.pointee.first) }
    var n = r.pointee.more
    while let c = n { n = c.pointee.next; justReactionFree(h, c.pointee.r); justReactionNodeDelete(h, c) }
    justPayloadDelete(h, r)
}
nonisolated let justTracePromise: JustTraceFn = { _, op, visit, ctx in
    guard let r = justPayloadPtr(justObjOf(op), JustPromiseRecord.self) else { return }
    justVisitValue(visit, ctx, r.pointee.result)
    @inline(__always) func one(_ x: JustReaction) {
        justVisitValue(visit, ctx, x.onFulfilled); justVisitValue(visit, ctx, x.onRejected)
        justVisitValue(visit, ctx, x.resultPromise); justVisitValue(visit, ctx, x.contData)
    }
    if r.pointee.hasFirst { one(r.pointee.first) }
    var n = r.pointee.more
    while let c = n { one(c.pointee.r); n = c.pointee.next }
}

// MARK: Map / Set / WeakMap / WeakSet: an insertion-ordered hash table

/// One entry. A deleted entry (tombstone) has key == .uninitialized; chains never contain tombstones.
nonisolated struct JustMapEntry { var key: JustValue; var value: JustValue; var hash: UInt32; var next: Int32 }

/// Entries in insertion order (`used` slots, tombstones included) + bucket heads (`bucketMask + 1` Int32s,
/// -1 empty). Indices are stable while `iterating > 0` (live iterators and running forEach loops hold that
/// count); compaction only happens when it is zero. Weak tables do not own their keys (CORE-12 registers the
/// entries in the weak table and removes the dead ones); sets keep `value` .undefined.
nonisolated struct JustMapTable {
    var entries: UnsafeMutablePointer<JustMapEntry>?
    var buckets: UnsafeMutablePointer<Int32>?
    var used: Int32
    var cap: Int32
    var bucketMask: Int32
    var live: Int32
    var iterating: Int32
    var flags: UInt32            // bit0 weak (keys unowned), bit1 set (no values)
}
nonisolated enum JustMapFlags { static let weak: UInt32 = 1; static let set: UInt32 = 2 }

@inline(__always) nonisolated private func justMix64(_ x0: UInt64) -> UInt32 {
    var x = x0
    x ^= x >> 33; x = x &* 0xff51afd7ed558ccd; x ^= x >> 33
    return UInt32(truncatingIfNeeded: x)
}
/// Hash consistent with SameValueZero: 1 and 1.0 hash alike, +0 and -0 alike, NaN one hash, strings by content,
/// bigints by value, everything else by identity.
nonisolated func justMapHash(_ h: JustHeapPtr, _ key: JustValue) -> UInt32 {
    if key.isNumber {
        let d = key.number
        if d.isNaN { return justMix64(0x7FF8_0000_0000_0000) }
        return justMix64(d == 0 ? 0 : d.bitPattern)
    }
    if key.isString { return justMix64(UInt64(justStringHash(h, key)) | 1 << 40) }
    if key.isBigInt {
        let b = key.bigPtr
        var x: UInt64 = UInt64(b.pointee.sign) &+ 0x9E37_79B9
        let limbs = justBigIntLimbs(b)
        var i = 0
        while i < Int(b.pointee.count) { x = (x ^ UInt64(limbs[i])) &* 0x100000001b3; i &+= 1 }
        return justMix64(x)
    }
    return justMix64(key.bits)
}

nonisolated func justNewMapTable(_ h: JustHeapPtr, flags: UInt32) -> UnsafeMutablePointer<JustMapTable> {
    let t = justPayloadNew(h, JustMapTable.self)
    t.pointee.flags = flags
    return t
}
/// A Map/Set/WeakMap/WeakSet object with an empty table.
nonisolated func justNewMapObject(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, class cls: JustClass) -> JustValue {
    var f: UInt32 = 0
    if cls == .weakMap || cls == .weakSet { f |= JustMapFlags.weak }
    if cls == .set || cls == .weakSet { f |= JustMapFlags.set }
    let t = justNewMapTable(h, flags: f)
    return justNewWithPayload(h, proto: proto, class: cls.rawValue, a: UInt64(UInt(bitPattern: t)), b: 0)
}
@inline(__always) nonisolated func justMapTable(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustMapTable> { justPayload(o, JustMapTable.self) }

/// PERF-MAPSET: content equality of two string cells that are not the same cell, for the table's probe. Two flat
/// Latin-1 cells of up to 64 units are compared here, eight bytes at a time; every other pair goes to
/// justStringEqualsCells (the same answer).
@inline(__always) nonisolated private func justMapStringEquals(_ a: JustStrPtr, _ b: JustStrPtr) -> Bool {
    let n = Int(a.pointee.length)
    guard n == Int(b.pointee.length) else { return false }
    guard a.pointee.kind | b.pointee.kind == JustStringKind.latin1, n <= 64 else { return justStringEqualsCells(a, b) }
    let pa = UnsafeRawPointer(justStringData(a)), pb = UnsafeRawPointer(justStringData(b))
    var i = 0
    while i &+ 8 <= n {
        if pa.loadUnaligned(fromByteOffset: i, as: UInt64.self) != pb.loadUnaligned(fromByteOffset: i, as: UInt64.self) { return false }
        i &+= 8
    }
    while i < n {
        if pa.load(fromByteOffset: i, as: UInt8.self) != pb.load(fromByteOffset: i, as: UInt8.self) { return false }
        i &+= 1
    }
    return true
}

/// The probe of justMapFind for a table with entries; `hashOut` receives the key's hash (for an insert after a miss).
/// PERF-MAPSET: string and Int32 keys (the common ones) are hashed and compared in place: a string by its cached
/// cell hash, then identity, then content; an Int32 by its bits, then SameValueZero (the entry may hold the same
/// number as a double). Other keys take justMapHash / justSameValueZero as before. The hash values are justMapHash's.
@inline(__always) nonisolated private func justMapProbe(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>,
                                                        _ buckets: UnsafeMutablePointer<Int32>, _ entries: UnsafeMutablePointer<JustMapEntry>,
                                                        _ key: JustValue, _ hashOut: inout UInt32) -> Int32 {
    if key.isString {
        let kc = key.strPtr
        let sh = kc.pointee.flags & JustStringFlag.hashValid != 0 ? kc.pointee.hash : justStringCellHash(kc)
        let hash = justMix64(UInt64(sh) | 1 << 40)
        hashOut = hash
        var i = buckets[Int(hash) & Int(t.pointee.bucketMask)]
        while i >= 0 {
            let e = entries + Int(i)
            if e.pointee.hash == hash {
                let ek = e.pointee.key
                if ek.bits == key.bits || (ek.isString && justMapStringEquals(ek.strPtr, kc)) { return i }
            }
            i = e.pointee.next
        }
        return -1
    }
    let hash: UInt32
    if key.isInt {
        hash = justMix64(Double(key.int32).bitPattern)       // +0 has bit pattern 0: justMapHash's value
        hashOut = hash
        var i = buckets[Int(hash) & Int(t.pointee.bucketMask)]
        while i >= 0 {
            let e = entries + Int(i)
            if e.pointee.hash == hash && (e.pointee.key.bits == key.bits || justSameValueZero(e.pointee.key, key)) { return i }
            i = e.pointee.next
        }
        return -1
    }
    hash = justMapHash(h, key)
    hashOut = hash
    var i = buckets[Int(hash) & Int(t.pointee.bucketMask)]
    while i >= 0 {
        let e = entries + Int(i)
        if e.pointee.hash == hash && justSameValueZero(e.pointee.key, key) { return i }
        i = e.pointee.next
    }
    return -1
}

nonisolated func justMapFind(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>, _ key: JustValue) -> Int32 {
    guard t.pointee.live != 0, let buckets = t.pointee.buckets, let entries = t.pointee.entries else { return -1 }
    var hash: UInt32 = 0
    return justMapProbe(h, t, buckets, entries, key, &hash)
}

nonisolated private func justMapRebuildBuckets(_ t: UnsafeMutablePointer<JustMapTable>) {
    let b = t.pointee.buckets.unsafelyUnwrapped
    let nb = Int(t.pointee.bucketMask) + 1
    var i = 0
    while i < nb { b[i] = -1; i &+= 1 }
    let entries = t.pointee.entries.unsafelyUnwrapped
    i = 0
    while i < Int(t.pointee.used) {
        let e = entries + i
        if !e.pointee.key.isUninitialized {
            let bi = Int(e.pointee.hash) & Int(t.pointee.bucketMask)
            e.pointee.next = b[bi]; b[bi] = Int32(i)
        }
        i &+= 1
    }
}

/// Make room for one more entry: compact tombstones away when nobody holds an index, else grow.
nonisolated private func justMapMakeRoom(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>) {
    let es = MemoryLayout<JustMapEntry>.stride
    if t.pointee.entries != nil, t.pointee.iterating == 0, t.pointee.live < t.pointee.used,
       Int(t.pointee.live) * 4 <= Int(t.pointee.cap) * 3 {
        let entries = t.pointee.entries.unsafelyUnwrapped
        var w = 0, r = 0
        while r < Int(t.pointee.used) {
            if !entries[r].key.isUninitialized { if w != r { entries[w] = entries[r] }; w &+= 1 }
            r &+= 1
        }
        t.pointee.used = Int32(w)
        justMapRebuildBuckets(t)
        return
    }
    let ncap = t.pointee.cap == 0 ? 4 : Int(t.pointee.cap) * 2
    let ne = justAlloc(h, bytes: ncap * es).bindMemory(to: JustMapEntry.self, capacity: ncap)
    if let old = t.pointee.entries {
        ne.update(from: old, count: Int(t.pointee.used))
        justDealloc(h, UnsafeMutableRawPointer(old), bytes: Int(t.pointee.cap) * es)
    }
    if let ob = t.pointee.buckets { justDealloc(h, UnsafeMutableRawPointer(ob), bytes: (Int(t.pointee.bucketMask) + 1) * 4) }
    t.pointee.entries = ne
    t.pointee.cap = Int32(ncap)
    t.pointee.bucketMask = Int32(ncap - 1)
    t.pointee.buckets = justAlloc(h, bytes: ncap * 4).bindMemory(to: Int32.self, capacity: ncap)
    justMapRebuildBuckets(t)
}

/// Map.prototype.set / Set.prototype.add storage. Consumes `value` always; consumes `key` unless the table is
/// weak (weak keys are borrowed: the table does not own them). A new key of -0 is stored as +0. If the key is
/// present only the value is replaced. Returns the entry index.
@discardableResult
nonisolated func justMapSet(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>, key: JustValue, value: JustValue) -> Int32 {
    let i = justMapPut(h, t, key: key, value: value)
    if t.pointee.flags & JustMapFlags.weak == 0 { justFree(h, key) }
    return i
}

/// justMapSet with `key` borrowed (PERF-MAPSET: the natives' form, no reference traffic when the key is present):
/// a strong table takes its own reference when it inserts the key. Consumes `value`. Returns the entry index.
@discardableResult
nonisolated func justMapPut(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>, key: JustValue, value: JustValue) -> Int32 {
    var hash: UInt32 = 0
    var hashed = false
    if t.pointee.live != 0, let buckets = t.pointee.buckets, let entries = t.pointee.entries {
        let found = justMapProbe(h, t, buckets, entries, key, &hash)
        if found >= 0 {
            justStore(&(entries + Int(found)).pointee.value, value, h)
            return found
        }
        hashed = true
    }
    if t.pointee.used == t.pointee.cap { justMapMakeRoom(h, t) }
    var k = key
    if k.isDouble && k.dbl == 0 { k = .int(0) }
    if t.pointee.flags & JustMapFlags.weak == 0 { justDup(k) }
    let i = Int(t.pointee.used)
    let e = t.pointee.entries.unsafelyUnwrapped + i
    if !hashed { hash = justMapHash(h, k) }                  // -0 and +0 hash alike: the probe's hash is k's
    let bi = Int(hash) & Int(t.pointee.bucketMask)
    e.initialize(to: JustMapEntry(key: k, value: value, hash: hash, next: t.pointee.buckets.unsafelyUnwrapped[bi]))
    t.pointee.buckets.unsafelyUnwrapped[bi] = Int32(i)
    t.pointee.used &+= 1
    t.pointee.live &+= 1
    return Int32(i)
}

nonisolated private func justMapKillEntry(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>, _ e: UnsafeMutablePointer<JustMapEntry>) {
    if t.pointee.flags & JustMapFlags.weak == 0 { justFree(h, e.pointee.key) }
    justFree(h, e.pointee.value)
    e.pointee.key = .uninitialized
    e.pointee.value = .undefined
    e.pointee.hash = 0
    e.pointee.next = -1
    t.pointee.live &-= 1
}

/// Removes `key`; true if it was present. (Weak tables: the caller drops the weak-table registration.)
nonisolated func justMapDelete(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>, _ key: JustValue) -> Bool {
    let i = justMapFind(h, t, key)
    if i < 0 { return false }
    justMapDeleteAt(h, t, i)
    return true
}
nonisolated func justMapDeleteAt(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>, _ idx: Int32) {
    let entries = t.pointee.entries.unsafelyUnwrapped, buckets = t.pointee.buckets.unsafelyUnwrapped
    let e = entries + Int(idx)
    let bi = Int(e.pointee.hash) & Int(t.pointee.bucketMask)
    if buckets[bi] == idx { buckets[bi] = e.pointee.next } else {
        var p = buckets[bi]
        while p >= 0 && entries[Int(p)].next != idx { p = entries[Int(p)].next }
        if p >= 0 { entries[Int(p)].next = e.pointee.next }
    }
    justMapKillEntry(h, t, e)
    if t.pointee.live == 0 && t.pointee.iterating == 0 { t.pointee.used = 0 }
}
/// Map.prototype.clear: live iterators keep their indices (every entry becomes a tombstone).
nonisolated func justMapClear(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>) {
    guard let entries = t.pointee.entries else { return }
    var i = 0
    while i < Int(t.pointee.used) {
        if !entries[i].key.isUninitialized { justMapKillEntry(h, t, entries + i) }
        i &+= 1
    }
    if let b = t.pointee.buckets {
        var k = 0
        while k <= Int(t.pointee.bucketMask) { b[k] = -1; k &+= 1 }
    }
    if t.pointee.iterating == 0 { t.pointee.used = 0 }
}
/// The entry at or after `*index` (live, in insertion order); advances `*index` past it. nil at the end.
/// The pointer is valid until the next mutation of the table.
@inline(__always) nonisolated func justMapNext(_ t: UnsafeMutablePointer<JustMapTable>, _ index: inout Int32) -> UnsafeMutablePointer<JustMapEntry>? {
    guard let entries = t.pointee.entries else { return nil }
    while index < t.pointee.used {
        let e = entries + Int(index)
        index &+= 1
        if !e.pointee.key.isUninitialized { return e }
    }
    return nil
}

nonisolated func justFreeMapTable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ t: UnsafeMutablePointer<JustMapTable>) {
    let es = MemoryLayout<JustMapEntry>.stride
    let weak = t.pointee.flags & JustMapFlags.weak != 0
    if let entries = t.pointee.entries {
        var i = 0
        while i < Int(t.pointee.used) {
            let e = entries + i
            if !e.pointee.key.isUninitialized {
                if weak { if justWeakIsRegistered(e.pointee.key) { justWeakRemoveValue(h, target: e.pointee.key, holder: UnsafeMutableRawPointer(o)) } }
                else { justFree(h, e.pointee.key) }
                justFree(h, e.pointee.value)
            }
            i &+= 1
        }
        justDealloc(h, UnsafeMutableRawPointer(entries), bytes: Int(t.pointee.cap) * es)
    }
    if let b = t.pointee.buckets { justDealloc(h, UnsafeMutableRawPointer(b), bytes: (Int(t.pointee.bucketMask) + 1) * 4) }
    justPayloadDelete(h, t)
}
nonisolated let justFinalizeMap: JustFinalizeFn = { hp, op in
    let o = justObjOf(op)
    if let t = justPayloadPtr(o, JustMapTable.self) { justFreeMapTable(justHeapOf(hp), o, t) }
}
/// Strong tables visit keys and values. Weak tables visit nothing here: the collector (Cycles.swift) handles
/// their values itself under the ephemeron rule (a value is a child of map AND key).
nonisolated let justTraceMap: JustTraceFn = { _, op, visit, ctx in
    guard let t = justPayloadPtr(justObjOf(op), JustMapTable.self), t.pointee.flags & JustMapFlags.weak == 0,
          let entries = t.pointee.entries else { return }
    var i = 0
    while i < Int(t.pointee.used) {
        let e = entries + i
        if !e.pointee.key.isUninitialized { justVisitValue(visit, ctx, e.pointee.key); justVisitValue(visit, ctx, e.pointee.value) }
        i &+= 1
    }
}

// MARK: Map / Set iterators

/// `b` of a map/set iterator: next entry index | kind << 32 | done << 40.
nonisolated enum JustIterKind { static let keys: UInt64 = 0; static let values: UInt64 = 1; static let entries: UInt64 = 2 }
@inline(__always) nonisolated func justMapIterIndex(_ o: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(truncatingIfNeeded: o.pointee.b) }
@inline(__always) nonisolated func justMapIterKind(_ o: UnsafeMutablePointer<JustObject>) -> UInt64 { (o.pointee.b >> 32) & 0xFF }
@inline(__always) nonisolated func justMapIterDone(_ o: UnsafeMutablePointer<JustObject>) -> Bool { o.pointee.b & (1 << 40) != 0 }

/// Iterator over `map` (borrowed; the iterator holds a reference and pins the table's indices while live).
nonisolated func justNewMapIterator(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, class cls: JustClass,
                                    map: UnsafeMutablePointer<JustObject>, kind: UInt64) -> JustValue {
    map.pointee.rc &+= 1
    justMapTable(map).pointee.iterating &+= 1
    return justNewWithPayload(h, proto: proto, class: cls.rawValue, a: JustValue.obj(map).bits, b: kind << 32)
}
/// The next live entry, or nil once exhausted (the iterator then lets go of the map). Valid until the next table mutation.
nonisolated func justMapIteratorNext(_ h: JustHeapPtr, _ it: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustMapEntry>? {
    if justMapIterDone(it) { return nil }
    let map = JustValue(bits: it.pointee.a).objPtr
    let t = justMapTable(map)
    var idx = justMapIterIndex(it)
    if let e = justMapNext(t, &idx) {
        it.pointee.b = (it.pointee.b & ~0xFFFF_FFFF) | UInt64(UInt32(bitPattern: idx))
        return e
    }
    it.pointee.b |= 1 << 40
    it.pointee.a = JustValue.undefined.bits
    t.pointee.iterating &-= 1
    justFree(h, .obj(map))
    return nil
}
nonisolated let justFinalizeMapIterator: JustFinalizeFn = { hp, op in
    let o = justObjOf(op)
    // The map may be garbage of the same collection and already finalized (CORE-12): then its table is gone.
    if !justMapIterDone(o), !justCycleDying(JustValue(bits: o.pointee.a).objPtr) {
        justMapTable(JustValue(bits: o.pointee.a).objPtr).pointee.iterating &-= 1
    }
    justFree(justHeapOf(hp), JustValue(bits: o.pointee.a))
}

// MARK: Iterator helpers, WrapForValidIterator, AsyncFromSyncIterator

nonisolated enum JustIterHelperKind { static let map: UInt8 = 0, filter: UInt8 = 1, take: UInt8 = 2, drop: UInt8 = 3, flatMap: UInt8 = 4, concat: UInt8 = 5, wrap: UInt8 = 6, asyncFromSync: UInt8 = 7 }
nonisolated enum JustIterHelperState { static let suspendedStart: UInt8 = 0, suspendedYield: UInt8 = 1, executing: UInt8 = 2, completed: UInt8 = 3 }
/// Every JustValue is owned (a completed helper keeps nothing alive: `justIterRecordRelease`).
nonisolated struct JustIterRecord {
    var iterator: JustValue          // [[UnderlyingIterator]] / [[Iterated]]
    var nextMethod: JustValue
    var fn: JustValue                // mapper / predicate
    var inner: JustValue             // flatMap / concat: the iterator being drained
    var innerNext: JustValue
    var items: UnsafeMutablePointer<JustValue>?   // concat: [open0, iterable0, open1, iterable1, ...], owned
    var counter: Double
    var remaining: Double            // take / drop (+inf allowed)
    var itemCount: Int32
    var itemIndex: Int32
    var kind: UInt8
    var state: UInt8
    var innerAlive: Bool
}
nonisolated func justNewIterRecordObject(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, class cls: JustClass, kind: UInt8) -> JustValue {
    let r = justPayloadNew(h, JustIterRecord.self)
    r.pointee.iterator = .undefined; r.pointee.nextMethod = .undefined; r.pointee.fn = .undefined
    r.pointee.inner = .undefined; r.pointee.innerNext = .undefined
    r.pointee.kind = kind
    return justNewWithPayload(h, proto: proto, class: cls.rawValue, a: UInt64(UInt(bitPattern: r)), b: 0)
}
@inline(__always) nonisolated func justIterRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustIterRecord> { justPayload(o, JustIterRecord.self) }
nonisolated func justIterRecordClearInner(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustIterRecord>) {
    justStore(&r.pointee.inner, .undefined, h); justStore(&r.pointee.innerNext, .undefined, h); r.pointee.innerAlive = false
}
/// Drops every reference (called on completion and by finalize); the record stays valid.
nonisolated func justIterRecordRelease(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustIterRecord>) {
    justIterRecordClearInner(h, r)
    justStore(&r.pointee.iterator, .undefined, h); justStore(&r.pointee.nextMethod, .undefined, h); justStore(&r.pointee.fn, .undefined, h)
    if let items = r.pointee.items {
        var i = 0
        while i < Int(r.pointee.itemCount) { justFree(h, items[i]); i &+= 1 }
        justDealloc(h, UnsafeMutableRawPointer(items), bytes: Int(r.pointee.itemCount) * 8)
        r.pointee.items = nil; r.pointee.itemCount = 0
    }
}
/// Gives the record `n` item slots (concat); the values are moved in (consumed).
nonisolated func justIterRecordSetItems(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustIterRecord>, _ items: UnsafePointer<JustValue>, _ n: Int) {
    let p = justAlloc(h, bytes: max(n, 1) * 8).bindMemory(to: JustValue.self, capacity: max(n, 1))
    p.update(from: items, count: n)
    r.pointee.items = p; r.pointee.itemCount = Int32(n)
}
nonisolated let justFinalizeIterRecord: JustFinalizeFn = { hp, op in
    guard let r = justPayloadPtr(justObjOf(op), JustIterRecord.self) else { return }
    let h = justHeapOf(hp)
    justIterRecordRelease(h, r)
    justPayloadDelete(h, r)
}
nonisolated let justTraceIterRecord: JustTraceFn = { _, op, visit, ctx in
    guard let r = justPayloadPtr(justObjOf(op), JustIterRecord.self) else { return }
    justVisitValue(visit, ctx, r.pointee.iterator); justVisitValue(visit, ctx, r.pointee.nextMethod); justVisitValue(visit, ctx, r.pointee.fn)
    justVisitValue(visit, ctx, r.pointee.inner); justVisitValue(visit, ctx, r.pointee.innerNext)
    if let items = r.pointee.items {
        var i = 0
        while i < Int(r.pointee.itemCount) { justVisitValue(visit, ctx, items[i]); i &+= 1 }
    }
}

// MARK: RegExp and RegExp String Iterator

/// [[OriginalSource]] / [[OriginalFlags]] and the compiled program. The compiled blob is malloc'd by the RegExp
/// package (`compiled`, `compiledBytes`) and freed with free() here.
nonisolated struct JustRegExpRecord {
    var source: JustValue            // owned string
    var flagsText: JustValue         // owned string
    var compiled: UnsafeMutableRawPointer?
    var compiledBytes: Int32
    var prefilter: RegExpPrefilter   // borrows its optional dispatch table from the compiled allocation
    var flagBits: UInt32             // d g i m s u v y as JustRegExpFlag bits
}
nonisolated enum JustRegExpFlag { static let hasIndices: UInt32 = 1, global: UInt32 = 2, ignoreCase: UInt32 = 4, multiline: UInt32 = 8,
                                  dotAll: UInt32 = 16, unicode: UInt32 = 32, unicodeSets: UInt32 = 64, sticky: UInt32 = 128 }
/// Takes ownership of `source`, `flagsText` and `compiled` (malloc'd or nil).
nonisolated func justNewRegExpObject(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, source: JustValue, flagsText: JustValue,
                                     flagBits: UInt32, compiled: UnsafeMutableRawPointer?, compiledBytes: Int) -> JustValue {
    let r = justPayloadNew(h, JustRegExpRecord.self)
    r.pointee.source = source; r.pointee.flagsText = flagsText
    r.pointee.compiled = compiled; r.pointee.compiledBytes = Int32(compiledBytes); r.pointee.flagBits = flagBits
    r.pointee.prefilter = RegExpPrefilter(code: justRegExpCode(r), flags: justRegExpCompilerFlags(flagBits))
    return justNewWithPayload(h, proto: proto, class: JustClass.regexp.rawValue, a: UInt64(UInt(bitPattern: r)), b: 0)
}
@inline(__always) nonisolated func justRegExpRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustRegExpRecord> { justPayload(o, JustRegExpRecord.self) }
nonisolated let justFinalizeRegExp: JustFinalizeFn = { hp, op in
    guard let r = justPayloadPtr(justObjOf(op), JustRegExpRecord.self) else { return }
    let h = justHeapOf(hp)
    justFree(h, r.pointee.source); justFree(h, r.pointee.flagsText)
    if let c = r.pointee.compiled { free(c) }
    justPayloadDelete(h, r)
}
nonisolated let justTraceRegExp: JustTraceFn = { _, op, visit, ctx in
    guard let r = justPayloadPtr(justObjOf(op), JustRegExpRecord.self) else { return }
    justVisitValue(visit, ctx, r.pointee.source); justVisitValue(visit, ctx, r.pointee.flagsText)
}

nonisolated struct JustRegExpIterRecord {
    var regexp: JustValue            // owned
    var string: JustValue            // owned
    var flags: UInt32                // bit0 global, bit1 unicode, bit2 done
}
nonisolated func justNewRegExpIterator(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, regexp: JustValue, string: JustValue,
                                       global: Bool, unicode: Bool) -> JustValue {
    let r = justPayloadNew(h, JustRegExpIterRecord.self)
    r.pointee.regexp = regexp; r.pointee.string = string
    r.pointee.flags = (global ? 1 : 0) | (unicode ? 2 : 0)
    return justNewWithPayload(h, proto: proto, class: JustClass.regexpStringIterator.rawValue, a: UInt64(UInt(bitPattern: r)), b: 0)
}
@inline(__always) nonisolated func justRegExpIterRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustRegExpIterRecord> { justPayload(o, JustRegExpIterRecord.self) }
nonisolated let justFinalizeRegExpIter: JustFinalizeFn = { hp, op in
    guard let r = justPayloadPtr(justObjOf(op), JustRegExpIterRecord.self) else { return }
    let h = justHeapOf(hp)
    justFree(h, r.pointee.regexp); justFree(h, r.pointee.string)
    justPayloadDelete(h, r)
}
nonisolated let justTraceRegExpIter: JustTraceFn = { _, op, visit, ctx in
    guard let r = justPayloadPtr(justObjOf(op), JustRegExpIterRecord.self) else { return }
    justVisitValue(visit, ctx, r.pointee.regexp); justVisitValue(visit, ctx, r.pointee.string)
}

// MARK: ArrayBuffer / SharedArrayBuffer / views

/// Raw bytes of an ArrayBuffer or SharedArrayBuffer (the API on top is BLT-12's). `dealloc` (with `opaque`)
/// releases externally owned bytes; nil means the bytes came from malloc.
typealias JustBufferDealloc = @convention(c) (UnsafeMutableRawPointer? /*data*/, Int /*byteLength*/, UnsafeMutableRawPointer? /*opaque*/) -> Void
nonisolated struct JustBufferRecord {
    var data: UnsafeMutableRawPointer?
    var byteLength: Int
    var maxByteLength: Int           // == byteLength unless resizable
    var dealloc: JustBufferDealloc?
    var opaque: UnsafeMutableRawPointer?
    var flags: UInt32                // JustBufferFlag
}
nonisolated enum JustBufferFlag { static let detached: UInt32 = 1, shared: UInt32 = 2, resizable: UInt32 = 4, external: UInt32 = 8 }
@inline(__always) nonisolated func justBufferRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustBufferRecord> { justPayload(o, JustBufferRecord.self) }

/// New buffer object over `data` (malloc'd, `byteLength` bytes; ownership passes) of class arrayBuffer/sharedArrayBuffer.
nonisolated func justNewBufferObject(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, class cls: JustClass,
                                     data: UnsafeMutableRawPointer?, byteLength: Int, maxByteLength: Int? = nil,
                                     dealloc: JustBufferDealloc? = nil, opaque: UnsafeMutableRawPointer? = nil) -> JustValue {
    let r = justPayloadNew(h, JustBufferRecord.self)
    r.pointee.data = data; r.pointee.byteLength = byteLength; r.pointee.maxByteLength = maxByteLength ?? byteLength
    r.pointee.dealloc = dealloc; r.pointee.opaque = opaque
    if cls == .sharedArrayBuffer { r.pointee.flags |= JustBufferFlag.shared }
    if maxByteLength != nil { r.pointee.flags |= JustBufferFlag.resizable }
    if dealloc != nil { r.pointee.flags |= JustBufferFlag.external }
    return justNewWithPayload(h, proto: proto, class: cls.rawValue, a: UInt64(UInt(bitPattern: r)), b: 0)
}
/// Detach: releases the bytes, length 0.
nonisolated func justBufferDetach(_ r: UnsafeMutablePointer<JustBufferRecord>) {
    if let d = r.pointee.data {
        if let release = r.pointee.dealloc { release(d, r.pointee.byteLength, r.pointee.opaque) }
        else if r.pointee.flags & JustBufferFlag.external == 0 { free(d) }
    }
    r.pointee.data = nil; r.pointee.byteLength = 0; r.pointee.flags |= JustBufferFlag.detached
}
nonisolated let justFinalizeBuffer: JustFinalizeFn = { hp, op in
    guard let r = justPayloadPtr(justObjOf(op), JustBufferRecord.self) else { return }
    if r.pointee.flags & JustBufferFlag.detached == 0 { justBufferDetach(r) }
    justPayloadDelete(justHeapOf(hp), r)
}

/// A typed-array or DataView window onto a buffer (the element loops are BLT-12's).
nonisolated struct JustViewRecord {
    var buffer: UnsafeMutablePointer<JustObject>   // owned reference to the ArrayBuffer/SharedArrayBuffer object
    var byteOffset: Int
    var length: Int                  // elements (typed array) or bytes (DataView); ignored when lengthTracking
    var flags: UInt32                // bit0 lengthTracking (auto length over a resizable buffer)
}
/// `buffer` is borrowed (the view takes its own reference).
nonisolated func justNewViewObject(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, class cls: UInt16,
                                   buffer: UnsafeMutablePointer<JustObject>, byteOffset: Int, length: Int, lengthTracking: Bool) -> JustValue {
    let r = justPayloadNew(h, JustViewRecord.self)
    buffer.pointee.rc &+= 1
    r.pointee.buffer = buffer; r.pointee.byteOffset = byteOffset; r.pointee.length = length
    r.pointee.flags = lengthTracking ? 1 : 0
    return justNewWithPayload(h, proto: proto, class: cls, a: UInt64(UInt(bitPattern: r)), b: 0)
}
@inline(__always) nonisolated func justViewRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustViewRecord> { justPayload(o, JustViewRecord.self) }
nonisolated let justFinalizeView: JustFinalizeFn = { hp, op in
    guard let r = justPayloadPtr(justObjOf(op), JustViewRecord.self) else { return }
    let h = justHeapOf(hp)
    justFree(h, .obj(r.pointee.buffer))
    justPayloadDelete(h, r)
}
nonisolated let justTraceView: JustTraceFn = { _, op, visit, ctx in
    guard let r = justPayloadPtr(justObjOf(op), JustViewRecord.self) else { return }
    visit(ctx, JustValue.obj(r.pointee.buffer).bits)
}

// MARK: WeakRef and FinalizationRegistry (storage; the clearing protocol is CORE-12's weak table)

nonisolated func justNewWeakRef(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, target: JustValue) -> JustValue {
    justNewWithPayload(h, proto: proto, class: JustClass.weakRef.rawValue, a: target.bits, b: 0)
}
/// The target (borrowed), or .undefined once the weak table cleared it.
@inline(__always) nonisolated func justWeakRefTarget(_ o: UnsafeMutablePointer<JustObject>) -> JustValue { JustValue(bits: o.pointee.a) }
nonisolated let justFinalizeWeakRef: JustFinalizeFn = { hp, op in
    let o = justObjOf(op)
    let t = JustValue(bits: o.pointee.a)
    if justWeakIsRegistered(t) {          // the target's flag: a weak reference always points at a live target
        justWeakRemoveValue(justHeapOf(hp), target: t, holder: UnsafeMutableRawPointer(o))
    }
}

/// One registration: `target` and `token` are weak (bits, 0 = none); `held` is owned.
nonisolated struct JustFinCell { var target: UInt64; var held: JustValue; var token: UInt64 }
nonisolated struct JustFinRegRecord {
    var cleanup: JustValue           // owned callback
    var cells: UnsafeMutablePointer<JustFinCell>?
    var count: Int32
    var cap: Int32
    var cleanupPending: Bool
}
nonisolated func justNewFinRegObject(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, cleanup: JustValue) -> JustValue {
    let r = justPayloadNew(h, JustFinRegRecord.self)
    r.pointee.cleanup = cleanup
    return justNewWithPayload(h, proto: proto, class: JustClass.finalizationRegistry.rawValue, a: UInt64(UInt(bitPattern: r)), b: 0)
}
@inline(__always) nonisolated func justFinRegRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustFinRegRecord> { justPayload(o, JustFinRegRecord.self) }
/// `held` is consumed. Returns the cell index.
@discardableResult
nonisolated func justFinRegAdd(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustFinRegRecord>, target: UInt64, held: JustValue, token: UInt64) -> Int32 {
    if r.pointee.count == r.pointee.cap {
        let ncap = r.pointee.cap == 0 ? 4 : Int(r.pointee.cap) * 2
        let n = justAlloc(h, bytes: ncap * MemoryLayout<JustFinCell>.stride).bindMemory(to: JustFinCell.self, capacity: ncap)
        if let old = r.pointee.cells {
            n.update(from: old, count: Int(r.pointee.count))
            justDealloc(h, UnsafeMutableRawPointer(old), bytes: Int(r.pointee.cap) * MemoryLayout<JustFinCell>.stride)
        }
        r.pointee.cells = n; r.pointee.cap = Int32(ncap)
    }
    let i = Int(r.pointee.count)
    (r.pointee.cells.unsafelyUnwrapped + i).initialize(to: JustFinCell(target: target, held: held, token: token))
    r.pointee.count &+= 1
    return Int32(i)
}
/// Removes cell `i` (order not kept); frees its held value.
nonisolated func justFinRegRemoveAt(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustFinRegRecord>, _ i: Int) {
    let c = r.pointee.cells.unsafelyUnwrapped
    justFree(h, c[i].held)
    r.pointee.count &-= 1
    c[i] = c[Int(r.pointee.count)]
}
nonisolated let justFinalizeFinReg: JustFinalizeFn = { hp, op in
    let o = justObjOf(op)
    guard let r = justPayloadPtr(o, JustFinRegRecord.self) else { return }
    let h = justHeapOf(hp)
    if let c = r.pointee.cells {
        var i = 0
        while i < Int(r.pointee.count) {
            let tv = JustValue(bits: c[i].target), kv = JustValue(bits: c[i].token)
            if c[i].target != 0 && justWeakIsRegistered(tv) { justWeakRemoveValue(h, target: tv, holder: UnsafeMutableRawPointer(o)) }
            if c[i].token != 0 && justWeakIsRegistered(kv) { justWeakRemoveValue(h, target: kv, holder: UnsafeMutableRawPointer(o)) }
            justFree(h, c[i].held)
            i &+= 1
        }
        justDealloc(h, UnsafeMutableRawPointer(c), bytes: Int(r.pointee.cap) * MemoryLayout<JustFinCell>.stride)
    }
    justFree(h, r.pointee.cleanup)
    justPayloadDelete(h, r)
}
nonisolated let justTraceFinReg: JustTraceFn = { _, op, visit, ctx in
    guard let r = justPayloadPtr(justObjOf(op), JustFinRegRecord.self) else { return }
    justVisitValue(visit, ctx, r.pointee.cleanup)
    if let c = r.pointee.cells {
        var i = 0
        while i < Int(r.pointee.count) { justVisitValue(visit, ctx, c[i].held); i &+= 1 }
    }
}

// MARK: Class table rows

/// Fills the payload classes' rows (flags, finalize, trace) in a fresh class table. Called by justInitBuiltinClasses.
nonisolated func justInitPayloadClasses(_ t: UnsafeMutablePointer<JustClassInfo>) {
    func row(_ c: JustClass, _ flags: JustClassFlags, fin: JustFinalizeFn?, trace: JustTraceFn?) {
        let p = t + Int(c.rawValue)
        p.pointee.flags.formUnion(flags)
        p.pointee.finalize = fin
        p.pointee.trace = trace
    }
    for c in [JustClass.number, .string, .boolean, .symbol, .bigint] { row(c, [.hasPayload], fin: justFinalizeValueA, trace: justTraceValueA) }
    justInitStringClass(t)                                   // BLT-18: String exotic object
    row(.date, [], fin: nil, trace: nil)
    row(.forInIterator, [.hasPayload], fin: justFinalizeForIn, trace: nil)
    row(.proxy, [.hasPayload], fin: justFinalizeProxy, trace: justTraceProxy)
    row(.promise, [.hasPayload], fin: justFinalizePromise, trace: justTracePromise)
    for c in [JustClass.map, .set, .weakMap, .weakSet] { row(c, [.hasPayload], fin: justFinalizeMap, trace: justTraceMap) }
    for c in [JustClass.mapIterator, .setIterator] { row(c, [.hasPayload], fin: justFinalizeMapIterator, trace: justTraceValueA) }
    for c in [JustClass.arrayIterator, .stringIterator] { row(c, [.hasPayload], fin: justFinalizeValueA, trace: justTraceValueA) }
    for c in [JustClass.iteratorHelper, .wrapForValidIterator, .asyncFromSyncIterator] {
        row(c, [.hasPayload], fin: justFinalizeIterRecord, trace: justTraceIterRecord)
    }
    row(.regexp, [.hasPayload], fin: justFinalizeRegExp, trace: justTraceRegExp)
    row(.regexpStringIterator, [.hasPayload], fin: justFinalizeRegExpIter, trace: justTraceRegExpIter)
    row(.intlObject, [.hasPayload], fin: justFinalizeIntl, trace: justTraceIntl)          // BLT-33 (Builtins/IntlCore.swift)
    for c in [JustClass.arrayBuffer, .sharedArrayBuffer] { row(c, [.hasPayload], fin: justFinalizeBuffer, trace: nil) }
    let views: [JustClass] = [.dataView, .uint8ClampedArray, .int8Array, .uint8Array, .int16Array, .uint16Array, .int32Array, .uint32Array,
                              .float16Array, .float32Array, .float64Array, .bigInt64Array, .bigUint64Array]
    for c in views { row(c, [.hasPayload], fin: justFinalizeView, trace: justTraceView) }
    justInitTypedArrayClasses(t)                             // BLT-13: integer-indexed exotic objects
    row(.weakRef, [.hasPayload], fin: justFinalizeWeakRef, trace: nil)
    row(.finalizationRegistry, [.hasPayload], fin: justFinalizeFinReg, trace: justTraceFinReg)
    for c in [JustClass.disposableStack, .asyncDisposableStack] { row(c, [.hasPayload], fin: justFinalizeValueA, trace: justTraceValueA) }   // T262-DISP
    // Default prototypes that already exist as intrinsics; the BLT packages append the rest of the
    // JustIntrinsic cases and set their rows' protoSlot next to the case.
    (t + Int(JustClass.promise.rawValue)).pointee.protoSlot = JustIntrinsic.promiseProto.rawValue
    (t + Int(JustClass.regexp.rawValue)).pointee.protoSlot = JustIntrinsic.regexpProto.rawValue
    (t + Int(JustClass.arrayIterator.rawValue)).pointee.protoSlot = JustIntrinsic.arrayIteratorProto.rawValue
    (t + Int(JustClass.generator.rawValue)).pointee.protoSlot = JustIntrinsic.generatorProto.rawValue
    (t + Int(JustClass.asyncGenerator.rawValue)).pointee.protoSlot = JustIntrinsic.asyncGeneratorProto.rawValue
}
