import Foundation

nonisolated public enum JustFontFaceStatus: String, Sendable {
    case unloaded, loading, loaded, error
}

/// The renderer's record of a CSS-connected face. Its identifier is stable while the rule is present.
nonisolated public struct JustFontFaceInfo: Sendable {
    public let id: String
    public let family: String
    public let style: String
    public let weight: String
    public let display: String
    public let status: JustFontFaceStatus

    public init(id: String, family: String, style: String = "normal", weight: String = "400",
                display: String = "auto", status: JustFontFaceStatus) {
        self.id = id
        self.family = family
        self.style = style
        self.weight = weight
        self.display = display
        self.status = status
    }
}

/// Both callbacks run on the owning page thread. A nil descriptor requests all CSS-connected faces;
/// a nil result for a descriptor indicates invalid CSS. The load completion includes all currently registered faces.
nonisolated public struct JustFontHost {
    let faces: (_ font: String?, _ text: String) -> [JustFontFaceInfo]?
    let load: (_ ids: Set<String>?, _ complete: @escaping ([JustFontFaceInfo]) -> Void) -> Void

    public init(faces: @escaping (String?, String) -> [JustFontFaceInfo]?,
                load: @escaping (Set<String>?, @escaping ([JustFontFaceInfo]) -> Void) -> Void) {
        self.faces = faces
        self.load = load
    }
}

nonisolated extension JustContext {
    public var fontFaceHost: JustFontHost? {
        get { justHostStateIfAny(realm)?.page?.fontHost }
        set { withRealm { justDOMPage(h).fontHost = newValue } }
    }
}

nonisolated final class JustFontFaceSet: JustEventTargetImpl {
    private weak var document: JustHostNode?
    private var values: [String: JustValue] = [:]
    private var ready: JustValue = .undefined
    private var readyResolved = false
    private var readyWaiting = false
    private var loading = 0
    private var pending: [UUID: JustValue] = [:]

    init(document: JustHostNode) { self.document = document }

    override func release(_ h: JustHeapPtr) {
        super.release(h)
        for value in values.values { justFree(h, value) }
        for value in pending.values { justFree(h, value) }
        justFree(h, ready)
        ready = .undefined
        values.removeAll()
        pending.removeAll()
    }

    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, ready)
        for value in values.values { justVisitValue(visit, ctx, value) }
        for value in pending.values { justVisitValue(visit, ctx, value) }
    }

    private func host(_ h: JustHeapPtr) -> JustFontHost? {
        guard let document, let page = justHostStateIfAny(h.pointee.realm)?.page, page.document === document else { return nil }
        return page.fontHost
    }

    func matching(_ h: JustHeapPtr, font: String?, text: String) -> [JustFontFaceInfo]? {
        if let host = host(h) { return host.faces(font, text) }
        if let font, !font.contains(where: \.isWhitespace) { return nil }
        return []
    }

    private func update(_ h: JustHeapPtr, _ faces: [JustFontFaceInfo]) {
        for info in faces {
            if let value = values[info.id] { justImplOf(value.objPtr, JustCSSFontFace.self).update(h, info) }
        }
    }

    func face(_ h: JustHeapPtr, _ info: JustFontFaceInfo) -> JustValue {
        if let value = values[info.id] {
            justImplOf(value.objPtr, JustCSSFontFace.self).update(h, info)
            return justDupped(value)
        }
        let result = justImplNewWrapper(h, "FontFace", JustCSSFontFace(owner: self, info: info))
        if !result.isException { values[info.id] = justDupped(result) }
        return result
    }

    func current(_ h: JustHeapPtr) -> [JustFontFaceInfo] { matching(h, font: nil, text: "") ?? [] }

    func status(_ h: JustHeapPtr) -> String {
        let faces = current(h)
        update(h, faces)
        return loading > 0 || faces.contains { $0.status == .loading } ? "loading" : "loaded"
    }

    func getReady(_ h: JustHeapPtr) -> JustValue {
        if readyResolved && status(h) == "loading" {
            justFree(h, ready)
            ready = .undefined
            readyResolved = false
        }
        if ready.isUndefined { ready = justNewPromiseValue(h) }
        let result = justDupped(ready)
        documentReady(h)
        return result
    }

    func documentReady(_ h: JustHeapPtr) {
        guard ready.isObj, !readyResolved, !readyWaiting else { return }
        let page = justDOMPage(h)
        if let host = host(h) {
            guard page.documentReadyState == .complete else { return }
            readyWaiting = true
            onComplete(h, page, host, ids: nil) { set, faces in
                set.update(h, faces)
                set.readyWaiting = false
                set.resolveReady(h)
            }
        } else { resolveReady(h) }
    }

    private func resolveReady(_ h: JustHeapPtr) {
        guard !readyResolved, let obj else { return }
        readyResolved = true
        justPromiseSettleAndTrigger(h, ready.objPtr, rejected: false, value: justDupped(.obj(obj)))
    }

    private func onComplete(_ h: JustHeapPtr, _ page: JustDOMPage, _ host: JustFontHost, ids: Set<String>?,
                            _ completion: @escaping (JustFontFaceSet, [JustFontFaceInfo]) -> Void) {
        let realm = h.pointee.realm
        host.load(ids) { [weak self, weak page] faces in
            guard let self, let page, !page.released, self.obj != nil else { return }
            let previous = h.pointee.realm
            if previous != realm { justEnterRealm(h, realm) }
            defer { if previous != realm { justEnterRealm(h, previous) } }
            completion(self, faces)
        }
    }

    fileprivate func load(_ h: JustHeapPtr, _ faces: [JustFontFaceInfo], single: JustCSSFontFace? = nil) -> JustValue {
        let promise = single?.promise(h) ?? justNewPromiseValue(h)
        guard promise.isObj else { return promise }
        if faces.isEmpty {
            justPromiseSettleAndTrigger(h, promise.objPtr, rejected: false, value: justNewArray(h, capacity: 0))
            return promise
        }
        if single?.requested == true { return promise }
        if let single { single.requested = true }
        guard let host = host(h) else {
            justPromiseSettleAndTrigger(h, promise.objPtr, rejected: true, value: justNewDOMException(h, "NetworkError"))
            return promise
        }
        let request = UUID()
        pending[request] = justDupped(promise)
        loading += 1
        onComplete(h, justDOMPage(h), host, ids: Set(faces.map(\.id))) { set, completed in
            defer { set.loading -= 1 }
            guard let p = set.pending.removeValue(forKey: request) else { return }
            defer { justFree(h, p) }
            set.update(h, completed)
            let byID = Dictionary(completed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let result = faces.compactMap { byID[$0.id] }
            guard result.count == faces.count, result.allSatisfy({ $0.status == .loaded }) else {
                justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justNewDOMException(h, "NetworkError"))
                return
            }
            if single != nil { return }  // its update settles FontFace.loaded
            let array = justNewArray(h, capacity: result.count)
            guard array.isObj else { return }
            for info in result {
                let value = set.face(h, info)
                if value.isException || justArrayPush(h, array.objPtr, value) < 0 {
                    justFree(h, array)
                    return
                }
            }
            justPromiseSettleAndTrigger(h, p.objPtr, rejected: false, value: array)
        }
        return promise
    }
}

