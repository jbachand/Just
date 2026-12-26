// Atoms.swift (DOM-00)
// The DOM's view of the engine's atom table and string cells, as stubs, until
// CORE-xx lands the real `JustString` / interned-atom contract (JUST_PORT §2).
//
//  * `JustDOMAtomSink`: the only thing the DOM needs from the atom table: intern
//    a run of code units, get a 32-bit id back (0 is never returned for a
//    real name). The arena asks the sink once per attribute/class token it
//    has to intern; compares everywhere else are integer compares.
//  * `JustDOMStr`: a refcounted, malloc'd, Latin-1-or-UTF-16 string cell with
//    spare capacity (so the parser's character runs append in place). It
//    stands in for `JustString*` (D94). It is created by and counted against
//    an arena (leak accounting); the swap to `JustString` is a typealias plus
//    the few functions below.
//  * `JustSimpleAtomSink`: a dictionary-backed sink for tests and for other
//    Wave-0 packages' unit tests (parser, selectors).
//
// Contract gaps (see the DOM-00 report): the real atom table must provide the
// three `atom(...)` entry points (any of them may be implemented by calling
// the others); the real string type must offer in-place append when uniquely
// referenced and an 8/16-bit flag, or `JustDOMStr` stays as the DOM's own cell.

import Foundation

nonisolated protocol JustDOMAtomSink: AnyObject {
    /// Interns a Latin-1 (ISO-8859-1) run. Bytes >= 0x80 are U+0080...U+00FF.
    func atom(latin1: UnsafeBufferPointer<UInt8>) -> UInt32
    func atom(utf16: UnsafeBufferPointer<UInt16>) -> UInt32
    func atom(utf8: UnsafeBufferPointer<UInt8>) -> UInt32
    /// Debug and tests only.
    func name(of atom: UInt32) -> String?
}

nonisolated extension JustDOMAtomSink {
    func atom(_ s: String) -> UInt32 {
        var s = s
        return s.withUTF8 { atom(utf8: $0) }
    }
}

/// Atoms the arena itself needs (interned once at arena creation).
nonisolated struct JustDOMWellKnown {
    var id: UInt32 = 0
    var `class`: UInt32 = 0
    var lang: UInt32 = 0
    var xmlLang: UInt32 = 0
    var name: UInt32 = 0          // doctype name (stored as an attribute)
    var publicId: UInt32 = 0
    var systemId: UInt32 = 0
}

/// Dictionary-backed sink. Atom ids start at 1.
nonisolated final class JustSimpleAtomSink: JustDOMAtomSink {
    private var ids: [String: UInt32] = [:]
    private var names: [String] = [""]
    init() {}
    private func intern(_ s: String) -> UInt32 {
        if let a = ids[s] { return a }
        let a = UInt32(names.count)
        names.append(s); ids[s] = a
        return a
    }
    func atom(latin1: UnsafeBufferPointer<UInt8>) -> UInt32 {
        var s = String.UnicodeScalarView()
        for b in latin1 { s.append(Unicode.Scalar(b)) }
        return intern(String(s))
    }
    func atom(utf16: UnsafeBufferPointer<UInt16>) -> UInt32 { intern(String(decoding: utf16, as: UTF16.self)) }
    func atom(utf8: UnsafeBufferPointer<UInt8>) -> UInt32 { intern(String(decoding: utf8, as: UTF8.self)) }
    func name(of atom: UInt32) -> String? { Int(atom) < names.count && atom != 0 ? names[Int(atom)] : nil }
    /// The atom of `s` if it was interned, without interning it (lookups that must not grow the table).
    func existingAtom(_ s: String) -> UInt32? { ids[s] }
    var count: Int { names.count - 1 }
}

// MARK: - JustDOMStr

/// 24-byte header followed by `cap` code units (1 byte each, or 2 when wide).
nonisolated struct JustDOMStrHeader {
    var rc: UInt32
    var lenFlags: UInt32          // bit 31 = UTF-16, low 31 bits = length in code units
    var cap: UInt32               // capacity in code units
    var pad: UInt32
    var arena: UnsafeMutablePointer<JustArenaState>?
}

