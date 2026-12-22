// Builtins/StructuredClone.swift — BRG-16: HTML §2.7 structured serialization.
//
//   StructuredSerializeInternal / StructuredDeserialize with the memory map (identity and cycles kept),
//   StructuredSerializeWithTransfer / StructuredDeserializeWithTransfer (ArrayBuffer detach, MessagePort ship),
//   StructuredSerializeForStorage (History state), and the global `structuredClone(value, {transfer})`.
//
// The serialized form (`JustSer`, `JustSerialized`) is pure Swift (no JS values, no heap pointers): it can sit in a port
// message queue, be delivered to several BroadcastChannels and be dropped at teardown without touching the heap.
// Strings keep their exact UTF-16 units (lone surrogates included).
//
// Types (HTML StructuredSerializeInternal order): undefined, null, booleans, numbers (-0 / NaN kept), strings, BigInts;
// Boolean / Number / String / BigInt objects; Date; RegExp (source + flags; lastIndex not kept); ArrayBuffer (copied,
// resizable keeps maxByteLength; transferred = detached, bytes taken after the whole graph is serialized); typed arrays
// and DataView (their buffer serialized once per graph; length-tracking views stay length-tracking; out of bounds or
// detached = DataCloneError); Map / Set (entries copied before any of them is serialized); Error (name in the seven
// native names else "Error"; own data `message` ToString'd; own data string `stack` kept, as WebKit and JeffJS do);
// arrays (length + own enumerable string keys, holes kept); ordinary objects (own enumerable string keys, getters run,
// a key deleted by an earlier getter is skipped; prototype becomes %Object.prototype%); [Serializable] platform objects
// through `justSerializableHooks` (DOMException, Blob / File); MessagePort through the transfer list only.
// Everything else throws DataCloneError: symbols, functions, Proxy, WeakMap / WeakSet / WeakRef / Promise, generators,
// the global, platform objects without a hook, and SharedArrayBuffer (Just is never cross-origin isolated, so HTML's
// "cross-origin isolated capability" check always fails).
//
// Texts (owner rule: JeffJS / the app's polyfills, WebWorkersGlue.swift serializerJS): DataCloneError "The object can not
// be cloned." (= BRG-01's default for the name) and "Duplicate transferable"; structuredClone with no argument:
// TypeError "Not enough arguments". Exceptions thrown by getters / ToString propagate unchanged. Deep graphs: the
// recursion checks the native stack and throws the engine's RangeError "Maximum call stack size exceeded.".

import Foundation

// MARK: - Serialized form

nonisolated indirect enum JustSer {
    case undefined, null
    case bool(Bool), number(Double), string([UInt16]), bigint([UInt16])
    case ref(Int)                                       // an object already serialized (memory index)
    case object([([UInt16], JustSer)])
    case array(UInt32, [([UInt16], JustSer)])
    case date(Double)
    case regexp([UInt16], [UInt16])
    case boxed(JustSer)                                 // Boolean / Number / String / BigInt object of that primitive
    case map([(JustSer, JustSer)]), set([JustSer])
    case error(String, [UInt16]?, [UInt16]?)            // name, message, stack
    case arrayBuffer([UInt8], Int?)                     // bytes, maxByteLength (resizable)
    case transferred(Int)                               // index into JustSerialized.buffers
    case view(Int, JustSer, Int, Int, Bool)             // TA kind (-1 DataView), buffer, byteOffset, length, length-tracking
    case platform(Int, AnyObject)                       // justSerializableHooks index, the hook's payload
    case port(Int)                                      // index into the transferred ports
}

/// A transferred ArrayBuffer's bytes (taken at the transfer step).
nonisolated struct JustSerBuffer {
    let bytes: [UInt8]
    let maxByteLength: Int?
}

/// A serialized value: the graph + what it transfers (MessagePort impls and ArrayBuffer contents, in transfer order).
nonisolated final class JustSerialized {
    let root: JustSer
    let ports: [JustMessagePortImpl]
    let buffers: [JustSerBuffer]
    init(root: JustSer, ports: [JustMessagePortImpl], buffers: [JustSerBuffer] = []) {
        self.root = root; self.ports = ports; self.buffers = buffers
    }
}

