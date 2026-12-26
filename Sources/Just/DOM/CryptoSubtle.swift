// DOM/CryptoSubtle.swift — Web Crypto (W3C WebCryptoAPI) secret-key algorithms for SubtleCrypto, with CryptoKey
// objects. IDL: Tools/just-idl/Overlay/brg08.idl (unchanged); the digest path stays in DOM/Crypto.swift.
//
// Algorithms (the set WebKit implements for secret keys):
//   AES-GCM, AES-CBC, AES-CTR   importKey raw / jwk, exportKey, generateKey, encrypt, decrypt (128 / 192 / 256-bit keys)
//   HMAC (SHA-1/256/384/512)    importKey raw / jwk, exportKey, generateKey, sign, verify
//   PBKDF2, HKDF                importKey raw (not extractable), deriveBits, deriveKey (to an AES or HMAC key)
// Asymmetric keys (RSA, EC, Ed25519, X25519), AES-KW, spki / pkcs8 and wrapKey / unwrapKey still reject with
// NotSupportedError "crypto.subtle.<method> is not supported" (or the method's text for an unknown algorithm).
//
// Spec steps kept: algorithm names are matched case-insensitively and reported in their registered case; usages
// outside the algorithm's set are a SyntaxError, an empty usage list for a secret key is a SyntaxError; a key used for
// an operation it lacks the usage for (or of another algorithm) is an InvalidAccessError; bad key data is a
// DataError; a failed decryption / bad parameters at operation time are an OperationError; a missing member of the
// algorithm dictionary is a TypeError. DOMException texts are WebKit's defaults for the name. `key.algorithm` and
// `key.usages` are the same object on each read (WebKit's cached attributes); usages are listed in the spec's order.
// Results settle in a later host task (WebKit resolves from its crypto work queue).
//
// Crypto: CryptoKit (GCM, HMAC, HKDF, SHA) and CommonCrypto (CBC, CTR, PBKDF2). AES-GCM tags shorter than 128 bits
// are produced (truncated) on encrypt; decrypting with one is an OperationError (CryptoKit verifies full tags only).
// `JUST_SUBTLE_CRYPTO_LEGACY=1` = every method but digest rejects as before.

import Foundation
#if canImport(CryptoKit)
import Security
import CryptoKit
#endif
#if canImport(CommonCrypto)
import CommonCrypto
#endif

#if canImport(CryptoKit)
nonisolated let justSubtleCryptoLegacy = ProcessInfo.processInfo.environment["JUST_SUBTLE_CRYPTO_LEGACY"] == "1"
#else
/// No CryptoKit (Android): the secret-key algorithms are not there, so every method but digest rejects and the code
/// below is never reached.
nonisolated let justSubtleCryptoLegacy = true
#endif
nonisolated let justCryptoTaskKind: UInt16 = 26

// MARK: - CryptoKey

nonisolated enum JustCryptoAlg: String, CaseIterable {
    case aesGCM = "AES-GCM", aesCBC = "AES-CBC", aesCTR = "AES-CTR", hmac = "HMAC", pbkdf2 = "PBKDF2", hkdf = "HKDF"
    var isAES: Bool { self == .aesGCM || self == .aesCBC || self == .aesCTR }
    /// The usages a secret key of this algorithm may have (WebCryptoAPI "importKey" steps per algorithm).
    var allowedUsages: UInt8 {
        switch self {
        case .aesGCM, .aesCBC, .aesCTR: return JustKeyUsage.encrypt | JustKeyUsage.decrypt | JustKeyUsage.wrapKey | JustKeyUsage.unwrapKey
        case .hmac: return JustKeyUsage.sign | JustKeyUsage.verify
        case .pbkdf2, .hkdf: return JustKeyUsage.deriveKey | JustKeyUsage.deriveBits
        }
    }
    static func named(_ s: String) -> JustCryptoAlg? { allCases.first { $0.rawValue.caseInsensitiveCompare(s) == .orderedSame } }
}

nonisolated enum JustKeyUsage {
    static let encrypt: UInt8 = 1, decrypt: UInt8 = 2, sign: UInt8 = 4, verify: UInt8 = 8
    static let deriveKey: UInt8 = 16, deriveBits: UInt8 = 32, wrapKey: UInt8 = 64, unwrapKey: UInt8 = 128
    static let names = ["encrypt", "decrypt", "sign", "verify", "deriveKey", "deriveBits", "wrapKey", "unwrapKey"]
    static func mask(_ list: [String]) -> UInt8 {
        var m: UInt8 = 0
        for u in list { if let i = names.firstIndex(of: u) { m |= 1 << UInt8(i) } }
        return m
    }
    static func list(_ m: UInt8) -> [String] { names.indices.filter { m & (1 << UInt8($0)) != 0 }.map { names[$0] } }
}

