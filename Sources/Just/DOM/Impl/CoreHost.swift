// DOM/Impl/CoreHost.swift — DOM-19: selectors and HTML through the host. The embedder's tree already has a selector
// engine, an HTML fragment parser and a serializer (the app's DOMNode: JeffJS's), so Just asks the host:
// `justQuerySelectorAll` / `justMatches` / `justInnerHTML` / `justSetInnerHTML` / `justOuterHTML`.
// A host that answers `.unsupported` / nil makes the call throw NotSupportedError.

import Foundation

nonisolated let justDOMTextNotSupported = "The operation is not supported."

@discardableResult
nonisolated func justDOMThrowBadSelector(_ h: JustHeapPtr) -> JustValue {
    justThrowDOMException(h, "SyntaxError", justDOMTextBadSelector)
}

/// Matches under `root` in tree order, nil with an exception pending.
nonisolated func justDOMQuery(_ h: JustHeapPtr, _ root: JustHostNode, _ selectors: String, firstOnly: Bool) -> [JustHostNode]? {
    switch root.justQuerySelectorAll(selectors, firstOnly: firstOnly) {
    case .nodes(let n): return n
    case .invalid: justDOMThrowBadSelector(h); return nil
    case .unsupported: justThrowDOMException(h, "NotSupportedError", justDOMTextNotSupported); return nil
    }
}

nonisolated func justDOMQuerySelector(_ h: JustHeapPtr, _ root: JustHostNode, _ selectors: String) -> JustValue {
    guard let r = justDOMQuery(h, root, selectors, firstOnly: true) else { return .exception }
    return justDOMWrapOrNull(h, r.first)
}

nonisolated func justDOMQuerySelectorAll(_ h: JustHeapPtr, _ root: JustHostNode, _ selectors: String) -> JustValue {
    guard let r = justDOMQuery(h, root, selectors, firstOnly: false) else { return .exception }
    return justDOMNewCollection(h, JustDOMCollection(root: root, kind: .snapshot, items: r), list: true)
}

/// Element.matches; nil with an exception pending.
nonisolated func justDOMMatches(_ h: JustHeapPtr, _ el: JustHostNode, _ selectors: String) -> Bool? {
    // Validity first (an invalid selector throws even when nothing could match).
    if case .invalid = el.justQuerySelectorAll(selectors, firstOnly: true) { justDOMThrowBadSelector(h); return nil }
    guard let m = el.justMatches(selectors) else {
        justThrowDOMException(h, "NotSupportedError", justDOMTextNotSupported); return nil
    }
    return m
}

nonisolated func justDOMInnerHTML(_ h: JustHeapPtr, _ n: JustHostNode) -> JustValue {
    guard let s = n.justInnerHTML() else { return justThrowDOMException(h, "NotSupportedError", justDOMTextNotSupported) }
    return justNewString(h, s)
}

nonisolated func justDOMOuterHTML(_ h: JustHeapPtr, _ n: JustHostNode) -> JustValue {
    guard let s = n.justOuterHTML() else { return justThrowDOMException(h, "NotSupportedError", justDOMTextNotSupported) }
    return justNewString(h, s)
}

/// Replaces the children of `n` with the parsed fragment. false with an exception pending.
nonisolated func justDOMSetInnerHTML(_ h: JustHeapPtr, _ n: JustHostNode, _ html: String) -> Bool {
    let target = n.justTemplateContent ?? n
    let observations = justHostMutationsIfAny(h)
    let wasConnected = justCustomElementsDefined(h) && justDOMRoot(target, composed: true).justKind == .document
    let removed = observations != nil || wasConnected ? justDOMChildren(target) : []
    // DOM-25: the host replaces the children itself; live ranges / iterators see a remove-all, then the inserts.
    if justDOMLiveIfAny(h) != nil { for k in justDOMChildren(target).reversed() { justDOMLiveWillRemove(h, k, target) } }
    guard n.justSetInnerHTML(html) else { justThrowDOMException(h, "NotSupportedError", justDOMTextNotSupported); return false }
    if justDOMLiveIfAny(h) != nil { for k in justDOMChildren(target) { justDOMLiveDidInsert(h, k) } }
    let inserted = justDOMChildren(target)
    justScriptMarkAlreadyStarted(h, in: inserted, onlyIfWouldStart: false)
    for child in removed { observations?.willRemove(h, child, from: target) }
    justDOMMutated(h, .childList, target, added: inserted, removed: removed)
    if wasConnected {
        justCustomReactions(h) {
            for child in removed { justCustomDisconnected(h, child) }
            for child in inserted { justCustomConnected(h, child) }
        }
    }
    return true
}

/// The nodes `html` parses to with `context` as the context element: the host parses into a scratch element's
/// children (a new element of the context's name), which are then detached and returned.
nonisolated func justDOMParseFragment(_ h: JustHeapPtr, _ html: String, context: JustHostNode,
                                      scriptsInert: Bool = true) -> [JustHostNode]? {
    guard let doc = justDOMDocumentOf(context),
          let scratch = doc.justCreateElement(localName: context.justKind == .element ? context.justLocalName : "body",
                                              namespaceURI: context.justKind == .element ? context.justNamespaceURI : justHTMLNamespace,
                                              prefix: nil),
          scratch.justSetInnerHTML(html) else {
        justThrowDOMException(h, "NotSupportedError", justDOMTextNotSupported); return nil
    }
    let container = scratch.justTemplateContent ?? scratch
    let kids = justDOMChildren(container)
    for k in kids { container.justRemoveChild(k) }
    if scriptsInert { justScriptMarkAlreadyStarted(h, in: kids, onlyIfWouldStart: false) }
    return kids
}
