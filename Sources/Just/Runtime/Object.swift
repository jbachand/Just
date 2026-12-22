// Object.swift — JUST_PORT.md §2.3 (Core v2 contract; owner after CORE-00: CORE-05).
// The object record v2 (exactly 64 bytes + 4 inline slots), allocation and the free path.

import Foundation

/// JustObject v2. EXACTLY 64 bytes (asserted by a test), followed by `justInlineSlots` = 4 inline value
/// slots in the same allocation (96 B total); native closures add nData data slots after those.
nonisolated struct JustObject {
    var rc: Int32                                   //  0  the only count
    var classID: UInt16                             //  4  JustClass raw value or a registered host class
    var flags: UInt8                                //  6  JustObjFlags
    var realm: UInt8                                //  7  creating realm (h.realms[realm])
    var gcPrev: UnsafeMutablePointer<JustObject>?   //  8  live list (cycle-collector input)
    var gcNext: UnsafeMutablePointer<JustObject>?   // 16  live list; also the free worklist link
    var shape: UnsafeMutablePointer<JustShape>      // 24  keys, per-property flags, [[Prototype]], extensible
    var slots: UnsafeMutablePointer<JustValue>?     // 32  out-of-line property slots (index >= 4)
    var slotCap: UInt32                             // 40  capacity of `slots`
    var u32: UInt32                                 // 44  per class: functions = name atom; Array/Arguments = length
    var a: UInt64                                   // 48  per class payload word A (see JustClass docs)
    var b: UInt64                                   // 56  per class payload word B
}

/// Per-class use of u32/a/b (the authoritative list; CORE-05 documents each new class here):
///   .object                    unused (0)
///   .array, .arguments         a = elements ptr (JustValue*), b = count | cap << 32, u32 = length;
///                              JustObjFlags.dictElements => a = JustDictElements*
///   .mappedArguments           as .arguments + b high = JustVarRef** for mapped slots
///   .error                     u32 = JustErrorType (CORE-08), a = captured frames (CORE-09), 0 today
///   .bytecodeFunction          a = UnsafeMutablePointer<JustCode>, b = var-ref array (count = code.closureVarCount), u32 = name atom
///   .nativeFunction            a = JustNativeFn bit pattern, b = JustNativeMeta, u32 = name atom;
///                              meta.nData data slots follow the 4 inline slots
///   .boundFunction             a = JustBoundRecord*, u32 = name atom
///   .number/.string/.boolean/.symbol/.bigint wrappers, .date
///                              a = the primitive's JustValue bits (Date: the time value as double bits)
///   forInIterator              a = JustKeyList* (shared), b = next index
///   map/set/weakMap/weakSet    a = JustMapTable*;  mapIterator/setIterator: a = map object, b = index | kind<<32 | done<<40
///   arrayIterator/stringIterator  a = iterated value (owned), b = class word
///   every other builtin class  a = pointer to its payload record (Payloads.swift header lists them), b = class-specific word
///   host classes               a = host payload pointer, b = host word (DOM: interface id | flags)
nonisolated enum JustObjFlags {
    static let lazyPrototype: UInt8   = 1 << 0   // `prototype` not yet materialised (prototype bit0)
    static let lazyNameLength: UInt8  = 1 << 1   // `name`/`length` synthesised on first own-key observation
    static let hasWeakRefs: UInt8     = 1 << 2   // in the heap weak table
    static let membersPending: UInt8  = 1 << 3   // lazy IDL prototype: reify before any own-key observation
    static let dictElements: UInt8    = 1 << 4
    static let immutableProto: UInt8  = 1 << 5   // Object.prototype, window
    static let gcMark: UInt8          = 1 << 6   // collector
    static let gcBuffered: UInt8      = 1 << 7   // collector candidate buffer
}

/// In-object properties (V8): the first justInlineSlots values live in the record itself, right after
/// the 64-byte header (a 96-byte record): a read is one load off the object.
nonisolated let justInlineSlots = 4
nonisolated let justRecordBytes = MemoryLayout<JustObject>.stride + justInlineSlots * MemoryLayout<JustValue>.stride

@inline(__always) nonisolated func justSlot(_ o: UnsafeMutablePointer<JustObject>, _ i: Int) -> UnsafeMutablePointer<JustValue> {
    if i < 4 { return (UnsafeMutableRawPointer(o) + MemoryLayout<JustObject>.stride).assumingMemoryBound(to: JustValue.self) + i }
    return o.pointee.slots.unsafelyUnwrapped + (i &- 4)
}