/// Handle to a string cell. Copyable value; ownership is explicit
/// (`retain` / `release`). The empty string is a valid cell, never nil.
nonisolated struct JustDOMStr: Equatable {
    let h: UnsafeMutablePointer<JustDOMStrHeader>

    @inline(__always) var count: Int { Int(h.pointee.lenFlags & 0x7FFF_FFFF) }
    @inline(__always) var isWide: Bool { h.pointee.lenFlags & 0x8000_0000 != 0 }
    @inline(__always) var latin1: UnsafeMutablePointer<UInt8> {
        UnsafeMutableRawPointer(h).advanced(by: MemoryLayout<JustDOMStrHeader>.size).assumingMemoryBound(to: UInt8.self)
    }
    @inline(__always) var utf16: UnsafeMutablePointer<UInt16> {
        UnsafeMutableRawPointer(h).advanced(by: MemoryLayout<JustDOMStrHeader>.size).assumingMemoryBound(to: UInt16.self)
    }
    @inline(__always) var refCount: UInt32 { h.pointee.rc }

    @inline(__always) func retain() -> JustDOMStr { h.pointee.rc &+= 1; return self }

    /// Drops one reference; frees at zero.
    func release() {
        h.pointee.rc &-= 1
        if h.pointee.rc == 0 {
            h.pointee.arena?.pointee.liveStrings -= 1
            h.deallocate()
        }
    }

    /// Code unit `i` (no bounds check).
    @inline(__always) func unit(_ i: Int) -> UInt16 { isWide ? utf16[i] : UInt16(latin1[i]) }

    static func allocate(arena: UnsafeMutablePointer<JustArenaState>, cap: Int, wide: Bool) -> JustDOMStr {
        let bytes = MemoryLayout<JustDOMStrHeader>.size + max(cap, 1) * (wide ? 2 : 1)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 8)
        let h = raw.bindMemory(to: JustDOMStrHeader.self, capacity: 1)
        h.pointee = JustDOMStrHeader(rc: 1, lenFlags: wide ? 0x8000_0000 : 0, cap: UInt32(max(cap, 1)), pad: 0, arena: arena)
        arena.pointee.liveStrings += 1
        return JustDOMStr(h: h)
    }

    /// New +1 string from Latin-1 bytes.
    static func make(_ a: UnsafeMutablePointer<JustArenaState>, latin1 p: UnsafeBufferPointer<UInt8>) -> JustDOMStr {
        let s = allocate(arena: a, cap: p.count, wide: false)
        if p.count > 0 { s.latin1.update(from: p.baseAddress!, count: p.count) }
        s.h.pointee.lenFlags = UInt32(p.count)
        return s
    }

    /// New +1 string from UTF-16; narrows to Latin-1 when every unit is < 256.
    static func make(_ a: UnsafeMutablePointer<JustArenaState>, utf16 p: UnsafeBufferPointer<UInt16>) -> JustDOMStr {
        var narrow = true
        for u in p where u > 0xFF { narrow = false; break }
        if narrow {
            let s = allocate(arena: a, cap: p.count, wide: false)
            for i in 0..<p.count { s.latin1[i] = UInt8(truncatingIfNeeded: p[i]) }
            s.h.pointee.lenFlags = UInt32(p.count)
            return s
        }
        let s = allocate(arena: a, cap: p.count, wide: true)
        s.utf16.update(from: p.baseAddress!, count: p.count)
        s.h.pointee.lenFlags = 0x8000_0000 | UInt32(p.count)
        return s
    }

    /// New +1 string from a Swift string (tests and host glue; not a hot path).
    static func make(_ a: UnsafeMutablePointer<JustArenaState>, _ s: String) -> JustDOMStr {
        let u = Array(s.utf16)
        return u.withUnsafeBufferPointer { make(a, utf16: $0) }
    }

    /// Appends in place when uniquely referenced and there is room (amortised
    /// doubling); otherwise returns a new cell and releases `self`. Either way
    /// the caller's single reference moves to the returned cell.
    func appending(latin1 p: UnsafeBufferPointer<UInt8>) -> JustDOMStr {
        guard p.count > 0 else { return self }
        let n = count
        if isWide {
            let t = growing(by: p.count, wide: true)
            for i in 0..<p.count { t.utf16[n + i] = UInt16(p[i]) }
            t.h.pointee.lenFlags = 0x8000_0000 | UInt32(n + p.count)
            return t
        }
        let t = growing(by: p.count, wide: false)
        (t.latin1 + n).update(from: p.baseAddress!, count: p.count)
        t.h.pointee.lenFlags = UInt32(n + p.count)
        return t
    }

    func appending(utf16 p: UnsafeBufferPointer<UInt16>) -> JustDOMStr {
        guard p.count > 0 else { return self }
        var narrow = !isWide
        if narrow { for u in p where u > 0xFF { narrow = false; break } }
        let n = count
        if narrow {
            let t = growing(by: p.count, wide: false)
            for i in 0..<p.count { t.latin1[n + i] = UInt8(truncatingIfNeeded: p[i]) }
            t.h.pointee.lenFlags = UInt32(n + p.count)
            return t
        }
        let t = growing(by: p.count, wide: true)
        (t.utf16 + n).update(from: p.baseAddress!, count: p.count)
        t.h.pointee.lenFlags = 0x8000_0000 | UInt32(n + p.count)
        return t
    }

    /// A cell (self if unique with room and the right width) able to hold
    /// `count + extra` units in the requested width; contents preserved.
    private func growing(by extra: Int, wide: Bool) -> JustDOMStr {
        let n = count
        let need = n + extra
        if isWide == wide, h.pointee.rc == 1, need <= Int(h.pointee.cap) { return self }
        let arena = h.pointee.arena!
        let t = JustDOMStr.allocate(arena: arena, cap: max(need, n * 2, 16), wide: wide)
        if isWide == wide {
            if wide { t.utf16.update(from: utf16, count: n) } else { t.latin1.update(from: latin1, count: n) }
        } else {
            for i in 0..<n { t.utf16[i] = UInt16(latin1[i]) }     // widening
        }
        t.h.pointee.lenFlags = (wide ? 0x8000_0000 : 0) | UInt32(n)
        release()
        return t
    }

    func equals(_ o: JustDOMStr) -> Bool {
        if h == o.h { return true }
        let n = count
        guard n == o.count else { return false }
        if isWide == o.isWide {
            return isWide ? memcmp(utf16, o.utf16, n * 2) == 0 : memcmp(latin1, o.latin1, n) == 0
        }
        for i in 0..<n where unit(i) != o.unit(i) { return false }
        return true
    }

    func toString() -> String {
        let n = count
        if isWide { return String(decoding: UnsafeBufferPointer(start: utf16, count: n), as: UTF16.self) }
        let src = UnsafeBufferPointer(start: latin1, count: n)
        // Latin-1 to UTF-8 in one pass: ASCII bytes copy, 0x80-0xFF become two bytes (no per-scalar append).
        var wide = 0
        for b in src where b >= 0x80 { wide += 1 }
        if wide == 0 { return String(decoding: src, as: UTF8.self) }
        return String(unsafeUninitializedCapacity: n + wide) { out in
            var k = 0
            for b in src {
                if b < 0x80 { out[k] = b; k += 1 }
                else { out[k] = 0xC0 | (b >> 6); out[k + 1] = 0x80 | (b & 0x3F); k += 2 }
            }
            return k
        }
    }

    /// Interns this string through the sink.
    func intern(_ sink: any JustDOMAtomSink) -> UInt32 {
        isWide ? sink.atom(utf16: UnsafeBufferPointer(start: utf16, count: count))
               : sink.atom(latin1: UnsafeBufferPointer(start: latin1, count: count))
    }
}
