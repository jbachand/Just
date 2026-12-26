// DOM/Crypto.swift — BRG-08: Web Crypto, the impl side of `interface Crypto / SubtleCrypto / CryptoKey`
// (Tools/just-idl/Overlay/brg08.idl). `crypto` itself is a host global attribute (DOM/Performance.swift).
//
// Behaviour and texts: JeffJS's (Sources/JeffJS/DOM/JeffJSWebAPIsBridge.swift registerCrypto / the subtle setup);
// argument-conversion and brand texts come from the shared generated binding runtime:
//   * getRandomValues(view): not an ArrayBufferView -> TypeError "Argument 1 ('array') to Crypto.getRandomValues must
//     be an instance of ArrayBufferView" (generated conversion; resizable / shared backing buffers too); a view that is
//     not an integer typed array (Float16/32/64, DataView) -> DOMException TypeMismatchError; more than 65,536 bytes ->
//     DOMException QuotaExceededError "The quota has been exceeded."; otherwise every byte is overwritten
//     (SecRandomCopyBytes) and the same view is returned (a detached view: length 0, returned as is).
//   * randomUUID(): a v4 UUID, lowercase.
//   * subtle ([SameObject]): digest(algorithm, data) for SHA-1 / SHA-256 / SHA-384 / SHA-512 (CryptoKit; names are
//     case-insensitive). A string is the name; an object's `name` is read (absent = ""); any other name ->
//     NotSupportedError "Unrecognized algorithm name" (JeffJS's text). The bytes are copied at call time, hashed, and the
//     promise is resolved with a new ArrayBuffer by a HOST TASK on the BRG-02 loop (`justDigestTaskKind`): WebKit
//     engines resolve from a crypto work queue, so a 0 ms timer queued before it runs first.
//   * encrypt / decrypt / sign / verify / generateKey / deriveKey / deriveBits / importKey / exportKey for the secret-key
//     algorithms (AES-GCM / CBC / CTR, HMAC, PBKDF2, HKDF) and CryptoKey objects: DOM/CryptoSubtle.swift. Any other
//     algorithm, wrapKey and unwrapKey convert their arguments (generated binding), then reject with NotSupportedError
//     "crypto.subtle.<method> is not supported" (JeffJS's text). `JUST_SUBTLE_CRYPTO_LEGACY=1` = all of them reject.
//   * Errors of promise-returning operations (brand, argument conversion) reject (generated `justIDLPromiseResult`).

import Foundation
#if canImport(CryptoKit)
import Security
import CryptoKit
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Crypto

/// JeffJS's getRandomValues TypeMismatchError text (JeffJSWebAPIsBridge.registerCrypto).
nonisolated let justCryptoTypeMismatch = "The type of an object was incompatible with the expected type of the parameter associated to the object."

nonisolated func justImpl_Crypto_getRandomValues(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ array: JustValue) -> JustValue {
    let v = array.objPtr, c = v.pointee.classID
    guard justIsTypedArrayClass(c) else { return justThrowDOMException(h, "TypeMismatchError", justCryptoTypeMismatch) }
    switch justTAKind(v) {
    case JustTAKind.float16, JustTAKind.float32, JustTAKind.float64: return justThrowDOMException(h, "TypeMismatchError", justCryptoTypeMismatch)
    default: break
    }
    guard let bytes = justIDLBufferBytes(array) else { return justDupped(array) }     // detached / out of bounds
    if bytes.count > 65536 { return justThrowDOMException(h, "QuotaExceededError", "The quota has been exceeded.") }
    #if canImport(CryptoKit)
    if bytes.count > 0, SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!) != errSecSuccess {
        return justThrowDOMException(h, "OperationError", "The operation failed for an operation-specific reason")
    }
    #else
    if bytes.count > 0 { arc4random_buf(bytes.baseAddress!, bytes.count) }   // bionic / glibc 2.36 CSPRNG
    #endif
    return justDupped(array)
}

nonisolated func justImpl_Crypto_randomUUID(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, UUID().uuidString.lowercased())
}

nonisolated func justImpl_Crypto_get_subtle(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let id = justIDLInterfaceId(h, "SubtleCrypto") else { return .undefined }
    return justIDLNewWrapper(h, id, payload: nil)
}

// MARK: - CryptoKey (DOM/CryptoSubtle.swift makes them)

nonisolated func justImpl_CryptoKey_get_type(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewStringASCII(h, "secret")
}
nonisolated func justImpl_CryptoKey_get_extractable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justCryptoKeyImpl(o)?.extractable ?? false
}
nonisolated func justImpl_CryptoKey_get_algorithm(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    if let k = justCryptoKeyImpl(o) { return k.algorithm(h) }
    return justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
}
nonisolated func justImpl_CryptoKey_get_usages(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    if let k = justCryptoKeyImpl(o) { return k.usageList(h) }
    return justNewArray(h, capacity: 0)
}