// MARK: - [Serializable] platform objects

/// A [Serializable] interface's serialization / deserialization steps. `serialize` returns nil when `v` is not an
/// instance of the interface, else the payload (pure Swift; immutable or copied). `deserialize` makes the new object in
/// the current realm (owned, or .exception). Packages with a [Serializable] interface add a row here.
nonisolated struct JustSerializableHook {
    let serialize: (JustHeapPtr, JustValue, _ forStorage: Bool) -> AnyObject?
    let deserialize: (JustHeapPtr, AnyObject) -> JustValue
}

nonisolated final class JustSerDOMException {
    let name: String, message: String
    init(name: String, message: String) { self.name = name; self.message = message }
}

nonisolated let justSerializableHooks: [JustSerializableHook] = [
    // DOMException (WebIDL §3.14.1): name + message.
    JustSerializableHook(serialize: { h, v, _ in
        justDOMExceptionSerialize(h, v).map { JustSerDOMException(name: $0.name, message: $0.message) }
    }, deserialize: { h, p in
        let d = unsafeDowncast(p, to: JustSerDOMException.self)
        return justDOMExceptionDeserialize(h, name: d.name, message: d.message)
    }),
    // Blob / File (FileAPI §3.1 / §4.1): the snapshot state is immutable, so the record itself is the payload.
    JustSerializableHook(serialize: { h, v, _ in justBlobDataIfBlob(h, v) },
                         deserialize: { h, p in justNewBlobValue(h, unsafeDowncast(p, to: JustBlobData.self)) }),
]

// MARK: - Texts

nonisolated let justDataCloneText = "The object can not be cloned."
nonisolated let justDuplicateTransferableText = "Duplicate transferable"

@discardableResult
nonisolated func justThrowDataClone(_ h: JustHeapPtr, _ message: String = justDataCloneText) -> JustValue {
    justThrowDOMException(h, "DataCloneError", message)
}

// MARK: - Helpers

nonisolated private struct JustCloneError: Error {}

nonisolated private func justUnits(_ h: JustHeapPtr, _ s: JustValue) -> [UInt16] {
    let u = justStringUnits(h, s)
    var out = [UInt16](repeating: 0, count: u.count)
    if let l = u.latin1 { for i in 0..<u.count { out[i] = UInt16(l[i]) } }
    else if let p = u.utf16 { for i in 0..<u.count { out[i] = p[i] } }
    return out
}
nonisolated private func justUnitsString(_ h: JustHeapPtr, _ u: [UInt16]) -> JustValue {
    u.withUnsafeBufferPointer { justNewStringUnitsNarrowing(h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, $0.count) }
}
nonisolated private let justSerErrorNames: Set<String> = ["Error", "EvalError", "RangeError", "ReferenceError", "SyntaxError",
                                                          "TypeError", "URIError"]

// MARK: - Serializer

