import Foundation

/// The host's estimate for one origin's local storage bucket. A host may omit quota when no combined limit is known.
nonisolated public struct JustStorageEstimate: Sendable {
    public let usage: UInt64
    public let quota: UInt64?

    public init(usage: UInt64, quota: UInt64? = nil) {
        self.usage = usage
        self.quota = quota
    }
}

nonisolated private final class JustStorageManagerImpl: JustWrapperImpl {
    let estimate: () throws -> JustStorageEstimate
    init(estimate: @escaping () throws -> JustStorageEstimate) { self.estimate = estimate }
}

nonisolated private let justNavigatorStorageGetter: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let id = justIDLInterfaceId(h, "Navigator"), let navigator = justIDLThis(h, this, id) else {
        return justIDLThrowGetter(h, "Navigator", "storage")
    }
    guard let realm = h.pointee.realms[Int(navigator.pointee.realm)], let host = justHostStateIfAny(realm) else {
        return JustValue.undefined.bits
    }
    return justDupped(host.storageManager).bits
}

nonisolated extension JustContext {
    /// Installs StorageManager for a secure, non-opaque top-level window before page code runs.
    /// The provider is bound to this window's serialized origin, independent of the current URL or caller realm.
    public func installStorageManager(for url: URL, estimate: @escaping (String) throws -> JustStorageEstimate) {
        live()
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty,
              JustCookieParsing.isSecure(url), runtime.options.effectiveWebFeatures.contains([.storage, .domLite]),
              realm.pointee.idl != nil else { return }
        let saved = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, saved) }
        guard let globalID = justIDLInterfaceId(h, "Window"), justIDLGlobalImplements(h, realm.pointee.global, globalID),
              let nav = justIDLInterfaceId(h, "Navigator"), let id = justIDLInterfaceId(h, "StorageManager") else { return }
        let state = justHostState(realm)
        guard state.storageManager.isUndefined else { return }
        let origin = JustWebStorageOrigin.key(for: url)
        let manager = justImplNewWrapper(h, "StorageManager", JustStorageManagerImpl(estimate: { try estimate(origin) }))
        guard manager.isObj else { return }
        state.storageManager = manager
        justIDLDefineGlobal(h, id)
        justIDLDefineRows(h, justIDLCacheOrDie(h), justIDLPrototype(h, nav), [
            .getter(.name("storage"), justNavigatorStorageGetter, attrs: [.e, .c])
        ])
    }
}

nonisolated func justImpl_StorageManager_persist(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    justPromiseResolve(h, .bool(false))
}

nonisolated func justImpl_StorageManager_persisted(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    justPromiseResolve(h, .bool(false))
}

nonisolated func justImpl_StorageManager_estimate(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    do {
        let estimate = try justImplOf(object, JustStorageManagerImpl.self).estimate()
        let result = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
        _ = justDefineValue(h, result, justStaticAtom(h, "usage"), .double(Double(estimate.usage)), flags: JP.cwe)
        if let quota = estimate.quota {
            _ = justDefineValue(h, result, justStaticAtom(h, "quota"), .double(Double(quota)), flags: JP.cwe)
        }
        defer { justFree(h, .obj(result)) }
        return justPromiseResolve(h, .obj(result))
    } catch {
        return justThrow(h, .typeError, "Unable to estimate storage usage")
    }
}

nonisolated func justImpl_StorageManager_getDirectory(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    justThrowDOMException(h, "NotSupportedError")
}
