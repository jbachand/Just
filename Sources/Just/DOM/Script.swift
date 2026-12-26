// DOM/Script.swift — DOM-09: the script element contract (HTML §4.12.1.1 "prepare the script element", "execute the
// script element"), `document.currentScript`, and the parser-insertion hooks the embedder's HTML parser calls.
// Logic ported from JeffJS (`JeffJSDOMBridge+Scripts.swift`, `noteParserInsertions` in `+Interaction`) and the
// app's runner (`JSScriptEngine.swift`: buildScriptJobs / executeScriptJobs / nomodule); the data
// structures are Just's own.
//
// MODEL (host tree, DOM-19)
//  * Per element: `JustScriptState` (already started, parser document, force async, preparation-time document,
//    from an external file, result, "steps when ready"), in a side table on the realm's `JustDOMPage`
//    (`JustScriptRegistry`, keyed by node identity, a weak node reference guards reuse). No JS values are held.
//  * Per document: `JustScriptDocState` (currentScript, list of scripts that will execute in order as soon as
//    possible, set of scripts that will execute as soon as possible, list of scripts that will execute when the
//    document has finished parsing, and a pending parsing-blocking script).
//  * Script-made triggers (DOM-19's mutation paths call in; nothing runs unless the embedder enabled scripts with
//    `JustContext.scriptingEnabled = true`):
//    post-connection steps (`justDOMInsert`), children changed steps (`justDOMMutated`: childList on a script,
//    characterData of a script's child), `src` attribute added / `async` attribute set (`justDOMSetAttr`), cloning
//    copies "already started" (`justDOMClone`), fragment parsing marks scripts already started (CoreHost).
//  * Fetching is the host's: `scriptLoader` gets a `JustScriptFetchRequest` and calls back with the source (from any
//    thread; Just posts the result to the runtime thread through `JustRuntime.taskPort`, so an external script never
//    runs inside the call that inserted it). Module scripts and import maps use the realm's HTML module loader
//    (BRG-17).
//  * Events: `load` / `error` at the element are trusted, non-bubbling, non-cancelable (`justFireEvent`), then the
//    host's `onScriptEvent` observer is told. An exception a classic script throws is reported (`justLoopReport`).
//  * Parser hooks (the app's parser, which parses before it runs scripts): `scriptCreatedByParser` (parser document,
//    force async false; fragment parsing: already started), `parserPrepareScript` (the `</script>` end tag; returns
//    whether the parser must wait for the pending parsing-blocking script), `executePendingParsingBlockingScript`,
//    `finishParsing` ("the end": deferred scripts in order, then the host's DOMContentLoaded callback).
//  * Parser insertions (D92, lazy): before a parser-inserted script runs and when parsing finishes, the parser's
//    insertions since the previous boundary are replayed to MutationObserver and `parserInsertionSink`, one per node,
//    then a microtask checkpoint. Without observers or a sink only the boundary node is remembered.

import Foundation

// MARK: - Public types

/// The script's type (HTML "prepare the script element" steps 8-10).
nonisolated enum JustScriptKind: String { case classic, module, importMap = "importmap" }

/// What the host loader returns for a classic script fetch.
public nonisolated enum JustScriptFetchResult: Sendable {
    // Only a loader with the actual fetch origin may opt into exposing rejection details.
    case success(source: String, mutedErrors: Bool = true)
    case failure
}

/// A classic script fetch the host performs ("fetch a classic script").
public nonisolated struct JustScriptFetchRequest {
    public let element: JustHostNode
    /// Absolute URL (parsed against the document URL).
    public let url: String
    public let crossOrigin: String?
    public let integrity: String
    public let referrerPolicy: String
    public let charset: String?
    /// Parser-inserted (the parser waits for it unless async / defer).
    public let parserInserted: Bool
    /// Blocking for the parser (parser-inserted, no async, no defer): fetch with high priority.
    public let parserBlocking: Bool
}

// MARK: - State

nonisolated enum JustScriptResult {
    case pending, failure, consumed
    case classic(String, mutedErrors: Bool)
    case module(JustModuleScript)
    case importMap(String)
}

nonisolated final class JustScriptState {
    /// The element by state key (`JustNodeStateRef`): "already started" and the parser flags stay with the node when
    /// its host object is released and recreated.
    var ref: JustNodeStateRef
    var node: JustHostNode? { ref.node }
    /// Strong while the script waits in a list or for its fetch (it runs even if removed meanwhile).
    var pin: JustHostNode?
    var alreadyStarted = false
    weak var parserDocument: JustHostNode?
    var forceAsync = true
    weak var preparationDocument: JustHostNode?
    var fromExternalFile = false
    var suppliesParserInsertionPoint = false
    var result: JustScriptResult = .pending
    var url = ""
    var baseURL = ""
    var whenReady: ((JustScriptState) -> Void)?
    init(_ n: JustHostNode) { ref = JustNodeStateRef(n) }
    var isReady: Bool { if case .pending = result { return false }; return true }
}

