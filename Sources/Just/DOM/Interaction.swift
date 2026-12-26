// DOM/Interaction.swift — DOM-08: interaction logic as pure Swift over the host tree (`JustHostNode`):
//   * focus (HTML §6.6): focusable areas, tabIndex, the sequential navigation order, the focus update steps
//     (blur / focusout then focus / focusin, FocusEvent with relatedTarget, trusted, dispatched with
//     `justDispatchHostEvent`), document.activeElement, autofocus; script-made changes are reported to the host
//     (`JustInteractionHost.justFocusChanged`), host-made ones come in through `JustContext.hostFocusChanged(to:)`;
//   * click() and activation behaviour (HTML §6.2, DOM §2.9): <a>/<area> hyperlinks and form submit / reset go to the
//     host for navigation or the engine for reset. <label> forwards the click to its labeled control.
//     checkbox / radio toggling with the legacy-pre-activation and legacy-canceled-activation behaviour (+ input /
//     change events); <summary> toggles its <details>;
//   * <details> toggle events (one coalesced host task per element, kind `justInteractionTaskKind`);
//   * form owner, labelable elements, label control / labels, "actually disabled".
// Ported from JeffJS DOM/JeffJSDOMBridge+Interaction.swift (focus, click / activation, formOwner, labels, details) and
// the app's interaction polyfill (focusable areas), logic only. Rendered text is DOM/InnerText.swift.
//
// Dispatch integration: BRG-06's dispatch runs activation through the realm's `JustEventPathProvider` hooks. The DOM-19
// provider forwards them to `justDOMProviderHasActivationBehavior` /
// `...LegacyPreActivation` / `...Activation` / `...LegacyCanceledActivation` below. click() asks the provider first:
// when it reports no activation behaviour for the target, click() runs the same steps itself around the dispatch.
// Checkedness is shared with the HTML form bindings in Forms.swift.

import Foundation

// MARK: - Host API

/// Activation behaviour Just leaves to the embedder.
nonisolated public enum JustActivationKind: Sendable {
    /// Follow the hyperlink of an <a> / <area> with an href.
    case hyperlink
    /// Submit the element's form owner (the element is the submitter).
    case submit
    /// Reset the element's form owner.
    case reset
}

/// The embedder's side of interaction (set with `JustContext.interactionHost`; held weakly).
nonisolated public protocol JustInteractionHost: AnyObject {
    /// The computed value of CSS `property` (lowercase name) for `element`, nil when the host has no layout value
    /// (Just then uses the inline `style` attribute, then the HTML UA stylesheet defaults).
    func justComputedStyle(_ element: JustHostNode, _ property: String) -> String?
    /// Script moved focus (`focus()`, `blur()`, autofocus, sequential navigation); nil = nothing focused.
    func justFocusChanged(to new: JustHostNode?, from old: JustHostNode?)
    /// Runs an activation behaviour; true when handled.
    func justActivate(_ element: JustHostNode, _ kind: JustActivationKind) -> Bool
    /// Performs the navigation after native form validity checking and submission events.
    func justSubmitForm(_ form: JustHostNode, submitter: JustHostNode?, entries: [JustFormSubmissionEntry]) -> Bool
}

nonisolated public extension JustInteractionHost {
    func justComputedStyle(_ element: JustHostNode, _ property: String) -> String? { nil }
    func justFocusChanged(to new: JustHostNode?, from old: JustHostNode?) {}
    func justActivate(_ element: JustHostNode, _ kind: JustActivationKind) -> Bool { false }
    func justSubmitForm(_ form: JustHostNode, submitter: JustHostNode?, entries: [JustFormSubmissionEntry]) -> Bool {
        guard let submitter else { return false }
        return justActivate(submitter, .submit)
    }
}

// MARK: - Per-realm state

/// A node a pending step (pre-activation result, queued toggle task) acts on later. WebKit's task / activation
/// state holds the element; here the box holds the host object strongly when the host recreates its objects
/// (`justStateKeyIsLive`), else weakly as before (`JUST_LIVETREE_STATE_KEY_LEGACY=1`).
nonisolated final class JustWeakNodeBox {
    weak var node: JustHostNode?
    private let pin: JustHostNode?
    init(_ n: JustHostNode) { node = n; pin = n.justStateKeyIsLive != nil ? n : nil }
}

/// Legacy-pre-activation result of a checkbox / radio.
nonisolated struct JustPreActivation {
    let input: JustWeakNodeBox
    let wasChecked: Bool
    let isRadio: Bool
    let previousRadio: JustWeakNodeBox?
}