nonisolated final class JustCryptoKeyImpl: JustWrapperImpl {
    let alg: JustCryptoAlg
    let bytes: [UInt8]
    let extractable: Bool
    let usages: UInt8
    let hash: String?            // HMAC
    private var algorithmObject = JustRetained(bits: JustValue.undefined.bits)
    private var usagesObject = JustRetained(bits: JustValue.undefined.bits)

    init(alg: JustCryptoAlg, bytes: [UInt8], extractable: Bool, usages: UInt8, hash: String?) {
        self.alg = alg; self.bytes = bytes; self.extractable = extractable; self.usages = usages; self.hash = hash
    }

    func algorithm(_ h: JustHeapPtr) -> JustValue {
        if algorithmObject.value.isObj { return justDupped(algorithmObject.value) }
        let o = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
        _ = justDefineValue(h, o.objPtr, JA.name, justNewString(h, alg.rawValue), flags: JP.cwe)
        if alg.isAES {
            _ = justDefineValue(h, o.objPtr, justStaticAtom(h, "length"), .int(Int32(bytes.count * 8)), flags: JP.cwe)
        } else if alg == .hmac {
            let hashObj = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
            _ = justDefineValue(h, hashObj.objPtr, JA.name, justNewString(h, hash ?? ""), flags: JP.cwe)
            _ = justDefineValue(h, o.objPtr, justStaticAtom(h, "hash"), hashObj, flags: JP.cwe)
            _ = justDefineValue(h, o.objPtr, justStaticAtom(h, "length"), .int(Int32(bytes.count * 8)), flags: JP.cwe)
        }
        algorithmObject = .retain(o)
        return o
    }
    func usageList(_ h: JustHeapPtr) -> JustValue {
        if usagesObject.value.isObj { return justDupped(usagesObject.value) }
        let a = justCryptoStringArray(h, JustKeyUsage.list(usages))
        usagesObject = .retain(a)
        return a
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        algorithmObject.trace(visit, ctx); usagesObject.trace(visit, ctx)
    }
    override func release(_ h: JustHeapPtr) { algorithmObject.release(h); usagesObject.release(h) }
}

nonisolated func justCryptoKeyImpl(_ o: UnsafeMutablePointer<JustObject>) -> JustCryptoKeyImpl? {
    guard justHostPayload(o) != nil else { return nil }
    return Unmanaged<JustWrapperImpl>.fromOpaque(justHostPayload(o).unsafelyUnwrapped).takeUnretainedValue() as? JustCryptoKeyImpl
}

// MARK: - Settling in a later task

nonisolated final class JustCryptoJob {
    let promise: JustValue        // owned
    let make: (JustHeapPtr) -> JustValue      // owned result or .exception (pending) on the runtime thread
    init(promise: JustValue, make: @escaping (JustHeapPtr) -> JustValue) { self.promise = promise; self.make = make }
}

nonisolated let justCryptoTask: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let h = justHeap(hp)
    let job = Unmanaged<JustCryptoJob>.fromOpaque(payload).takeRetainedValue()
    defer { justFree(h, job.promise) }
    guard run, job.promise.isObj, let r = h.pointee.realms[Int(job.promise.objPtr.pointee.realm)] else { return }
    let saved = h.pointee.realm
    if r != saved { justEnterRealm(h, r) }
    defer { if h.pointee.realm != saved, h.pointee.realms[Int(saved.pointee.index)] == saved { justEnterRealm(h, saved) } }
    let v = job.make(h)
    if v.isException { justPromiseSettleAndTrigger(h, job.promise.objPtr, rejected: true, value: justTakeException(h)); return }
    justPromiseSettleAndTrigger(h, job.promise.objPtr, rejected: false, value: v)
}