nonisolated final class JustScriptDocState {
    weak var document: JustHostNode?
    var currentScript: JustHostNode?
    var inOrder: [JustScriptState] = []
    var asap: [JustScriptState] = []
    var deferred: [JustScriptState] = []
    var pendingParsingBlocking: JustScriptState?
    var parsingFinished = false
    var afterDeferred: (() -> Void)?
    var activeWriter: JustParserWriteFrame?
    var writers: [JustParserWriteFrame] = []
    var writtenNodes: [JustHostNodeKey: JustParserWrittenNode] = [:]
    // D92 parser insertions
    weak var lastBoundary: JustHostNode?
    var insertionsDone = false
    init(_ d: JustHostNode) { document = d }
}

/// Per-realm script machinery (`JustDOMPage.scripts`), made by the first `JustContext` script API call.
nonisolated final class JustScriptRegistry {
    weak var ctx: JustContext?
    private var taskPort: JustTaskPort?
    var states: [JustHostNodeKey: JustScriptState] = [:]
    var docs: [ObjectIdentifier: JustScriptDocState] = [:]
    var pruneAt = 256
    var scriptingEnabled = false
    var loader: ((JustScriptFetchRequest, @escaping (JustScriptFetchResult) -> Void) -> Void)?
    var onEvent: ((JustHostNode, String) -> Void)?
    var onParsingBlockingReady: ((JustHostNode) -> Void)?
    var parserInsertionSink: ((_ parent: JustHostNode, _ node: JustHostNode, _ previousSibling: JustHostNode?) -> Void)?
    func bind(_ c: JustContext) {
        ctx = c
        if taskPort == nil { taskPort = c.owner.taskPort }
    }

    func state(_ n: JustHostNode, create: Bool) -> JustScriptState? {
        let k = n.justStateKey
        if let s = states[k], s.ref.matches(n) { s.ref.node = n; return s }
        guard create else { return nil }
        if states.count >= pruneAt {
            states = states.filter { $0.value.ref.alive || $0.value.pin != nil }
            pruneAt = max(256, states.count * 2)
        }
        let s = JustScriptState(n)
        states[k] = s
        return s
    }

    func doc(_ d: JustHostNode) -> JustScriptDocState {
        let k = ObjectIdentifier(d)
        if let s = docs[k], s.document === d { return s }
        docs = docs.filter { $0.value.document != nil }
        let s = JustScriptDocState(d)
        docs[k] = s
        return s
    }

    /// Captures the task port on the runtime thread. The returned callback may be invoked from any thread.
    func completion<T>(_ body: @escaping (JustHeapPtr, JustScriptRegistry, T) -> Void) -> (T) -> Void {
        guard let port = taskPort else { return { _ in } }
        return { [weak self] result in
            port.post { [weak self] _ in
                guard let self, let c = self.ctx, !c.owner.isTornDown else { return }
                let previousRealm = c.h.pointee.realm
                justEnterRealm(c.h, c.realm)
                defer { justEnterRealm(c.h, previousRealm) }
                body(c.h, self, result)
            }
        }
    }

    func release() {
        states = [:]; docs = [:]
        loader = nil; onEvent = nil; onParsingBlockingReady = nil; parserInsertionSink = nil
        taskPort = nil; ctx = nil
    }
}

@inline(__always) nonisolated func justScriptRegistryIfAny(_ h: JustHeapPtr) -> JustScriptRegistry? {
    justHostStateIfAny(h.pointee.realm)?.page?.scripts
}

nonisolated func justScriptRegistry(_ h: JustHeapPtr) -> JustScriptRegistry {
    let page = justDOMPage(h)
    if let scripts = page.scripts { return scripts }
    let scripts = JustScriptRegistry()
    page.scripts = scripts
    return scripts
}

// MARK: - Element predicates

/// MIME Sniffing "JavaScript MIME type essence match" strings (JeffJS `javaScriptMIMETypes`).
nonisolated let justScriptJSMIMETypes: Set<String> = [
    "application/ecmascript", "application/javascript", "application/x-ecmascript",
    "application/x-javascript", "text/ecmascript", "text/javascript", "text/javascript1.0",
    "text/javascript1.1", "text/javascript1.2", "text/javascript1.3", "text/javascript1.4",
    "text/javascript1.5", "text/jscript", "text/livescript", "text/x-ecmascript",
    "text/x-javascript",
]

nonisolated func justScriptIsHTMLScript(_ n: JustHostNode) -> Bool {
    n.justKind == .element && n.justLocalName == "script" && justDOMIsHTML(n)
}

nonisolated func justScriptTrimASCII(_ s: String) -> String {
    s.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\u{0C}\r"))
}