nonisolated final class JustDOMInteractionState {
    weak var host: JustInteractionHost?
    weak var focused: JustHostNode?
    /// Pending pre-activation results, keyed by the click event's payload.
    var preActivation: [ObjectIdentifier: JustPreActivation] = [:]
    var clickInProgress: Set<ObjectIdentifier> = []
    /// <details> with a queued toggle task: node + the old open state.
    var pendingToggles: [ObjectIdentifier: (box: JustWeakNodeBox, wasOpen: Bool)] = [:]
    init() {}
}

nonisolated func justInteractionStateIfAny(_ h: JustHeapPtr) -> JustDOMInteractionState? {
    justHostStateIfAny(h.pointee.realm)?.interaction
}

nonisolated func justInteractionState(_ h: JustHeapPtr) -> JustDOMInteractionState {
    let st = justHostState(h.pointee.realm)
    if let s = st.interaction { return s }
    let s = JustDOMInteractionState(); st.interaction = s
    return s
}

// MARK: - Small helpers

@inline(__always) nonisolated func justDOMInputType(_ n: JustHostNode) -> String {
    justDOMAttr(n, "type")?.lowercased() ?? "text"
}

/// The first element in tree order under `root` (inclusive of descendants only) matching `pred`.
nonisolated func justDOMFirstDescendant(_ root: JustHostNode, _ pred: (JustHostNode) -> Bool) -> JustHostNode? {
    var node = root.justFirstChild
    while let current = node {
        if current.justKind == .element && pred(current) { return current }
        if let firstChild = current.justFirstChild {
            node = firstChild
            continue
        }
        var ancestor: JustHostNode? = current
        node = nil
        while let candidate = ancestor, candidate !== root {
            if let next = candidate.justNextSibling {
                node = next
                break
            }
            ancestor = candidate.justParent
        }
    }
    return nil
}

/// The element's wrapper (owned) or nil when the realm has no DOM interfaces.
nonisolated func justDOMWrapIfAny(_ h: JustHeapPtr, _ n: JustHostNode) -> JustValue? {
    let v = justDOMWrap(h, n)
    if v.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return nil }
    if !v.isObj { justFree(h, v); return nil }
    return v
}

/// Fires a trusted event built from `spec` at `node` (relatedTarget given as a node). Returns the dispatch result.
@discardableResult
nonisolated func justDOMFireAt(_ h: JustHeapPtr, _ node: JustHostNode, _ spec: JustHostEvent, related: JustHostNode? = nil) -> Bool {
    guard let t = justDOMWrapIfAny(h, node) else { return true }
    defer { justFree(h, t) }
    var s = spec
    var rel: JustValue = .null
    if let r = related, let rv = justDOMWrapIfAny(h, r) { rel = rv }
    defer { justFree(h, rel) }
    s.relatedTarget = rel
    return justDispatchHostEvent(h, target: t, s) ?? true
}

// MARK: - Disabled, labelable, form owner

nonisolated let justDOMDisableableControls: Set<String> = ["button", "input", "select", "textarea", "optgroup", "option", "fieldset"]

/// "Actually disabled" (HTML §4.10.18.5): the disabled attribute, a disabled <optgroup> parent of an option, or a
/// disabled <fieldset> ancestor (outside its first <legend>).
nonisolated func justDOMIsDisabledFormControl(_ node: JustHostNode) -> Bool {
    let tag = justDOMHTMLTag(node)
    guard justDOMDisableableControls.contains(tag) else { return false }
    if justDOMAttr(node, "disabled") != nil { return true }
    if tag == "option" || tag == "optgroup" {
        if let p = node.justParent, justDOMHTMLTag(p) == "optgroup", justDOMAttr(p, "disabled") != nil { return true }
        return false
    }
    var child = node
    var cur = node.justParent
    while let a = cur {
        if justDOMHTMLTag(a) == "fieldset", justDOMAttr(a, "disabled") != nil {
            var firstLegend: JustHostNode? = nil
            var c = a.justFirstChild
            while let k = c { if justDOMHTMLTag(k) == "legend" { firstLegend = k; break }; c = k.justNextSibling }
            if firstLegend !== child { return true }
        }
        child = a
        cur = a.justParent
    }
    return false
}

nonisolated let justDOMLabelableTags: Set<String> = ["button", "input", "meter", "output", "progress", "select", "textarea"]

/// Labelable elements (HTML §4.10.2): button, input (not hidden), meter, output, progress, select, textarea.
nonisolated func justDOMIsLabelable(_ node: JustHostNode) -> Bool {
    let tag = justDOMHTMLTag(node)
    guard justDOMLabelableTags.contains(tag) else { return false }
    return !(tag == "input" && justDOMInputType(node) == "hidden")
}