/// A promise settled by `make` in a later host task.
nonisolated private func justCryptoLater(_ h: JustHeapPtr, _ make: @escaping (JustHeapPtr) -> JustValue) -> JustValue {
    let p = justNewPromiseValue(h)
    justSetTaskHandler(h, kind: justCryptoTaskKind, justCryptoTask)
    justPostTask(h, kind: justCryptoTaskKind, payload: Unmanaged.passRetained(JustCryptoJob(promise: justDupped(p), make: make)).toOpaque())
    return p
}
nonisolated private func justCryptoBytesLater(_ h: JustHeapPtr, _ bytes: [UInt8]) -> JustValue {
    justCryptoLater(h) { h in justCryptoArrayBuffer(h, bytes) }
}
nonisolated private func justCryptoReject(_ h: JustHeapPtr, _ name: String) -> JustValue {
    justThrowValue(h, justNewDOMException(h, name))
}
nonisolated func justCryptoStringArray(_ h: JustHeapPtr, _ items: [String]) -> JustValue {
    guard !items.isEmpty else { return justNewArray(h, capacity: 0) }
    var vals = items.map { justNewString(h, $0) }
    return vals.withUnsafeMutableBufferPointer { justNewArrayFrom(h, UnsafePointer($0.baseAddress!), $0.count, consume: true) }
}
nonisolated func justCryptoArrayBuffer(_ h: JustHeapPtr, _ bytes: [UInt8]) -> JustValue {
    let ab = justNewArrayBuffer(h, byteLength: bytes.count)
    if ab.isException { return ab }
    if let dst = justBufferBytes(ab.objPtr), !bytes.isEmpty { bytes.withUnsafeBytes { dst.copyMemory(from: $0) } }
    return ab
}

// MARK: - Reading algorithm dictionaries

/// A member of the algorithm object (owned; .undefined when absent or when the identifier is a string).
nonisolated private func justCryptoMember(_ h: JustHeapPtr, _ alg: JustIDLUnion, _ name: String) -> JustValue {
    guard alg.tag == 0, alg.value.isObj else { return .undefined }
    return justGet(h, alg.value.objPtr, justAtom(h, name))
}
/// A required BufferSource member, copied. nil with a TypeError (or the getter's exception) pending.
nonisolated private func justCryptoBufferMember(_ h: JustHeapPtr, _ alg: JustIDLUnion, _ name: String, required: Bool = true) -> [UInt8]?? {
    let v = justCryptoMember(h, alg, name)
    if v.isException { return .some(nil) }
    defer { justFree(h, v) }
    if v.isUndefined && !required { return .none }
    guard justIDLIsBuffer(v, .bufferSource, shared: false, resizable: false) else {
        _ = justThrow(h, .typeError, "Member \(name) is required and must be an instance of BufferSource")
        return .some(nil)
    }
    return .some(justIDLBufferBytes(v).map { Array(UnsafeRawBufferPointer($0)) } ?? [])
}
/// A required / optional numeric member (ToNumber, truncated). nil with an exception pending; .some(nil) when absent.
nonisolated private func justCryptoNumberMember(_ h: JustHeapPtr, _ alg: JustIDLUnion, _ name: String, required: Bool) -> Double?? {
    let v = justCryptoMember(h, alg, name)
    if v.isException { return .none }
    defer { justFree(h, v) }
    if v.isUndefined {
        if required { _ = justThrow(h, .typeError, "Member \(name) is required"); return .none }
        return .some(nil)
    }
    guard let d = justToNumber(h, v) else { return .none }
    return .some(d.isFinite ? d.rounded(.towardZero) : 0)
}
/// The `hash` member (string or {name}) normalised to a SHA name; nil with an exception pending.
nonisolated private func justCryptoHashMember(_ h: JustHeapPtr, _ alg: JustIDLUnion) -> String? {
    let v = justCryptoMember(h, alg, "hash")
    if v.isException { return nil }
    defer { justFree(h, v) }
    if v.isUndefined { _ = justThrow(h, .typeError, "Member hash is required"); return nil }
    var u = JustIDLUnion()
    if v.isObj { u.tag = 0; u.value = v } else {
        let s = justIDLToDOMString(h, v)
        if s.isException { return nil }
        defer { justFree(h, s) }
        return justCryptoHashName(justToSwiftString(h, s) ?? "") ?? { _ = justCryptoReject(h, "NotSupportedError"); return nil }()
    }
    guard let name = justCryptoAlgorithmName(h, u) else { return nil }
    return justCryptoHashName(name) ?? { _ = justCryptoReject(h, "NotSupportedError"); return nil }()
}
nonisolated private func justCryptoHashName(_ s: String) -> String? {
    ["SHA-1", "SHA-256", "SHA-384", "SHA-512"].first { $0.caseInsensitiveCompare(s) == .orderedSame }
}
nonisolated private func justCryptoHashBlockBits(_ hash: String) -> Int { hash == "SHA-384" || hash == "SHA-512" ? 1024 : 512 }