// MARK: - Algorithm normalisation

/// The algorithm name of an AlgorithmIdentifier union (tag 0 = object, 1 = DOMString), nil with an exception pending.
/// JeffJS's digest: a string is the name, an object's `name` (absent = ""), then ToString.
nonisolated func justCryptoAlgorithmName(_ h: JustHeapPtr, _ alg: JustIDLUnion) -> String? {
    if alg.tag == 1 { return justToSwiftString(h, alg.value) ?? "" }
    let n = justGet(h, alg.value.objPtr, JA.name)
    if n.isException { return nil }
    defer { justFree(h, n) }
    if n.isUndefined { return "" }
    let s = justIDLToDOMString(h, n)
    if s.isException { return nil }
    defer { justFree(h, s) }
    return justToSwiftString(h, s) ?? ""
}

/// A promise rejected with a NotSupportedError DOMException (owned).
nonisolated func justCryptoNotSupported(_ h: JustHeapPtr, _ message: String) -> JustValue {
    justIDLRejectedPromise(h, justNewDOMException(h, "NotSupportedError", message))
}
/// Every SubtleCrypto method but digest (JeffJS's text).
nonisolated func justCryptoUnsupported(_ h: JustHeapPtr, _ method: String) -> JustValue {
    justCryptoNotSupported(h, "crypto.subtle.\(method) is not supported")
}

// MARK: - digest

/// Host task kind that resolves a digest promise (payload = `JustDigestJob`, retained).
nonisolated let justDigestTaskKind: UInt16 = 9

nonisolated final class JustDigestJob {
    let promise: JustValue        // owned
    let bytes: [UInt8]
    init(promise: JustValue, bytes: [UInt8]) { self.promise = promise; self.bytes = bytes }
}

nonisolated let justDigestTask: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let h = justHeap(hp)
    let job = Unmanaged<JustDigestJob>.fromOpaque(payload).takeRetainedValue()
    defer { justFree(h, job.promise) }
    guard run, job.promise.isObj, let r = h.pointee.realms[Int(job.promise.objPtr.pointee.realm)] else { return }
    let saved = h.pointee.realm
    if r != saved { justEnterRealm(h, r) }
    defer { if h.pointee.realm != saved, h.pointee.realms[Int(saved.pointee.index)] == saved { justEnterRealm(h, saved) } }
    let ab = justNewArrayBuffer(h, byteLength: job.bytes.count)
    if ab.isException {
        justPromiseSettleAndTrigger(h, job.promise.objPtr, rejected: true, value: justTakeException(h))
        return
    }
    if let dst = justBufferBytes(ab.objPtr), !job.bytes.isEmpty {
        job.bytes.withUnsafeBytes { dst.copyMemory(from: $0) }
    }
    justPromiseSettleAndTrigger(h, job.promise.objPtr, rejected: false, value: ab)
}

/// SHA digest of `data` for an upper-cased algorithm name, nil when the name is not a digest algorithm.
nonisolated func justCryptoDigest(_ name: String, _ data: UnsafeRawBufferPointer) -> [UInt8]? {
    #if canImport(CryptoKit)
    switch name {
    case "SHA-1": return Array(Insecure.SHA1.hash(data: data))
    case "SHA-256": return Array(SHA256.hash(data: data))
    case "SHA-384": return Array(SHA384.hash(data: data))
    case "SHA-512": return Array(SHA512.hash(data: data))
    default: return nil
    }
    #else
    let bytes = Array(data)
    switch name {
    case "SHA-1": return PortableSHA.sha1(bytes)
    case "SHA-256": return PortableSHA.sha256(bytes)
    case "SHA-384": return PortableSHA.sha384(bytes)
    case "SHA-512": return PortableSHA.sha512(bytes)
    default: return nil
    }
    #endif
}

nonisolated func justImpl_SubtleCrypto_digest(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ alg: JustIDLUnion,
                                              _ data: JustValue) -> JustValue {
    guard let name = justCryptoAlgorithmName(h, alg) else { return .exception }
    // The bytes are read after the algorithm (its `name` getter may detach or resize the buffer).
    let bytes = justIDLBufferBytes(data).map { UnsafeRawBufferPointer($0) } ?? UnsafeRawBufferPointer(start: nil, count: 0)
    guard let digest = justCryptoDigest(name.uppercased(), bytes) else { return justCryptoNotSupported(h, "Unrecognized algorithm name") }
    let p = justNewPromiseValue(h)
    justSetTaskHandler(h, kind: justDigestTaskKind, justDigestTask)
    let job = JustDigestJob(promise: justDupped(p), bytes: digest)
    justPostTask(h, kind: justDigestTaskKind, payload: Unmanaged.passRetained(job).toOpaque())
    return p
}