/// A label's labeled control: its `for` target (the first element with that id in the label's tree, if labelable),
/// else its first labelable descendant.
nonisolated func justDOMLabeledControl(_ label: JustHostNode) -> JustHostNode? {
    if let forID = justDOMAttr(label, "for") {
        guard let target = justDOMGetElementById(justDOMRoot(label), forID) else { return nil }
        return justDOMIsLabelable(target) ? target : nil
    }
    return justDOMFirstDescendant(label, justDOMIsLabelable)
}

/// A labelable element's labels, in tree order (empty for anything else).
nonisolated func justDOMLabels(_ node: JustHostNode) -> [JustHostNode] {
    guard justDOMIsLabelable(node) else { return [] }
    var out: [JustHostNode] = []
    justDOMForEachDescendant(justDOMRoot(node)) { n in
        if justDOMHTMLTag(n) == "label", justDOMLabeledControl(n) === node { out.append(n) }
    }
    return out
}

/// Listed form-associated elements (the `form` content attribute applies to them).
nonisolated let justDOMListedElements: Set<String> = ["button", "fieldset", "input", "object", "output", "select", "textarea"]

/// The form owner (HTML §4.10.17.3): with a `form` attribute, the first element with that id in the tree if it is a
/// <form> (else none); otherwise the nearest <form> ancestor.
nonisolated func justDOMFormOwner(_ node: JustHostNode) -> JustHostNode? {
    let tag = justDOMHTMLTag(node)
    guard !tag.isEmpty else { return nil }
    if justDOMListedElements.contains(tag), let formID = justDOMAttr(node, "form") {
        guard !formID.isEmpty, let t = justDOMGetElementById(justDOMRoot(node), formID) else { return nil }
        return justDOMHTMLTag(t) == "form" ? t : nil
    }
    var cur = node.justParent
    while let n = cur {
        if justDOMHTMLTag(n) == "form" { return n }
        cur = n.justParent
    }
    return nil
}

// MARK: - Focus

/// HTML "rules for parsing integers" over the tabindex attribute; nil when absent or not an integer.
nonisolated func justDOMTabIndexAttribute(_ node: JustHostNode) -> Int32? {
    guard let v = justDOMAttr(node, "tabindex") else { return nil }
    var s = Substring(v).drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0C}" }
    var neg = false
    if s.first == "-" { neg = true; s = s.dropFirst() } else if s.first == "+" { s = s.dropFirst() }
    let digits = s.prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty, let n = Int64(digits.prefix(12)) else { return nil }
    let r = neg ? -n : n
    guard r >= Int64(Int32.min), r <= Int64(Int32.max) else { return nil }
    return Int32(r)
}

/// The summary of its parent details (the first <summary> child).
nonisolated func justDOMIsDetailsSummary(_ node: JustHostNode) -> Bool {
    guard justDOMHTMLTag(node) == "summary", let p = node.justParent, justDOMHTMLTag(p) == "details" else { return false }
    return justDOMDetailsSummary(p) === node
}

/// Elements that are focusable areas without a tabindex (the app polyfill's list).
nonisolated func justDOMIsFocusableByDefault(_ node: JustHostNode) -> Bool {
    guard node.justKind == .element else { return false }
    if justDOMIsHTML(node) {
        switch node.justLocalName.lowercased() {
        case "a", "area": if justDOMAttr(node, "href") != nil { return true }
        case "button", "select", "textarea", "iframe": return true
        case "input": return justDOMInputType(node) != "hidden"
        case "summary": if justDOMIsDetailsSummary(node) { return true }
        case "audio", "video": if justDOMAttr(node, "controls") != nil { return true }
        default: break
        }
        if let ce = justDOMAttr(node, "contenteditable")?.lowercased(), ce != "false" { return true }
        return false
    }
    if node.justNamespaceURI == "http://www.w3.org/2000/svg", node.justLocalName == "a" {
        return justDOMAttr(node, "href") != nil || justDOMAttr(node, "xlink:href") != nil
    }
    return false
}

/// A focusable area (HTML §6.6.2): focusable by default or with a valid tabindex, not disabled, connected, being
/// rendered and visible.
nonisolated func justDOMIsFocusable(_ node: JustHostNode, _ style: JustDOMStyleReader) -> Bool {
    guard node.justKind == .element, justDOMIsConnected(node) else { return false }
    guard justDOMTabIndexAttribute(node) != nil || justDOMIsFocusableByDefault(node) else { return false }
    guard !justDOMIsDisabledFormControl(node), justDOMIsBeingRendered(node, style) else { return false }
    let vis = style.inherited(node, "visibility") ?? "visible"
    return vis != "hidden" && vis != "collapse"
}

