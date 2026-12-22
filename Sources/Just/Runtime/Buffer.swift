// Buffer.swift — BLT-12: the byte-store API over CORE-05's `JustBufferRecord` (Runtime/Payloads.swift).
// Every ArrayBuffer / SharedArrayBuffer is one record: `data` (nil when empty or detached), `byteLength`,
// `maxByteLength` (== byteLength unless resizable/growable), `dealloc` + `opaque`, flags.
//
// Two kinds of bytes:
//   * counted: zeroed `calloc` blocks made here, charged to `h.bytes` (so `memoryLimit` and the cycle trigger see
//     them) and released by `justBufferCountedRelease` (the record's `dealloc`, `opaque` = the heap). Resizable
//     buffers `realloc` on resize/grow: **a view must re-read `data` on every access** (never cache the pointer
//     across anything that can run JS).
//   * external: host-owned memory (`justNewExternalArrayBuffer`): the host's release callback runs once, when the
//     buffer is detached or finalized. Never resized by the engine.
// Detach (`justArrayBufferDetach`) releases the bytes and leaves byteLength 0; a buffer marked
// `JustBufferFlagX.notDetachable` (wasm memory) refuses. Typed arrays / DataView (BLT-13/14) read through
// `justBufferBytes` and test `justBufferIsDetached`.

import Foundation

/// Flag bits this file adds to `JustBufferRecord.flags` (CORE-05 owns 1/2/4/8 in `JustBufferFlag`).
nonisolated enum JustBufferFlagX {
    /// Bytes were allocated here and are counted in `h.bytes` (`dealloc` = `justBufferCountedRelease`).
    static let counted: UInt32 = 0x100
    /// Detaching is refused (WebAssembly.Memory buffers: JSC's [[ArrayBufferDetachKey]] case).
    static let notDetachable: UInt32 = 0x200
}

/// JSC's largest ArrayBuffer (MAX_ARRAY_BUFFER_SIZE on 64-bit macOS): 2^32 bytes; larger requests are
/// RangeError "Out of memory" without trying to allocate.
#if _pointerBitWidth(_64)
nonisolated let justBufferMaxBytes = 1 << 32
#else
/// arm64_32 (32-bit Int): `1 << 32` would be 0. Every byte count an Int holds, one below Int.max so callers'
/// `justBufferMaxBytes + 1` ("too large") still fits.
nonisolated let justBufferMaxBytes = Int.max - 1
#endif

/// The release callback of counted bytes: `opaque` is the heap.
nonisolated let justBufferCountedRelease: JustBufferDealloc = { data, n, opaque in
    if let hp = opaque { hp.assumingMemoryBound(to: JustHeap.self).pointee.bytes &-= n }
    free(data)
}

/// Zeroed counted block of `n` bytes (nil for n == 0). `.exception` is set and `ok` false when it cannot be had:
/// over `memoryLimit` = uncatchable OOM (D82), malloc failure = RangeError "Out of memory".
nonisolated func justBufferAllocBytes(_ h: JustHeapPtr, _ n: Int, ok: inout Bool) -> UnsafeMutableRawPointer? {
    ok = true
    if n == 0 { return nil }
    if !justMemoryFits(h, n) { _ = justThrowOutOfMemory(h); ok = false; return nil }
    guard let p = calloc(n, 1) else { _ = justThrow(h, .rangeError, .outOfMemory); ok = false; return nil }
    h.pointee.bytes &+= n
    h.pointee.bytesSinceCycle &+= n
    justCycleNoteGrowth(h)
    return p
}

// MARK: Making buffers

/// New ArrayBuffer (or SharedArrayBuffer when `shared`) of `byteLength` zero bytes, counted in `h.bytes`.
/// `maxByteLength` non-nil = resizable (growable when shared); the caller checked `byteLength <= maxByteLength`.
/// `proto` nil = the realm's %ArrayBuffer.prototype% / %SharedArrayBuffer.prototype%. Owned result or `.exception`.
nonisolated func justNewArrayBuffer(_ h: JustHeapPtr, byteLength: Int, maxByteLength: Int? = nil, shared: Bool = false,
                                    proto: UnsafeMutablePointer<JustObject>? = nil) -> JustValue {
    if byteLength > justBufferMaxBytes || (maxByteLength ?? 0) > justBufferMaxBytes {
        return justThrow(h, .rangeError, .outOfMemory)
    }
    var ok = true
    let data = justBufferAllocBytes(h, byteLength, ok: &ok)
    if !ok { return .exception }
    return justWrapBufferBytes(h, data, byteLength: byteLength, maxByteLength: maxByteLength, shared: shared, proto: proto)
}

