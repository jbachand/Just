// RegExpGlobal.swift — PERF-REGEX: the global loops of @@match / @@replace on a pristine RegExp with ONE matcher
// (machine + prefilter built once, regExpExecLoop) instead of a RegExpBuiltinExec per match.
//
// Exactness: on a pristine receiver nothing user-visible runs between two matches, so the per-match lastIndex
// writes and legacy-static records of the generic loop are only observable through their final state, which this
// loop reproduces: legacy statics = the last successful match, lastIndex = 0
// after the final failing scan, or = the start of the failing scan before a matcher error (step limit / OOM) is
// thrown. A next start inside a surrogate pair under u / v (RegExpBuiltinExec's `midPair` retry) is not handled
// here: the loop stops with `.fallback` and lastIndex set, and the caller continues with its generic loop.

import Foundation

nonisolated enum JustRegExpGlobalResult { case done, exception, fallback }

/// Runs every remaining match of the pristine global RegExp `rx` over `s` (borrowed; lastIndex already set by the
/// caller, normally 0). `onMatch(caps, nCap)` sees each match's capture pairs (valid during the call only).
nonisolated func justRegExpGlobalEach(_ h: JustHeapPtr, _ rx: UnsafeMutablePointer<JustObject>, _ s: JustValue, unicode: Bool,
                                      _ onMatch: (UnsafeMutablePointer<Int32>, Int) -> Void) -> JustRegExpGlobalResult {
    guard let li = justRegExpGetLastIndex(h, rx) else { return .exception }
    let rec = justRegExpRecord(rx)
    let bits = rec.pointee.flagBits
    let uv = bits & (JustRegExpFlag.unicode | JustRegExpFlag.unicodeSets) != 0
    let units = justStringCellUnits(s.strPtr)
    let length = units.count
    let start = Int(li)
    if start > length || (uv && justRegExpMidPair(units, start)) { return .fallback }
    let code = justRegExpCode(rec)
    if code.count <= regExpHeaderSize { return justRegExpSetLastIndex(h, rx, 0) ? .done : .exception }
    let nCap = max(1, regExpCaptureCount(code))
    let state = justRegExpRealmState(h)
    let input: UnsafeRawPointer = units.latin1.map { UnsafeRawPointer($0) } ?? UnsafeRawPointer(units.utf16.unsafelyUnwrapped)
    let isLatin1 = units.latin1 != nil
    return withUnsafeTemporaryAllocation(of: Int32.self, capacity: nCap * 2) { buf -> JustRegExpGlobalResult in
        let caps = buf.baseAddress!
        var lastStart: Int32 = -1
        var lastEnd: Int32 = -1
        var fallbackAt = -1
        var at = 0
        var sc = RegExpScratch()
        let own = !state.pointee.scratch.inUse
        let st = withUnsafeMutablePointer(to: &sc) { tmp -> RegExpExecStatus in
            let scr = own ? (UnsafeMutableRawPointer(state) + MemoryLayout<JustRegExpRealmState>.offset(of: \.scratch)!)
                .assumingMemoryBound(to: RegExpScratch.self) : tmp
            return regExpExecLoop(code: code, input: input, isLatin1: isLatin1, length: length, start: start, prefilter: rec.pointee.prefilter,
                                  scratch: scr, captures: caps, at: &at) { c in
                if nCap == 1 {
                    // Only the full match survives. A later unsuccessful scan may clobber c.
                    lastStart = c[0]
                    lastEnd = c[1]
                } else {
                    justRegExpRecordLegacy(h, state, s, c, nCap)
                }
                onMatch(c, nCap)
                let ms = Int(c[0]), me = Int(c[1])
                let next = me == ms ? Int(justAdvanceStringIndex(units, Int64(me), unicode: unicode)) : me
                if uv && justRegExpMidPair(units, next) { fallbackAt = next; return -1 }
                return next
            }
        }
        if lastStart >= 0 {
            caps[0] = lastStart
            caps[1] = lastEnd
            justRegExpRecordLegacy(h, state, s, caps, 1)
        }
        sc.free()
        switch st {
        case .noMatch: return justRegExpSetLastIndex(h, rx, 0) ? .done : .exception
        case .match: return justRegExpSetLastIndex(h, rx, fallbackAt) ? .fallback : .exception
        default:
            if !justRegExpSetLastIndex(h, rx, at) { return .exception }
            _ = justRegExpStatusThrow(h, st)
            return .exception
        }
    }
}

/// True when `i` is the low half of a surrogate pair of `u` (RegExpBuiltinExec's mid-pair lastIndex case).
@inline(__always) nonisolated func justRegExpMidPair(_ u: JustCodeUnits, _ i: Int) -> Bool {
    guard let w = u.utf16, i > 0, i < u.count else { return false }
    return w[i] & 0xFC00 == 0xDC00 && w[i - 1] & 0xFC00 == 0xD800
}
