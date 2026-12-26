// Bindings/DOMException.swift — BRG-01: the impl side of `interface DOMException` (Tools/just-idl/Overlay/web.idl ->
// Bindings/Web.generated.swift) and `justThrowDOMException`, the one way host code throws a DOMException.
//
// WebKit's shape (WKWebView probe rows `/*brg*/` in Tests/JustTests/Golden/bindings.webkit.txt):
//   * DOMException.prototype inherits %Error.prototype% (`JustIDLFlags.errorPrototype`); the interface object inherits
//     %Function.prototype%; `constructor`, `code` / `name` / `message` getters, 25 legacy constants, @@toStringTag.
//   * Instances are wrappers of a host class (no [[ErrorData]]: `Error.isError(new DOMException)` is false, like
//     Safari), with NO own properties: `new DOMException()` has no `stack`; Object.prototype.toString gives
//     "[object DOMException]" through @@toStringTag, `String(e)` = Error.prototype.toString = "NotFoundError: hi".
//   * A DOMException THROWN BY THE HOST (`justThrowDOMException`) gets own `line` / `column` / `sourceURL` (W E C) and
//     `stack` (W C) like WebKit's ErrorInstance capture for host exceptions: "createElement@[native code]\n@url:1:63".
//     Created-not-thrown host exceptions (`justNewDOMException`, e.g. AbortSignal.abort().reason) have none.
// Payload: a malloc'd `JustDOMExceptionRecord` (name + message strings owned, legacy code); the wrapper class owns it.

import Foundation

/// The payload of a DOMException wrapper.
nonisolated struct JustDOMExceptionRecord {
    var name: JustValue       // owned string
    var message: JustValue    // owned string
    var code: UInt16
}

/// WebIDL's error names table (DOMException names with a legacy code). Names without one (EncodingError,
/// NotReadableError, UnknownError, ConstraintError, DataError, TransactionInactiveError, ReadOnlyError, VersionError,
/// OperationError, NotAllowedError, OptOutError, ...) have code 0; so does any other name. Codes 2, 6 and 16 have
/// constants but no name (WebKit: `new DOMException('', 'ValidationError').code` is 0).
nonisolated let justDOMExceptionCodes: [String: UInt16] = [
    "IndexSizeError": 1, "HierarchyRequestError": 3, "WrongDocumentError": 4, "InvalidCharacterError": 5,
    "NoModificationAllowedError": 7, "NotFoundError": 8, "NotSupportedError": 9, "InUseAttributeError": 10,
    "InvalidStateError": 11, "SyntaxError": 12, "InvalidModificationError": 13, "NamespaceError": 14,
    "InvalidAccessError": 15, "TypeMismatchError": 17, "SecurityError": 18, "NetworkError": 19, "AbortError": 20,
    "URLMismatchError": 21, "QuotaExceededError": 22, "TimeoutError": 23, "InvalidNodeTypeError": 24, "DataCloneError": 25,
]

/// WebKit's default message for a host exception of `name` (ExceptionCode descriptions, as a WKWebView shows them;
/// probes in bindings.webkit.txt). Hosts pass their own message when the operation has a specific one.
nonisolated func justDOMExceptionDefaultMessage(_ name: String) -> String {
    switch name {
    case "IndexSizeError": return "The index is not in the allowed range."
    case "InvalidCharacterError": return "The string contains invalid characters."
    case "TypeMismatchError": return "The type of an object was incompatible with the expected type of the parameter associated to the object."
    case "AbortError": return "The operation was aborted."
    case "DataCloneError": return "The object can not be cloned."
    default: return ""
    }
}

// MARK: - Interface id in the realm's table

/// The id of interface `name` in the current realm's IDL table (nil: no table, or the table lacks it). The overlay
/// table has DOMException = 0, console = 1; the DOM-12 corpus will place them elsewhere, so impls look the id up.
nonisolated func justIDLInterfaceId(_ h: JustHeapPtr, _ name: StaticString) -> Int? {
    guard let c = justIDLCache(h) else { return nil }
    let want = UnsafeRawBufferPointer(start: name.utf8Start, count: name.utf8CodeUnitCount)
    for id in 0..<c.pointee.count {
        let n = justIDLInterfaceRow(c, id).pointee.name
        if n.utf8CodeUnitCount == want.count && memcmp(n.utf8Start, want.baseAddress!, want.count) == 0 { return id }
    }
    return nil
}

// MARK: - Wrapper class

nonisolated let justDOMExceptionFinalize: JustFinalizeFn = { hp, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let r = p.assumingMemoryBound(to: JustDOMExceptionRecord.self)
    let h = justHeap(hp)
    justFree(h, r.pointee.name); justFree(h, r.pointee.message)
    r.deinitialize(count: 1); r.deallocate()
    o.pointee.a = 0
}

@inline(__always) nonisolated func justDOMExceptionRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustDOMExceptionRecord> {
    justIDLPayload(o).unsafelyUnwrapped.assumingMemoryBound(to: JustDOMExceptionRecord.self)
}

