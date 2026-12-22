// Native.swift — JUST_PORT.md §2.11 (Core v2 contract; owner after CORE-00: CORE-14).
// THE native-call ABI v2 (D14): the prototype's thin C function pointer + the callee.

import Foundation

/// THE native ABI. Args borrowed (in place on the caller's stack), result owned.
/// argc: low 30 bits = count, bit 30 = [[Construct]] (then `this` = new.target).
/// Throw: set h.exception (justThrow*) and return JustValue.exception.bits.
typealias JustNativeFn = @convention(c) (_ h: UnsafeMutableRawPointer, _ this: UInt64, _ argv: UnsafeMutableRawPointer,
                                         _ argc: Int32, _ callee: UnsafeMutableRawPointer) -> UInt64
nonisolated enum JustCallBits { static let construct: Int32 = 1 << 30; static let countMask: Int32 = (1 << 30) - 1 }

/// Packed in a native function's `b` word.
nonisolated struct JustNativeMeta { var magic: Int16; var length: UInt16; var flags: UInt8; var nData: UInt8; var pad: UInt16 }
nonisolated struct JustNativeFlags: OptionSet {
    let rawValue: UInt8
    static let constructor = JustNativeFlags(rawValue: 1 << 0)
    static let ctorOrFunc = JustNativeFlags(rawValue: 1 << 1)        // callable both ways
    static let getter = JustNativeFlags(rawValue: 1 << 2)
    static let setter = JustNativeFlags(rawValue: 1 << 3)
    static let keepsAccessorPrefix = JustNativeFlags(rawValue: 1 << 4)
    static let hostIndex = JustNativeFlags(rawValue: 1 << 5)
}

/// borrowed; .undefined if absent
@inline(__always) nonisolated func justArg(_ argv: UnsafeMutableRawPointer, _ argc: Int32, _ i: Int) -> JustValue {
    i < Int(argc & JustCallBits.countMask) ? JustValue(bits: argv.load(fromByteOffset: i &* 8, as: UInt64.self)) : .undefined
}
@inline(__always) nonisolated func justArgc(_ argc: Int32) -> Int { Int(argc & JustCallBits.countMask) }
@inline(__always) nonisolated func justIsConstruct(_ argc: Int32) -> Bool { argc & JustCallBits.construct != 0 }
@inline(__always) nonisolated func justHeap(_ hp: UnsafeMutableRawPointer) -> JustHeapPtr { hp.assumingMemoryBound(to: JustHeap.self) }
@inline(__always) nonisolated func justCallee(_ c: UnsafeMutableRawPointer) -> UnsafeMutablePointer<JustObject> {
    c.assumingMemoryBound(to: JustObject.self)
}
@inline(__always) nonisolated func justNativeMetaOf(_ o: UnsafeMutablePointer<JustObject>) -> JustNativeMeta {
    unsafeBitCast(o.pointee.b, to: JustNativeMeta.self)
}
@inline(__always) nonisolated func justMagic(_ c: UnsafeMutableRawPointer) -> Int16 { justNativeMetaOf(justCallee(c)).magic }
/// Data slot i of a native function record (after the 4 inline property slots).
@inline(__always) nonisolated func justDataSlot(_ o: UnsafeMutablePointer<JustObject>, _ i: Int) -> UnsafeMutablePointer<JustValue> {
    (UnsafeMutableRawPointer(o) + justRecordBytes).assumingMemoryBound(to: JustValue.self) + i
}
/// Data slot i of a native closure (owned by the function; read borrowed, replace with justFree + store).
@inline(__always) nonisolated func justData(_ c: UnsafeMutableRawPointer, _ i: Int) -> UnsafeMutablePointer<JustValue> {
    justDataSlot(justCallee(c), i)
}
/// The function's native body (word a).
@inline(__always) nonisolated func justNativeFnOf(_ o: UnsafeMutablePointer<JustObject>) -> JustNativeFn {
    unsafeBitCast(UInt(o.pointee.a), to: JustNativeFn.self)
}

nonisolated func justRealmOf(_ h: JustHeapPtr, _ c: UnsafeMutableRawPointer) -> JustRealmPtr {
    h.pointee.realms[Int(justCallee(c).pointee.realm)].unsafelyUnwrapped
}

/// New native function object (owned). `data` values are consumed into data slots.
nonisolated func justNewNative(_ h: JustHeapPtr, _ fn: JustNativeFn, name: JustAtom, length: Int, magic: Int16 = 0,
                               flags: JustNativeFlags = [], data: UnsafePointer<JustValue>? = nil, nData: Int = 0) -> JustValue {
    precondition(nData <= 255, "justNewNative: more than 255 data slots")
    let root = h.pointee.realm.pointee.functionRoot
    let o: UnsafeMutablePointer<JustObject>
    if nData == 0 {
        o = justNewObjectOnShape(h, root, classID: JustClass.nativeFunction.rawValue)
    } else {
        // A bigger record (header + 4 inline slots + data slots), freed with free() (justFreeObject).
        let p = UnsafeMutableRawPointer(malloc(justRecordBytes + nData * 8)!).bindMemory(to: JustObject.self, capacity: 1)
        root.pointee.rc &+= 1
        let head = h.pointee.gcHead
        p.initialize(to: JustObject(rc: 1, classID: JustClass.nativeFunction.rawValue, flags: 0, realm: h.pointee.realmIndex,
                                    gcPrev: nil, gcNext: head, shape: root, slots: nil, slotCap: 0, u32: 0, a: 0, b: 0))
        if let hd = head { hd.pointee.gcPrev = p }
        h.pointee.gcHead = p
        h.pointee.liveObjects &+= 1
        for i in 0..<nData { justDataSlot(p, i).initialize(to: data.map { $0[i] } ?? .undefined) }
        o = p
    }
    o.pointee.a = UInt64(UInt(bitPattern: unsafeBitCast(fn, to: UnsafeRawPointer.self)))
    o.pointee.b = unsafeBitCast(JustNativeMeta(magic: magic, length: UInt16(clamping: length), flags: flags.rawValue,
                                               nData: UInt8(nData), pad: 0), to: UInt64.self)
    o.pointee.u32 = name
    return .obj(o)
}

/// Define a method property (W|C, not E) holding a new native.
nonisolated func justDefineNative(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ fn: JustNativeFn,
                                  length: Int, magic: Int16 = 0) -> Int32 {
    justDefineValue(h, o, a, justNewNative(h, fn, name: a, length: length, magic: magic), flags: JP.wc)
}
