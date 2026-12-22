import Foundation

nonisolated public struct JustImageInfo {
    public var currentSrc: String
    public var naturalWidth: UInt32
    public var naturalHeight: UInt32
    public var complete: Bool

    public init(currentSrc: String, naturalWidth: UInt32, naturalHeight: UInt32, complete: Bool) {
        self.currentSrc = currentSrc
        self.naturalWidth = naturalWidth
        self.naturalHeight = naturalHeight
        self.complete = complete
    }
}

/// Callbacks run on the owning page thread. Decode completion must return to that thread.
nonisolated public struct JustImageHost {
    let info: (JustHostNode) -> JustImageInfo
    let decode: (JustHostNode, @escaping (Bool) -> Void) -> Void
    let updateDetachedSource: ((JustHostNode) -> Void)?

    public init(info: @escaping (JustHostNode) -> JustImageInfo,
                decode: @escaping (JustHostNode, @escaping (Bool) -> Void) -> Void) {
        self.init(info: info, decode: decode, updateDetachedSource: nil)
    }

    public init(info: @escaping (JustHostNode) -> JustImageInfo,
                decode: @escaping (JustHostNode, @escaping (Bool) -> Void) -> Void,
                updateDetachedSource: ((JustHostNode) -> Void)?) {
        self.info = info
        self.decode = decode
        self.updateDetachedSource = updateDetachedSource
    }
}

nonisolated extension JustContext {
    public var imageHost: JustImageHost? {
        get { withRealm { justHostStateIfAny(realm)?.page?.imageHost } }
        set { withRealm { justDOMPage(h).imageHost = newValue } }
    }
}

nonisolated private func justImageInfo(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustImageInfo {
    let image = justDOMN(object)
    let page = justDOMPage(h)
    if image.justOwnerDocument === page.document, let host = page.imageHost { return host.info(image) }
    let empty = justDOMAttrByNS(image, nil, "srcset") == nil && (justDOMAttrByNS(image, nil, "src")?.value ?? "").isEmpty
    return JustImageInfo(currentSrc: "", naturalWidth: 0, naturalHeight: 0, complete: empty)
}

nonisolated func justImpl_HTMLImageElement_get_currentSrc(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    justNewString(h, justImageInfo(h, object).currentSrc)
}
nonisolated func justImpl_HTMLImageElement_get_naturalWidth(_ h: JustHeapPtr, _ object: JustObjPtr) -> UInt32 {
    justImageInfo(h, object).naturalWidth
}
nonisolated func justImpl_HTMLImageElement_get_naturalHeight(_ h: JustHeapPtr, _ object: JustObjPtr) -> UInt32 {
    justImageInfo(h, object).naturalHeight
}
nonisolated func justImpl_HTMLImageElement_get_complete(_ h: JustHeapPtr, _ object: JustObjPtr) -> Bool {
    justImageInfo(h, object).complete
}

nonisolated private let justImageSourceAttributes = ["src", "srcset", "sizes", "crossorigin", "referrerpolicy"]
nonisolated private let justImageDecodeTaskKind: UInt16 = 25

nonisolated final class JustImageDecodeRequest {
    let image: JustHostNode
    let promise: JustValue
    let source: [String?]
    var cancelled = false

    init(image: JustHostNode, promise: JustValue) {
        self.image = image
        self.promise = promise
        self.source = Self.imageSource(image)
    }

    static func imageSource(_ image: JustHostNode) -> [String?] {
        justImageSourceAttributes.map { justDOMAttrByNS(image, nil, $0)?.value }
    }
}

nonisolated private final class JustImageDecodeResult {
    let realm: UInt8
    let request: UUID
    let decoded: Bool

    init(realm: UInt8, request: UUID, decoded: Bool) {
        self.realm = realm
        self.request = request
        self.decoded = decoded
    }
}

nonisolated private func justImagePostDecodeResult(_ h: JustHeapPtr, realm: UInt8, request: UUID, decoded: Bool) {
    let result = JustImageDecodeResult(realm: realm, request: request, decoded: decoded)
    justSetTaskHandler(h, kind: justImageDecodeTaskKind, justImageDecodeTaskHandler)
    justPostTask(h, kind: justImageDecodeTaskKind, payload: Unmanaged.passRetained(result).toOpaque())
}

nonisolated private let justImageDecodeTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let result = Unmanaged<JustImageDecodeResult>.fromOpaque(payload).takeRetainedValue()
    guard run else { return }
    let h = justHeap(hp)
    guard let realm = h.pointee.realms[Int(result.realm)], let page = justHostStateIfAny(realm)?.page,
          let request = page.imageDecodes.removeValue(forKey: result.request) else { return }
    let previous = h.pointee.realm
    if previous != realm { justEnterRealm(h, realm) }
    defer {
        justFree(h, request.promise)
        if previous != realm { justEnterRealm(h, previous) }
    }
    let ok = result.decoded && !request.cancelled && request.image.justOwnerDocument === page.document &&
        request.source == JustImageDecodeRequest.imageSource(request.image)
    justPromiseSettleAndTrigger(h, request.promise.objPtr, rejected: !ok,
                                value: ok ? .undefined : justNewDOMException(h, "EncodingError"))
}