/// A new DOMException wrapper (owned) in the current realm, or .exception (a `prototype` getter of `newTarget`).
/// `name` / `message` are borrowed strings. nil: the realm has no DOMException interface.
nonisolated func justNewDOMExceptionValue(_ h: JustHeapPtr, name: JustValue, message: JustValue,
                                          newTarget: JustValue = .undefined) -> JustValue? {
    guard let id = justIDLInterfaceId(h, "DOMException") else { return nil }
    let cls = justIDLWrapperClass(h, id, finalize: justDOMExceptionFinalize)
    let code = justDOMExceptionCodes[justToSwiftString(h, name) ?? ""] ?? 0
    let r = UnsafeMutablePointer<JustDOMExceptionRecord>.allocate(capacity: 1)
    r.initialize(to: JustDOMExceptionRecord(name: justDupped(name), message: justDupped(message), code: code))
    let v = justIDLNewWrapper(h, id, payload: UnsafeMutableRawPointer(r), cls: cls, newTarget: newTarget)
    if v.isException {
        justFree(h, r.pointee.name); justFree(h, r.pointee.message)
        r.deinitialize(count: 1); r.deallocate()
    }
    return v
}

/// A DOMException that is created, not thrown (AbortSignal.abort().reason, a rejected promise's reason): no stack.
/// Owned; an Error with `name` set when the realm has no DOMException interface.
nonisolated func justNewDOMException(_ h: JustHeapPtr, _ name: String, _ message: String? = nil) -> JustValue {
    let n = justNewString(h, name), m = justNewString(h, message ?? justDOMExceptionDefaultMessage(name))
    defer { justFree(h, n); justFree(h, m) }
    if justRejectionDebug {                         // Runtime/DebugTrace.swift: which host API made it, called from where
        let at = justStackCaptureForHost(h).map { $0.stack.split(separator: "\n").prefix(3).joined(separator: " | ") } ?? "no script frame"
        fputs("[JustRejection] host DOMException \(name): \(message ?? justDOMExceptionDefaultMessage(name)) at \(at)\n", stderr)
    }
    if let v = justNewDOMExceptionValue(h, name: n, message: m) { return v }
    // No web surface in this realm (a plain JustRuntime): an Error carrying the name.
    let e = justNewError(h, .error, message: justDupped(m))
    if e.isObj { _ = justDefineValue(h, e.objPtr, JA.name, justDupped(n), flags: JP.wc) }
    return e
}

/// Throws a DOMException from host code: `return justThrowDOMException(h, "NotFoundError", "...").bits` from a
/// native. The exception gets WebKit's own `line` / `column` / `sourceURL` / `stack` (see the file header). `message`
/// nil = WebKit's default text for the name. Always returns .exception.
@discardableResult
nonisolated func justThrowDOMException(_ h: JustHeapPtr, _ name: String, _ message: String? = nil) -> JustValue {
    let e = justNewDOMException(h, name, message)
    if e.isException { return e }
    if e.isObj, e.objPtr.pointee.classID != JustClass.error.rawValue, let cap = justStackCaptureForHost(h) {
        let o = e.objPtr
        if cap.line > 0 {
            _ = justDefineValue(h, o, justStaticAtom(h, "line"), .int(Int32(clamping: cap.line)), flags: JP.cwe)
            _ = justDefineValue(h, o, justStaticAtom(h, "column"), .int(Int32(clamping: cap.column)), flags: JP.cwe)
            if !cap.url.isEmpty { _ = justDefineValue(h, o, justStaticAtom(h, "sourceURL"), justNewString(h, cap.url), flags: JP.cwe) }
        }
        _ = justDefineValue(h, o, JA.stack, justNewString(h, cap.stack), flags: JP.wc)
    }
    return justThrowValue(h, e)
}

/// Is `v` a DOMException wrapper of any realm with the web surface?
nonisolated func justIsDOMException(_ h: JustHeapPtr, _ v: JustValue) -> Bool {
    guard v.isObj, let id = justIDLInterfaceId(h, "DOMException") else { return false }
    return justIDLImplements(h, v, id)
}

// MARK: - Serializable (structured clone hooks; StructuredSerializeInternal's "DOMException" branch)

/// The serialized form of a DOMException (WebIDL: name and message), nil when `v` is not one.
nonisolated func justDOMExceptionSerialize(_ h: JustHeapPtr, _ v: JustValue) -> (name: String, message: String)? {
    guard justIsDOMException(h, v) else { return nil }
    let r = justDOMExceptionRecord(v.objPtr)
    return (justToSwiftString(h, r.pointee.name) ?? "", justToSwiftString(h, r.pointee.message) ?? "")
}
/// The deserialization steps: a new DOMException in the current realm (owned; code recomputed from the name).
nonisolated func justDOMExceptionDeserialize(_ h: JustHeapPtr, name: String, message: String) -> JustValue {
    justNewDOMException(h, name, message)
}

// MARK: - Generated impl contract (Bindings/Web.generated.swift)

nonisolated func justImpl_DOMException_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ message: JustValue,
                                                   _ name: JustValue) -> JustValue {
    justNewDOMExceptionValue(h, name: name, message: message, newTarget: newTarget)
        ?? justThrow(h, .typeError, "Illegal constructor")
}
nonisolated func justImpl_DOMException_get_code(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 {
    justDOMExceptionRecord(o).pointee.code
}
nonisolated func justImpl_DOMException_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justDOMExceptionRecord(o).pointee.name)
}
nonisolated func justImpl_DOMException_get_message(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justDOMExceptionRecord(o).pointee.message)
}