/// HTML "prepare" steps 8-10: the script's type, nil when the user agent does not run it.
nonisolated func justScriptKind(of el: JustHostNode) -> JustScriptKind? {
    let typeAttr = justDOMAttr(el, "type"), language = justDOMAttr(el, "language")
    let typeString: String
    if let t = typeAttr, !t.isEmpty {
        typeString = t
    } else if typeAttr == nil, let l = language, !l.isEmpty {
        typeString = "text/" + l
    } else {
        return .classic
    }
    let t = typeString.lowercased()
    if justScriptJSMIMETypes.contains(t) || (typeAttr != nil && justScriptJSMIMETypes.contains(justScriptTrimASCII(t))) {
        return .classic
    }
    if t == "module" { return .module }
    if t == "importmap" { return .importMap }
    return nil
}

/// "Child text content": the Text children's data, concatenated.
nonisolated func justScriptChildText(_ el: JustHostNode) -> String {
    var s = "", c = el.justFirstChild
    while let n = c {
        if n.justKind == .text || n.justKind == .cdataSection { s += n.justData }
        c = n.justNextSibling
    }
    return s
}

@inline(__always) nonisolated func justScriptConnected(_ n: JustHostNode) -> Bool {
    justDOMRoot(n, composed: true).justKind == .document
}

/// Whether prepare would set "already started" (steps 1-10 without the connectedness check; JeffJS scriptWouldStart).
nonisolated func justScriptWouldStart(_ reg: JustScriptRegistry?, _ el: JustHostNode) -> Bool {
    guard justScriptIsHTMLScript(el) else { return false }
    if let s = reg?.state(el, create: false), s.alreadyStarted { return false }
    if justDOMAttr(el, "src") == nil && justScriptChildText(el).isEmpty { return false }
    return justScriptKind(of: el) != nil
}

/// Script elements among `nodes` and their descendants, tree order, not already started; template contents skipped.
nonisolated func justScriptElements(_ reg: JustScriptRegistry, in nodes: [JustHostNode]) -> [JustHostNode] {
    var out: [JustHostNode] = []
    var stack = Array(nodes.reversed())
    while let n = stack.popLast() {
        guard n.justKind == .element || n.justKind == .documentFragment else { continue }
        if n.justKind == .element && justDOMIsHTML(n) {
            let name = n.justLocalName
            if name == "script" {
                if !(reg.state(n, create: false)?.alreadyStarted ?? false) { out.append(n) }
            } else if name == "template" { continue }
        }
        var kids: [JustHostNode] = []
        var c = n.justFirstChild
        while let k = c { kids.append(k); c = k.justNextSibling }
        stack.append(contentsOf: kids.reversed())
    }
    return out
}

/// Marks every script in `nodes`' subtrees already started (fragment parsing, DOMParser, a host-parsed document).
nonisolated func justScriptMarkAlreadyStarted(_ h: JustHeapPtr, in nodes: [JustHostNode], onlyIfWouldStart: Bool) {
    var stack = Array(nodes.reversed())
    while let n = stack.popLast() {
        if justScriptIsHTMLScript(n), !onlyIfWouldStart || justScriptWouldStart(justScriptRegistryIfAny(h), n) {
            justScriptRegistry(h).state(n, create: true)!.alreadyStarted = true
        }
        stack.append(contentsOf: justDOMChildren(n).reversed())
    }
}

// MARK: - DOM-19 mutation hooks (called only when a registry exists)

/// DOM "insert" post-connection steps for the inserted `nodes` (after the whole insertion, tree order, static list).
nonisolated func justScriptPostConnection(_ h: JustHeapPtr, _ reg: JustScriptRegistry, _ nodes: [JustHostNode]) {
    guard reg.scriptingEnabled else { return }
    guard let first = nodes.first, justScriptConnected(first) else { return }
    for s in justScriptElements(reg, in: nodes) where justScriptConnected(s) {
        if reg.state(s, create: false)?.parserDocument != nil { continue }
        justScriptPrepare(h, reg, s)
    }
}

/// Children changed steps (childList on a script, characterData of a script's child).
nonisolated func justScriptOnMutation(_ h: JustHeapPtr, _ reg: JustScriptRegistry, _ kind: JustDOMMutation.Kind, _ target: JustHostNode) {
    guard reg.scriptingEnabled else { return }
    let el: JustHostNode
    switch kind {
    case .childList: el = target
    case .characterData: guard let p = target.justParent else { return }; el = p
    case .attributes, .shadowRoot: return
    }
    guard justScriptIsHTMLScript(el), justScriptConnected(el) else { return }
    if reg.state(el, create: false)?.parserDocument != nil { return }
    justScriptPrepare(h, reg, el)
}

/// Before `a` is set on `el`: the `async` attribute resets force async; returns true when a `src` attribute is being
/// added where there was none (the caller then calls `justScriptSrcAdded` after the change).
nonisolated func justScriptAttrWillSet(_ h: JustHeapPtr, _ el: JustHostNode, _ a: JustHostAttribute) -> Bool {
    guard a.namespaceURI == nil, a.localName == "async" || a.localName == "src",
          justScriptIsHTMLScript(el) else { return false }
    if a.localName == "async" { justScriptRegistry(h).state(el, create: true)!.forceAsync = false }
    return a.localName == "src" && justScriptRegistryIfAny(h)?.scriptingEnabled == true && justDOMAttr(el, "src") == nil
}

