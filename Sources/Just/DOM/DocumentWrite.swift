// Parser-time dynamic markup insertion over the embedder's already-parsed tree.

nonisolated final class JustParserWrittenNode {
    /// By state key: the written node is recognised at the parser's next boundary through any host object.
    let ref: JustNodeStateRef
    init(_ node: JustHostNode) { ref = JustNodeStateRef(node) }
}

nonisolated struct JustParserWriteInsertion {
    let node: JustHostNode
    let parent: JustHostNode
    let reference: JustHostNode?
}

/// A script's insertion point stays before its original next sibling across writes.
nonisolated final class JustParserWriteFrame {
    let parent: JustHostNode
    let reference: JustHostNode?
    var insertions: [JustParserWriteInsertion] = []
    var next = 0
    var hasPendingInsertions: Bool { next < insertions.count }

    init(parent: JustHostNode, reference: JustHostNode?) {
        self.parent = parent
        self.reference = reference
    }

    func append(_ nodes: [JustHostNode]) {
        // Split the parsed fragment into tree order so a written script cannot observe markup
        // after it before the parser reaches that markup. Script text and template contents
        // stay attached to their original elements.
        var stack = nodes.reversed().map { JustParserWriteInsertion(node: $0, parent: parent, reference: reference) }
        while let insertion = stack.popLast() {
            insertions.append(insertion)
            let node = insertion.node
            if justScriptIsHTMLScript(node) || (justDOMIsHTML(node) && node.justLocalName == "template") { continue }
            let children = justDOMChildren(node)
            for child in children { node.justRemoveChild(child) }
            stack.append(contentsOf: children.reversed().map {
                JustParserWriteInsertion(node: $0, parent: node, reference: nil)
            })
        }
    }
}

nonisolated private func justRunWrittenMarkup(_ h: JustHeapPtr, _ registry: JustScriptRegistry,
                                            _ state: JustScriptDocState, _ frame: JustParserWriteFrame) {
    while state.pendingParsingBlocking == nil && frame.hasPendingInsertions {
        let insertion = frame.insertions[frame.next]
        frame.next += 1
        let node = insertion.node
        let isScript = justScriptIsHTMLScript(node)
        if isScript, let script = registry.state(node, create: true), let document = state.document {
            script.parserDocument = document
            script.forceAsync = false
        }
        state.writtenNodes[node.justStateKey] = JustParserWrittenNode(node)
        let reference = insertion.reference?.justParent === insertion.parent ? insertion.reference : nil
        justDOMInsert(h, node, into: insertion.parent, before: reference)
        registry.parserInsertionSink?(insertion.parent, node, node.justPreviousSibling)
        if isScript { justScriptPrepare(h, registry, node) }
    }
    if !frame.hasPendingInsertions {
        frame.insertions.removeAll(keepingCapacity: true)
        frame.next = 0
    }
}

nonisolated func justResumeWrittenMarkup(_ h: JustHeapPtr, _ registry: JustScriptRegistry, _ state: JustScriptDocState) {
    while state.pendingParsingBlocking == nil, let frame = state.writers.first {
        justRunWrittenMarkup(h, registry, state, frame)
        if !frame.hasPendingInsertions { state.writers.removeAll { $0 === frame } }
    }
}

nonisolated private func justDocumentWrite(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                          _ args: JustValueList, newline: Bool) {
    let document = justDOMN(object)
    guard document.justContentType == "text/html" else {
        _ = justThrowDOMException(h, "InvalidStateError", "Dynamic markup insertion is unavailable in XML documents.")
        return
    }
    if let (context, host) = justDocumentStreamTarget(h, document) {
        let state = justHostStateIfAny(context.realm)?.page?.scripts?.docs[ObjectIdentifier(document)]
        let source = justDocumentWriteText(h, args, newline: newline)
        if source.isEmpty || host.writeDocumentStream(source, document: document, in: context,
                                                       atInsertionPoint: state?.activeWriter != nil) { return }
        if state?.activeWriter == nil {
            let opened = justOpenDocumentStream(h, object, document: document, context: context, host: host)
            if !opened.isException {
                justFree(h, opened)
                _ = host.writeDocumentStream(source, document: document, in: context, atInsertionPoint: false)
            }
            return
        }
    }
    // The parser's existing fragment/write path remains available to ordinary page scripts.
    guard let registry = justScriptRegistryIfAny(h), registry.scriptingEnabled,
          let state = registry.docs[ObjectIdentifier(document)], state.document === document,
          !state.parsingFinished, let frame = state.activeWriter else { return }
    let source = justDocumentWriteText(h, args, newline: newline)
    guard !source.isEmpty, let nodes = justDOMParseFragment(h, source, context: frame.parent, scriptsInert: false) else { return }
    frame.append(nodes)
    justRunWrittenMarkup(h, registry, state, frame)
}