/// The tabIndex IDL getter: the attribute when it parses, else 0 for the elements HTML lists as focusable by default
/// (a, area, button, frame, iframe, input, object, select, textarea, SVG a, a details summary, editing hosts), else -1.
nonisolated func justDOMTabIndex(_ node: JustHostNode) -> Int32 {
    if let v = justDOMTabIndexAttribute(node) { return v }
    if justDOMIsHTML(node) {
        switch node.justLocalName.lowercased() {
        case "a", "area", "button", "frame", "iframe", "input", "object", "select", "textarea": return 0
        case "summary": if justDOMIsDetailsSummary(node) { return 0 }
        default: break
        }
        if let ce = justDOMAttr(node, "contenteditable")?.lowercased(), ce != "false" { return 0 }
        return -1
    }
    if node.justNamespaceURI == "http://www.w3.org/2000/svg", node.justLocalName == "a" { return 0 }
    return -1
}

/// The sequential focus navigation order of `root`'s focusable areas (HTML §6.6.3): positive tabindex ascending
/// (tree order within a value), then tabindex 0 / default in tree order; negative tabindex is skipped.
nonisolated func justDOMSequentialFocusOrder(_ root: JustHostNode, _ style: JustDOMStyleReader) -> [JustHostNode] {
    var positive: [(Int32, Int, JustHostNode)] = []
    var zero: [JustHostNode] = []
    var i = 0
    justDOMForEachDescendant(root) { n in
        guard n.justKind == .element, justDOMIsFocusable(n, style) else { return }
        let t = justDOMTabIndexAttribute(n) ?? 0
        if t > 0 { positive.append((t, i, n)); i += 1 } else if t == 0 { zero.append(n) }
    }
    positive.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
    return positive.map { $0.2 } + zero
}

/// The focused element of the realm, while it is connected.
nonisolated func justDOMFocused(_ h: JustHeapPtr) -> JustHostNode? {
    guard let st = justInteractionStateIfAny(h), let f = st.focused else { return nil }
    guard justDOMIsConnected(f) else { st.focused = nil; return nil }
    return f
}

/// document.activeElement: the focused element in `doc`, else the host's, else body, else the document element.
nonisolated func justDOMActiveElement(_ h: JustHeapPtr, _ doc: JustHostNode) -> JustHostNode? {
    if let f = justDOMFocused(h), justDOMRoot(f) === doc { return f }
    return doc.justActiveElement ?? justDOMDocBody(doc) ?? justDOMDocumentElement(doc)
}

/// HTML "focus update steps": blur + focusout at the old element (activeElement already moved), then focus +
/// focusin at the new one; blur / focus do not bubble, focusout / focusin do; relatedTarget = the other element.
nonisolated func justDOMFocusUpdate(_ h: JustHeapPtr, to newFocus: JustHostNode?, notifyHost: Bool) {
    let st = justInteractionState(h)
    let old = justDOMFocused(h)
    if old === newFocus { return }
    st.focused = nil
    if let old {
        var blur = JustHostEvent(.focus, "blur", composed: true); blur.view = .obj(h.pointee.realm.pointee.global)
        justDOMFireAt(h, old, blur, related: newFocus)
        var out = JustHostEvent(.focus, "focusout", bubbles: true, composed: true); out.view = blur.view
        justDOMFireAt(h, old, out, related: newFocus)
        // A blur / focusout listener moved focus itself: that wins.
        if st.focused != nil { if notifyHost { st.host?.justFocusChanged(to: st.focused, from: old) }; return }
    }
    if let n = newFocus {
        st.focused = n
        var focus = JustHostEvent(.focus, "focus", composed: true); focus.view = .obj(h.pointee.realm.pointee.global)
        justDOMFireAt(h, n, focus, related: old)
        var fin = JustHostEvent(.focus, "focusin", bubbles: true, composed: true); fin.view = focus.view
        justDOMFireAt(h, n, fin, related: old)
    }
    if notifyHost { st.host?.justFocusChanged(to: justDOMFocused(h), from: old) }
}

/// `el.focus()`: the focusing steps when `node` is a focusable area.
nonisolated func justDOMFocus(_ h: JustHeapPtr, _ node: JustHostNode) {
    guard justDOMIsFocusable(node, justDOMStyle(h)), justDOMFocused(h) !== node else { return }
    justDOMFocusUpdate(h, to: node, notifyHost: true)
}

/// `el.blur()`: the unfocusing steps when `node` is focused.
nonisolated func justDOMBlur(_ h: JustHeapPtr, _ node: JustHostNode) {
    guard justDOMFocused(h) === node else { return }
    justDOMFocusUpdate(h, to: nil, notifyHost: true)
}