nonisolated func justScriptSrcAdded(_ h: JustHeapPtr, _ el: JustHostNode) {
    guard let reg = justScriptRegistryIfAny(h), justScriptConnected(el) else { return }
    if reg.state(el, create: false)?.parserDocument != nil { return }
    justScriptPrepare(h, reg, el)
}

/// Cloning steps: the copy's "already started" is the source's.
nonisolated func justScriptCloned(_ h: JustHeapPtr, from n: JustHostNode, to c: JustHostNode) {
    guard let reg = justScriptRegistryIfAny(h), let s = reg.state(n, create: false), s.alreadyStarted,
          justScriptIsHTMLScript(n) else { return }
    reg.state(c, create: true)!.alreadyStarted = true
}

/// Fragment parsing created `nodes`: their scripts never run (HTML §13.4).
// MARK: - HTMLScriptElement async state

/// `script.async` getter: force async, or the content attribute.
nonisolated func justScriptAsyncGet(_ h: JustHeapPtr, _ el: JustHostNode) -> Bool {
    let forced = justScriptRegistryIfAny(h)?.state(el, create: false)?.forceAsync ?? true
    return forced || justDOMAttr(el, "async") != nil
}

/// `script.async` setter: force async false, then the content attribute.
nonisolated func justScriptAsyncSet(_ h: JustHeapPtr, _ el: JustHostNode, _ v: Bool) {
    justScriptRegistry(h).state(el, create: true)!.forceAsync = false
    if v {
        justDOMSetAttr(h, el, JustHostAttribute("async", ""))
    } else if let a = el.justAttributes.first(where: { $0.namespaceURI == nil && $0.localName == "async" }) {
        justDOMRemoveAttr(h, el, a)
    }
}

// MARK: - Prepare (HTML §4.12.1.1)

nonisolated func justScriptPrepare(_ h: JustHeapPtr, _ reg: JustScriptRegistry, _ el: JustHostNode) {
    guard justScriptIsHTMLScript(el) else { return }
    let st = reg.state(el, create: true)!
    // 1. already started
    if st.alreadyStarted { return }
    // 2-4. parser document; force async
    let parserDocument = st.parserDocument
    st.parserDocument = nil
    let hasAsync = justDOMAttr(el, "async") != nil
    if parserDocument != nil && !hasAsync { st.forceAsync = true }
    // 5-6. source text
    let srcAttr = justDOMAttr(el, "src")
    let source = srcAttr == nil ? justScriptChildText(el) : ""
    if srcAttr == nil && source.isEmpty { return }
    // 7. connected
    if !justScriptConnected(el) { return }
    // 8-10. type
    guard let kind = justScriptKind(of: el) else { return }
    // 11. parser-inserted again
    if let pd = parserDocument { st.parserDocument = pd; st.forceAsync = false }
    // 12. already started
    st.alreadyStarted = true
    // 13-14. preparation-time document
    let doc = justDOMDocumentOf(el)
    st.preparationDocument = doc
    if let pd = parserDocument, pd !== doc { return }
    guard let document = doc, justDOMPage(h).document === document else { return }
    // 15. scripting disabled
    if !reg.scriptingEnabled { return }
    // 16. nomodule on a classic script (a UA that supports modules; the app's fix for Next.js polyfill bundles)
    if kind == .classic && justDOMAttr(el, "nomodule") != nil { return }
    // 18. event / for (legacy `for="window" event="onload"`)
    if kind == .classic, let ev = justDOMAttr(el, "event"), let f = justDOMAttr(el, "for") {
        if justScriptTrimASCII(f).lowercased() != "window" { return }
        let e = justScriptTrimASCII(ev).lowercased()
        if e != "onload" && e != "onload()" { return }
    }
    let parserInserted = parserDocument != nil
    st.result = .pending
    let ds = reg.doc(document)
    let base = document.justBaseURL
    st.baseURL = base
    // 31. external
    if let raw = srcAttr {
        if kind == .importMap || raw.isEmpty {
            st.pin = el
            justScriptQueueEvent(reg, st, "error")
            return
        }
        st.fromExternalFile = true
        guard let url = WHATWGURL.parse(raw, base: base)?.href else {
            st.pin = el
            justScriptQueueEvent(reg, st, "error")
            return
        }
        st.url = url
        st.pin = el
        let blocking = kind == .classic && parserInserted && !hasAsync && justDOMAttr(el, "defer") == nil
        if kind == .classic {
            let completion: (JustScriptFetchResult) -> Void = reg.completion { [weak st] _, _, result in
                guard let st, !st.isReady else { return }
                if case .success(let source, let mutedErrors) = result {
                    st.result = .classic(source, mutedErrors: mutedErrors)
                } else {
                    st.result = .failure
                }
                justScriptMarkReady(st)
            }
            if let load = reg.loader {
                let req = JustScriptFetchRequest(element: el, url: url, crossOrigin: justDOMAttr(el, "crossorigin"),
                                                 integrity: justDOMAttr(el, "integrity") ?? "",
                                                 referrerPolicy: justDOMAttr(el, "referrerpolicy") ?? "",
                                                 charset: justDOMAttr(el, "charset"),
                                                 parserInserted: parserInserted, parserBlocking: blocking)
                load(req, completion)
            } else {
                completion(.failure)
            }
        } else {
            justScriptFetchModule(reg, st, el, url: url, source: source)
        }
    } else {
        // 32. inline
        switch kind {
        case .classic: st.result = .classic(source, mutedErrors: false)
        case .importMap: st.result = .importMap(source)
        case .module:
            st.pin = el
            justScriptFetchModule(reg, st, el, url: nil, source: source)
        }
    }
    // 33. scheduling
    let external = srcAttr != nil
    let hasDefer = justDOMAttr(el, "defer") != nil
    st.suppliesParserInsertionPoint = parserInserted && kind == .classic && (!external || (!hasAsync && !hasDefer))
    if parserInserted && !hasAsync && ((kind == .classic && external && hasDefer) || kind == .module) {
        ds.deferred.append(st)
        st.whenReady = { [weak reg, weak ds] _ in
            if let reg, let ds, let ctx = reg.ctx { justScriptProcessDeferred(ctx.h, reg, ds) }
        }
    } else if kind == .classic && external && parserInserted && !hasAsync {
        ds.pendingParsingBlocking = st
        st.whenReady = { [weak reg] s in if let n = s.pin { reg?.onParsingBlockingReady?(n) } }
    } else if ((kind == .classic && external) || kind == .module) && !hasAsync && !st.forceAsync {
        ds.inOrder.append(st)
        st.whenReady = { [weak reg, weak ds] _ in
            if let reg, let ds, let ctx = reg.ctx { justScriptProcessInOrder(ctx.h, reg, ds) }
        }
    } else if (kind == .classic && external) || kind == .module {
        ds.asap.append(st)
        st.whenReady = { [weak reg, weak ds] s in
            guard let reg, let ds, let ctx = reg.ctx else { return }
            if let i = ds.asap.firstIndex(where: { $0 === s }) { ds.asap.remove(at: i) }
            justScriptExecute(ctx.h, reg, s)
        }
    } else {
        // inline classic / import map: immediately, even if other scripts are already executing
        st.pin = el
        justScriptExecute(h, reg, st)
    }
}