nonisolated private func justCryptoUsageStrings(_ h: JustHeapPtr, _ list: JustValueList) -> [String] {
    (0..<list.count).map { justToSwiftString(h, list.ptr.unsafelyUnwrapped[$0]) ?? "" }
}

// MARK: - Key construction

/// Spec checks shared by importKey / generateKey / deriveKey; nil with the exception pending.
nonisolated private func justCryptoMakeKey(_ h: JustHeapPtr, _ alg: JustCryptoAlg, _ bytes: [UInt8], _ extractable: Bool,
                                           _ usages: [String], hash: String?) -> JustCryptoKeyImpl? {
    let mask = JustKeyUsage.mask(usages)
    if mask & ~alg.allowedUsages != 0 || mask == 0 { _ = justCryptoReject(h, "SyntaxError"); return nil }
    if alg.isAES, ![16, 24, 32].contains(bytes.count) { _ = justCryptoReject(h, "DataError"); return nil }
    if alg == .hmac, bytes.isEmpty { _ = justCryptoReject(h, "DataError"); return nil }
    if (alg == .pbkdf2 || alg == .hkdf) && extractable { _ = justCryptoReject(h, "SyntaxError"); return nil }
    return JustCryptoKeyImpl(alg: alg, bytes: bytes, extractable: extractable, usages: mask, hash: hash)
}
nonisolated private func justCryptoKeyLater(_ h: JustHeapPtr, _ key: JustCryptoKeyImpl) -> JustValue {
    justCryptoLater(h) { h in justImplNewWrapper(h, "CryptoKey", key) }
}
/// The algorithm a key operation names, checked against the key (InvalidAccessError) and its usage.
nonisolated private func justCryptoOpKey(_ h: JustHeapPtr, _ alg: JustIDLUnion, _ keyObj: UnsafeMutablePointer<JustObject>,
                                         _ usage: UInt8) -> (JustCryptoAlg, JustCryptoKeyImpl)?? {
    guard let name = justCryptoAlgorithmName(h, alg) else { return .some(nil) }
    guard let a = JustCryptoAlg.named(name) else { return .none }            // not ours: the caller's NotSupported text
    guard let key = justCryptoKeyImpl(keyObj), key.alg == a, key.usages & usage != 0 else {
        _ = justCryptoReject(h, "InvalidAccessError"); return .some(nil)
    }
    return .some((a, key))
}

// MARK: - Base64url (JWK)

nonisolated private func justBase64URL(_ bytes: [UInt8]) -> String {
    Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}
nonisolated private func justBase64URLDecode(_ s: String) -> [UInt8]? {
    var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    if t.contains("=") { return nil }
    while t.count % 4 != 0 { t += "=" }
    return Data(base64Encoded: t).map { [UInt8]($0) }
}
nonisolated private func justJWKAlg(_ key: JustCryptoKeyImpl) -> String? {
    switch key.alg {
    case .aesGCM: return "A\(key.bytes.count * 8)GCM"
    case .aesCBC: return "A\(key.bytes.count * 8)CBC"
    case .aesCTR: return "A\(key.bytes.count * 8)CTR"
    case .hmac: return key.hash.map { "HS" + $0.dropFirst(4) }
    default: return nil
    }
}

// MARK: - Crypto primitives

nonisolated private func justAESCipher(_ mode: Int, encrypt: Bool, key: [UInt8], iv: [UInt8], data: [UInt8]) -> [UInt8]? {
    #if canImport(CommonCrypto)
    var cryptor: CCCryptorRef?
    let op = CCOperation(encrypt ? kCCEncrypt : kCCDecrypt)
    let padding = mode == kCCModeCBC ? CCPadding(ccPKCS7Padding) : CCPadding(ccNoPadding)
    let status = key.withUnsafeBytes { k in iv.withUnsafeBytes { v in
        CCCryptorCreateWithMode(op, CCMode(mode), CCAlgorithm(kCCAlgorithmAES), padding, v.baseAddress, k.baseAddress, key.count,
                                nil, 0, 0, mode == kCCModeCTR ? CCModeOptions(kCCModeOptionCTR_BE) : 0, &cryptor)
    } }
    guard status == kCCSuccess, let c = cryptor else { return nil }
    defer { CCCryptorRelease(c) }
    var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
    var moved = 0, total = 0
    let s1 = data.withUnsafeBytes { d in out.withUnsafeMutableBytes { o in
        CCCryptorUpdate(c, d.baseAddress, data.count, o.baseAddress, o.count, &moved)
    } }
    guard s1 == kCCSuccess else { return nil }
    total = moved
    let s2 = out.withUnsafeMutableBytes { o in CCCryptorFinal(c, o.baseAddress! + total, o.count - total, &moved) }
    guard s2 == kCCSuccess else { return nil }
    total += moved
    return Array(out[0..<total])
    #else
    return nil
    #endif
}

