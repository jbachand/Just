// Positions.swift (Runtime) — PARSE-21: reading the sparse position table and the shared source text.
// API for CORE-09 (Error.stack), the error-text appender (CORE-08) and Function.prototype.toString. Format and
// rules: Compiler/Positions.swift, docs/JUST_POSITIONS.md. All of this is cold: nothing here runs on the VM's paths.
//
// The `word` every lookup takes is a word index into `code.ops`: the instruction's op word or any of its operand
// words. For a frame suspended at a call, `resumeIP` points just past the call: pass `resumeWord - 1`.

import Foundation

// MARK: Shared source text (JustSource, D40)

/// A refcounted copy of one script's text. rc starts at 1 (the creator); every `JustFunctionInfo.source` holds one.
nonisolated func justSourceCreate(_ bytes: UnsafeBufferPointer<UInt8>, url: JustAtom = JA.null) -> UnsafeMutablePointer<JustSource> {
    let b = UnsafeMutablePointer<UInt8>.allocate(capacity: max(bytes.count, 1))
    if let base = bytes.baseAddress { b.initialize(from: base, count: bytes.count) }
    let s = UnsafeMutablePointer<JustSource>.allocate(capacity: 1)
    s.initialize(to: JustSource(rc: 1, flags: 0, bytes: UnsafePointer(b), count: bytes.count, url: url, lineStarts: nil, lineCount: 0))
    return s
}
@discardableResult
nonisolated func justSourceRetain(_ s: UnsafeMutablePointer<JustSource>) -> UnsafeMutablePointer<JustSource> { s.pointee.rc &+= 1; return s }
nonisolated func justSourceRelease(_ s: UnsafeMutablePointer<JustSource>) {
    s.pointee.rc &-= 1
    guard s.pointee.rc == 0 else { return }
    if s.pointee.flags & JustSourceFlags.registered != 0 { JustScriptSources.unregister(s) }   // MISC-11
    UnsafeMutablePointer(mutating: s.pointee.bytes).deallocate()
    s.pointee.lineStarts?.deallocate()
    s.deallocate()
}

/// The source as a buffer (borrowed).
nonisolated func justSourceBuffer(_ s: UnsafePointer<JustSource>) -> UnsafeBufferPointer<UInt8> {
    UnsafeBufferPointer(start: s.pointee.bytes, count: s.pointee.count)
}

/// Borrowed bytes [start, end) (clamped), including any internal WTF-8.
nonisolated private func justSourceBytes(_ s: UnsafePointer<JustSource>, _ start: Int,
                                         _ end: Int) -> UnsafeBufferPointer<UInt8> {
    let a = max(0, min(start, s.pointee.count)), b = max(a, min(end, s.pointee.count))
    return UnsafeBufferPointer(start: s.pointee.bytes + a, count: b - a)
}

/// Text of bytes [start, end) (clamped), as a Swift String for diagnostics.
nonisolated func justSourceSlice(_ s: UnsafePointer<JustSource>, _ start: Int, _ end: Int) -> String {
    String(decoding: justSourceBytes(s, start, end), as: UTF8.self)
}

/// Line starts, built on the first query (LF, CR, CRLF, LS, PS: the same rule as `JustLineMap`).
nonisolated private func justSourceBuildLines(_ s: UnsafeMutablePointer<JustSource>) {
    let n = s.pointee.count, p = s.pointee.bytes
    var cap = 64, cnt = 1
    var starts = UnsafeMutablePointer<UInt32>.allocate(capacity: cap)
    starts[0] = 0
    func push(_ v: Int) {
        if cnt == cap { let nb = UnsafeMutablePointer<UInt32>.allocate(capacity: cap * 2); nb.moveInitialize(from: starts, count: cnt); starts.deallocate(); starts = nb; cap *= 2 }
        starts[cnt] = UInt32(truncatingIfNeeded: v); cnt += 1
    }
    var i = 0
    while i < n {
        let c = p[i]
        if c == 0x0A { push(i + 1) }
        else if c == 0x0D { if i + 1 < n && p[i + 1] == 0x0A { i += 1 }; push(i + 1) }
        else if c == 0xE2 && i + 2 < n && p[i + 1] == 0x80 && (p[i + 2] == 0xA8 || p[i + 2] == 0xA9) { i += 2; push(i + 1) }
        i += 1
    }
    s.pointee.lineStarts = starts; s.pointee.lineCount = Int32(cnt)
}

/// 1-based line and column (UTF-16 units) of a byte offset, as JSC reports them.
nonisolated func justSourceLineColumn(_ s: UnsafeMutablePointer<JustSource>, _ offset: Int) -> (line: Int, col: Int) {
    if s.pointee.lineStarts == nil { justSourceBuildLines(s) }
    let starts = s.pointee.lineStarts.unsafelyUnwrapped
    let off = max(0, min(offset, s.pointee.count))
    var lo = 0, hi = Int(s.pointee.lineCount) - 1
    while lo < hi { let mid = (lo + hi + 1) >> 1; if Int(starts[mid]) <= off { lo = mid } else { hi = mid - 1 } }
    var col = 0, i = Int(starts[lo])
    while i < off {
        let c = s.pointee.bytes[i]
        let len = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4
        col += len == 4 ? 2 : 1
        i += len
    }
    return (lo + 1, col + 1)
}