nonisolated func justScriptFetchModule(_ reg: JustScriptRegistry, _ st: JustScriptState, _ node: JustHostNode,
                                      url: String?, source: String) {
    guard let ctx = reg.ctx else { return }
    let credentials = justDOMAttr(node, "crossorigin")?.lowercased() == "use-credentials" ? "include" : "same-origin"
    let options = JustModuleScriptOptions(credentials: credentials, integrity: justDOMAttr(node, "integrity") ?? "")
    let completion: (JustModuleScript) -> Void = reg.completion { [weak st] _, _, script in
        guard let st, !st.isReady else { return }
        st.result = script.isNull ? .failure : .module(script)
        justScriptMarkReady(st)
    }
    if let url {
        justFetchModuleScript(ctx, url: url, baseURL: st.baseURL, options: options, completion: completion)
    } else {
        justFetchModuleScript(ctx, source: source, baseURL: st.baseURL, options: options, completion: completion)
    }
}

/// "Mark as ready": the result is in; run the steps when ready.
nonisolated func justScriptMarkReady(_ st: JustScriptState) {
    let f = st.whenReady
    st.whenReady = nil
    f?(st)
}

nonisolated func justScriptProcessInOrder(_ h: JustHeapPtr, _ reg: JustScriptRegistry, _ ds: JustScriptDocState) {
    while let first = ds.inOrder.first, first.isReady {
        ds.inOrder.removeFirst()
        justScriptExecute(h, reg, first)
    }
}

/// "The end" step 3: deferred scripts in order once parsing finished and no parsing-blocking script is pending; then
/// the host's continuation (DOMContentLoaded).
nonisolated func justScriptProcessDeferred(_ h: JustHeapPtr, _ reg: JustScriptRegistry, _ ds: JustScriptDocState) {
    guard ds.parsingFinished, ds.pendingParsingBlocking == nil else { return }
    while let first = ds.deferred.first, first.isReady {
        ds.deferred.removeFirst()
        justScriptExecute(h, reg, first)
    }
    if ds.deferred.isEmpty, let k = ds.afterDeferred {
        ds.afterDeferred = nil
        k()
    }
}

