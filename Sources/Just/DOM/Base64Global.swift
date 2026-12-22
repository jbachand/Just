// DOM/Base64Global.swift — BRG-04: atob / btoa (HTML §8.3 "Base64 utility methods", WindowOrWorkerGlobalScope).
//
// Global operations of a [Global] interface: own {W, E, C} data properties of a window / worker global, installed with
// the web surface (`justInstallWebSurface`) as DOM-15 kind-lazy entries (`JustIDLLazyWhat.hostOp`, indices from
// `justBase64OpBase` so they share the code space with BRG-02's timer ops) or eagerly (JUST_IDL_EAGER=1).
// Behaviour (HTML): `this` must be a realm's global (undefined / null = the function's realm), else the binding text
// "Can only call Window.atob on instances of Window" (BRG-02's timers use the same); the argument is a DOMString
// (ToString; a Symbol throws). atob = forgiving-base64 decode (ASCII whitespace TAB LF FF CR SPACE removed; one or two
// trailing '=' dropped only when the length is a multiple of 4; length % 4 == 1 or a unit outside the alphabet fails;
// leftover bits ignored); btoa fails on a code unit above U+00FF. Failures are DOMException InvalidCharacterError
// (`justThrowDOMException`) carrying JeffJS's texts (StdLib/JeffJSStdLib.swift jsAtob / jsBtoa):
//   atob  "The string to be decoded is not correctly encoded"
//   btoa  "The string to be encoded contains characters outside of the Latin1 range"
//   no argument: TypeError "atob requires 1 argument" / "btoa requires 1 argument".

import Foundation

nonisolated let justAtobFailText = "The string to be decoded is not correctly encoded"
nonisolated let justBtoaFailText = "The string to be encoded contains characters outside of the Latin1 range"

/// First host-op index of the base64 ops (BRG-02's timer ops use 0..<0x100).
nonisolated let justBase64OpBase = 0x100

nonisolated let justBase64Ops: [(name: StaticString, fn: JustNativeFn)] = [
    ("atob", justAtobFn),
    ("btoa", justBtoaFn),
]

/// The function a lazy host-op entry stands for (owned), made in the current realm.
nonisolated func justBase64OpValue(_ h: JustHeapPtr, _ index: Int) -> JustValue {
    guard index >= 0, index < justBase64Ops.count else { return .undefined }
    let op = justBase64Ops[index]
    return justNewBuiltinFunction(h, op.fn, name: justStaticAtom(h, op.name), length: 1, magic: Int16(index))
}

/// Puts atob, btoa on the current realm's global `g` (lazy entries, or plain properties).
nonisolated func justBase64Install(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, lazy: Bool) {
    for i in 0..<justBase64Ops.count {
        let a = justStaticAtom(h, justBase64Ops[i].name)
        if lazy {
            justLazyGlobalReserve(h, g, a, UInt32(justBase64OpBase + i) | JustIDLLazyWhat.hostOp << 16, flags: JP.cwe)
        } else {
            _ = justDefineValue(h, g, a, justBase64OpValue(h, i), flags: JP.cwe)
        }
    }
}

/// Brand + argument steps shared by both ops: the DOMString argument (owned), or nil with an exception pending.
@inline(__always) nonisolated private func justBase64Arg(_ h: JustHeapPtr, _ this: UInt64, _ argv: UnsafeMutableRawPointer,
                                                         _ argc: Int32, _ callee: UnsafeMutableRawPointer, atob: Bool) -> JustValue? {
    let t = JustValue(bits: this)
    if !t.isUndefinedOrNull {
        guard t.isObj, let r = h.pointee.realms[Int(t.objPtr.pointee.realm)], r.pointee.global == t.objPtr else {
            _ = atob ? justIDLThrowThis(h, "Window", "atob") : justIDLThrowThis(h, "Window", "btoa")
            return nil
        }
    }
    if justArgc(argc) < 1 {
        _ = justThrow(h, .typeError, atob ? "atob requires 1 argument" : "btoa requires 1 argument")
        return nil
    }
    let s = justIDLToDOMString(h, justArg(argv, argc, 0))
    return s.isException ? nil : s
}

@inline(__always) nonisolated private func justB64Value(_ c: UInt16) -> UInt8 {
    switch c {
    case 0x41...0x5A: return UInt8(c - 0x41)
    case 0x61...0x7A: return UInt8(c - 0x61 + 26)
    case 0x30...0x39: return UInt8(c - 0x30 + 52)
    case 0x2B: return 62
    case 0x2F: return 63
    default: return 0xFF
    }
}

/// Forgiving-base64 decode of `u` into `out` (capacity >= u.count * 3 / 4 + 3); nil = failure, else bytes written.
nonisolated func justForgivingBase64Decode(_ u: JustCodeUnits, _ out: UnsafeMutablePointer<UInt8>) -> Int? {
    // Pass 1: count the non-whitespace units and find the significant end.
    @inline(__always) func ws(_ c: UInt16) -> Bool { c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D || c == 0x20 }
    var n = 0
    for i in 0..<u.count where !ws(u[i]) { n += 1 }
    var strip = 0
    if n % 4 == 0 && n > 0 {
        // Trailing '=' among the significant units.
        var k = u.count - 1, seen = 0
        while k >= 0 && seen < 2 {
            let c = u[k]
            if ws(c) { k -= 1; continue }
            if c == 0x3D { strip += 1; seen += 1; k -= 1 } else { break }
        }
    }
    let len = n - strip
    if len % 4 == 1 { return nil }
    var acc: UInt32 = 0, bits = 0, o = 0, taken = 0
    for i in 0..<u.count {
        let c = u[i]
        if ws(c) { continue }
        if taken == len { break }                  // only the stripped '=' remain
        let v = justB64Value(c)
        if v == 0xFF { return nil }
        taken += 1
        acc = acc << 6 | UInt32(v); bits += 6
        if bits >= 8 { bits -= 8; out[o] = UInt8(truncatingIfNeeded: acc >> UInt32(bits)); o += 1 }
    }
    return o
}

/// atob(data)
nonisolated let justAtobFn: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    guard let s = justBase64Arg(h, this, argv, argc, callee, atob: true) else { return JustValue.exception.bits }
    defer { justFree(h, s) }
    let u = justStringUnits(h, s)
    let cap = u.count / 4 * 3 + 3
    return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: cap) { buf -> UInt64 in
        guard let n = justForgivingBase64Decode(u, buf.baseAddress!) else {
            return justThrowDOMException(h, "InvalidCharacterError", justAtobFailText).bits
        }
        return justNewStringLatin1(h, buf.baseAddress!, n).bits
    }
}

/// btoa(data)
nonisolated let justBtoaFn: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    guard let s = justBase64Arg(h, this, argv, argc, callee, atob: false) else { return JustValue.exception.bits }
    defer { justFree(h, s) }
    let u = justStringUnits(h, s)
    if let l = u.latin1 { return justBase64Encode(h, l, u.count, url: false, pad: true).bits }
    let p = u.utf16.unsafelyUnwrapped
    for i in 0..<u.count where p[i] > 0xFF { return justThrowDOMException(h, "InvalidCharacterError", justBtoaFailText).bits }
    return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: max(u.count, 1)) { buf -> UInt64 in
        for i in 0..<u.count { buf[i] = UInt8(truncatingIfNeeded: p[i]) }
        return justBase64Encode(h, buf.baseAddress!, u.count, url: false, pad: true).bits
    }
}