nonisolated private let justImageBeginDecode: JustHostJobFn = { hp, imageBits, promiseBits, _ in
    let h = justHeap(hp)
    let image = justDOMN(JustValue(bits: imageBits).objPtr)
    let promise = JustValue(bits: promiseBits)
    let page = justDOMPage(h)
    guard let document = page.document, image.justOwnerDocument === document, let host = page.imageHost else {
        justPromiseSettleAndTrigger(h, promise.objPtr, rejected: true, value: justNewDOMException(h, "EncodingError"))
        return
    }
    let id = UUID()
    let realm = h.pointee.realmIndex
    page.imageDecodes[id] = JustImageDecodeRequest(image: image, promise: justDupped(promise))
    host.decode(image) { [weak page] decoded in
        guard let page, !page.released, page.imageDecodes[id] != nil else { return }
        justImagePostDecodeResult(h, realm: realm, request: id, decoded: decoded)
    }
}

nonisolated func justImpl_HTMLImageElement_decode(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    let promise = justNewPromiseValue(h)
    if promise.isObj { justEnqueueHostJob(h, justImageBeginDecode, justDupped(.obj(object)), justDupped(promise)) }
    return promise
}

/// The last relevant mutation in a script owns source selection. A wrapper keeps the image
/// alive until the microtask, even if script dropped its reference before assigning onload.
nonisolated private let justImageUpdateDetachedSource: JustHostJobFn = { hp, imageBits, _, _ in
    let h = justHeap(hp)
    let image = justDOMN(JustValue(bits: imageBits).objPtr)
    guard let page = justHostStateIfAny(h.pointee.realm)?.page,
          page.pendingDetachedImageSources.remove(ObjectIdentifier(image)) != nil,
          let document = page.document, image.justOwnerDocument === document,
          justDOMRoot(image, composed: true) !== document,
          justDOMAttrByNS(image, nil, "loading")?.value.lowercased() != "lazy" else { return }
    page.imageHost?.updateDetachedSource?(image)
}

nonisolated func justImageSourceDidChange(_ h: JustHeapPtr, _ image: JustHostNode, _ attribute: JustHostAttribute) {
    guard attribute.namespaceURI == nil, justDOMHTMLTag(image) == "img", justImageSourceAttributes.contains(attribute.localName),
          let page = justHostStateIfAny(h.pointee.realm)?.page else { return }
    if !page.imageDecodes.isEmpty {
        let source = JustImageDecodeRequest.imageSource(image)
        for (id, request) in page.imageDecodes where request.image === image && !request.cancelled && request.source != source {
            request.cancelled = true
            justImagePostDecodeResult(h, realm: h.pointee.realmIndex, request: id, decoded: false)
        }
    }
    guard page.imageHost?.updateDetachedSource != nil, let document = page.document,
          image.justOwnerDocument === document, justDOMRoot(image, composed: true) !== document,
          page.pendingDetachedImageSources.insert(ObjectIdentifier(image)).inserted else { return }
    let wrapper = justDOMWrap(h, image)
    guard wrapper.isObj else {
        page.pendingDetachedImageSources.remove(ObjectIdentifier(image))
        return
    }
    justEnqueueHostJob(h, justImageUpdateDetachedSource, wrapper)
}