/// HTML §6.6.5 autofocus: the first connected focusable `[autofocus]` element of the document, unless something
/// already has focus. Returns the element focused.
@discardableResult
nonisolated func justDOMRunAutofocus(_ h: JustHeapPtr) -> JustHostNode? {
    guard justDOMFocused(h) == nil, let doc = justDOMPage(h).document else { return nil }
    let style = justDOMStyle(h)
    guard let n = justDOMFirstDescendant(doc, { justDOMAttr($0, "autofocus") != nil && justDOMIsFocusable($0, style) }) else { return nil }
    justDOMFocusUpdate(h, to: n, notifyHost: true)
    return n
}

/// Sequential focus navigation (Tab / Shift-Tab): moves focus to the next / previous area of the realm's document,
/// wrapping around. Returns the new focus (nil when the document has no area).
@discardableResult
nonisolated func justDOMMoveFocus(_ h: JustHeapPtr, backward: Bool) -> JustHostNode? {
    guard let doc = justDOMPage(h).document else { return nil }
    let order = justDOMSequentialFocusOrder(doc, justDOMStyle(h))
    guard !order.isEmpty else { return nil }
    var next: JustHostNode
    if let cur = justDOMFocused(h), let i = order.firstIndex(where: { $0 === cur }) {
        next = order[(i + (backward ? order.count - 1 : 1)) % order.count]
    } else if let cur = justDOMFocused(h) {
        // Focus outside the order (tabindex -1): continue from its tree position among the tabindex-0 areas.
        var pos: [ObjectIdentifier: Int] = [:]
        var i = 0, curPos = -1
        justDOMForEachDescendant(doc) { n in
            if n === cur { curPos = i }
            pos[ObjectIdentifier(n)] = i; i += 1
        }
        let zeros = order.filter { (justDOMTabIndexAttribute($0) ?? 0) == 0 }
        if backward {
            next = zeros.last(where: { pos[ObjectIdentifier($0)]! < curPos }) ?? order[order.count - 1]
        } else {
            next = zeros.first(where: { pos[ObjectIdentifier($0)]! > curPos }) ?? order[0]
        }
    } else {
        next = backward ? order[order.count - 1] : order[0]
    }
    justDOMFocusUpdate(h, to: next, notifyHost: true)
    return justDOMFocused(h)
}

// MARK: - Checkedness

/// The checkedness of an <input>.
nonisolated func justDOMChecked(_ h: JustHeapPtr, _ node: JustHostNode) -> Bool {
    justFormCheckedness(justDOMPage(h).forms, node)
}

/// Sets the checkedness (dirty). A radio set to true unchecks the rest of its group.
nonisolated func justDOMSetChecked(_ h: JustHeapPtr, _ node: JustHostNode, _ value: Bool) {
    justFormSetCheckedness(h, node, value, dirty: true)
}

/// The other radio buttons of `input`'s group: same non-empty name, same form owner, same tree.
nonisolated func justDOMRadioGroup(_ input: JustHostNode) -> [JustHostNode] {
    guard let name = justDOMAttr(input, "name"), !name.isEmpty else { return [] }
    let owner = justDOMFormOwner(input)
    var out: [JustHostNode] = []
    justDOMForEachDescendant(justDOMRoot(input)) { n in
        if n !== input, justDOMHTMLTag(n) == "input", justDOMInputType(n) == "radio",
           justDOMAttr(n, "name") == name, justDOMFormOwner(n) === owner { out.append(n) }
    }
    return out
}

// MARK: - Activation behaviour

/// The element has activation behaviour (HTML): a / area with href, button, label, checkbox / radio / submit /
/// image / reset / button inputs, the summary of its details.
nonisolated func justDOMHasActivationBehavior(_ node: JustHostNode) -> Bool {
    switch justDOMHTMLTag(node) {
    case "a", "area": return justDOMAttr(node, "href") != nil
    case "button", "label": return true
    case "input": return ["checkbox", "radio", "submit", "image", "reset", "button"].contains(justDOMInputType(node))
    case "summary": return justDOMIsDetailsSummary(node)
    default: return false
    }
}

/// DOM dispatch's activation target for a click at `node`: itself, else the nearest ancestor with activation
/// behaviour (click bubbles).
nonisolated func justDOMActivationTarget(_ node: JustHostNode) -> JustHostNode? {
    var cur: JustHostNode? = node
    while let n = cur, n.justKind == .element {
        if justDOMHasActivationBehavior(n) { return n }
        cur = n.justParent
    }
    return nil
}

