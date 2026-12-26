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

/// FORM-FACTS: a selector call on Just's live tree sees the page's form control state. The live tree keeps a
/// control's content attributes and the page keeps its checkedness, selectedness and value (`JustFormsState`), so
/// without this `:checked` / `:placeholder-shown` / `:indeterminate` matched the attributes, where WebKit matches the
/// state. Other hosts answer from their own trees (the app's DOMNode holds the state in its attributes).
/// `JUST_LIVETREE_FORM_FACTS_LEGACY=1` = the attributes; `JUST_LIVETREE_FORM_FACTS_DEBUG=1` prints each answer.
nonisolated func justDOMWithFormFacts<T>(_ h: JustHeapPtr, _ node: JustHostNode, _ body: () -> T) -> T {
    guard let live = node as? JustLiveHostNode, !live.id.isNone, !JustLiveTree.formFactsLegacy else { return body() }
    let tree = live.tree
    return tree.withFormFacts({ id, query in
        guard let n = tree.hostNode(for: id) else { return -1 }
        let f = justDOMFormFact(justDOMPage(h).forms, n, query)
        if JustLiveTree.formFactsDebug { print("[JustLiveTree] form fact \(justFormTag(n)) q=\(query) -> \(f)") }
        return f
    }, body)
}

/// One form fact for the selector matcher (`JustFormQuery`): 1 / 0, or -1 when the node is not such a control.
nonisolated func justDOMFormFact(_ st: JustFormsState?, _ n: JustHostNode, _ query: UInt32) -> Int32 {
    let tag = justFormTag(n)
    switch query {
    case JustFormQuery.checked:
        if tag == "input" { return justFormCheckedness(st, n) ? 1 : 0 }
        if tag == "option" {
            // Selectedness with the select's rules (a single select with none selected shows its first option).
            if let sel = justFormSelectOf(n) {
                let key = n.justStateKey
                return justFormSelectedOptions(st, sel).contains { $0 === n || $0.justStateKey == key } ? 1 : 0
            }
            return justFormSelectedness(st, n) ? 1 : 0
        }
        return -1
    case JustFormQuery.valueEmpty:
        if tag == "input" { return justFormInputValue(st, n).isEmpty ? 1 : 0 }
        if tag == "textarea" { return justFormTextareaRaw(st, n).isEmpty ? 1 : 0 }
        return -1
    case JustFormQuery.indeterminate:
        return tag == "input" ? ((st?.entry(n)?.indeterminate ?? false) ? 1 : 0) : -1
    default:
        return -1
    }
}

/// Matches under `root` in tree order, nil with an exception pending.
nonisolated func justDOMQuery(_ h: JustHeapPtr, _ root: JustHostNode, _ selectors: String, firstOnly: Bool) -> [JustHostNode]? {
    switch justDOMWithFormFacts(h, root, { root.justQuerySelectorAll(selectors, firstOnly: firstOnly) }) {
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
    guard let m = justDOMWithFormFacts(h, el, { el.justMatches(selectors) }) else {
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