/// Fires `error` at the element in a later task ("queue an element task").
nonisolated func justScriptQueueEvent(_ reg: JustScriptRegistry, _ st: JustScriptState, _ type: String) {
    let fire: (String) -> Void = reg.completion { [weak st] h, reg, type in
        guard let st, st.preparationDocument != nil else { return }
        if let n = st.pin ?? st.node { justScriptFireEvent(h, reg, n, type) }
        st.pin = nil
    }
    fire(type)
}

nonisolated func justScriptFireEvent(_ h: JustHeapPtr, _ reg: JustScriptRegistry, _ el: JustHostNode, _ type: String) {
    if justIDLCache(h) != nil {
        let w = justDOMWrap(h, el)
        if w.isObj { justFireEvent(h, at: w, type) }
        justFree(h, w)
        justLoopReport(h)
    }
    reg.onEvent?(el, type)
}

// MARK: - Execute (HTML "execute the script element")

nonisolated func justScriptExecute(_ h: JustHeapPtr, _ reg: JustScriptRegistry, _ st: JustScriptState) {
    guard let el = st.pin ?? st.node else { return }
    st.pin = nil
    let result = st.result
    st.result = .consumed
    // 1-2. preparation-time document
    guard let document = justDOMDocumentOf(el), st.preparationDocument === document else { return }
    // 4. no result
    if case .failure = result { justScriptFireEvent(h, reg, el, "error"); return }
    let ds = reg.doc(document)
    switch result {
    case .classic(let source, let mutedErrors):
        let old = ds.currentScript
        ds.currentScript = justDOMRoot(el).justShadowHost == nil ? el : nil
        let previousWriter = ds.activeWriter
        let writer: JustParserWriteFrame?
        if st.suppliesParserInsertionPoint, !ds.parsingFinished, let parent = el.justParent {
            let frame = JustParserWriteFrame(parent: parent, reference: el.justNextSibling)
            ds.activeWriter = frame
            ds.writers.insert(frame, at: 0)
            writer = frame
        } else {
            writer = nil
        }
        justScriptRunClassic(h, reg, source, filename: st.fromExternalFile ? st.url : document.justURL,
                             mutedErrors: mutedErrors)
        ds.activeWriter = previousWriter
        if let writer, !writer.hasPendingInsertions { ds.writers.removeAll { $0 === writer } }
        ds.currentScript = old
    case .module(let m):
        let old = ds.currentScript
        ds.currentScript = nil
        if let ctx = reg.ctx { justRunModuleScript(ctx, m) }
        ds.currentScript = old
    case .importMap(let s):
        _ = reg.ctx?.registerImportMap(s, baseURL: st.baseURL)
    case .pending, .consumed, .failure: return
    }
    if st.fromExternalFile { justScriptFireEvent(h, reg, el, "load") }
}

/// "Run a classic script": evaluate, report an exception, clean up after running script (a microtask checkpoint
/// when no script is on the stack).
nonisolated func justScriptRunClassic(_ h: JustHeapPtr, _ reg: JustScriptRegistry, _ source: String,
                                       filename: String, mutedErrors: Bool) {
    guard let ctx = reg.ctx else { return }
    let v = ctx.owner.scriptCodeCache.map {
        justScriptEvalCached(ctx, $0, source, filename: filename, mutedErrors: mutedErrors)   // API/ScriptCodeCache.swift
    } ?? ctx.eval(source: source, filename: filename, mutedErrors: mutedErrors)
    if v.isException { justLoopReport(h) } else { justFree(h, v) }
    if ctx.isIdle { _ = ctx.drainMicrotasks() }
}

// MARK: - Parser insertions (D92, lazy)

/// Reports the parser's insertions after the previous boundary through `boundary`'s subtree (through the end of the
/// document when nil) to the sink, one per node (target = parent, previous sibling as now, next = null).
nonisolated func justScriptNoteParserInsertions(_ h: JustHeapPtr, _ reg: JustScriptRegistry, _ ds: JustScriptDocState,
                                                upTo boundary: JustHostNode?) {
    if ds.insertionsDone { return }
    let previous = ds.lastBoundary
    if let b = boundary { ds.lastBoundary = b } else { ds.insertionsDone = true }
    let sink = reg.parserInsertionSink
    let observations = justHostMutationsIfAny(h)
    let reports = sink != nil || observations?.hasRegistrations == true
    let upgrades = justCustomParserUpgradesWanted(h)   // parser-created custom elements (CustomElements.swift)
    guard reports || upgrades, let document = ds.document else { return }
    if let b = boundary, !justScriptConnected(b) { return }
    // Start: after `previous`'s subtree; at `boundary` when `previous` left the document; else the first child.
    var start: JustHostNode?
    if let p = previous {
        start = justScriptConnected(p) ? justScriptNextSkippingSubtree(p, root: document) : boundary
    } else {
        start = document.justFirstChild
    }
    let stop: JustHostNode? = boundary.flatMap { justScriptNextSkippingSubtree($0, root: document) }
    var n = start
    var emitted = false
    var created: [JustHostNode] = []
    while let cur = n, cur !== stop {
        if upgrades, cur.justKind == .element { created.append(cur) }
        if reports {
            let alreadyReported = ds.writtenNodes.removeValue(forKey: cur.justStateKey)?.ref.matches(cur) == true
            if !alreadyReported, let parent = cur.justParent {
                let previous = cur.justPreviousSibling
                observations?.queue(h, .childList, target: parent, added: [cur], previous: previous)
                sink?(parent, cur, previous)
                emitted = true
            }
        }
        n = justScriptNextInTree(cur, root: document)
    }
    if !created.isEmpty {
        justCustomParserCreated(h, created)
        emitted = true
    }
    if emitted, let ctx = reg.ctx, ctx.isIdle { _ = ctx.drainMicrotasks() }
}