/// Legacy-pre-activation behaviour: a checkbox toggles, a radio becomes checked (the old one of its group is
/// remembered). Stored under `key` (the click event) for the activation / canceled step.
nonisolated func justDOMLegacyPreActivation(_ h: JustHeapPtr, _ node: JustHostNode, key: ObjectIdentifier) {
    guard justDOMHTMLTag(node) == "input" else { return }
    let type = justDOMInputType(node)
    guard type == "checkbox" || type == "radio" else { return }
    let was = justDOMChecked(h, node)
    let st = justInteractionState(h)
    if type == "checkbox" {
        justDOMSetChecked(h, node, !was)
        st.preActivation[key] = JustPreActivation(input: JustWeakNodeBox(node), wasChecked: was, isRadio: false, previousRadio: nil)
        return
    }
    let previous = justDOMRadioGroup(node).first { justDOMChecked(h, $0) }
    justDOMSetChecked(h, node, true)
    st.preActivation[key] = JustPreActivation(input: JustWeakNodeBox(node), wasChecked: was, isRadio: true,
                                              previousRadio: previous.map(JustWeakNodeBox.init))
}

/// Legacy-canceled-activation behaviour: the checkedness before the click comes back.
nonisolated func justDOMLegacyCanceledActivation(_ h: JustHeapPtr, _ node: JustHostNode, key: ObjectIdentifier) {
    guard let pre = justInteractionState(h).preActivation.removeValue(forKey: key), let input = pre.input.node else { return }
    if pre.isRadio, !pre.wasChecked, let p = pre.previousRadio?.node {
        justDOMSetChecked(h, p, true)                   // unchecks `input` (same group)
    }
    justDOMSetChecked(h, input, pre.wasChecked)
}

/// Fires the trusted `input` (bubbles, composed) and `change` (bubbles) events of a form control.
nonisolated func justDOMFireInputAndChange(_ h: JustHeapPtr, _ node: JustHostNode) {
    justDOMFireAt(h, node, JustHostEvent(.event, "input", bubbles: true, composed: true))
    justDOMFireAt(h, node, JustHostEvent(.event, "change", bubbles: true))
}

/// Form submission / reset of `node`'s form owner: DOM-24's hook, else the host.
nonisolated func justDOMFormAction(_ h: JustHeapPtr, _ node: JustHostNode, _ kind: JustActivationKind) {
    guard let form = justFormOwner(node) else { return }
    if kind == .submit {
        justFormSubmit(h, form, submitter: node)
    } else if justFormReset(h, form) {
        _ = justInteractionStateIfAny(h)?.host?.justActivate(node, kind)
    }
}

/// Activation behaviour of `node` for a click whose target is `clickTarget`.
nonisolated func justDOMRunActivation(_ h: JustHeapPtr, _ node: JustHostNode, clickTarget: JustHostNode?, key: ObjectIdentifier) {
    let pre = justInteractionState(h).preActivation.removeValue(forKey: key)
    switch justDOMHTMLTag(node) {
    case "input":
        if pre != nil {
            // HTML §4.10.5.1.15 / 16: input then change, when the state changed.
            guard justDOMIsConnected(node) else { return }
            if pre!.isRadio && pre!.wasChecked { return }
            justDOMFireInputAndChange(h, node)
            return
        }
        guard !justDOMIsDisabledFormControl(node) else { return }
        switch justDOMInputType(node) {
        case "submit", "image": justDOMFormAction(h, node, .submit)
        case "reset": justDOMFormAction(h, node, .reset)
        default: break
        }
    case "button":
        guard !justDOMIsDisabledFormControl(node) else { return }
        switch justDOMAttr(node, "type")?.lowercased() {
        case "reset": justDOMFormAction(h, node, .reset)
        case "button": break
        default: justDOMFormAction(h, node, .submit)
        }
    case "label":
        // A click on the label (not from the control or inside it) clicks the control.
        guard let control = justDOMLabeledControl(node) else { return }
        if let t = clickTarget, justDOMIsInclusiveAncestor(control, of: t) { return }
        justDOMClick(h, control)
    case "summary":
        guard justDOMIsDetailsSummary(node), let details = node.justParent else { return }
        if let a = justDOMAttrByNS(details, nil, "open") { justDOMRemoveAttr(h, details, a) }
        else { justDOMSetAttr(h, details, JustHostAttribute("open", "")) }
    case "a", "area":
        guard justDOMAttr(node, "href") != nil else { return }
        _ = justInteractionStateIfAny(h)?.host?.justActivate(node, .hyperlink)
    default:
        break
    }
}