nonisolated private final class JustSerializer {
    let h: JustHeapPtr
    let forStorage: Bool
    var memory: [UInt: Int] = [:]
    var count = 0
    var transferPorts: [UInt: Int] = [:]
    var transferBuffers: [UInt: Int] = [:]
    init(_ h: JustHeapPtr, forStorage: Bool) { self.h = h; self.forStorage = forStorage }

    func fail() throws -> Never {
        if !justHasException(h) { justThrowDataClone(h) }
        throw JustCloneError()
    }
    func remember(_ key: UInt) { memory[key] = count; count += 1 }

    func ser(_ v: JustValue) throws -> JustSer {
        if v.isUndefined { return .undefined }
        if v.isNull { return .null }
        if v.isBool { return .bool(v.boolValue) }
        if v.isNumber { return .number(v.number) }
        if v.isString { return .string(justUnits(h, v)) }
        if v.isBigInt { return .bigint(try bigintText(v)) }
        guard v.isObj else { try fail() }          // symbols
        let o = v.objPtr
        let key = UInt(bitPattern: o)
        if let i = memory[key] { return .ref(i) }
        if justNativeStackLow() { _ = justThrow(h, .rangeError, .stackOverflow); throw JustCloneError() }
        if let p = transferPorts[key] { remember(key); return .port(p) }
        if let b = transferBuffers[key] { remember(key); return .transferred(b) }
        let cid = o.pointee.classID
        if cid >= JustClass.firstHost {
            for (i, hook) in justSerializableHooks.enumerated() {
                guard let payload = hook.serialize(h, v, forStorage) else { continue }
                remember(key)
                return .platform(i, payload)
            }
            try fail()
        }
        if justIsCallable(h, v) { try fail() }
        guard let c = JustClass(rawValue: cid) else { try fail() }
        switch c {
        case .boolean, .number, .string, .bigint:
            remember(key)
            return .boxed(try ser(justBoxedValue(o)))
        case .date:
            remember(key)
            return .date(justDateTime(o))
        case .regexp:
            remember(key)
            let r = justRegExpRecord(o)
            return .regexp(justUnits(h, r.pointee.source), justUnits(h, r.pointee.flagsText))
        case .arrayBuffer:
            let r = justBufferRecord(o)
            if r.pointee.flags & JustBufferFlag.detached != 0 { try fail() }
            remember(key)
            let n = r.pointee.byteLength
            var bytes = [UInt8](repeating: 0, count: n)
            if n > 0, let d = r.pointee.data { bytes.withUnsafeMutableBytes { $0.baseAddress!.copyMemory(from: d, byteCount: n) } }
            return .arrayBuffer(bytes, r.pointee.flags & JustBufferFlag.resizable != 0 ? r.pointee.maxByteLength : nil)
        case .dataView, .uint8ClampedArray, .int8Array, .uint8Array, .int16Array, .uint16Array, .int32Array, .uint32Array,
             .float16Array, .float32Array, .float64Array, .bigInt64Array, .bigUint64Array:
            let r = justViewRecord(o)
            let kind = c == .dataView ? -1 : Int(cid - JustClass.uint8ClampedArray.rawValue)
            let len = kind < 0 ? justDVLen(o) : justTALen(o)
            if len < 0 { try fail() }                                  // IsArrayBufferViewOutOfBounds (detached included)
            let tracking = r.pointee.flags & 1 != 0
            let off = r.pointee.byteOffset
            remember(key)
            let b = try ser(.obj(r.pointee.buffer))
            return .view(kind, b, off, tracking ? 0 : len, tracking)
        case .map, .set:
            remember(key)
            let t = justMapTable(o)
            var pairs: [(JustValue, JustValue)] = []
            for i in 0..<Int(t.pointee.used) {
                let e = t.pointee.entries.unsafelyUnwrapped[i]
                if e.key.isUninitialized { continue }
                pairs.append((justDupped(e.key), justDupped(e.value)))
            }
            defer { for (k, x) in pairs { justFree(h, k); justFree(h, x) } }
            if c == .map {
                var out: [(JustSer, JustSer)] = []
                out.reserveCapacity(pairs.count)
                for (k, x) in pairs { out.append((try ser(k), try ser(x))) }
                return .map(out)
            }
            var out: [JustSer] = []
            out.reserveCapacity(pairs.count)
            for (k, _) in pairs { out.append(try ser(k)) }
            return .set(out)
        case .error:
            remember(key)
            let nv = justGet(h, o, JA.name)
            if nv.isException { try fail() }
            var name = "Error"
            if nv.isString, let s = justToSwiftString(h, nv), justSerErrorNames.contains(s) { name = s }
            justFree(h, nv)
            return .error(name, try ownDataString(o, JA.message, convert: true), try ownDataString(o, JA.stack, convert: false))
        case .array, .object, .arguments, .mappedArguments:
            remember(key)
            var keys = JustValueList(ptr: nil, count: 0, cap: 0)
            guard justOwnKeys(h, o, [.strings, .enumerableOnly], &keys) else { try fail() }
            defer { justListFree(h, &keys) }
            var props: [([UInt16], JustSer)] = []
            props.reserveCapacity(Int(keys.count))
            for i in 0..<Int(keys.count) {
                let k = keys.ptr.unsafelyUnwrapped[i]
                let a = justToPropertyKey(h, k)
                let has = justHasOwn(h, o, a)                         // a getter may have deleted it
                if has < 0 { try fail() }
                if has == 0 { continue }
                let ks = justToString(h, justDupped(k))
                if ks.isException { try fail() }
                let ku = justUnits(h, ks)
                justFree(h, ks)
                let x = justGet(h, o, a)
                if x.isException { try fail() }
                defer { justFree(h, x) }
                props.append((ku, try ser(x)))
            }
            if c == .array { return .array(justArrayGetLength(o), props) }
            return .object(props)
        default:
            try fail()
        }
    }

    /// An own data property's value as UTF-16 (ToString'd when `convert`, else only when it is a string); nil = absent,
    /// an accessor, or (without `convert`) not a string.
    func ownDataString(_ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, convert: Bool) throws -> [UInt16]? {
        var d = JustPropDesc()
        let has = justGetOwn(h, o, a, &d)
        if has < 0 { try fail() }
        if has == 0 { return nil }
        defer { justFree(h, d.value); justFree(h, d.getter); justFree(h, d.setter) }
        guard d.flags & JP.hasValue != 0 else { return nil }
        if d.value.isString { return justUnits(h, d.value) }
        if !convert { return nil }
        let s = justToString(h, justDupped(d.value))
        if s.isException { try fail() }
        defer { justFree(h, s) }
        return justUnits(h, s)
    }

    func bigintText(_ v: JustValue) throws -> [UInt16] {
        let s = justBigIntToString(h, v, radix: 10)
        if s.isException { try fail() }
        defer { justFree(h, s) }
        return justUnits(h, s)
    }
}