/// The class payload record a word `a` points at.
@inline(__always) nonisolated func justPayload<T>(_ o: UnsafeMutablePointer<JustObject>, _: T.Type) -> UnsafeMutablePointer<T> {
    UnsafeMutablePointer<T>(bitPattern: UInt(o.pointee.a)).unsafelyUnwrapped
}

// MARK: Allocation (the prototype's hot path)

/// A new object with refcount 1 on `shape` (shape count taken), class `cls`, payload words zero.
/// The VM's allocation path; `justNewObject(h, proto:class:)` is the contract entry on top of it.
@inline(__always) nonisolated func justNewObjectOnShape(_ h: JustHeapPtr, _ shape: UnsafeMutablePointer<JustShape>,
                                                        classID cls: UInt16, flags: UInt8 = 0) -> UnsafeMutablePointer<JustObject> {
    let p: UnsafeMutablePointer<JustObject>
    if let f = h.pointee.freeObjects, !h.pointee.useMalloc {
        h.pointee.freeObjects = f.pointee.gcNext
        p = f
    } else {
        p = UnsafeMutableRawPointer(malloc(justRecordBytes)!).bindMemory(to: JustObject.self, capacity: 1)
        h.pointee.bytesSinceCycle &+= justRecordBytes     // growth, not reuse, counts toward a collection (CORE-12)
        justCycleNoteGrowth(h)
    }
    shape.pointee.rc &+= 1
    let head = h.pointee.gcHead
    p.initialize(to: JustObject(rc: 1, classID: cls, flags: flags, realm: h.pointee.realmIndex, gcPrev: nil, gcNext: head,
                                shape: shape, slots: nil, slotCap: 0, u32: 0, a: 0, b: 0))
    if let hd = head { hd.pointee.gcPrev = p }
    h.pointee.gcHead = p
    h.pointee.liveObjects &+= 1
    return p
}

// justFreeObject (the iterative free) lives in Free.swift (CORE-01).

// MARK: Contract entries

/// New ordinary object, rc 1 (owned). Shape = the realm's root for (proto, class).
nonisolated func justNewObject(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, class cls: JustClass = .object) -> UnsafeMutablePointer<JustObject> {
    let classKey: UInt16 = justClassIsExotic(h, cls.rawValue) ? cls.rawValue : 0
    return justNewObjectOnShape(h, justRootShape(h, proto: proto, classKey: classKey), classID: cls.rawValue)
}

nonisolated func justNewObjectValue(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, class cls: JustClass = .object) -> JustValue {
    .obj(justNewObject(h, proto: proto, class: cls))
}

/// Object whose prototype comes from newTarget.prototype (GetPrototypeFromConstructor with realm fallback).
nonisolated func justNewFromConstructor(_ h: JustHeapPtr, newTarget: JustValue, fallback: JustIntrinsic, class cls: JustClass) -> JustValue {
    var proto: UnsafeMutablePointer<JustObject>? = nil
    if newTarget.isObj {
        let pv = justGet(h, newTarget.objPtr, JA.prototype)
        if pv.isException { return pv }
        if pv.isObj { proto = pv.objPtr }
        let o = justNewObjectValue(h, proto: proto ?? justIntrinsicObject(h, fallback), class: cls)
        justFree(h, pv)
        return o
    }
    return justNewObjectValue(h, proto: justIntrinsicObject(h, fallback), class: cls)
}

/// Object with a payload record already allocated by the caller (ownership passes to the object; class finalize frees it).
nonisolated func justNewWithPayload(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, class cls: UInt16,
                                    a: UInt64, b: UInt64) -> JustValue {
    let classKey: UInt16 = justClassIsExotic(h, cls) ? cls : 0
    let o = justNewObjectOnShape(h, justRootShape(h, proto: proto, classKey: classKey), classID: cls)
    o.pointee.a = a; o.pointee.b = b
    return .obj(o)
}

// justNewArray / justNewArrayFrom / justArrayPush live in Elements.swift (CORE-16).

/// IsArray (sees through proxies; -1 revoked).
nonisolated func justIsArray(_ h: JustHeapPtr, _ v: JustValue) -> Int32 {
    guard v.isObj else { return 0 }
    let c = v.objPtr.pointee.classID
    if c == JustClass.array.rawValue { return 1 }
    if c == JustClass.proxy.rawValue { return justProxyIsArray(h, v.objPtr) }   // BLT-08 (Builtins/Proxy.swift)
    return 0
}

/// The one trap for contract bodies whose package has not landed: a clear message naming the owner.
nonisolated func justUnimplemented(_ package: StaticString, _ what: StaticString, file: StaticString = #fileID, line: UInt = #line) -> Never {
    fatalError("\(package): not implemented (\(what))", file: file, line: line)
}