nonisolated func justImpl_SubtleCrypto_encrypt(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ alg: JustIDLUnion,
                                               _ key: UnsafeMutablePointer<JustObject>, _ data: JustValue) -> JustValue {
    if !justSubtleCryptoLegacy, let r = justSubtleCipher(h, alg, key, data, encrypt: true) { return r }
    return justCryptoUnsupported(h, "encrypt")
}
nonisolated func justImpl_SubtleCrypto_decrypt(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ alg: JustIDLUnion,
                                               _ key: UnsafeMutablePointer<JustObject>, _ data: JustValue) -> JustValue {
    if !justSubtleCryptoLegacy, let r = justSubtleCipher(h, alg, key, data, encrypt: false) { return r }
    return justCryptoUnsupported(h, "decrypt")
}
nonisolated func justImpl_SubtleCrypto_sign(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ alg: JustIDLUnion,
                                            _ key: UnsafeMutablePointer<JustObject>, _ data: JustValue) -> JustValue {
    if !justSubtleCryptoLegacy, let r = justSubtleSign(h, alg, key, nil, data) { return r }
    return justCryptoUnsupported(h, "sign")
}
nonisolated func justImpl_SubtleCrypto_verify(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ alg: JustIDLUnion,
                                              _ key: UnsafeMutablePointer<JustObject>, _ signature: JustValue, _ data: JustValue) -> JustValue {
    if !justSubtleCryptoLegacy, let r = justSubtleSign(h, alg, key, signature, data) { return r }
    return justCryptoUnsupported(h, "verify")
}
nonisolated func justImpl_SubtleCrypto_generateKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ alg: JustIDLUnion,
                                                   _ extractable: Bool, _ usages: JustValueList) -> JustValue {
    if !justSubtleCryptoLegacy, let r = justSubtleGenerateKey(h, alg, extractable, usages) { return r }
    return justCryptoUnsupported(h, "generateKey")
}
nonisolated func justImpl_SubtleCrypto_deriveKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ alg: JustIDLUnion,
                                                 _ baseKey: UnsafeMutablePointer<JustObject>, _ derived: JustIDLUnion,
                                                 _ extractable: Bool, _ usages: JustValueList) -> JustValue {
    if !justSubtleCryptoLegacy, let r = justSubtleDeriveKey(h, alg, baseKey, derived, extractable, usages) { return r }
    return justCryptoUnsupported(h, "deriveKey")
}
nonisolated func justImpl_SubtleCrypto_deriveBits(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ alg: JustIDLUnion,
                                                  _ baseKey: UnsafeMutablePointer<JustObject>, _ length: UInt32?) -> JustValue {
    if !justSubtleCryptoLegacy, let r = justSubtleDeriveBits(h, alg, baseKey, length) { return r }
    return justCryptoUnsupported(h, "deriveBits")
}
nonisolated func justImpl_SubtleCrypto_importKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ format: Int,
                                                 _ keyData: JustIDLUnion, _ alg: JustIDLUnion, _ extractable: Bool,
                                                 _ usages: JustValueList) -> JustValue {
    if !justSubtleCryptoLegacy, let r = justSubtleImportKey(h, format, keyData, alg, extractable, usages) { return r }
    return justCryptoUnsupported(h, "importKey")
}
nonisolated func justImpl_SubtleCrypto_exportKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ format: Int,
                                                 _ key: UnsafeMutablePointer<JustObject>) -> JustValue {
    if !justSubtleCryptoLegacy, let r = justSubtleExportKey(h, format, key) { return r }
    return justCryptoUnsupported(h, "exportKey")
}
nonisolated func justImpl_SubtleCrypto_wrapKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ format: Int,
                                               _ key: UnsafeMutablePointer<JustObject>, _ wrappingKey: UnsafeMutablePointer<JustObject>,
                                               _ alg: JustIDLUnion) -> JustValue {
    justCryptoUnsupported(h, "wrapKey")
}
nonisolated func justImpl_SubtleCrypto_unwrapKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ format: Int,
                                                 _ wrapped: JustValue, _ unwrappingKey: UnsafeMutablePointer<JustObject>,
                                                 _ unwrapAlg: JustIDLUnion, _ keyAlg: JustIDLUnion, _ extractable: Bool,
                                                 _ usages: JustValueList) -> JustValue {
    justCryptoUnsupported(h, "unwrapKey")
}