/// Heap teardown: release script declaration metadata, source positions and the shared source.
nonisolated func justCodeFreeCold(_ c: UnsafeMutablePointer<JustCode>) {
    if let bindings = c.pointee.info.scriptBindings {
        bindings.deinitialize(count: 1)
        bindings.deallocate()
    }
    c.pointee.info.positions?.deallocate()
    if let s = c.pointee.info.source { justSourceRelease(s) }
    if let sites = c.pointee.info.templateSites {
        for i in 0..<c.pointee.info.templateSiteCount { UnsafeMutablePointer(mutating: sites[i].elements).deallocate() }
        sites.deallocate()
    }
}

// MARK: The position table

/// (number of position entries, number of span pairs).
@inline(__always) nonisolated private func justPosCounts(_ i: JustFunctionInfo) -> (pos: Int, spans: Int) {
    let n = Int(i.posCount)
    guard n > 0, let t = i.positions, t[n - 1].offset == justPosTrailerMagic else { return (n, 0) }
    let sp = Int(t[n - 1].op)
    return (n - 1 - 2 * sp, sp)
}

/// The source byte offset recorded for the last site at or before `word`; nil when the function has no table.
/// A word before the first entry gets the first entry (JeffJS's rule), so a frame always has a position.
nonisolated func justCodeSourceOffset(_ code: UnsafePointer<JustCode>, _ word: Int) -> Int? {
    let info = code.pointee.info
    let (np, _) = justPosCounts(info)
    guard np > 0, let t = info.positions else { return nil }
    var lo = 0, hi = np - 1, best = 0
    let w = UInt32(truncatingIfNeeded: max(word, 0))
    while lo <= hi { let mid = (lo + hi) >> 1; if t[mid].op <= w { best = mid; lo = mid + 1 } else { hi = mid - 1 } }
    return Int(t[best].offset)
}

/// `justCodePosition(code, word) -> (line, col)`: 1-based line, 1-based UTF-16 column of the site covering `word`.
/// (0, 0) when the code has no source or no table (native frames, the prototype compiler's code).
nonisolated func justCodePosition(_ code: UnsafePointer<JustCode>, _ word: Int) -> (line: Int, col: Int) {
    guard let src = code.pointee.info.source, let off = justCodeSourceOffset(code, word) else { return (0, 0) }
    return justSourceLineColumn(src, off)
}

/// The expression span [start, end) recorded for the instruction containing `word` (member access, call, `new`).
nonisolated func justCodeExprSpan(_ code: UnsafePointer<JustCode>, _ word: Int) -> (start: Int, end: Int)? {
    justCodeExprSpanAt(code, word, alt: false)
}

/// PARSE-24: the alternate span of the instruction containing `word` (a second pair recorded for the same word, an
/// iterator open), else its only span.
nonisolated func justCodeExprAltSpan(_ code: UnsafePointer<JustCode>, _ word: Int) -> (start: Int, end: Int)? {
    justCodeExprSpanAt(code, word, alt: true)
}

nonisolated private func justCodeExprSpanAt(_ code: UnsafePointer<JustCode>, _ word: Int, alt: Bool) -> (start: Int, end: Int)? {
    let info = code.pointee.info
    let (np, ns) = justPosCounts(info)
    guard ns > 0, let t = info.positions, word >= 0 else { return nil }
    let sp = t + np
    var lo = 0, hi = ns - 1, best = -1
    let w = UInt32(truncatingIfNeeded: word)
    while lo <= hi { let mid = (lo + hi) >> 1; if sp[2 * mid].op <= w { best = mid; lo = mid + 1 } else { hi = mid - 1 } }
    guard best >= 0 else { return nil }
    let last = best
    while best > 0, sp[2 * (best - 1)].op == sp[2 * best].op { best -= 1 }   // the primary of a pair
    let start = Int(sp[2 * best].op)                    // the instruction's op word
    guard let op = JOp(rawValue: UInt8(truncatingIfNeeded: code.pointee.ops[start])), word <= start + justOperandCount(op) else { return nil }
    let k = alt ? last : best
    return (Int(sp[2 * k].offset), Int(sp[2 * k + 1].offset))
}

/// The text error messages quote: "o.f()" for "(In 'o.f()', 'o.f' is undefined)", "w.C[b]" for "(evaluating 'w.C[b]')".
nonisolated func justCodeExprText(_ code: UnsafePointer<JustCode>, _ word: Int) -> String? {
    guard let src = code.pointee.info.source, let sp = justCodeExprSpan(code, word) else { return nil }
    return justSourceSlice(src, sp.start, sp.end)
}

/// The file / script name atom of the code (`JustSource.url`; `JA.null` for anonymous text).
nonisolated func justCodeSourceURL(_ code: UnsafePointer<JustCode>) -> JustAtom {
    code.pointee.info.source?.pointee.url ?? code.pointee.info.fileAtom
}

// MARK: Function.prototype.toString

/// The function's source text, exactly as written (a class constructor: the whole class; a method / accessor: from its
/// key or modifier; an arrow: from its parameters). nil: no source (native, or compiled without one): the caller
/// answers "function name() {\n    [native code]\n}".
nonisolated func justFunctionSourceBytes(_ code: UnsafePointer<JustCode>) -> UnsafeBufferPointer<UInt8>? {
    let i = code.pointee.info
    guard let src = i.source, i.srcEnd > i.srcStart else { return nil }
    return justSourceBytes(src, Int(i.srcStart), Int(i.srcEnd))
}

nonisolated func justFunctionSourceText(_ code: UnsafePointer<JustCode>) -> String? {
    justFunctionSourceBytes(code).map { String(decoding: $0, as: UTF8.self) }
}