nonisolated private func justHMAC(_ hash: String, key: [UInt8], data: [UInt8]) -> [UInt8] {
    #if canImport(CryptoKit)
    let k = SymmetricKey(data: key)
    switch hash {
    case "SHA-1": return Array(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: k))
    case "SHA-384": return Array(HMAC<SHA384>.authenticationCode(for: data, using: k))
    case "SHA-512": return Array(HMAC<SHA512>.authenticationCode(for: data, using: k))
    default: return Array(HMAC<SHA256>.authenticationCode(for: data, using: k))
    }
    #else
    fatalError("no CryptoKit")
    #endif
}

nonisolated private func justPBKDF2(_ hash: String, password: [UInt8], salt: [UInt8], iterations: Int, bytes: Int) -> [UInt8]? {
    #if canImport(CommonCrypto)
    let prf: CCPseudoRandomAlgorithm
    switch hash {
    case "SHA-1": prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1)
    case "SHA-384": prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA384)
    case "SHA-512": prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512)
    default: prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256)
    }
    var out = [UInt8](repeating: 0, count: bytes)
    let status = password.withUnsafeBytes { p in salt.withUnsafeBytes { s in out.withUnsafeMutableBytes { o in
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                             s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count, prf, UInt32(iterations),
                             o.baseAddress!.assumingMemoryBound(to: UInt8.self), bytes)
    } } }
    return status == kCCSuccess ? out : nil
    #else
    return nil
    #endif
}

nonisolated private func justHKDF(_ hash: String, ikm: [UInt8], salt: [UInt8], info: [UInt8], bytes: Int) -> [UInt8] {
    #if canImport(CryptoKit)
    let k = SymmetricKey(data: ikm)
    func run<H: HashFunction>(_: H.Type) -> [UInt8] {
        HKDF<H>.deriveKey(inputKeyMaterial: k, salt: salt, info: info, outputByteCount: bytes).withUnsafeBytes { Array($0) }
    }
    switch hash {
    case "SHA-1": return run(Insecure.SHA1.self)
    case "SHA-384": return run(SHA384.self)
    case "SHA-512": return run(SHA512.self)
    default: return run(SHA256.self)
    }
    #else
    fatalError("no CryptoKit")
    #endif
}

// MARK: - Operations