/// `HTMLElement.click()` (HTML §6.2): fires a synthetic (untrusted) click PointerEvent; the activation behaviour runs
/// through the provider when it has one for the target, else here. Returns false when a listener canceled it.
@discardableResult
nonisolated func justDOMClick(_ h: JustHeapPtr, _ node: JustHostNode) -> Bool {
    guard node.justKind == .element, !justDOMIsDisabledFormControl(node) else { return true }
    let st = justInteractionState(h)
    let nodeKey = ObjectIdentifier(node)
    guard st.clickInProgress.insert(nodeKey).inserted else { return true }
    defer { st.clickInProgress.remove(nodeKey) }
    guard let target = justDOMWrapIfAny(h, node) else { return true }
    defer { justFree(h, target) }
    var spec = JustHostEvent(.pointer, "click", bubbles: true, cancelable: true, composed: true)
    spec.view = .obj(h.pointee.realm.pointee.global)
    spec.pointerId = -1
    spec.detail = 1
    let ev = justNewHostEvent(h, spec)
    if ev.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return true }
    defer { justFree(h, ev) }
    guard let e = justImplIfIs(h, ev, "Event", JustEventImpl.self) else { return true }
    e.isTrusted = false
    let key = ObjectIdentifier(e)
    var own: JustHostNode? = nil
    if let a = justDOMActivationTarget(node), let aw = justDOMWrapIfAny(h, a) {
        if !justEventProvider(h, for: target).hasActivationBehavior(h, aw) { own = a }
        justFree(h, aw)
    }
    if let a = own { justDOMLegacyPreActivation(h, a, key: key) }
    let r = justEventDispatch(h, target: target, event: ev, e)
    if r == nil, let x = justTakeCatchableException(h) { justFree(h, x) }
    let notCanceled = r ?? true
    if let a = own {
        if notCanceled { justDOMRunActivation(h, a, clickTarget: node, key: key) }
        else { justDOMLegacyCanceledActivation(h, a, key: key) }
    }
    st.preActivation.removeValue(forKey: key)
    return notCanceled
}

// MARK: - Provider hooks (for the DOM-19 node JustEventPathProvider)

nonisolated func justDOMProviderHasActivationBehavior(_ h: JustHeapPtr, _ t: JustValue) -> Bool {
    guard let n = justDOMHostNode(h, t) else { return false }
    return justDOMHasActivationBehavior(n)
}
nonisolated func justDOMProviderLegacyPreActivation(_ h: JustHeapPtr, _ t: JustValue, event: JustEventImpl) {
    guard let n = justDOMHostNode(h, t) else { return }
    justDOMLegacyPreActivation(h, n, key: ObjectIdentifier(event))
}
nonisolated func justDOMProviderActivation(_ h: JustHeapPtr, _ t: JustValue, event: JustValue) {
    guard let n = justDOMHostNode(h, t), let e = justImplIfIs(h, event, "Event", JustEventImpl.self) else { return }
    justDOMRunActivation(h, n, clickTarget: justDOMHostNode(h, e.target), key: ObjectIdentifier(e))
}
nonisolated func justDOMProviderLegacyCanceledActivation(_ h: JustHeapPtr, _ t: JustValue, event: JustEventImpl) {
    guard let n = justDOMHostNode(h, t) else { return }
    justDOMLegacyCanceledActivation(h, n, key: ObjectIdentifier(event))
}

// MARK: - <details> toggle (HTML §4.11.1)

nonisolated let justInteractionTaskKind: UInt16 = 0x0808

nonisolated final class JustToggleTask {
    let realm: UInt8
    let key: ObjectIdentifier
    init(realm: UInt8, key: ObjectIdentifier) { self.realm = realm; self.key = key }
}

/// Before an attribute change: the open state of a <details> whose `open` attribute is about to change, else nil.
nonisolated func justDOMOpenStateBefore(_ el: JustHostNode, localName: String, namespaceURI: String?) -> Bool? {
    guard localName == "open", namespaceURI == nil, justDOMHTMLTag(el) == "details" else { return nil }
    return justDOMAttrByNS(el, nil, "open") != nil
}

/// After the change: queues the details toggle task when the open state changed (coalesced: a pending task keeps
/// its old state and fires with the state at run time).
nonisolated func justDOMOpenStateAfter(_ h: JustHeapPtr, _ el: JustHostNode, wasOpen: Bool?) {
    guard let was = wasOpen, was != (justDOMAttrByNS(el, nil, "open") != nil) else { return }
    let st = justInteractionState(h)
    let key = ObjectIdentifier(el)
    if let p = st.pendingToggles[key], p.box.node === el { return }
    st.pendingToggles[key] = (JustWeakNodeBox(el), was)
    justSetTaskHandler(h, kind: justInteractionTaskKind, justInteractionTaskHandler)
    let t = JustToggleTask(realm: h.pointee.realm.pointee.index, key: key)
    justPostTask(h, kind: justInteractionTaskKind, payload: Unmanaged.passRetained(t).toOpaque())
}