nonisolated private final class JustCSSFontFace: JustWrapperImpl {
    weak var owner: JustFontFaceSet?
    var info: JustFontFaceInfo
    private var loaded: JustValue = .undefined
    var requested = false

    init(owner: JustFontFaceSet, info: JustFontFaceInfo) { self.owner = owner; self.info = info }
    override func release(_ h: JustHeapPtr) { justFree(h, loaded); loaded = .undefined }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, loaded) }

    func update(_ h: JustHeapPtr, _ info: JustFontFaceInfo) {
        self.info = info
        if loaded.isObj { finish(h) }
    }

    func refresh(_ h: JustHeapPtr) {
        if let info = owner?.current(h).first(where: { $0.id == self.info.id }) { update(h, info) }
    }

    func promise(_ h: JustHeapPtr) -> JustValue {
        refresh(h)
        if loaded.isUndefined { loaded = justNewPromiseValue(h); finish(h) }
        return justDupped(loaded)
    }

    private func finish(_ h: JustHeapPtr) {
        guard loaded.isObj, let obj, justPromiseRecord(loaded.objPtr).pointee.state == JustPromiseState.pending else { return }
        switch info.status {
        case .loaded: justPromiseSettleAndTrigger(h, loaded.objPtr, rejected: false, value: justDupped(.obj(obj)))
        case .error: justPromiseSettleAndTrigger(h, loaded.objPtr, rejected: true, value: justNewDOMException(h, "NetworkError"))
        default: break
        }
    }
}

nonisolated func justImpl_Document_get_fonts(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let doc = justDOMNodeOf(o) else { return JustValue(bits: justIDLThrowTypeError(h)) }
    let set = JustFontFaceSet(document: doc)
    let value = justImplNewWrapper(h, "FontFaceSet", set)
    let page = justDOMPage(h)
    if !value.isException, page.document === doc { page.activeFontSet = set }
    return value
}

nonisolated private func justFontSet(_ o: UnsafeMutablePointer<JustObject>) -> JustFontFaceSet {
    justImplOf(o, JustFontFaceSet.self)
}