nonisolated private func justDocumentWriteText(_ h: JustHeapPtr, _ args: JustValueList, newline: Bool) -> String {
    var source = ""
    for index in 0..<args.count { source += justDOMStr(h, args.ptr.unsafelyUnwrapped[index]) }
    if newline { source += "\n" }
    return source
}

nonisolated private func justDocumentStreamTarget(_ h: JustHeapPtr, _ document: JustHostNode)
    -> (JustContext, any JustFrameHost)? {
    guard let realm = justDOMEventRealm(h, for: document), justActiveFrameEmbedding(h, realm.pointee.global) != nil,
          let state = justHostStateIfAny(realm), let context = state.window?.context,
          let host = state.page?.frameHost else { return nil }
    return (context, host)
}

nonisolated private func justOpenDocumentStream(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                document: JustHostNode, context: JustContext,
                                                host: any JustFrameHost) -> JustValue {
    guard let page = justHostStateIfAny(context.realm)?.page else { return justThrowDOMException(h, "InvalidStateError") }
    let scripts = page.scripts?.docs[ObjectIdentifier(document)]
    if scripts?.activeWriter != nil { return justDupped(.obj(object)) }

    let caller = h.pointee.vmFP.flatMap { top -> UInt8? in
        guard top > h.pointee.frames else { return nil }
        let frame = (top - 1).pointee
        if let fn = frame.fn { return fn.pointee.realm }
        if justDOMIsWindow(h, frame.thisV) { return frame.thisV.objPtr.pointee.realm }
        return nil
    }
    let entryRealm = caller.flatMap { h.pointee.realms[Int($0)] } ?? h.pointee.realm
    let entryDocument = justHostStateIfAny(entryRealm)?.page?.document
    let entryURL = entryDocument?.justURL ?? document.justURL
    guard host.beginDocumentStream(document, in: context, entryURL: entryURL) else {
        return justThrowDOMException(h, "InvalidStateError", "The frame no longer has this active document.")
    }

    let previous = h.pointee.realm
    justEnterRealm(h, context.realm)
    defer { justEnterRealm(h, previous) }
    page.windowEvents?.removeAllListeners(h)
    page.windowHandlerBody = nil
    var stack = [document]
    while let node = stack.popLast() {
        let key = ObjectIdentifier(node)
        let wrapper = page.wrappers[key].map { justDupped(JustValue(bits: $0)) } ?? justDOMWrapperInOtherRealm(h, key)
        if let wrapper {
            justEventTargetImpl(h, wrapper.objPtr)?.removeAllListeners(h)
            justFree(h, wrapper)
        }
        stack.append(contentsOf: justDOMChildren(node))
        if let shadow = node.justAttachedShadowRoot { stack.append(shadow) }
    }
    if let registry = page.scripts {
        for script in registry.states.values where script.preparationDocument === document {
            script.preparationDocument = nil
            script.result = .consumed
            script.pin = nil
            script.whenReady = nil
        }
        registry.docs.removeValue(forKey: ObjectIdentifier(document))
    }
    page.documentReadyState = .loading
    justDOMReplaceAll(h, nil, in: document)
    return justDupped(.obj(object))
}

nonisolated func justImpl_Document_open_0(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                       _ unused1: JustValue, _ unused2: JustValue) -> JustValue {
    let document = justDOMN(object)
    guard document.justContentType == "text/html" else { return justThrowDOMException(h, "InvalidStateError") }
    guard let (context, host) = justDocumentStreamTarget(h, document) else {
        return justThrowDOMException(h, "NotSupportedError", "Opening the input stream requires an active same-origin frame.")
    }
    return justOpenDocumentStream(h, object, document: document, context: context, host: host)
}

nonisolated func justImpl_Document_open_1(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                         _ url: JustValue, _ name: JustValue, _ features: JustValue) -> JustValue {
    justThrowDOMException(h, "NotSupportedError", "This document cannot open a new browsing context.")
}

nonisolated func justImpl_Document_close(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) {
    let document = justDOMN(object)
    guard document.justContentType == "text/html" else {
        _ = justThrowDOMException(h, "InvalidStateError")
        return
    }
    guard let (context, host) = justDocumentStreamTarget(h, document) else {
        _ = justThrowDOMException(h, "NotSupportedError", "Closing the input stream requires an active same-origin frame.")
        return
    }
    if !host.endDocumentStream(document, in: context) {
        _ = justThrowDOMException(h, "InvalidStateError", "The frame no longer has this active document.")
    }
}

nonisolated func justImpl_Document_write(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ args: JustValueList) {
    justDocumentWrite(h, object, args, newline: false)
}

nonisolated func justImpl_Document_writeln(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ args: JustValueList) {
    justDocumentWrite(h, object, args, newline: true)
}