nonisolated let justInteractionTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let t = Unmanaged<JustToggleTask>.fromOpaque(payload).takeRetainedValue()
    guard run else { return }
    let h = justHeap(hp)
    guard let r = h.pointee.realms[Int(t.realm)], let st = justHostStateIfAny(r)?.interaction,
          let p = st.pendingToggles.removeValue(forKey: t.key), let el = p.box.node else { return }
    let saved = h.pointee.realm
    if saved != r { justEnterRealm(h, r) }
    defer { if h.pointee.realm != saved { justEnterRealm(h, saved) } }
    // MORE-EVENTS: a ToggleEvent with the old and new state (DOM/MoreEvents.swift); a plain Event under
    // JUST_MORE_EVENTS_LEGACY=1.
    let isOpen = justDOMAttrByNS(el, nil, "open") != nil
    if !justMoreEventsLegacy {
        guard let t = justDOMWrapIfAny(h, el) else { return }
        defer { justFree(h, t) }
        if t.isObj, let target = justEventTargetImpl(h, t.objPtr),
           let (event, impl) = justNewToggleEvent(h, wasOpen: p.wasOpen, isOpen: isOpen) {
            justDispatchEvent(h, target, event, impl)
            justFree(h, event)
            return
        }
    }
    justDOMFireAt(h, el, JustHostEvent(.event, "toggle"))
}

// MARK: - Bindings

nonisolated func justImpl_HTMLElement_click(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    justDOMClick(h, justDOMN(p0))
}
nonisolated func justImpl_HTMLElement_focus(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustIDLDict_FocusOptions) {
    justDOMFocus(h, justDOMN(p0))
}
nonisolated func justImpl_HTMLElement_blur(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    justDOMBlur(h, justDOMN(p0))
}
nonisolated func justImpl_HTMLElement_get_tabIndex(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 {
    justDOMTabIndex(justDOMN(p0))
}
nonisolated func justImpl_HTMLElement_set_tabIndex(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Int32) {
    justDOMSetAttrQName(h, justDOMN(p0), "tabindex", String(p1))
}

// MARK: - Embedding API

nonisolated extension JustContext {
    /// The embedder's interaction side (computed style, focus changes, link / form activation). Held weakly.
    public var interactionHost: JustInteractionHost? {
        get { justHostStateIfAny(realm)?.interaction?.host }
        set { withRealm { justInteractionState(h).host = newValue } }
    }

    /// The focused element (nil: none; document.activeElement then answers body).
    public var focusedNode: JustHostNode? {
        withRealm { justDOMFocused(h) }
    }

    /// The host focused `node` itself (a native control became first responder; nil = it resigned): runs the focus
    /// update steps (events fire), without calling back `justFocusChanged`.
    public func hostFocusChanged(to node: JustHostNode?) {
        withRealm { justDOMFocusUpdate(h, to: node, notifyHost: false) }
    }

    /// Sequential focus navigation (Tab / Shift-Tab). Returns the new focus.
    @discardableResult public func moveFocus(backward: Bool = false) -> JustHostNode? {
        withRealm { justDOMMoveFocus(h, backward: backward) }
    }

    /// The document's sequential focus navigation order.
    public func sequentialFocusOrder() -> [JustHostNode] {
        withRealm {
            guard let d = justDOMPage(h).document else { return [] }
            return justDOMSequentialFocusOrder(d, justDOMStyle(h))
        }
    }

    /// Flushes autofocus candidates (call at the first rendering opportunity). Returns the element focused.
    @discardableResult public func runAutofocus() -> JustHostNode? {
        withRealm { justDOMRunAutofocus(h) }
    }

    /// `element.click()` from the host. Returns false when a listener canceled it.
    @discardableResult public func click(_ element: JustHostNode) -> Bool {
        withRealm { justDOMClick(h, element) }
    }

    /// The checkedness of a checkbox / radio input.
    public func isChecked(_ input: JustHostNode) -> Bool {
        withRealm { justDOMChecked(h, input) }
    }
    /// Sets the checkedness (a radio unchecks its group).
    public func setChecked(_ input: JustHostNode, _ value: Bool) {
        withRealm { justDOMSetChecked(h, input, value) }
    }

    /// innerText of an element (the host's computed style is used when an interaction host is set).
    public func innerText(of element: JustHostNode) -> String {
        withRealm { justDOMInnerText(element, justDOMStyle(h)) }
    }
}
