// SourceAppender.swift — PARSE-24: JavaScriptCore's source appenders (ErrorInstance::m_sourceAppender).
//
// JSC creates some runtime errors with a base text ("undefined is not an object") and an appender. When the error is
// unwound through a frame whose instruction has an expression range, the appender completes the message with the
// source text of that range: "undefined is not an object (evaluating 'o.a.b')". Just does the same, all on the cold
// path: the throw site calls `justThrowAppended` (Runtime/Errors.swift), which records the appender kind in the heap
// (`appendKind` / `appendType` / `appendError`); `justUnwind` (VM/Exceptions.swift) calls `justApplyAppender` for each
// frame it visits while one is pending. A frame without a span for its word (prototype compiler code, no table)
// leaves it pending for the next frame up (JSC: a native's error is completed at the JS call that reached it).
// Any new exception, or a take, drops it. Every text here was diffed against the system jsc
// (Scripts/just_jsc_probes.js `pos.*` probes, Tests/JustTests/SourceAppenderTests.swift).

import Foundation

/// Appender kinds (h.appendKind). 0 = none.
nonisolated enum JustAppender {
    /// "<base> (evaluating '<text>')": not an object, not a constructor.
    static let evaluating: UInt8 = 1
    /// "<callee> is not a function. (In '<text>', '<callee>' is <value>)"; no call base: "<base> (near '...<text>...')".
    static let notAFunction: UInt8 = 2
    /// `in` with a non-object right operand: "<rhs text> is not an Object. (evaluating '<text>')".
    static let inOperator: UInt8 = 3
    /// `instanceof` with a non-callable object: "<rhs text> is not a function. (evaluating '<text>')".
    static let instanceofNotFunction: UInt8 = 4
    /// `instanceof` with a non-callable @@hasInstance: "<rhs text>[Symbol.hasInstance] is not a function, undefined, or null. (...)".
    static let instanceofHasInstance: UInt8 = 5
    /// An iterator's `next` is not callable: as notAFunction over the open's alternate span (the for-of head / pattern).
    static let iteratorNext: UInt8 = 6
    /// A TDZ read / write: the message is rebuilt from the identifier that ends at the instruction's position.
    static let tdzName: UInt8 = 7
    /// FIX-FUSEDPRIM: as `evaluating` over the instruction's alternate span (arithFF's second base `b.g`).
    static let evaluatingAlt: UInt8 = 8
}

/// JSC `functionCallBase`, extended for optional calls: `o.f` out of `o.f(x)` / `o.f?.(x)`. nil when the text does not
/// end in `)` or the call's `(` is not found past the first character.
nonisolated func justJscCallBase(_ text: [UInt16]) -> [UInt16]? {
    let n = text.count
    guard n >= 2, text[n - 1] == 0x29 else { return nil }
    var depth = 1, inComment = false, idx = n - 2
    while depth > 0 && idx > 0 {
        let c = text[idx]
        if inComment {
            if c == 0x2A, text[idx - 1] == 0x2F { inComment = false; idx -= 1 }
        } else if c == 0x28 { depth -= 1 }
        else if c == 0x29 { depth += 1 }
        else if c == 0x2F, text[idx - 1] == 0x2A { inComment = true; idx -= 1 }
        if depth > 0 { idx -= 1 }
    }
    guard depth == 0, idx > 0 else { return nil }
    var end = idx
    if end >= 2, text[end - 1] == 0x2E, text[end - 2] == 0x3F { end -= 2 }          // `?.(`
    return Array(text[0 ..< end])
}

@inline(__always) nonisolated private func justIsJscSpace(_ c: UInt16) -> Bool {
    c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0B || c == 0x0C || c == 0xA0 || c == 0x2028 || c == 0x2029 || c == 0xFEFF
}
nonisolated private func justTrim(_ s: [UInt16]) -> [UInt16] {
    var a = 0, b = s.count
    while a < b, justIsJscSpace(s[a]) { a += 1 }
    while b > a, justIsJscSpace(s[b - 1]) { b -= 1 }
    return Array(s[a ..< b])
}
/// Occurrences of `word` in `s` (overlapping allowed: JSC's find / reverseFind compare).
nonisolated private func justFindAll(_ s: [UInt16], _ word: String) -> [Int] {
    let w = Array(word.utf16)
    guard s.count >= w.count else { return [] }
    var r: [Int] = []
    for i in 0 ... s.count - w.count where Array(s[i ..< i + w.count]) == w { r.append(i) }
    return r
}
@inline(__always) nonisolated private func justStr(_ u: [UInt16]) -> String { String(decoding: u, as: UTF16.self) }