nonisolated func justImpl_FontFaceSet_get_ready(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFontSet(o).getReady(h)
}

nonisolated func justImpl_FontFaceSet_get_status(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justFontSet(o).status(h))
}

nonisolated func justImpl_FontFaceSet_load(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                          _ font: JustValue, _ text: JustValue) -> JustValue {
    let set = justFontSet(o)
    guard let faces = set.matching(h, font: justToSwiftString(h, font) ?? "", text: justToSwiftString(h, text) ?? "") else {
        let p = justNewPromiseValue(h)
        if p.isObj { justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justNewDOMException(h, "SyntaxError")) }
        return p
    }
    return set.load(h, faces)
}

nonisolated func justImpl_FontFaceSet_check(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                           _ font: JustValue, _ text: JustValue) -> Bool {
    guard let faces = justFontSet(o).matching(h, font: justToSwiftString(h, font) ?? "", text: justToSwiftString(h, text) ?? "") else {
        _ = justThrowDOMException(h, "SyntaxError")
        return false
    }
    return faces.allSatisfy { $0.status == .loaded }
}

nonisolated func justImpl_FontFaceSet_size(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                          _ argv: UnsafeMutableRawPointer, _ argc: Int32) -> JustValue {
    .int(Int32(clamping: justFontSet(o).current(h).count))
}

nonisolated func justImpl_FontFaceSet_has(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                         _ argv: UnsafeMutableRawPointer, _ argc: Int32) -> JustValue {
    let set = justFontSet(o)
    let wanted = justArg(argv, argc, 0)
    return .bool(set.current(h).contains {
        let candidate = set.face(h, $0)
        defer { justFree(h, candidate) }
        return candidate.bits == wanted.bits
    })
}

nonisolated private func justFontIterator(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ kind: UInt64) -> JustValue {
    let set = justFontSet(o)
    let list = justNewMapObject(h, proto: justIntrinsicObject(h, .setProto), class: .set)
    guard list.isObj else { return list }
    defer { justFree(h, list) }
    for face in set.current(h) {
        let value = set.face(h, face)
        if value.isException { return value }
        justMapSet(h, justMapTable(list.objPtr), key: value, value: .undefined)
    }
    return justNewMapIterator(h, proto: justIntrinsicObject(h, .setIteratorProto), class: .setIterator, map: list.objPtr, kind: kind)
}

nonisolated func justImpl_FontFaceSet_values(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                             _ argv: UnsafeMutableRawPointer, _ argc: Int32) -> JustValue {
    justFontIterator(h, o, JustIterKind.values)
}

nonisolated func justImpl_FontFaceSet_keys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                           _ argv: UnsafeMutableRawPointer, _ argc: Int32) -> JustValue {
    justFontIterator(h, o, JustIterKind.values)
}

nonisolated func justImpl_FontFaceSet_entries(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                              _ argv: UnsafeMutableRawPointer, _ argc: Int32) -> JustValue {
    justFontIterator(h, o, JustIterKind.entries)
}

nonisolated func justImpl_FontFaceSet_forEach(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                              _ argv: UnsafeMutableRawPointer, _ argc: Int32) -> JustValue {
    let set = justFontSet(o)
    let cb = justArg(argv, argc, 0)
    guard justIsCallable(h, cb) else { return justThrow(h, .typeError, "FontFaceSet.forEach: callback is not a function") }
    let thisArg = justArg(argv, argc, 1)
    for info in set.current(h) {
        let v = set.face(h, info)
        if v.isException { return v }
        let result = justCall3(h, cb, thisArg, v, v, .obj(o))
        justFree(h, v)
        if result.isException { return result }
        justFree(h, result)
    }
    return .undefined
}

nonisolated private func justFontFace(_ o: UnsafeMutablePointer<JustObject>) -> JustCSSFontFace {
    justImplOf(o, JustCSSFontFace.self)
}

nonisolated func justImpl_FontFace_get_family(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justFontFace(o).info.family)
}
nonisolated func justImpl_FontFace_get_style(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justFontFace(o).info.style)
}
nonisolated func justImpl_FontFace_get_weight(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justFontFace(o).info.weight)
}
nonisolated func justImpl_FontFace_get_display(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justFontFace(o).info.display)
}
nonisolated func justImpl_FontFace_get_status(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let face = justFontFace(o)
    face.refresh(h)
    return justNewString(h, face.info.status.rawValue)
}
nonisolated func justImpl_FontFace_get_loaded(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFontFace(o).promise(h)
}
nonisolated func justImpl_FontFace_load(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let face = justFontFace(o)
    face.refresh(h)
    if let owner = face.owner, face.info.status == .unloaded || face.info.status == .loading {
        return owner.load(h, [face.info], single: face)
    }
    return face.promise(h)
}