/// Object over counted bytes `data` (ownership passes).
nonisolated func justWrapBufferBytes(_ h: JustHeapPtr, _ data: UnsafeMutableRawPointer?, byteLength: Int, maxByteLength: Int?,
                                     shared: Bool, proto: UnsafeMutablePointer<JustObject>?) -> JustValue {
    let cls: JustClass = shared ? .sharedArrayBuffer : .arrayBuffer
    let p = proto ?? justIntrinsicObject(h, shared ? .sharedArrayBufferProto : .arrayBufferProto)
    let v = justNewBufferObject(h, proto: p, class: cls, data: data, byteLength: byteLength, maxByteLength: maxByteLength,
                                dealloc: justBufferCountedRelease, opaque: UnsafeMutableRawPointer(h))
    let r = justBufferRecord(v.objPtr)
    r.pointee.flags = (r.pointee.flags & ~JustBufferFlag.external) | JustBufferFlagX.counted
    return v
}

/// External-bytes API (host-owned memory: wasm memory, fetch bodies, decoded images). The buffer views `data`
/// (`byteLength` bytes) without copying; `release(data, byteLength, opaque)` runs exactly once, when the buffer is
/// detached or finalized (never if `data` is nil). The bytes are not counted in `h.bytes`. Fixed length.
/// `detachable: false` makes `transfer()` / `justArrayBufferDetach` refuse (WebAssembly.Memory). Owned result.
nonisolated func justNewExternalArrayBuffer(_ h: JustHeapPtr, data: UnsafeMutableRawPointer?, byteLength: Int,
                                                   release: JustBufferDealloc?, opaque: UnsafeMutableRawPointer?,
                                                   shared: Bool = false, detachable: Bool = true) -> JustValue {
    let cls: JustClass = shared ? .sharedArrayBuffer : .arrayBuffer
    let v = justNewBufferObject(h, proto: justIntrinsicObject(h, shared ? .sharedArrayBufferProto : .arrayBufferProto), class: cls,
                                data: data, byteLength: byteLength, dealloc: release, opaque: opaque)
    let r = justBufferRecord(v.objPtr)
    r.pointee.flags |= JustBufferFlag.external          // also when release is nil (bytes the host keeps alive itself)
    if !detachable { r.pointee.flags |= JustBufferFlagX.notDetachable }
    return v
}

// MARK: Queries