/// encrypt / decrypt for the AES algorithms; .none when the algorithm is not one of them.
nonisolated func justSubtleCipher(_ h: JustHeapPtr, _ alg: JustIDLUnion, _ keyObj: UnsafeMutablePointer<JustObject>,
                                  _ data: JustValue, encrypt: Bool) -> JustValue? {
    guard let opt = justCryptoOpKey(h, alg, keyObj, encrypt ? JustKeyUsage.encrypt : JustKeyUsage.decrypt) else { return nil }
    guard let (a, key) = opt else { return .exception }
    let input = justIDLBufferBytes(data).map { Array(UnsafeRawBufferPointer($0)) } ?? []
    switch a {
    case .aesGCM:
        #if canImport(CryptoKit)
        guard case .some(let ivOpt) = justCryptoBufferMember(h, alg, "iv"), let iv = ivOpt else { return .exception }
        let aadM = justCryptoBufferMember(h, alg, "additionalData", required: false)
        var aad: [UInt8] = []
        if case .some(let x) = aadM { guard let x else { return .exception }; aad = x }
        guard let tagM = justCryptoNumberMember(h, alg, "tagLength", required: false) else { return .exception }
        let tagBits = Int(tagM ?? 128)
        guard [32, 64, 96, 104, 112, 120, 128].contains(tagBits) else { return justCryptoReject(h, "OperationError") }
        guard !iv.isEmpty, let nonce = try? AES.GCM.Nonce(data: iv) else { return justCryptoReject(h, "OperationError") }
        let k = SymmetricKey(data: key.bytes)
        if encrypt {
            guard let box = try? AES.GCM.seal(input, using: k, nonce: nonce, authenticating: aad) else { return justCryptoReject(h, "OperationError") }
            return justCryptoBytesLater(h, Array(box.ciphertext) + Array(box.tag.prefix(tagBits / 8)))
        }
        guard tagBits == 128, input.count >= 16,
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: input.dropLast(16), tag: input.suffix(16)),
              let plain = try? AES.GCM.open(box, using: k, authenticating: aad) else { return justCryptoReject(h, "OperationError") }
        return justCryptoBytesLater(h, Array(plain))
        #else
        return justCryptoReject(h, "NotSupportedError")
        #endif
    case .aesCBC, .aesCTR:
        #if canImport(CommonCrypto)
        let ivName = a == .aesCBC ? "iv" : "counter"
        guard case .some(let ivOpt) = justCryptoBufferMember(h, alg, ivName), let iv = ivOpt else { return .exception }
        if a == .aesCTR {
            guard let lenM = justCryptoNumberMember(h, alg, "length", required: true), let len = lenM else { return .exception }
            guard len >= 1 && len <= 128 else { return justCryptoReject(h, "OperationError") }
        }
        guard iv.count == 16 else { return justCryptoReject(h, "OperationError") }
        guard let out = justAESCipher(a == .aesCBC ? kCCModeCBC : kCCModeCTR, encrypt: encrypt, key: key.bytes, iv: iv, data: input)
        else { return justCryptoReject(h, "OperationError") }
        return justCryptoBytesLater(h, out)
        #else
        return justCryptoReject(h, "NotSupportedError")
        #endif
    default:
        return justCryptoReject(h, "InvalidAccessError")
    }
}

nonisolated func justSubtleSign(_ h: JustHeapPtr, _ alg: JustIDLUnion, _ keyObj: UnsafeMutablePointer<JustObject>,
                                _ signature: JustValue?, _ data: JustValue) -> JustValue? {
    guard let opt = justCryptoOpKey(h, alg, keyObj, signature == nil ? JustKeyUsage.sign : JustKeyUsage.verify) else { return nil }
    guard let (a, key) = opt else { return .exception }
    guard a == .hmac else { return justCryptoReject(h, "InvalidAccessError") }
    let input = justIDLBufferBytes(data).map { Array(UnsafeRawBufferPointer($0)) } ?? []
    let mac = justHMAC(key.hash ?? "SHA-256", key: key.bytes, data: input)
    guard let signature else { return justCryptoBytesLater(h, mac) }
    let sig = justIDLBufferBytes(signature).map { Array(UnsafeRawBufferPointer($0)) } ?? []
    var diff = UInt8(sig.count == mac.count ? 0 : 1)
    if sig.count == mac.count { for i in 0..<mac.count { diff |= sig[i] ^ mac[i] } }
    let ok = diff == 0
    return justCryptoLater(h) { _ in .bool(ok) }
}

