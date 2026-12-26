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

/// A face made by `new FontFace(...)`: its descriptors as the script gave them.
nonisolated public struct JustScriptFontFace: Sendable {
    nonisolated public enum Source: Sendable {
        /// The value of a CSS `src` descriptor (`url(...)`, `local(...)`).
        case css(String)
        case data([UInt8])
    }
    public let id: String
    public let family: String
    public let style: String
    public let weight: String
    public let stretch: String
    public let unicodeRange: String
    public let source: Source
}

/// What the renderer does with script-made faces. Called on the owning page thread, and `complete` too.
nonisolated public struct JustScriptFontHost {
    /// Fetch and parse the face without using it for text. false: network error or not a font.
    let load: (JustScriptFontFace, _ complete: @escaping (Bool) -> Void) -> Void
    /// A loaded face entered or left `document.fonts`.
    let setActive: (_ id: String, Bool) -> Void
    /// The face object is gone.
    let discard: (_ id: String) -> Void

    public init(load: @escaping (JustScriptFontFace, @escaping (Bool) -> Void) -> Void,
                setActive: @escaping (String, Bool) -> Void, discard: @escaping (String) -> Void) {
        self.load = load
        self.setActive = setActive
        self.discard = discard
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
    public var scriptFontHost: JustScriptFontHost? {
        get { justHostStateIfAny(realm)?.page?.scriptFontHost }
        set { withRealm { justDOMPage(h).scriptFontHost = newValue } }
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
    private var scriptFaces: [JustValue] = []   // owned, in insertion order

    init(document: JustHostNode) { self.document = document }

    override func release(_ h: JustHeapPtr) {
        super.release(h)
        for value in values.values { justFree(h, value) }
        for value in pending.values { justFree(h, value) }
        let faces = scriptFaces
        scriptFaces = []
        for value in faces { justFree(h, value) }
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
        for value in scriptFaces { justVisitValue(visit, ctx, value) }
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
        return loading > 0 || faces.contains { $0.status == .loading }
            || scripted().contains { $0.info.status == .loading } ? "loading" : "loaded"
    }

    // MARK: Script-made faces

    fileprivate func scripted() -> [JustCSSFontFace] { scriptFaces.map { justImplOf($0.objPtr, JustCSSFontFace.self) } }

    /// The script-made faces a `font` value names. By family only: the renderer picks among styles when it draws.
    fileprivate func scripted(matching font: String) -> [JustCSSFontFace] {
        let names = font.lowercased()
        return scripted().filter { names.contains($0.info.family.lowercased()) }
    }

    /// Every member (owned): the CSS-connected faces, then the script-made ones.
    func members(_ h: JustHeapPtr) -> [JustValue]? {
        var out: [JustValue] = []
        for info in current(h) {
            let value = face(h, info)
            if value.isException {
                for v in out { justFree(h, v) }
                return nil
            }
            out.append(value)
        }
        return out + scriptFaces.map { justDupped($0) }
    }

    fileprivate func add(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
        let face = justFontFace(o)
        guard face.source != nil else {
            _ = justThrowDOMException(h, "InvalidModificationError")
            return
        }
        guard !scriptFaces.contains(where: { $0.objPtr == o }) else { return }
        scriptFaces.append(justDupped(.obj(o)))
        if face.info.status == .loaded { justDOMPage(h).scriptFontHost?.setActive(face.info.id, true) }
        // A browser loads the face when text first uses it; the renderer does not ask, so load it now.
        else { face.start(h) }
    }

    fileprivate func remove(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
        guard let index = scriptFaces.firstIndex(where: { $0.objPtr == o }) else { return false }
        let value = scriptFaces.remove(at: index)
        justDOMPage(h).scriptFontHost?.setActive(justFontFace(o).info.id, false)
        justFree(h, value)
        return true
    }

    fileprivate func removeAll(_ h: JustHeapPtr) {
        while let last = scriptFaces.last { _ = remove(h, last.objPtr) }
    }

    fileprivate func loaded(_ h: JustHeapPtr, _ face: JustCSSFontFace) {
        if let o = face.obj, scriptFaces.contains(where: { $0.objPtr == o }) {
            justDOMPage(h).scriptFontHost?.setActive(face.info.id, true)
        }
        documentReady(h)
    }

    /// `load(font)` when script-made faces match: the promise settles after the last of them.
    fileprivate func load(_ h: JustHeapPtr, scripted faces: [JustCSSFontFace], css: [JustFontFaceInfo]) -> JustValue {
        if !css.isEmpty { justFree(h, load(h, css)) }
        let promise = justNewPromiseValue(h)
        guard promise.isObj else { return promise }
        let request = UUID()
        pending[request] = justDupped(promise)
        var left = faces.count
        for face in faces {
            face.whenSettled(h) { [weak self, weak face] h in
                left -= 1
                guard let self, left == 0 || face?.info.status == .error, let p = self.pending.removeValue(forKey: request) else { return }
                defer { justFree(h, p) }
                guard face?.info.status != .error else {
                    justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justNewDOMException(h, "NetworkError"))
                    return
                }
                let array = justNewArray(h, capacity: faces.count)
                guard array.isObj else { return }
                for face in faces { if let o = face.obj { _ = justArrayPush(h, array.objPtr, justDupped(.obj(o))) } }
                justPromiseSettleAndTrigger(h, p.objPtr, rejected: false, value: array)
            }
        }
        return promise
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

nonisolated fileprivate final class JustCSSFontFace: JustWrapperImpl {
    weak var owner: JustFontFaceSet?
    var info: JustFontFaceInfo
    /// A script-made face; nil for a CSS-connected one.
    let source: JustScriptFontFace?
    let stretch: String, unicodeRange: String, featureSettings: String
    private var discard: ((String) -> Void)?
    private var settled: [(JustHeapPtr) -> Void] = []
    private var loaded: JustValue = .undefined
    var requested = false

    init(owner: JustFontFaceSet, info: JustFontFaceInfo) {
        self.owner = owner
        self.info = info
        source = nil
        stretch = "normal"; unicodeRange = "U+0-10FFFF"; featureSettings = "normal"
    }
    init(script source: JustScriptFontFace, display: String, featureSettings: String) {
        info = JustFontFaceInfo(id: source.id, family: source.family, style: source.style, weight: source.weight,
                                display: display, status: .unloaded)
        self.source = source
        stretch = source.stretch; unicodeRange = source.unicodeRange
        self.featureSettings = featureSettings
    }
    override func release(_ h: JustHeapPtr) {
        justFree(h, loaded)
        loaded = .undefined
        settled = []
        discard?(info.id)
        discard = nil
    }

    /// Starts loading a script-made face (once).
    func start(_ h: JustHeapPtr) {
        guard let source, info.status == .unloaded else { return }
        let page = justDOMPage(h), realm = h.pointee.realm
        guard let host = page.scriptFontHost else { return finish(h, .error) }
        update(h, info.with(.loading))
        discard = host.discard
        root(h)                       // the host answers later
        host.load(source) { [weak self, weak page] ok in
            guard let self, self.rooted, let page, !page.released, self.obj != nil else { return }
            justInRealm(h, realm) { self.finish(h, ok ? .loaded : .error) }
            self.unroot(h)
        }
    }

    private func finish(_ h: JustHeapPtr, _ status: JustFontFaceStatus) {
        update(h, info.with(status))
        let waiting = settled
        settled = []
        for body in waiting { body(h) }
        justDOMPage(h).activeFontSet?.loaded(h, self)
    }

    func whenSettled(_ h: JustHeapPtr, _ body: @escaping (JustHeapPtr) -> Void) {
        if info.status == .loaded || info.status == .error { return body(h) }
        settled.append(body)
        start(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, loaded) }

    func update(_ h: JustHeapPtr, _ info: JustFontFaceInfo) {
        self.info = info
        if loaded.isObj { finish(h) }
    }

    func refresh(_ h: JustHeapPtr) {
        if source != nil { return }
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
    let descriptor = justToSwiftString(h, font) ?? ""
    guard let faces = set.matching(h, font: descriptor, text: justToSwiftString(h, text) ?? "") else {
        let p = justNewPromiseValue(h)
        if p.isObj { justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justNewDOMException(h, "SyntaxError")) }
        return p
    }
    let scripted = set.scripted(matching: descriptor)
    return scripted.isEmpty ? set.load(h, faces) : set.load(h, scripted: scripted, css: faces)
}

nonisolated func justImpl_FontFaceSet_add(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                          _ face: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFontSet(o).add(h, face)
    return justHasException(h) ? .exception : justDupped(.obj(o))
}
nonisolated func justImpl_FontFaceSet_delete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                             _ face: UnsafeMutablePointer<JustObject>) -> Bool {
    justFontSet(o).remove(h, face)
}
nonisolated func justImpl_FontFaceSet_clear(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    justFontSet(o).removeAll(h)
}

nonisolated func justImpl_FontFaceSet_check(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                           _ font: JustValue, _ text: JustValue) -> Bool {
    let descriptor = justToSwiftString(h, font) ?? ""
    guard let faces = justFontSet(o).matching(h, font: descriptor, text: justToSwiftString(h, text) ?? "") else {
        _ = justThrowDOMException(h, "SyntaxError")
        return false
    }
    return faces.allSatisfy { $0.status == .loaded }
        && justFontSet(o).scripted(matching: descriptor).allSatisfy { $0.info.status == .loaded }
}

nonisolated func justImpl_FontFaceSet_size(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                          _ argv: UnsafeMutableRawPointer, _ argc: Int32) -> JustValue {
    .int(Int32(clamping: justFontSet(o).current(h).count + justFontSet(o).scripted().count))
}

nonisolated func justImpl_FontFaceSet_has(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                         _ argv: UnsafeMutableRawPointer, _ argc: Int32) -> JustValue {
    let wanted = justArg(argv, argc, 0)
    guard let members = justFontSet(o).members(h) else { return .exception }
    defer { for v in members { justFree(h, v) } }
    return .bool(members.contains { $0.bits == wanted.bits })
}

nonisolated private func justFontIterator(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ kind: UInt64) -> JustValue {
    let set = justFontSet(o)
    let list = justNewMapObject(h, proto: justIntrinsicObject(h, .setProto), class: .set)
    guard list.isObj else { return list }
    defer { justFree(h, list) }
    guard let members = set.members(h) else { return .exception }
    for value in members {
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
    guard let members = set.members(h) else { return .exception }
    defer { for v in members { justFree(h, v) } }
    for v in members {
        let result = justCall3(h, cb, thisArg, v, v, .obj(o))
        if result.isException { return result }
        justFree(h, result)
    }
    return .undefined
}

nonisolated private func justFontFace(_ o: UnsafeMutablePointer<JustObject>) -> JustCSSFontFace {
    justImplOf(o, JustCSSFontFace.self)
}

nonisolated private extension JustFontFaceInfo {
    func with(_ status: JustFontFaceStatus) -> JustFontFaceInfo {
        JustFontFaceInfo(id: id, family: family, style: style, weight: weight, display: display, status: status)
    }
}

nonisolated func justImpl_FontFace_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ family: JustValue,
                                               _ source: JustValue, _ descriptors: JustIDLDict_FontFaceDescriptors) -> JustValue {
    let content: JustScriptFontFace.Source
    if justIDLIsBuffer(source, .bufferSource, shared: false, resizable: false) {
        content = .data(justIDLBufferBytes(source).map { [UInt8]($0) } ?? [])
    } else {
        let text = justToString(h, justDupped(source))
        if text.isException { return text }
        defer { justFree(h, text) }
        content = .css(justToSwiftString(h, text) ?? "")
    }
    func text(_ v: JustValue) -> String { justToSwiftString(h, v) ?? "" }
    var name = text(family).trimmingCharacters(in: .whitespacesAndNewlines)
    if name.count > 1, let quote = name.first, quote == "\"" || quote == "'", name.last == quote { name = String(name.dropFirst().dropLast()) }
    let face = JustScriptFontFace(id: "script-" + UUID().uuidString, family: name, style: text(descriptors.style),
                                  weight: text(descriptors.weight), stretch: text(descriptors.stretch),
                                  unicodeRange: text(descriptors.unicodeRange), source: content)
    let impl = JustCSSFontFace(script: face, display: text(descriptors.display), featureSettings: text(descriptors.featureSettings))
    let value = justImplNewWrapper(h, "FontFace", impl, newTarget: newTarget)
    // Font data needs no fetch: it is parsed right away (CSS Font Loading §2.2).
    if !value.isException, case .data = content { impl.start(h) }
    return value
}

nonisolated func justImpl_FontFace_get_stretch(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justFontFace(o).stretch)
}
nonisolated func justImpl_FontFace_get_unicodeRange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justFontFace(o).unicodeRange)
}
nonisolated func justImpl_FontFace_get_featureSettings(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justFontFace(o).featureSettings)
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
    if face.source != nil {
        let promise = face.promise(h)
        face.start(h)
        return promise
    }
    face.refresh(h)
    if let owner = face.owner, face.info.status == .unloaded || face.info.status == .loading {
        return owner.load(h, [face.info], single: face)
    }
    return face.promise(h)
}