nonisolated func justScriptNextInTree(_ n: JustHostNode, root: JustHostNode) -> JustHostNode? {
    if let f = n.justFirstChild { return f }
    return justScriptNextSkippingSubtree(n, root: root)
}

nonisolated func justScriptNextSkippingSubtree(_ n: JustHostNode, root: JustHostNode) -> JustHostNode? {
    var up: JustHostNode? = n
    while let u = up, u !== root {
        if let s = u.justNextSibling { return s }
        up = u.justParent
    }
    return nil
}

// MARK: - Bindings

nonisolated func justImpl_Document_get_currentScript(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let reg = justScriptRegistryIfAny(h), let d = justDOMNodeOf(p0),
          let ds = reg.docs[ObjectIdentifier(d)], ds.document === d else { return .null }
    return justDOMWrapOrNull(h, ds.currentScript)
}

nonisolated func justImpl_HTMLScriptElement_get_text(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justScriptChildText(justDOMN(o)))
}

nonisolated func justImpl_HTMLScriptElement_set_text(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justDOMSetTextContent(h, justDOMN(o), justDOMStr(h, value))
}

nonisolated func justImpl_HTMLScriptElement_get_innerText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMInnerText(justDOMN(o), justDOMStyle(h)))
}

nonisolated func justImpl_HTMLScriptElement_set_innerText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justDOMSetInnerText(h, justDOMN(o), justDOMStr(h, value))
}

nonisolated func justImpl_HTMLScriptElement_get_textContent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_Node_get_textContent(h, o)
}

nonisolated func justImpl_HTMLScriptElement_set_textContent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justImpl_Node_set_textContent(h, o, value)
}

nonisolated func justImpl_HTMLScriptElement_get_async(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justScriptAsyncGet(h, justDOMN(o))
}

nonisolated func justImpl_HTMLScriptElement_set_async(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: Bool) {
    justScriptAsyncSet(h, justDOMN(o), value)
}

nonisolated func justImpl_HTMLScriptElement_get_src(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let node = justDOMN(o)
    guard let value = justDOMAttr(node, "src") else { return justNewString(h, "") }
    let resolved = WHATWGURL.parse(value, base: justDOMDocumentOf(node)?.justBaseURL)?.href
    return justNewString(h, resolved ?? value)
}

nonisolated func justImpl_HTMLScriptElement_set_src(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justDOMSetAttrQName(h, justDOMN(o), "src", justDOMStr(h, value))
}

nonisolated func justImpl_HTMLScriptElement_static_supports(_ h: JustHeapPtr, _ type: JustValue) -> Bool {
    JustScriptKind(rawValue: justDOMStr(h, type)) != nil
}

// MARK: - Embedding API