/// importKey; .none when the algorithm is not one of ours.
nonisolated func justSubtleImportKey(_ h: JustHeapPtr, _ format: Int, _ keyData: JustIDLUnion, _ alg: JustIDLUnion,
                                     _ extractable: Bool, _ usagesList: JustValueList) -> JustValue? {
    guard let name = justCryptoAlgorithmName(h, alg) else { return .exception }
    guard let a = JustCryptoAlg.named(name) else { return nil }
    var usages = justCryptoUsageStrings(h, usagesList)
    var hash: String? = nil
    if a == .hmac { guard let x = justCryptoHashMember(h, alg) else { return .exception }; hash = x }
    let formats = ["raw", "spki", "pkcs8", "jwk"]
    let f = format >= 0 && format < formats.count ? formats[format] : ""
    var bytes: [UInt8]
    var ext = extractable
    switch f {
    case "raw":
        guard keyData.tag == 0 else { _ = justThrow(h, .typeError, "Type error"); return .exception }
        bytes = justIDLBufferBytes(keyData.value).map { Array(UnsafeRawBufferPointer($0)) } ?? []
    case "jwk":
        guard keyData.tag == 1, keyData.value.isObj, a != .pbkdf2, a != .hkdf else {
            return justCryptoReject(h, keyData.tag == 1 ? "NotSupportedError" : "DataError")
        }
        let jwk = keyData.value.objPtr
        func str(_ k: String) -> String?? {
            let v = justGet(h, jwk, justAtom(h, k))
            if v.isException { return .none }
            defer { justFree(h, v) }
            if v.isUndefined { return .some(nil) }
            return .some(justToSwiftString(h, v) ?? "")
        }
        guard let kty = str("kty"), let k = str("k"), let jalg = str("alg") else { return .exception }
        guard kty == "oct", let kk = k, let decoded = justBase64URLDecode(kk) else { return justCryptoReject(h, "DataError") }
        bytes = decoded
        let probe = JustCryptoKeyImpl(alg: a, bytes: bytes, extractable: true, usages: 0, hash: hash)
        if let jalg, let want = justJWKAlg(probe), jalg != want { return justCryptoReject(h, "DataError") }
        let extV = justGet(h, jwk, justAtom(h, "ext"))
        if extV.isException { return .exception }
        if extV.isBool, !extV.boolValue, extractable { justFree(h, extV); return justCryptoReject(h, "DataError") }
        justFree(h, extV)
        let ops = justGet(h, jwk, justAtom(h, "key_ops"))
        if ops.isException { return .exception }
        defer { justFree(h, ops) }
        if ops.isObj {
            var list = JustValueList(ptr: nil, count: 0, cap: 0)
            defer { justListFree(h, &list) }
            if !justIDLToSequence(h, ops, &list) { return .exception }
            let allowed = Set(justCryptoUsageStrings(h, list))
            if !usages.allSatisfy({ allowed.contains($0) }) { return justCryptoReject(h, "DataError") }
        }
        ext = extractable
    default:
        return justCryptoReject(h, "NotSupportedError")
    }
    if a == .hmac {
        guard let lenM = justCryptoNumberMember(h, alg, "length", required: false) else { return .exception }
        if let len = lenM, len > 0 {
            let bits = Int(len)
            guard bits <= bytes.count * 8, bits > (bytes.count - 1) * 8 else { return justCryptoReject(h, "DataError") }
        }
    }
    usages = Array(Set(usages))
    guard let key = justCryptoMakeKey(h, a, bytes, ext, usages, hash: hash) else { return .exception }
    return justCryptoKeyLater(h, key)
}

nonisolated func justSubtleExportKey(_ h: JustHeapPtr, _ format: Int, _ keyObj: UnsafeMutablePointer<JustObject>) -> JustValue? {
    guard let key = justCryptoKeyImpl(keyObj) else { return nil }
    guard key.extractable else { return justCryptoReject(h, "InvalidAccessError") }
    switch format {
    case 0:    // raw
        return justCryptoBytesLater(h, key.bytes)
    case 3:    // jwk
        guard key.alg.isAES || key.alg == .hmac else { return justCryptoReject(h, "NotSupportedError") }
        return justCryptoLater(h) { h in
            let o = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
            func put(_ k: String, _ v: JustValue) { _ = justDefineValue(h, o.objPtr, justAtom(h, k), v, flags: JP.cwe) }
            if let alg = justJWKAlg(key) { put("alg", justNewString(h, alg)) }
            put("ext", .bool(true))
            put("k", justNewString(h, justBase64URL(key.bytes)))
            put("key_ops", justCryptoStringArray(h, JustKeyUsage.list(key.usages)))
            put("kty", justNewString(h, "oct"))
            return o
        }
    default:
        return justCryptoReject(h, "NotSupportedError")
    }
}

nonisolated func justSubtleGenerateKey(_ h: JustHeapPtr, _ alg: JustIDLUnion, _ extractable: Bool, _ usagesList: JustValueList) -> JustValue? {
    guard let name = justCryptoAlgorithmName(h, alg) else { return .exception }
    guard let a = JustCryptoAlg.named(name), a.isAES || a == .hmac else { return nil }
    var hash: String? = nil
    var byteCount: Int
    if a == .hmac {
        guard let x = justCryptoHashMember(h, alg) else { return .exception }
        hash = x
        guard let lenM = justCryptoNumberMember(h, alg, "length", required: false) else { return .exception }
        let bits = Int(lenM ?? Double(justCryptoHashBlockBits(x)))
        guard bits > 0 else { return justCryptoReject(h, "OperationError") }
        byteCount = (bits + 7) / 8
    } else {
        guard let lenM = justCryptoNumberMember(h, alg, "length", required: true), let len = lenM else { return .exception }
        guard [128, 192, 256].contains(Int(len)) else { return justCryptoReject(h, "OperationError") }
        byteCount = Int(len) / 8
    }
    var bytes = [UInt8](repeating: 0, count: byteCount)
    #if canImport(CryptoKit)
    _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
    #else
    arc4random_buf(&bytes, byteCount)
    #endif
    guard let key = justCryptoMakeKey(h, a, bytes, extractable, justCryptoUsageStrings(h, usagesList), hash: hash) else { return .exception }
    return justCryptoKeyLater(h, key)
}