// MARK: - Serialize entry points

/// StructuredSerialize(value) / StructuredSerializeForStorage(value). nil = threw (DataCloneError or an exception from a
/// getter / ToString).
nonisolated func justStructuredSerialize(_ h: JustHeapPtr, _ value: JustValue, forStorage: Bool) -> JustSerialized? {
    let s = JustSerializer(h, forStorage: forStorage)
    guard let root = try? s.ser(value) else { return nil }
    return JustSerialized(root: root, ports: [])
}

/// StructuredSerializeWithTransfer(value, transferList). `transfer` borrowed. nil = threw. On success the transferred
/// ArrayBuffers are detached (their bytes are in the result) and the transferred MessagePorts are detached from this
/// side (`detached`, queue disabled); the caller ships them (`justShipPort`) when it deserializes.
nonisolated func justStructuredSerializeWithTransfer(_ h: JustHeapPtr, _ value: JustValue,
                                                     transfer: UnsafeBufferPointer<JustValue>) -> JustSerialized? {
    let s = JustSerializer(h, forStorage: false)
    var ports: [JustMessagePortImpl] = []
    var buffers: [UnsafeMutablePointer<JustObject>] = []
    for t in transfer {
        guard t.isObj else { justThrowDataClone(h); return nil }
        let k = UInt(bitPattern: t.objPtr)
        if s.transferPorts[k] != nil || s.transferBuffers[k] != nil {
            justThrowDataClone(h, justDuplicateTransferableText); return nil
        }
        if t.objPtr.pointee.classID == JustClass.arrayBuffer.rawValue {
            let f = justBufferRecord(t.objPtr).pointee.flags
            if f & (JustBufferFlag.detached | JustBufferFlagX.notDetachable) != 0 { justThrowDataClone(h); return nil }
            s.transferBuffers[k] = buffers.count
            buffers.append(t.objPtr)
        } else if let p = justImplIfIs(h, t, "MessagePort", JustMessagePortImpl.self) {
            if p.detached { justThrowDataClone(h); return nil }
            s.transferPorts[k] = ports.count
            ports.append(p)
        } else {
            justThrowDataClone(h); return nil                  // SharedArrayBuffer, non-transferable objects
        }
    }
    guard let root = try? s.ser(value) else { return nil }
    // Transfer steps (after the whole graph: getters may have detached something meanwhile).
    for b in buffers where justBufferIsDetached(b) { justThrowDataClone(h); return nil }
    for p in ports where p.detached { justThrowDataClone(h); return nil }
    var moved: [JustSerBuffer] = []
    moved.reserveCapacity(buffers.count)
    for b in buffers {
        let r = justBufferRecord(b)
        let n = r.pointee.byteLength
        var bytes = [UInt8](repeating: 0, count: n)
        if n > 0, let d = r.pointee.data { bytes.withUnsafeMutableBytes { $0.baseAddress!.copyMemory(from: d, byteCount: n) } }
        moved.append(JustSerBuffer(bytes: bytes, maxByteLength: r.pointee.flags & JustBufferFlag.resizable != 0 ? r.pointee.maxByteLength : nil))
        justArrayBufferDetach(h, b)
    }
    for p in ports { p.detached = true; p.enabled = false }
    return JustSerialized(root: root, ports: ports, buffers: moved)
}