nonisolated extension JustContext {
    var scriptRegistry: JustScriptRegistry {
        withRealm {
            let registry = justScriptRegistry(h)
            registry.bind(self)
            return registry
        }
    }

    /// Turns the script element machinery on (scripts inserted by script run, parser hooks work) and sets the
    /// document's scripting flag. Off by default: a realm with no runner never prepares scripts.
    public var scriptingEnabled: Bool {
        get { justHostStateIfAny(realm)?.page?.scripts?.scriptingEnabled ?? false }
        set { scriptRegistry.scriptingEnabled = newValue }
    }

    /// Fetches classic scripts. Call the completion once, from any thread. Without a loader an external classic
    /// script fails (`error` event).
    public var scriptLoader: ((JustScriptFetchRequest, @escaping (JustScriptFetchResult) -> Void) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.scripts?.loader }
        set { scriptRegistry.loader = newValue }
    }

    /// Told after `load` / `error` was dispatched at a script element.
    public var onScriptEvent: ((JustHostNode, String) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.scripts?.onEvent }
        set { scriptRegistry.onEvent = newValue }
    }

    /// The pending parsing-blocking script became ready: call `executePendingParsingBlockingScript()` and resume.
    public var onParsingBlockingScriptReady: ((JustHostNode) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.scripts?.onParsingBlockingReady }
        set { scriptRegistry.onParsingBlockingReady = newValue }
    }

    /// Receives the parser's insertions (D92) before each parser-inserted script runs and when parsing finishes:
    /// (parent, node, previousSibling). Native MutationObserver registrations receive these insertions as well.
    public var parserInsertionSink: ((JustHostNode, JustHostNode, JustHostNode?) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.scripts?.parserInsertionSink }
        set { scriptRegistry.parserInsertionSink = newValue }
    }

    /// `document.currentScript` of `document`.
    public func currentScript(of document: JustHostNode) -> JustHostNode? {
        guard let reg = justHostStateIfAny(realm)?.page?.scripts, let ds = reg.docs[ObjectIdentifier(document)],
              ds.document === document else { return nil }
        return ds.currentScript
    }

    /// The HTML parser created `script` (tree builder: parser document, force async false). Fragment parsing
    /// (innerHTML-like host paths): its scripts never run.
    public func scriptCreatedByParser(_ script: JustHostNode, fragmentParsing: Bool = false) {
        let reg = scriptRegistry
        guard justScriptIsHTMLScript(script) else { return }
        let st = reg.state(script, create: true)!
        if fragmentParsing { st.alreadyStarted = true; return }
        st.parserDocument = justDOMDocumentOf(script)
        st.forceAsync = false
    }

    /// The parser popped `</script>`: replays the parser's insertions so far, prepares the script. Returns true when
    /// the parser must stop until the pending parsing-blocking script ran (`onParsingBlockingScriptReady`, then
    /// `executePendingParsingBlockingScript()`).
    @discardableResult
    public func parserPrepareScript(_ script: JustHostNode) -> Bool {
        withRealm {
            let reg = scriptRegistry
            guard let d = justDOMDocumentOf(script) else { return false }
            let ds = reg.doc(d)
            if justScriptIsHTMLScript(script), reg.state(script, create: false)?.parserDocument != nil {
                justScriptNoteParserInsertions(h, reg, ds, upTo: script)
            }
            justScriptPrepare(h, reg, script)
            return ds.pendingParsingBlocking != nil
        }
    }

    /// Runs the pending parsing-blocking script of `document` if it is ready. Returns true when the parser may go
    /// on (nothing pending any more).
    @discardableResult
    public func executePendingParsingBlockingScript(in document: JustHostNode) -> Bool {
        withRealm {
            let reg = scriptRegistry
            let ds = reg.doc(document)
            if let st = ds.pendingParsingBlocking {
                guard st.isReady else { return false }
                ds.pendingParsingBlocking = nil
                st.whenReady = nil
                justScriptExecute(h, reg, st)
            }
            justResumeWrittenMarkup(h, reg, ds)
            if ds.parsingFinished { justScriptProcessDeferred(h, reg, ds) }
            return ds.pendingParsingBlocking == nil
        }
    }

    /// HTML "the end": the parser finished. Reports the rest of the parser's insertions, runs the deferred scripts
    /// in order as they become ready, then calls `afterDeferredScripts` (the host fires DOMContentLoaded there).
    public func finishParsing(_ document: JustHostNode, afterDeferredScripts: @escaping () -> Void) {
        withRealm {
            let reg = scriptRegistry
            let ds = reg.doc(document)
            justScriptNoteParserInsertions(h, reg, ds, upTo: nil)
            ds.writtenNodes.removeAll()
            ds.parsingFinished = true
            ds.afterDeferred = afterDeferredScripts
            justScriptProcessDeferred(h, reg, ds)
        }
    }

    /// Scripts of `document` still waiting to run (the in-order list, the as-soon-as-possible set, the deferred
    /// list, the parsing-blocking script): while non-zero they delay the load event.
    public func pendingScriptCount(in document: JustHostNode) -> Int {
        guard let reg = justHostStateIfAny(realm)?.page?.scripts, let ds = reg.docs[ObjectIdentifier(document)],
              ds.document === document else { return 0 }
        return ds.inOrder.count + ds.asap.count + ds.deferred.count + (ds.pendingParsingBlocking == nil ? 0 : 1)
    }

    /// Marks the scripts in `nodes`' subtrees already started (a document the host parsed and ran itself, DOMParser
    /// output). `onlyIfWouldStart`: only those the parser's prepare would have started (an empty or non-JS script
    /// stays startable).
    public func markScriptsAlreadyStarted(in nodes: [JustHostNode], onlyIfWouldStart: Bool = false) {
        withRealm {
            _ = scriptRegistry
            justScriptMarkAlreadyStarted(h, in: nodes, onlyIfWouldStart: onlyIfWouldStart)
        }
    }

    /// The element's "already started" flag.
    public func scriptAlreadyStarted(_ script: JustHostNode) -> Bool {
        justHostStateIfAny(realm)?.page?.scripts?.state(script, create: false)?.alreadyStarted ?? false
    }
}
