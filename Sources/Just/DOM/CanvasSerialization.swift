import Foundation

nonisolated public struct JustCanvasEncodedImage: Sendable {
    public let bytes: [UInt8]
    public let type: String

    public init(bytes: [UInt8], type: String) {
        self.bytes = bytes
        self.type = type
    }
}

public typealias JustCanvasImageEncoding = @Sendable () -> JustCanvasEncodedImage?

/// Hosts with a data URL encoder already captured the image. Convert its format
/// and bytes off the page thread, using the returned MIME type after fallback.
nonisolated func justCanvasDataURLEncoding(_ url: String) -> JustCanvasImageEncoding? {
    guard let comma = url.firstIndex(of: ",") else { return nil }
    let type: String
    switch url[..<comma] {
    case "data:image/png;base64": type = "image/png"
    case "data:image/jpeg;base64": type = "image/jpeg"
    default: return nil
    }
    return {
        guard let data = Data(base64Encoded: String(url[url.index(after: comma)...])), !data.isEmpty else { return nil }
        return JustCanvasEncodedImage(bytes: Array(data), type: type)
    }
}

nonisolated struct JustCanvasBlobRequest {
    let callback: JustValue
    let document: JustHostNode?
    let waitingForEncoder: Bool
    let completion: JustCanvasBlobCompletion
}

nonisolated func justCanvasReleaseBlobRequests(_ h: JustHeapPtr, _ page: JustDOMPage) {
    let requests = page.canvasBlobRequests
    page.canvasBlobRequests.removeAll()
    for request in requests.values {
        _ = request.completion.takeEncoding()
        if request.waitingForEncoder { justLoopState(h).pointee.external -= 1 }
        justFree(h, request.callback)
    }
}

nonisolated final class JustCanvasBlobCompletion: @unchecked Sendable {
    let id = UUID()
    let realmIndex: UInt8
    private weak var page: JustDOMPage?
    private let lock = NSLock()
    private var encoding: JustCanvasImageEncoding?

    init(_ page: JustDOMPage, _ realmIndex: UInt8, _ encoding: JustCanvasImageEncoding?) {
        self.page = page
        self.realmIndex = realmIndex
        self.encoding = encoding
    }

    /// A queued snapshot can be released on navigation before the worker runs.
    func takeEncoding() -> JustCanvasImageEncoding? {
        lock.withLock {
            defer { encoding = nil }
            return encoding
        }
    }

    // Invoked only on the runtime thread. The request table owns the JS handle,
    // so a retired page releases callbacks even if a worker is still encoding.
    func finish(_ h: JustHeapPtr, _ file: JustCanvasEncodedImage?) {
        guard let page, !page.released, let realm = h.pointee.realms[Int(realmIndex)],
              justHostStateIfAny(realm)?.page === page,
              let request = page.canvasBlobRequests.removeValue(forKey: id) else { return }
        if request.waitingForEncoder { justLoopState(h).pointee.external -= 1 }
        defer { justFree(h, request.callback) }
        guard page.document === request.document else { return }

        let saved = h.pointee.realm
        let savedIndex = saved.pointee.index
        if realm != saved { justEnterRealm(h, realm) }
        defer {
            if h.pointee.realm != saved, h.pointee.realms[Int(savedIndex)] == saved { justEnterRealm(h, saved) }
        }
        let blob = file.map { justNewBlobValue(h, JustBlobData(bytes: $0.bytes, type: $0.type)) } ?? .null
        if !blob.isException {
            let result = justCall1(h, request.callback, .undefined, blob)
            justFree(h, result)
            justFree(h, blob)
        }
        justLoopReport(h)
    }
}

nonisolated private let justCanvasBlobTaskKind: UInt16 = 0x0814
nonisolated private let justCanvasBlobTask: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let completion = Unmanaged<JustCanvasBlobCompletion>.fromOpaque(payload).takeRetainedValue()
    if run { completion.finish(justHeap(hp), nil) }
}

nonisolated private let justCanvasBlobWorker = DispatchQueue(label: "just.canvas.encoding", qos: .userInitiated)

nonisolated func justImpl_HTMLCanvasElement_toBlob(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ callback: JustValue,
                                                   _ type: JustValue, _ quality: JustValue) {
    guard justCanvasRecord(h, justDOMN(o))?.originClean != false else {
        _ = justThrowDOMException(h, "SecurityError")
        return
    }
    let hasPixels = justImpl_HTMLCanvasElement_get_width(h, o) > 0 && justImpl_HTMLCanvasElement_get_height(h, o) > 0
    let page = justDOMPage(h)
    let document = page.document
    let encoding = hasPixels ? justCanvasBlobEncoding(h, o, type: justDOMStr(h, type).lowercased(),
                                                     quality: justCanvasImageQuality(quality)) : nil
    guard !justHasException(h) else { return }
    let port = encoding == nil ? nil : page.canvas?.runtime?.taskPort
    let completion = JustCanvasBlobCompletion(page, h.pointee.realmIndex, port == nil ? nil : encoding)
    page.canvasBlobRequests[completion.id] = JustCanvasBlobRequest(callback: justDupped(callback), document: document,
                                                                  waitingForEncoder: port != nil, completion: completion)
    if let port {
        justLoopState(h).pointee.external += 1
        let wake = page.canvas?.serializationWake
        justCanvasBlobWorker.async {
            guard let encoding = completion.takeEncoding() else { return }
            let file = encoding()
            if port.post({ runtime in completion.finish(runtime.heap, file) }) { wake?() }
        }
    } else {
        justSetTaskHandler(h, kind: justCanvasBlobTaskKind, justCanvasBlobTask)
        justPostTask(h, kind: justCanvasBlobTaskKind, payload: Unmanaged.passRetained(completion).toOpaque())
    }
}