/// `v` is an ArrayBuffer or SharedArrayBuffer object.
@inline(__always) nonisolated func justIsAnyArrayBuffer(_ v: JustValue) -> Bool {
    guard v.isObj else { return false }
    let c = v.objPtr.pointee.classID
    return c == JustClass.arrayBuffer.rawValue || c == JustClass.sharedArrayBuffer.rawValue
}
/// `v` is a typed array or DataView (ArrayBuffer.isView): the contiguous view classes of `JustClass`.
@inline(__always) nonisolated func justIsBufferView(_ v: JustValue) -> Bool {
    guard v.isObj else { return false }
    let c = v.objPtr.pointee.classID
    return c >= JustClass.dataView.rawValue && c <= JustClass.bigUint64Array.rawValue
}
@inline(__always) nonisolated func justBufferIsDetached(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justBufferRecord(o).pointee.flags & JustBufferFlag.detached != 0
}
@inline(__always) nonisolated func justBufferIsShared(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justBufferRecord(o).pointee.flags & JustBufferFlag.shared != 0
}
@inline(__always) nonisolated func justBufferIsResizable(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justBufferRecord(o).pointee.flags & JustBufferFlag.resizable != 0
}
/// Current byte length (0 when detached).
@inline(__always) nonisolated func justBufferByteLength(_ o: UnsafeMutablePointer<JustObject>) -> Int {
    justBufferRecord(o).pointee.byteLength
}
/// The bytes (borrowed; valid until the next resize/detach, i.e. until anything can run JS). nil when detached;
/// an empty buffer may have a nil base address.
@inline(__always) nonisolated func justBufferBytes(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutableRawBufferPointer? {
    let r = justBufferRecord(o)
    if r.pointee.flags & JustBufferFlag.detached != 0 { return nil }
    return UnsafeMutableRawBufferPointer(start: r.pointee.data, count: r.pointee.byteLength)
}

// MARK: Detach / resize / move

/// DetachArrayBuffer: releases the bytes (host callback or counted free), byteLength 0. false = refused
/// (shared buffers and `notDetachable` buffers never detach). Detaching a detached buffer is a no-op (true).
@discardableResult
nonisolated func justArrayBufferDetach(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let r = justBufferRecord(o)
    if r.pointee.flags & (JustBufferFlag.shared | JustBufferFlagX.notDetachable) != 0 { return false }
    if r.pointee.flags & JustBufferFlag.detached != 0 { return true }
    justBufferDetach(r)
    return true
}

/// Sets the byte length of a counted buffer to `n` (resize / grow; new bytes are zero). The caller checked the
/// bounds against maxByteLength. false = exception set (memoryLimit / malloc failure); the buffer is unchanged.
nonisolated func justBufferSetLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ n: Int) -> Bool {
    let r = justBufferRecord(o)
    let old = r.pointee.byteLength
    if n == old { return true }
    precondition(r.pointee.flags & JustBufferFlagX.counted != 0, "BLT-12: resizing an external buffer")
    if n == 0 {
        if let d = r.pointee.data { free(d); h.pointee.bytes &-= old }
        r.pointee.data = nil; r.pointee.byteLength = 0
        return true
    }
    if n > old && !justMemoryFits(h, n - old) { _ = justThrowOutOfMemory(h); return false }
    guard let p = realloc(r.pointee.data, n) else { _ = justThrow(h, .rangeError, .outOfMemory); return false }
    if n > old {
        memset(p + old, 0, n - old)
        h.pointee.bytesSinceCycle &+= n - old
    }
    h.pointee.bytes &+= n - old
    r.pointee.data = p; r.pointee.byteLength = n
    return true
}

/// ArrayBufferCopyAndDetach's allocation step: a new non-shared buffer of `n` bytes holding the first
/// min(n, byteLength) bytes of `o` (rest zero), then `o` detached. Moves the block instead of copying when it can
/// (counted bytes realloc in place; external bytes of the same length move with their release callback).
/// `maxByteLength` non-nil = the result is resizable. The caller checked detached / detachable / bounds.
nonisolated func justBufferTransfer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, newLength n: Int, maxByteLength: Int?) -> JustValue {
    let r = justBufferRecord(o)
    let old = r.pointee.byteLength
    if n > justBufferMaxBytes || (maxByteLength ?? 0) > justBufferMaxBytes { return justThrow(h, .rangeError, .outOfMemory) }
    if r.pointee.flags & JustBufferFlagX.counted != 0 {
        // Take the block, then size it (on failure the source keeps its bytes).
        if n > old && !justMemoryFits(h, n - old) { return justThrowOutOfMemory(h) }
        var data = r.pointee.data
        if n != old {
            if n == 0 {
                if let d = data { free(d) }
                data = nil
            } else {
                guard let p = realloc(data, n) else { return justThrow(h, .rangeError, .outOfMemory) }
                if n > old { memset(p + old, 0, n - old); h.pointee.bytesSinceCycle &+= n - old }
                data = p
            }
            h.pointee.bytes &+= n - old
        }
        r.pointee.data = nil; r.pointee.byteLength = 0; r.pointee.flags |= JustBufferFlag.detached
        return justWrapBufferBytes(h, data, byteLength: n, maxByteLength: maxByteLength, shared: false, proto: nil)
    }
    if n == old && maxByteLength == nil {
        // External bytes keep their owner: the new buffer takes the release callback.
        let v = justNewExternalArrayBuffer(h, data: r.pointee.data, byteLength: n, release: r.pointee.dealloc, opaque: r.pointee.opaque)
        r.pointee.data = nil; r.pointee.byteLength = 0; r.pointee.flags |= JustBufferFlag.detached
        return v
    }
    let v = justNewArrayBuffer(h, byteLength: n, maxByteLength: maxByteLength)
    if v.isException { return v }
    let c = min(n, old)
    if c > 0, let s = r.pointee.data { memcpy(justBufferRecord(v.objPtr).pointee.data!, s, c) }
    justBufferDetach(r)
    return v
}