// MARK: - Deserializer

nonisolated private final class JustDeserializer {
    let h: JustHeapPtr
    let s: JustSerialized
    var memory: [JustValue] = []                       // borrowed (owned by the graph being built)
    let ports: [JustValue]
    init(_ h: JustHeapPtr, _ s: JustSerialized, ports: [JustValue]) { self.h = h; self.s = s; self.ports = ports }

    func intr(_ i: JustIntrinsic) -> UnsafeMutablePointer<JustObject>? { justIntrinsicObject(h, i) }

    func newBuffer(_ bytes: [UInt8], _ maxByteLength: Int?) -> JustValue {
        let b = justNewArrayBuffer(h, byteLength: bytes.count, maxByteLength: maxByteLength)
        if b.isException { return b }
        if !bytes.isEmpty, let d = justBufferRecord(b.objPtr).pointee.data {
            bytes.withUnsafeBytes { d.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
        }
        return b
    }

    /// Owned value or .exception.
    func de(_ x: JustSer) -> JustValue {
        switch x {
        case .undefined: return .undefined
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .number(let d): return justNumber(d)
        case .string(let u): return justUnitsString(h, u)
        case .bigint(let u):
            let t = justUnitsString(h, u); defer { justFree(h, t) }
            return justStringToBigInt(h, t)
        case .ref(let i): return justDupped(memory[i])
        case .port(let i): return keep(justDupped(ports[i]))
        case .platform(let i, let p): return keep(justSerializableHooks[i].deserialize(h, p))
        case .date(let t): return keep(justNewDate(h, proto: intr(.dateProto), time: t))
        case .regexp(let src, let fl):
            let p = justUnitsString(h, src), f = justUnitsString(h, fl)
            defer { justFree(h, p); justFree(h, f) }
            return keep(justRegExpCreate(h, p, f))
        case .boxed(let inner):
            let v = de(inner)
            if v.isException { return v }
            let (cls, proto): (JustClass, JustIntrinsic) = v.isBool ? (.boolean, .booleanProto) : v.isString ? (.string, .stringProto)
                : v.isBigInt ? (.bigint, .bigintProto) : (.number, .numberProto)
            if cls == .string { defer { justFree(h, v) }; return keep(justToObject(h, v)) }
            return keep(justNewBoxed(h, proto: intr(proto), class: cls, value: v))
        case .arrayBuffer(let bytes, let max): return keep(newBuffer(bytes, max))
        case .transferred(let i): return keep(newBuffer(s.buffers[i].bytes, s.buffers[i].maxByteLength))
        case .view(let kind, let bs, let off, let len, let tracking):
            let slot = memory.count
            memory.append(.undefined)
            let b = de(bs)
            if b.isException { return b }
            defer { justFree(h, b) }
            let bl = justBufferByteLength(b.objPtr)
            let bytes = tracking ? 0 : (kind < 0 ? len : len << JustTAKind.shift(kind))
            if off > bl || off + bytes > bl { return justThrowDataClone(h) }
            let v = kind < 0
                ? justNewViewObject(h, proto: intr(.dataViewProto), class: JustClass.dataView.rawValue, buffer: b.objPtr,
                                    byteOffset: off, length: len, lengthTracking: tracking)
                : justNewTypedArrayView(h, kind: kind, buffer: b.objPtr, byteOffset: off, length: len, lengthTracking: tracking)
            if !v.isException { memory[slot] = v }
            return v
        case .map(let pairs):
            let m = keep(justNewMapObject(h, proto: intr(.mapProto), class: .map))
            if m.isException { return m }
            for (ks, vs) in pairs {
                let k = de(ks); if k.isException { justFree(h, m); return k }
                let v = de(vs); if v.isException { justFree(h, k); justFree(h, m); return v }
                justMapSet(h, justMapTable(m.objPtr), key: k, value: v)
            }
            return m
        case .set(let items):
            let m = keep(justNewMapObject(h, proto: intr(.setProto), class: .set))
            if m.isException { return m }
            for ks in items {
                let k = de(ks); if k.isException { justFree(h, m); return k }
                justMapSet(h, justMapTable(m.objPtr), key: k, value: .undefined)
            }
            return m
        case .error(let name, let msg, let stack):
            let t: JustErrorType = ["EvalError": .evalError, "RangeError": .rangeError, "ReferenceError": .referenceError,
                                    "SyntaxError": .syntaxError, "TypeError": .typeError, "URIError": .uriError][name] ?? .error
            let e = keep(justNewError(h, t, message: msg.map { justUnitsString(h, $0) } ?? .undefined))
            if let stack, e.isObj {
                _ = justDefineValue(h, e.objPtr, JA.stack, justUnitsString(h, stack), flags: JP.wc)
            }
            return e
        case .array(let len, let props):
            let a = keep(justNewArray(h, capacity: 0))
            if a.isException { return a }
            if len > 0, justSet(h, a.objPtr, JA.length, justNumber(Double(len))) < 0 { justFree(h, a); return .exception }
            if let r = fill(a, props) { return r }
            return a
        case .object(let props):
            let o = keep(.obj(justNewObject(h, proto: intr(.objectProto))))
            if let r = fill(o, props) { return r }
            return o
        }
    }

    func keep(_ v: JustValue) -> JustValue {
        if !v.isException { memory.append(v) }
        return v
    }

    /// Defines the properties; nil on success, else .exception (the object was released).
    func fill(_ o: JustValue, _ props: [([UInt16], JustSer)]) -> JustValue? {
        if justNativeStackLow() { justFree(h, o); return justThrow(h, .rangeError, .stackOverflow) }
        for (k, xs) in props {
            let x = de(xs)
            if x.isException { justFree(h, o); return x }
            let ks = justUnitsString(h, k)
            let a = justToPropertyKey(h, ks)
            justFree(h, ks)
            if justDefineValue(h, o.objPtr, a, x, flags: JP.cwe) < 0 { justFree(h, o); return .exception }
        }
        return nil
    }
}

/// StructuredDeserialize / StructuredDeserializeWithTransfer in the current realm: the value (owned) or .exception.
/// `ports` = the new MessagePort wrappers made for `s.ports` (borrowed), in order.
nonisolated func justStructuredDeserialize(_ h: JustHeapPtr, _ s: JustSerialized, ports: [JustValue] = []) -> JustValue {
    JustDeserializer(h, s, ports: ports).de(s.root)
}

/// StructuredDeserialize(StructuredSerialize(value)) in the current realm (History state with `forStorage`, User
/// Timing's detail). Owned result or .exception.
nonisolated func justStructuredCloneValue(_ h: JustHeapPtr, _ value: JustValue, forStorage: Bool = false) -> JustValue {
    guard let s = justStructuredSerialize(h, value, forStorage: forStorage) else { return .exception }
    return justStructuredDeserialize(h, s)
}

// MARK: - postMessage plumbing (BRG-07 callers)

/// StructuredSerializeWithTransfer for postMessage (MessagePort, BroadcastChannel). nil = threw.
nonisolated func justSerializeForMessage(_ h: JustHeapPtr, _ message: JustValue, transfer: UnsafeBufferPointer<JustValue>) -> JustSerialized? {
    justStructuredSerializeWithTransfer(h, message, transfer: transfer)
}
/// StructuredDeserializeWithTransfer for a message task (the target's realm entered). `ports` borrowed.
nonisolated func justDeserializeMessage(_ h: JustHeapPtr, _ s: JustSerialized, ports: [JustValue]) -> JustValue {
    justStructuredDeserialize(h, s, ports: ports)
}

// MARK: - structuredClone (WindowOrWorkerGlobalScope)

/// Host-op index of structuredClone in the lazy global code space (BRG-02 timers 0..<0x100, BRG-04 atob/btoa 0x100..).
nonisolated let justStructuredCloneOpIndex = 0x210

/// The function a lazy host-op entry stands for (owned), made in the current realm.
nonisolated func justStructuredCloneOpValue(_ h: JustHeapPtr) -> JustValue {
    justNewBuiltinFunction(h, justStructuredCloneFn, name: JA.structuredClone, length: 1, magic: 0)
}

/// Puts structuredClone on the current realm's global `g` (a lazy entry, or a plain property).
nonisolated func justStructuredCloneInstall(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, lazy: Bool) {
    if lazy {
        justLazyGlobalReserve(h, g, JA.structuredClone, UInt32(justStructuredCloneOpIndex) | JustIDLLazyWhat.hostOp << 16, flags: JP.cwe)
    } else {
        _ = justDefineValue(h, g, JA.structuredClone, justStructuredCloneOpValue(h), flags: JP.cwe)
    }
}

// MARK: - reportError (WindowOrWorkerGlobalScope, HTML §8.1.4.6)

nonisolated let justReportErrorOpIndex = 0x211

nonisolated func justReportErrorOpValue(_ h: JustHeapPtr) -> JustValue {
    justNewBuiltinFunction(h, justReportErrorFn, name: justAtom(h, "reportError"), length: 1, magic: 0)
}

nonisolated func justReportErrorInstall(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, lazy: Bool) {
    let a = justAtom(h, "reportError")
    if lazy {
        justLazyGlobalReserve(h, g, a, UInt32(justReportErrorOpIndex) | JustIDLLazyWhat.hostOp << 16, flags: JP.cwe)
    } else {
        _ = justDefineValue(h, g, a, justReportErrorOpValue(h), flags: JP.cwe)
    }
}

/// reportError(e): `e` goes where an uncaught exception goes (the embedder's error hook: the `error` event, the console).
nonisolated let justReportErrorFn: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    if justArgc(argc) < 1 { return justIDLThrowNotEnoughArgs(h) }
    let e = justDupped(justArg(argv, argc, 0))
    if let hook = h.pointee.errorHook { hook(hp, e.bits, nil) }
    justFree(h, e)
    return JustValue.undefined.bits
}

