// DOM/WorkersClone.swift — DOM-23: the structured-clone path of worker postMessage, behind ONE pair of functions so
// BRG-16 (Builtins/StructuredClone.swift) can replace it: `justWorkerClone` (StructuredSerializeWithTransfer in the
// sender's heap) and `justWorkerCloneRead` (StructuredDeserialize in the receiver's heap, on another thread).
//
// The record is BRG-07's pure-Swift `JustSer` tree (DOM/MessagingClone.swift): no JS values, no heap pointers, so it
// can cross threads. Supported: primitives, plain objects, arrays, ArrayBuffers (copied; transferred = detached in the
// sender), typed arrays / DataView, Date, RegExp, Map, Set, Error, boxed primitives, DOMException, cycles and identity.
// MessagePorts cannot cross heaps yet: a port in the message or the transfer list is a DataCloneError (gap).

import Foundation

/// A serialized worker message (immutable; safe to hand to another thread).
nonisolated final class JustWorkerPayload: @unchecked Sendable {
    let record: JustSerialized
    init(_ r: JustSerialized) { record = r }
}

/// Serializes `message` (borrowed) with `transfer` (borrowed objects) in the current heap. nil = threw (pending).
nonisolated func justWorkerClone(_ h: JustHeapPtr, _ message: JustValue, transfer: UnsafeBufferPointer<JustValue>) -> JustWorkerPayload? {
    for t in transfer where justImplIfIs(h, t, "MessagePort", JustMessagePortImpl.self) != nil {
        _ = justThrowDOMException(h, "DataCloneError")
        return nil
    }
    guard let s = justSerializeForMessage(h, message, transfer: transfer) else { return nil }
    return JustWorkerPayload(s)
}

/// Deserializes `p` in the current realm of `h`: owned value, or .exception (pending).
nonisolated func justWorkerCloneRead(_ h: JustHeapPtr, _ p: JustWorkerPayload) -> JustValue {
    justDeserializeMessage(h, p.record, ports: [])
}