/// The derived bytes of deriveBits / deriveKey; nil with an exception pending, .none when not ours.
nonisolated private func justSubtleDerive(_ h: JustHeapPtr, _ alg: JustIDLUnion, _ keyObj: UnsafeMutablePointer<JustObject>,
                                          bits: Int?, usage: UInt8) -> [UInt8]?? {
    guard let opt = justCryptoOpKey(h, alg, keyObj, usage) else { return .none }
    guard let (a, key) = opt else { return .some(nil) }
    guard a == .pbkdf2 || a == .hkdf else { _ = justCryptoReject(h, "InvalidAccessError"); return .some(nil) }
    guard let hash = justCryptoHashMember(h, alg) else { return .some(nil) }
    guard case .some(let saltOpt) = justCryptoBufferMember(h, alg, "salt"), let salt = saltOpt else { return .some(nil) }
    guard let bits, bits > 0, bits % 8 == 0 else { _ = justCryptoReject(h, "OperationError"); return .some(nil) }
    if a == .pbkdf2 {
        guard let itM = justCryptoNumberMember(h, alg, "iterations", required: true), let it = itM else { return .some(nil) }
        guard it > 0 else { _ = justCryptoReject(h, "OperationError"); return .some(nil) }
        guard let out = justPBKDF2(hash, password: key.bytes, salt: salt, iterations: Int(it), bytes: bits / 8) else {
            _ = justCryptoReject(h, "OperationError"); return .some(nil)
        }
        return .some(out)
    }
    guard case .some(let infoOpt) = justCryptoBufferMember(h, alg, "info"), let info = infoOpt else { return .some(nil) }
    let hashBytes = hash == "SHA-1" ? 20 : hash == "SHA-384" ? 48 : hash == "SHA-512" ? 64 : 32
    guard bits / 8 <= 255 * hashBytes else { _ = justCryptoReject(h, "OperationError"); return .some(nil) }
    return .some(justHKDF(hash, ikm: key.bytes, salt: salt, info: info, bytes: bits / 8))
}

nonisolated func justSubtleDeriveBits(_ h: JustHeapPtr, _ alg: JustIDLUnion, _ keyObj: UnsafeMutablePointer<JustObject>,
                                      _ length: UInt32?) -> JustValue? {
    guard let r = justSubtleDerive(h, alg, keyObj, bits: length.map(Int.init), usage: JustKeyUsage.deriveBits) else { return nil }
    guard let bytes = r else { return .exception }
    return justCryptoBytesLater(h, bytes)
}

nonisolated func justSubtleDeriveKey(_ h: JustHeapPtr, _ alg: JustIDLUnion, _ keyObj: UnsafeMutablePointer<JustObject>,
                                     _ derived: JustIDLUnion, _ extractable: Bool, _ usagesList: JustValueList) -> JustValue? {
    guard let dname = justCryptoAlgorithmName(h, derived) else { return .exception }
    guard let da = JustCryptoAlg.named(dname), da.isAES || da == .hmac else { return justCryptoReject(h, "NotSupportedError") }
    var hash: String? = nil
    let bits: Int
    if da == .hmac {
        guard let x = justCryptoHashMember(h, derived) else { return .exception }
        hash = x
        guard let lenM = justCryptoNumberMember(h, derived, "length", required: false) else { return .exception }
        bits = Int(lenM ?? Double(justCryptoHashBlockBits(x)))
    } else {
        guard let lenM = justCryptoNumberMember(h, derived, "length", required: true), let len = lenM else { return .exception }
        guard [128, 192, 256].contains(Int(len)) else { return justCryptoReject(h, "OperationError") }
        bits = Int(len)
    }
    guard let r = justSubtleDerive(h, alg, keyObj, bits: bits, usage: JustKeyUsage.deriveKey) else { return nil }
    guard let bytes = r else { return .exception }
    guard let key = justCryptoMakeKey(h, da, bytes, extractable, justCryptoUsageStrings(h, usagesList), hash: hash) else { return .exception }
    return justCryptoKeyLater(h, key)
}
