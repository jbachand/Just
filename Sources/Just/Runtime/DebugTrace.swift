import Foundation

// Debug traces for "x is not a function" hunts (off unless the env switch is set; one Bool test on the miss paths).
//
// JUST_CALL_UNDEFINED_DEBUG=1: when a call throws "… is not a function", stderr gets the callee value, the receiver
//   (method calls) with its [[Prototype]] chain, and the last property read that found nothing (key + holder chain),
//   which is usually the lookup that produced the undefined callee.
// JUST_MISSING_PROPERTY_DEBUG=1: every [[Get]] of a string key that finds nothing on a host object or the global
//   (window, navigator, document, element wrappers …) is logged once per (class, key).

nonisolated let justCallUndefinedDebug = getenv("JUST_CALL_UNDEFINED_DEBUG") != nil
nonisolated let justMissingPropertyDebug = getenv("JUST_MISSING_PROPERTY_DEBUG") != nil
nonisolated let justPropertyMissTrace = justCallUndefinedDebug || justMissingPropertyDebug

nonisolated final class JustDebugTraceState: @unchecked Sendable {
    static let shared = JustDebugTraceState()
    let lock = NSLock()
    var lastMiss: [UInt: String] = [:]          // heap address -> "key on chain"
    var seen: Set<String> = []
}

/// "Class -> Proto -> Proto" for `o` (plain data reads only: no getter runs).
nonisolated func justDebugChain(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> String {
    var parts: [String] = []
    var cur: UnsafeMutablePointer<JustObject>? = o
    var depth = 0
    while let c = cur, depth < 12 {
        let cid = c.pointee.classID
        let internalName = justAtomToSwiftString(h, h.pointee.classes[Int(cid)].name)
        parts.append(justJscClassName(h, c) + "{cls=\(internalName)#\(cid)}")
        cur = c.pointee.shape.pointee.proto
        depth += 1
    }
    return parts.joined(separator: " -> ")
}

nonisolated func justDebugAtomText(_ h: JustHeapPtr, _ a: JustAtom) -> String {
    justAtomIsIndex(a) ? "[\(justAtomIndex(a))]" : "'" + justAtomToSwiftString(h, a) + "'"
}

/// A [[Get]] of `a` on `o` found nothing (called only when justPropertyMissTrace).
@inline(never) nonisolated func justDebugPropertyMiss(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) {
    if justAtomIsIndex(a) { return }
    let key = justDebugAtomText(h, a)
    let st = JustDebugTraceState.shared
    if justCallUndefinedDebug {
        let text = key + " on " + justDebugChain(h, o)
        st.lock.lock(); st.lastMiss[UInt(bitPattern: h)] = text; st.lock.unlock()
    }
    if justMissingPropertyDebug {
        let cid = o.pointee.classID
        guard cid >= JustClass.firstHost || cid == JustClass.global.rawValue else { return }
        let cls = justJscClassName(h, o)
        let tag = cls + "." + key
        st.lock.lock(); let fresh = st.seen.insert(tag).inserted; st.lock.unlock()
        if fresh { fputs("[JustMissingProperty] \(cls).\(key) absent (chain \(justDebugChain(h, o)))\n", stderr) }
    }
}

/// A call's callee `fv` is not callable (called only when justCallUndefinedDebug). `receiver` = the method call's this.
@inline(never) nonisolated func justDebugNotCallable(_ h: JustHeapPtr, _ fv: JustValue, receiver: JustValue?) {
    let st = JustDebugTraceState.shared
    st.lock.lock(); let miss = st.lastMiss[UInt(bitPattern: h)] ?? "none"; st.lock.unlock()
    var line = "[JustCallUndefined] callee=" + justJscValueDescription(h, fv)
    if fv.isObj { line += " (" + justDebugChain(h, fv.objPtr) + ")" }
    if let r = receiver {
        line += " receiver=" + justJscValueDescription(h, r)
        if r.isObj { line += " (" + justDebugChain(h, r.objPtr) + ")" }
    }
    line += " lastMiss=" + miss
    fputs(line + "\n", stderr)
}

// JUST_REJECTION_DEBUG=1: an unhandled rejection's reason (also from a muted script, whose text the page never sees)
// is printed to stderr with its class chain and own data properties, nested objects one level deep (plain data reads
// only: no getter, proxy trap or conversion runs).
nonisolated let justRejectionDebug = getenv("JUST_REJECTION_DEBUG") != nil

nonisolated func justDebugDescribe(_ h: JustHeapPtr, _ v: JustValue, depth: Int = 0) -> String {
    guard v.isObj else { return justJscValueDescription(h, v) }
    let o = v.objPtr
    if depth > 1 { return justJscClassName(h, o) }
    var parts: [String] = []
    if let id = justIDLInterfaceId(h, "DOMException"), justIDLImplements(h, v, id) {
        let r = justDOMExceptionRecord(o).pointee
        parts.append("name: " + justJscValueDescription(h, r.name) + ", message: " + justJscValueDescription(h, r.message))
    }
    let s = o.pointee.shape
    var i: Int32 = 0
    while i < s.pointee.count, parts.count < 24 {
        let a = justShapeKeyAt(s, i)
        if a != 0, UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindData {
            parts.append(justDebugAtomText(h, a) + ": " + justDebugDescribe(h, justSlot(o, Int(i)).pointee, depth: depth + 1))
        } else if a != 0 {
            parts.append(justDebugAtomText(h, a) + ": <accessor>")
        }
        i += 1
    }
    if o.pointee.classID == JustClass.array.rawValue { parts.insert("length: \(o.pointee.u32)", at: 0) }
    return justJscClassName(h, o) + " {" + parts.joined(separator: ", ") + "}"
}

@inline(never) nonisolated func justDebugRejection(_ h: JustHeapPtr, _ reason: JustValue, _ origin: String) {
    var line = "[JustRejection] \(origin): " + justDebugDescribe(h, reason)
    if reason.isObj { line += " chain " + justDebugChain(h, reason.objPtr) }
    fputs(line + "\n", stderr)
}