/// structuredClone(value, options): HTML §2.7.11 "structured clone": serialize with the transfer list, then
/// deserialize in the current realm (transferred ports become new ports here).
nonisolated let justStructuredCloneFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    if !t.isUndefinedOrNull {
        guard t.isObj, let r = h.pointee.realms[Int(t.objPtr.pointee.realm)], r.pointee.global == t.objPtr else {
            return justIDLThrowThis(h, "Window", "structuredClone")
        }
    }
    if justArgc(argc) < 1 { return justThrow(h, .typeError, "Not enough arguments").bits }
    var opts = JustIDLDict_StructuredSerializeOptions()
    if !justIDLConvert_StructuredSerializeOptions(h, justArg(argv, argc, 1), &opts) { return JustValue.exception.bits }
    defer { justIDLFree_StructuredSerializeOptions(h, &opts) }
    let list = UnsafeBufferPointer(start: opts.transfer.ptr, count: Int(opts.transfer.count))
    guard let s = justStructuredSerializeWithTransfer(h, justArg(argv, argc, 0), transfer: list) else { return JustValue.exception.bits }
    var newPorts: [JustValue] = []
    defer { for p in newPorts { justFree(h, p) } }
    for old in s.ports {
        let (v, _) = justShipPort(h, old)
        if v.isException { return v.bits }
        newPorts.append(v)
    }
    return justStructuredDeserialize(h, s, ports: newPorts).bits
}