/// The completed message for appender `kind` (pure; the tests call it directly).
/// `base` = the message the throw site gave, `text` = the source text of the range, `type` = h.appendType.
nonisolated func justAppendedMessage(kind: UInt8, base: String, text: String, type: UInt8) -> String {
    let t = Array(text.utf16)
    func evaluating() -> String { base + " (evaluating '" + text + "')" }
    func near() -> String { base + " (near '..." + text + "...')" }
    switch kind {
    case JustAppender.notAFunction, JustAppender.iteratorNext:
        guard let callee = justJscCallBase(t) else { return near() }
        let marker = " is not a function"
        var value = base
        if let r = base.range(of: marker, options: .backwards) { value = String(base[base.startIndex ..< r.lowerBound]) }
        let shown = type == 2 ? "a Symbol" : type == 1 ? "an instance of " + value : value
        let c = justStr(callee)
        return c + " is not a function. (In '" + text + "', '" + c + "' is " + shown + ")"
    case JustAppender.inOperator, JustAppender.instanceofNotFunction, JustAppender.instanceofHasInstance:
        let word = kind == JustAppender.inOperator ? "in" : "instanceof"
        let hits = justFindAll(t, word)
        guard hits.count == 1 else { return evaluating() }
        let rhs = justStr(justTrim(Array(t[(hits[0] + word.utf16.count)...])))
        switch kind {
        case JustAppender.inOperator: return rhs + " is not an Object. (evaluating '" + text + "')"
        case JustAppender.instanceofNotFunction: return rhs + " is not a function. (evaluating '" + text + "')"
        default: return rhs + "[Symbol.hasInstance] is not a function, undefined, or null. (evaluating '" + text + "')"
        }
    default:
        return evaluating()
    }
}

/// Called by justUnwind for each frame (code, word) while h.appendKind != 0. Completes the pending error's message
/// when the instruction at `word` has an expression span; otherwise leaves the appender pending.
@inline(never) nonisolated func justApplyAppender(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>, _ word: Int) {
    let err = h.pointee.exception
    guard err.bits == h.pointee.appendError, justIsError(err) else { h.pointee.appendKind = 0; return }
    let kind = h.pointee.appendKind
    if kind == JustAppender.tdzName { justApplyTDZName(h, code, word, err); return }
    guard let src = code.pointee.info.source,
          let sp = kind == JustAppender.iteratorNext || kind == JustAppender.evaluatingAlt ? justCodeExprAltSpan(code, word) : justCodeExprSpan(code, word) else { return }
    h.pointee.appendKind = 0
    let o = err.objPtr
    let i = justShapeFind(o.pointee.shape, JA.message)
    guard i >= 0, UInt32(justShapePropFlags(o.pointee.shape, i)) & JP.kindMask == JP.kindData else { return }
    let slot = justSlot(o, Int(i))
    guard slot.pointee.isString else { return }
    let base = justStringCellToSwift(slot.pointee.strPtr)
    let text = justSourceSlice(src, sp.start, sp.end)
    let msg = justAppendedMessage(kind: kind, base: base, text: text, type: h.pointee.appendType)
    let old = slot.pointee
    slot.pointee = justNewString(h, msg)
    justFree(h, old)
}

/// The TDZ text: the identifier site records the END of the identifier (Compiler/Positions.swift), so the name is
/// the identifier run that ends there. No source / no identifier at the position: the generic text stays.
nonisolated private func justApplyTDZName(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>, _ word: Int, _ err: JustValue) {
    guard let src = code.pointee.info.source, let end = justCodeSourceOffset(code, word) else { return }
    h.pointee.appendKind = 0
    let b = src.pointee.bytes, n = src.pointee.count
    func isIdent(_ c: UInt8) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x24 || c >= 0x80
    }
    guard end > 0, end <= n, isIdent(b[end - 1]), end == n || !isIdent(b[end]) else { return }
    var start = end
    while start > 0, isIdent(b[start - 1]) { start -= 1 }
    guard !(b[start] >= 0x30 && b[start] <= 0x39) else { return }
    let o = err.objPtr
    let i = justShapeFind(o.pointee.shape, JA.message)
    guard i >= 0, UInt32(justShapePropFlags(o.pointee.shape, i)) & JP.kindMask == JP.kindData else { return }
    let slot = justSlot(o, Int(i))
    let old = slot.pointee
    slot.pointee = justNewString(h, justJscTDZText(justSourceSlice(src, start, end)))
    justFree(h, old)
}
