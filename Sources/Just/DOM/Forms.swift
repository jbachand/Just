// HTML form controls over the host tree. Current values and dirty flags belong to the page.
import Foundation

/// Not-an-attribute state of one control.
nonisolated final class JustFormControlState {
    weak var node: AnyObject?
    /// Set for a host whose objects are recreated (`JustHostNode.justStateKeyIsLive`): the entry is matched by key and
    /// lives while the keyed node does, whether or not `node` is still around.
    var isLive: (() -> Bool)?
    var value: String? = nil          // input / textarea value while dirty (input: sanitized for `valueType`)
    var rawValueUnits: [UInt16]?
    var textSelection = JustTextControlSelection(start: 0, end: 0)
    // A DOM default is observable, but should not overwrite an editor's initial native caret.
    var hasEstablishedTextSelection = false
    var selectionChangePending = false
    var valueType = ""
    var dirtyValue = false
    var userEdited = false
    var badInput = false
    var customValidity = ""
    var checked: Bool? = nil          // nil = follows the `checked` content attribute
    var dirtyChecked = false
    var selected: Bool? = nil         // nil = follows the `selected` content attribute
    var dirtySelected = false
    var indeterminate = false
    var selCleared = false            // select: script deselected every option
    var outputDefaultOverride: String? = nil   // output: the default value override (HTMLMoreElements.swift)
    init(_ n: JustHostNode) { node = n; isLive = n.justStateKeyIsLive }
}

/// Per-page DOM-24 state (`JustDOMPage.forms`).
nonisolated final class JustFormsState {
    var controls: [JustHostNodeKey: JustFormControlState] = [:]
    var controlsPurgeAt = 256
    var valueDidChange: ((JustHostNode, String) -> Void)?
    var selectionDidChange: ((JustHostNode, JustTextControlSelection) -> Void)?
    // Once true this can stay true. Most documents never store an unpaired surrogate in a form value.
    var hasRawTextCodeUnits = false
    var checkedDidChange: ((JustHostNode, Bool) -> Void)?
    var stateDidReset: ((JustHostNode) -> Void)?
    var submitting: Set<ObjectIdentifier> = []
    var constructingData: Set<ObjectIdentifier> = []
    var resetting: Set<ObjectIdentifier> = []
    init() {}

    func entry(_ n: JustHostNode) -> JustFormControlState? {
        let k = n.justStateKey
        guard let e = controls[k] else { return nil }
        if e.isLive != nil { return e }       // the key names the node (its id generation guards reuse)
        if e.node !== n { controls[k] = nil; return nil }
        return e
    }
    func make(_ n: JustHostNode) -> JustFormControlState {
        if let e = entry(n) { return e }
        let e = JustFormControlState(n)
        controls[n.justStateKey] = e
        if controls.count >= controlsPurgeAt {
            controls = controls.filter { $0.value.isLive?() ?? ($0.value.node != nil) }
            controlsPurgeAt = max(256, controls.count * 2)
        }
        return e
    }
}

nonisolated func justFormsState(_ h: JustHeapPtr) -> JustFormsState {
    let p = justDOMPage(h)
    if let s = p.forms { return s }
    let s = JustFormsState(); p.forms = s
    return s
}

// MARK: - Attribute helpers

/// The HTML local name of an element (lowercase), "" for anything else.
@inline(__always) nonisolated func justFormTag(_ n: JustHostNode?) -> String {
    guard let n = n, n.justKind == .element, justDOMIsHTML(n) else { return "" }
    return n.justLocalName
}
@inline(__always) nonisolated func justFormAttr(_ n: JustHostNode, _ name: String) -> String? {
    for a in n.justAttributes where a.namespaceURI == nil && a.localName == name { return a.value }
    return nil
}
@inline(__always) nonisolated func justFormHas(_ n: JustHostNode, _ name: String) -> Bool { justFormAttr(n, name) != nil }

nonisolated func justFormSetAttr(_ h: JustHeapPtr, _ n: JustHostNode, _ name: String, _ v: String?) {
    if let v = v {
        justDOMSetAttr(h, n, JustHostAttribute(name, v))
    } else if let a = n.justAttributes.first(where: { $0.namespaceURI == nil && $0.localName == name }) {
        justDOMRemoveAttr(h, n, a)
    }
}

nonisolated func justFormLower(_ s: String) -> String {
    String(decoding: s.utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0 }, as: UTF8.self)
}

@inline(__always) nonisolated func justFormIsWS(_ c: Unicode.Scalar) -> Bool {
    c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}"
}
nonisolated func justFormTrim(_ s: String) -> String {
    let u = Array(s.unicodeScalars)
    var i = 0, j = u.count
    while i < j && justFormIsWS(u[i]) { i += 1 }
    while j > i && justFormIsWS(u[j - 1]) { j -= 1 }
    if i == 0 && j == u.count { return s }
    var out = String.UnicodeScalarView(); out.append(contentsOf: u[i..<j])
    return String(out)
}
nonisolated func justFormStripNL(_ s: String) -> String {
    s.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) ? String(String.UnicodeScalarView(s.unicodeScalars.filter { $0 != "\n" && $0 != "\r" })) : s
}
/// Strip and collapse ASCII whitespace.
nonisolated func justFormCollapse(_ s: String) -> String { justDOMSplitSpaces(s).joined(separator: " ") }

/// HTML "valid floating-point number" (the polyfill's FLOAT regexp).
nonisolated func justFormIsFloat(_ s: String) -> Bool {
    let u = Array(s.utf8)
    var i = 0
    func digits() -> Int { let b = i; while i < u.count && u[i] >= 0x30 && u[i] <= 0x39 { i += 1 }; return i - b }
    if i < u.count && u[i] == 0x2D { i += 1 }
    let intDigits = digits()
    if i < u.count && u[i] == 0x2E {
        i += 1
        if digits() == 0 { return false }
    } else if intDigits == 0 { return false }
    if i < u.count && (u[i] == 0x65 || u[i] == 0x45) {
        i += 1
        if i < u.count && (u[i] == 0x2B || u[i] == 0x2D) { i += 1 }
        if digits() == 0 { return false }
    }
    return i == u.count
}
nonisolated func justFormParseFloat(_ s: String) -> Double { justFormIsFloat(s) ? (Double(s) ?? .nan) : .nan }

/// A numeric content attribute (min / max / step / maxlength ...), `dflt` when missing or invalid.
nonisolated func justFormNumAttr(_ n: JustHostNode, _ name: String, _ dflt: Double) -> Double {
    guard let v = justFormAttr(n, name) else { return dflt }
    let x = justFormParseFloat(justFormTrim(v))
    return x.isFinite ? x : dflt
}

/// HTML "rules for parsing non-negative integers" (nil = error).
nonisolated func justFormParseNonNeg(_ s: String?) -> Int? {
    s.flatMap { justReflectParseInteger($0, allowNegative: false) }.map(Int.init)
}

// MARK: - Tree helpers

nonisolated func justFormRoot(_ n: JustHostNode) -> JustHostNode { justDOMRoot(n) }

/// Inclusive descendants of `root` in tree order that satisfy `pred`.
nonisolated func justFormCollect(_ root: JustHostNode, includeRoot: Bool = true, _ pred: (JustHostNode) -> Bool) -> [JustHostNode] {
    var out: [JustHostNode] = []
    if includeRoot && pred(root) { out.append(root) }
    justDOMForEachDescendant(root) { if pred($0) { out.append($0) } }
    return out
}

nonisolated func justFormFindById(_ root: JustHostNode, _ id: String) -> JustHostNode? {
    if id.isEmpty { return nil }
    var hit: JustHostNode? = nil
    justDOMForEachDescendant(root) { n in if hit == nil, n.justKind == .element, justFormAttr(n, "id") == id { hit = n } }
    return hit
}

nonisolated func justFormElementChildren(_ n: JustHostNode) -> [JustHostNode] {
    var out: [JustHostNode] = []
    var c = n.justFirstChild
    while let x = c { if x.justKind == .element { out.append(x) }; c = x.justNextSibling }
    return out
}

nonisolated func justFormHasAncestor(_ n: JustHostNode, _ tag: String) -> Bool {
    var p = n.justParent
    while let x = p { if justFormTag(x) == tag { return true }; p = x.justParent }
    return false
}

// MARK: - Form owner (§4.10.17.3)

nonisolated let justFormListed: Set<String> = ["button", "fieldset", "input", "object", "output", "select", "textarea"]
nonisolated let justFormLabelable: Set<String> = ["button", "input", "meter", "output", "progress", "select", "textarea"]

nonisolated func justFormOwner(_ el: JustHostNode) -> JustHostNode? {
    let t = justFormTag(el)
    guard justFormListed.contains(t) || t == "img" else { return nil }
    if let fa = justFormAttr(el, "form"), t != "img" {
        let f = justFormFindById(justFormRoot(el), fa)
        return justFormTag(f) == "form" ? f : nil
    }
    var p = el.justParent
    while let x = p { if justFormTag(x) == "form" { return x }; p = x.justParent }
    return nil
}

// MARK: - Disabled

nonisolated func justFormIsDisabled(_ el: JustHostNode) -> Bool {
    let t = justFormTag(el)
    switch t {
    case "option":
        if justFormHas(el, "disabled") { return true }
        if let p = el.justParent, justFormTag(p) == "optgroup", justFormHas(p, "disabled") { return true }
        return false
    case "optgroup": return justFormHas(el, "disabled")
    case "button", "input", "select", "textarea", "fieldset":
        if justFormHas(el, "disabled") { return true }
        // A disabled fieldset ancestor disables its descendants, except those in its first legend child.
        var child: JustHostNode = el
        var p = el.justParent
        while let x = p {
            if justFormTag(x) == "fieldset", justFormHas(x, "disabled") {
                let firstLegend = justFormElementChildren(x).first { justFormTag($0) == "legend" }
                if !(firstLegend != nil && firstLegend! === child) { return true }
            }
            child = x; p = x.justParent
        }
        return false
    default: return false
    }
}

// MARK: - input type / value (§4.10.5)

nonisolated let justFormInputTypes: Set<String> = ["hidden", "text", "search", "tel", "url", "email", "password", "date", "month",
    "week", "time", "datetime-local", "number", "range", "color", "checkbox", "radio", "file", "submit", "image", "reset", "button"]

nonisolated func justFormInputType(_ el: JustHostNode) -> String {
    guard let t = justFormAttr(el, "type") else { return "text" }
    let l = justFormLower(t)
    return justFormInputTypes.contains(l) ? l : "text"
}

nonisolated enum JustFormValueMode { case value, defaultMode, defaultOn, filename }

nonisolated func justFormValueMode(_ t: String) -> JustFormValueMode {
    switch t {
    case "hidden", "submit", "image", "reset", "button": return .defaultMode
    case "checkbox", "radio": return .defaultOn
    case "file": return .filename
    default: return .value
    }
}

nonisolated func justFormMatchesDate(_ t: String, _ v: String) -> Bool {
    let u = Array(v.utf8)
    var i = 0
    func digits(_ min: Int, _ max: Int = Int.max) -> Bool {
        let b = i; while i < u.count && u[i] >= 0x30 && u[i] <= 0x39 && i - b < max { i += 1 }
        return i - b >= min
    }
    func ch(_ c: UInt8) -> Bool { if i < u.count && u[i] == c { i += 1; return true }; return false }
    func time() -> Bool {
        guard digits(2, 2), ch(0x3A), digits(2, 2) else { return false }
        if ch(0x3A) {
            guard digits(2, 2) else { return false }
            if ch(0x2E) { guard digits(1, 3) else { return false } }
        }
        return true
    }
    switch t {
    case "date": return digits(4) && ch(0x2D) && digits(2, 2) && ch(0x2D) && digits(2, 2) && i == u.count
    case "month": return digits(4) && ch(0x2D) && digits(2, 2) && i == u.count
    case "week": return digits(4) && ch(0x2D) && ch(0x57) && digits(2, 2) && i == u.count
    case "time": return time() && i == u.count
    case "datetime-local":
        guard digits(4), ch(0x2D), digits(2, 2), ch(0x2D), digits(2, 2) else { return false }
        guard ch(0x54) || ch(0x20) else { return false }
        return time() && i == u.count
    default: return false
    }
}

/// The value sanitization algorithm of input type `t`.
nonisolated func justFormSanitize(_ el: JustHostNode, _ t: String, _ v: String) -> String {
    switch t {
    case "text", "search", "tel", "password": return justFormStripNL(v)
    case "url": return justFormTrim(justFormStripNL(v))
    case "email":
        if justFormHas(el, "multiple") {
            return v.split(separator: ",", omittingEmptySubsequences: false).map { justFormTrim(String($0)) }.joined(separator: ",")
        }
        return justFormTrim(justFormStripNL(v))
    case "number": return justFormNumericValue(t, v) == nil ? "" : v
    case "range":
        let mn = justFormNumAttr(el, "min", 0)
        var mx = justFormNumAttr(el, "max", 100)
        if mx < mn { mx = mn }
        var x = justFormNumericValue(t, v) ?? (mn / 2 + mx / 2)
        if x < mn { x = mn }
        if x > mx { x = mx }
        return justFormNumberText(justFormRangeAlign(el, x))
    case "color":
        let u = Array(v.utf8)
        if u.count == 7 && u[0] == 0x23 && u[1...].allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) || ($0 >= 0x41 && $0 <= 0x46) }) {
            return justFormLower(v)
        }
        return "#000000"
    case "date", "month", "week", "time", "datetime-local":
        guard justFormNumericValue(t, v) != nil else { return "" }
        if t == "datetime-local" { return v.replacingOccurrences(of: " ", with: "T") }
        return v
    default: return v
    }
}

/// JS Number::toString for the values the form code produces.
nonisolated func justFormNumberText(_ x: Double) -> String { justNumberToString(x) }

/// The input's value (IDL `value` getter, value mode rules).
nonisolated func justFormInputValue(_ st: JustFormsState?, _ el: JustHostNode, inputType: String? = nil) -> String {
    let t = inputType ?? justFormInputType(el)
    switch justFormValueMode(t) {
    case .defaultMode: return justFormAttr(el, "value") ?? ""
    case .defaultOn: return justFormAttr(el, "value") ?? "on"
    case .filename: return ""
    case .value:
        if let e = st?.entry(el), e.dirtyValue, let v = e.value {
            // A type change re-runs the sanitization on the stored value (§4.10.5 "type" attribute change steps).
            if e.valueType != t {
                e.value = justFormSanitize(el, t, v)
                e.valueType = t
                if let units = e.rawValueUnits {
                    e.rawValueUnits = justTextSelectionApplies(el) ? justTextSanitizedUnits(el, units) : nil
                }
            }
            return e.value ?? ""
        }
        return justFormSanitize(el, t, justFormAttr(el, "value") ?? "")
    }
}

nonisolated let justFormTextFilename = "The input element accepts a filename, which may only be programmatically set to the empty string."

/// IDL `value` setter. false = threw.
@discardableResult
nonisolated private func justFormSetInputValue(_ h: JustHeapPtr, _ el: JustHostNode, _ v: String, type t: String) -> Bool {
    switch justFormValueMode(t) {
    case .defaultMode, .defaultOn: justFormSetAttr(h, el, "value", v)
    case .filename:
        if !v.isEmpty { justThrowDOMException(h, "InvalidStateError", justFormTextFilename); return false }
    case .value:
        let e = justFormsState(h).make(el)
        e.value = justFormSanitize(el, t, v); e.valueType = t
        e.rawValueUnits = nil
        e.dirtyValue = true
        e.userEdited = false
        e.badInput = false
    }
    return true
}

// MARK: - textarea

nonisolated func justFormTextareaRaw(_ st: JustFormsState?, _ el: JustHostNode) -> String {
    if let e = st?.entry(el), e.dirtyValue { return e.value ?? "" }
    return justDOMTextContent(el) ?? ""
}
/// API value: CRLF and CR normalized to LF.
nonisolated func justFormAPIValue(_ raw: String) -> String {
    raw.utf8.contains(13) ? raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") : raw
}

// MARK: - checkedness (§4.10.5.1.15)

nonisolated func justFormCheckedness(_ st: JustFormsState?, _ el: JustHostNode) -> Bool {
    if let e = st?.entry(el), let c = e.checked { return c }
    return justFormHas(el, "checked")
}

nonisolated func justFormRadioGroup(_ el: JustHostNode) -> [JustHostNode] {
    guard let name = justFormAttr(el, "name"), !name.isEmpty else { return [] }
    let owner = justFormOwner(el)
    return justFormCollect(justFormRoot(el)) { x in
        x !== el && justFormTag(x) == "input" && justFormInputType(x) == "radio" && justFormAttr(x, "name") == name && justFormOwner(x) === owner
    }
}

nonisolated func justFormSetCheckedness(_ h: JustHeapPtr, _ el: JustHostNode, _ on: Bool, dirty: Bool) {
    let st = justFormsState(h)
    let wasChecked = justFormCheckedness(st, el)
    let entry = st.make(el)
    entry.checked = on
    if dirty { entry.dirtyChecked = true }
    if on && justFormInputType(el) == "radio" {
        for other in justFormRadioGroup(el) where justFormCheckedness(st, other) {
            st.make(other).checked = false
            st.checkedDidChange?(other, false)
        }
    }
    if wasChecked != on { st.checkedDidChange?(el, on) }
}

// MARK: - select / option (§4.10.7, §4.10.10)

nonisolated func justFormSelectOf(_ opt: JustHostNode) -> JustHostNode? {
    var p = opt.justParent
    if let x = p, justFormTag(x) == "optgroup" { p = x.justParent }
    return justFormTag(p) == "select" ? p : nil
}

nonisolated func justFormOptions(_ sel: JustHostNode) -> [JustHostNode] {
    var out: [JustHostNode] = []
    for k in justFormElementChildren(sel) {
        let t = justFormTag(k)
        if t == "option" { out.append(k) }
        else if t == "optgroup" { for g in justFormElementChildren(k) where justFormTag(g) == "option" { out.append(g) } }
    }
    return out
}

nonisolated func justFormSelectedness(_ st: JustFormsState?, _ o: JustHostNode) -> Bool {
    if let e = st?.entry(o), let s = e.selected { return s }
    return justFormHas(o, "selected")
}

nonisolated func justFormDisplaySize(_ sel: JustHostNode) -> Int {
    if let n = justFormParseNonNeg(justFormAttr(sel, "size")), n > 0 { return n }
    return justFormHas(sel, "multiple") ? 4 : 1
}

/// The selected options, with the single-select rules applied lazily: the last selected one wins; with none, the
/// first enabled option (display size 1), unless script deselected everything.
nonisolated func justFormSelectedOptions(_ st: JustFormsState?, _ sel: JustHostNode) -> [JustHostNode] {
    let os = justFormOptions(sel)
    let picked = os.filter { justFormSelectedness(st, $0) }
    if justFormHas(sel, "multiple") { return picked }
    if let last = picked.last { return [last] }
    if st?.entry(sel)?.selCleared == true { return [] }
    if justFormDisplaySize(sel) > 1 { return [] }
    if let first = os.first(where: { !justFormIsDisabled($0) }) { return [first] }
    return []
}

nonisolated func justFormOptionText(_ o: JustHostNode) -> String {
    var s = ""
    justDOMForEachDescendant(o) { d in
        if d.justKind == .text || d.justKind == .cdataSection {
            // script descendants are skipped (§4.10.10 "text" IDL attribute)
            var p = d.justParent, inScript = false
            while let x = p, x !== o { if justFormTag(x) == "script" { inScript = true; break }; p = x.justParent }
            if !inScript { s += d.justData }
        }
    }
    return justFormCollapse(s)
}
nonisolated func justFormOptionValue(_ o: JustHostNode) -> String { justFormAttr(o, "value") ?? justFormOptionText(o) }

/// Selects `target` (nil = none) in `sel`; others are deselected for a single select or a nil target.
nonisolated func justFormSelectOption(_ h: JustHeapPtr, _ sel: JustHostNode, _ target: JustHostNode?, dirty: Bool, exclusively: Bool = false) {
    let st = justFormsState(h)
    let multiple = justFormHas(sel, "multiple")
    for o in justFormOptions(sel) {
        if let t = target, o === t {
            let e = st.make(o); e.selected = true
            if dirty { e.dirtySelected = true }
        } else if !multiple || target == nil || exclusively {
            if justFormSelectedness(st, o) { st.make(o).selected = false }
        }
    }
    st.make(sel).selCleared = target == nil
    justDOMPage(h).version &+= 1          // selectedOptions / options are live collections
}

// MARK: - Attribute changes, cloning, reset

/// A script write of a content attribute (`justDOMMutated`): clean controls follow their checked / selected
/// attribute again.
nonisolated func justFormsAttributeChanged(_ h: JustHeapPtr, _ el: JustHostNode, _ name: String?) {
    guard name == "checked" || name == "selected" else { return }
    let st = justFormsState(h)
    if name == "checked", justFormTag(el) == "input" {
        if st.entry(el)?.dirtyChecked == true { return }
        st.entry(el)?.checked = nil
        if justFormHas(el, "checked"), justFormInputType(el) == "radio" {
            for g in justFormRadioGroup(el) where justFormCheckedness(st, g) { st.make(g).checked = false }
        }
    } else if name == "selected", justFormTag(el) == "option" {
        guard st.entry(el)?.dirtySelected != true else { return }
        st.entry(el)?.selected = nil
        if justFormHas(el, "selected"), let sel = justFormSelectOf(el), !justFormHas(sel, "multiple") {
            for o in justFormOptions(sel) where o !== el && justFormSelectedness(st, o) { st.make(o).selected = false }
            st.entry(sel)?.selCleared = false
        }
    }
}

/// HTML cloning steps (input / textarea / option): the copy gets the state and dirty flags.
nonisolated func justFormsCloneState(_ h: JustHeapPtr, from: JustHostNode, to: JustHostNode) {
    guard let st = justDOMPage(h).forms, let e = st.entry(from) else { return }
    let t = justFormTag(from)
    guard t == "input" || t == "textarea" || t == "option" else { return }
    let c = st.make(to)
    c.value = e.value; c.valueType = e.valueType; c.dirtyValue = e.dirtyValue
    c.rawValueUnits = e.rawValueUnits
    c.checked = e.checked; c.dirtyChecked = e.dirtyChecked
    c.selected = e.selected; c.dirtySelected = e.dirtySelected
    c.indeterminate = e.indeterminate
}

/// The reset algorithm of one control.
nonisolated func justFormResetControl(_ h: JustHeapPtr, _ el: JustHostNode) {
    let st = justFormsState(h)
    switch justFormTag(el) {
    case "input", "textarea":
        if let e = st.entry(el) {
            e.value = nil; e.dirtyValue = false; e.checked = nil; e.dirtyChecked = false
            e.rawValueUnits = nil
            justTextControlClampSelection(h, el)
            e.userEdited = false; e.badInput = false
        }
    case "select":
        for o in justFormOptions(el) { if let e = st.entry(o) { e.selected = nil; e.dirtySelected = false } }
        st.entry(el)?.selCleared = false
        justDOMPage(h).version &+= 1
    case "output":
        justHTMLOutputReset(h, el)
    default: break
    }
}

// MARK: - Host and WebIDL bindings

nonisolated func justFormControlValue(_ h: JustHeapPtr, _ node: JustHostNode) -> String {
    let state = justDOMPage(h).forms
    switch justFormTag(node) {
    case "input": return justFormInputValue(state, node)
    case "textarea": return justFormAPIValue(justFormTextareaRaw(state, node))
    case "select":
        return justFormSelectedOptions(state, node).first.map(justFormOptionValue) ?? ""
    default: return ""
    }
}

nonisolated func justSetFormControlValue(_ h: JustHeapPtr, _ node: JustHostNode, _ value: String,
                                         userEdited: Bool = false, rawUnits: [UInt16]? = nil) {
    switch justFormTag(node) {
    case "input":
        let type = justFormInputType(node)
        if justTextInputSelectionApplies(type) {
            justSetTextFormValue(h, node, value, inputType: type, userEdited: userEdited, rawUnits: rawUnits)
            return
        }
        guard justFormSetInputValue(h, node, value, type: type) else { return }
        if userEdited {
            let forms = justFormsState(h)
            let entry = forms.make(node)
            entry.userEdited = true
            entry.badInput = !value.isEmpty && justFormNumericTypes.contains(type) &&
                justFormInputValue(forms, node, inputType: type).isEmpty
        }
    case "textarea":
        justSetTextFormValue(h, node, value, inputType: nil, userEdited: userEdited, rawUnits: rawUnits)
        return
    case "select":
        let match = justFormOptions(node).first { justFormOptionValue($0) == value }
        justFormSelectOption(h, node, match, dirty: true, exclusively: true)
    default: return
    }
    justFormNotifyValue(h, node)
}

nonisolated private func justSetTextFormValue(_ h: JustHeapPtr, _ node: JustHostNode, _ value: String,
                                             inputType: String?, userEdited: Bool, rawUnits: [UInt16]?) {
    let forms = justFormsState(h)
    let entry = forms.make(node)
    let before: String?
    if userEdited {
        before = nil
    } else if entry.dirtyValue, entry.valueType == (inputType ?? ""), let value = entry.value {
        before = inputType == nil ? justFormAPIValue(value) : value
    } else if let inputType {
        before = justFormInputValue(forms, node, inputType: inputType)
    } else {
        before = justFormAPIValue(justFormTextareaRaw(forms, node))
    }
    let previousUnits = entry.rawValueUnits
    let units = rawUnits.map { justTextSanitizedUnits(node, $0) }
    let stored: String
    if let units {
        forms.hasRawTextCodeUnits = true
        stored = String(decoding: units, as: UTF16.self)
    } else if let inputType {
        stored = justFormSanitize(node, inputType, value)
    } else {
        stored = value
    }
    entry.value = stored
    entry.valueType = inputType ?? ""
    entry.rawValueUnits = units
    entry.dirtyValue = true
    entry.userEdited = userEdited
    entry.badInput = false

    let effective = inputType == nil ? justFormAPIValue(stored) : stored
    forms.valueDidChange?(node, effective)
    let length = units?.count ?? effective.utf16.count
    if let before {
        if previousUnits != units || !before.utf16.elementsEqual(effective.utf16) {
            justStoreTextSelection(h, node, .init(start: length, end: length), forms: forms, entry: entry,
                                   selectEvent: false, notifyHost: true, refreshHost: true)
        }
    } else {
        justStoreTextSelection(h, node, entry.textSelection.clamped(to: length), forms: forms, entry: entry,
                               selectEvent: false, notifyHost: false, refreshHost: false, establishesSelection: false)
    }
}

nonisolated func justFormNotifyValue(_ h: JustHeapPtr, _ node: JustHostNode) {
    if let callback = justDOMPage(h).forms?.valueDidChange { callback(node, justFormControlValue(h, node)) }
}

nonisolated extension JustContext {
    public func formControlValue(_ node: JustHostNode) -> String {
        live()
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        return justFormControlValue(h, node)
    }

    public func setFormControlValue(_ node: JustHostNode, _ value: String, userEdited: Bool = false) {
        live()
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        if justFormTag(node) == "input", justFormInputType(node) == "file", !value.isEmpty { return }
        justSetFormControlValue(h, node, value, userEdited: userEdited)
    }

    /// A select's selected options as the page sees them (`selectedOptions`), for a host that draws the control.
    /// `formValueDidChange` fires for a select whenever script or the host changes its selection.
    public func formSelectedOptions(_ node: JustHostNode) -> [JustHostNode] {
        live()
        guard justFormTag(node) == "select" else { return [] }
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        return justFormSelectedOptions(justDOMPage(h).forms, node)
    }

    public func resetForm(_ node: JustHostNode) {
        live()
        guard justFormTag(node) == "form" else { return }
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        _ = justFormReset(h, node)
    }

    public var formValueDidChange: ((JustHostNode, String) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.forms?.valueDidChange }
        set {
            live()
            let previous = h.pointee.realm
            justEnterRealm(h, realm)
            defer { justEnterRealm(h, previous) }
            justFormsState(h).valueDidChange = newValue
        }
    }
    public var formCheckedDidChange: ((JustHostNode, Bool) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.forms?.checkedDidChange }
        set {
            live()
            let previous = h.pointee.realm
            justEnterRealm(h, realm)
            defer { justEnterRealm(h, previous) }
            justFormsState(h).checkedDidChange = newValue
        }
    }

    public var formStateDidReset: ((JustHostNode) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.forms?.stateDidReset }
        set {
            live()
            let previous = h.pointee.realm
            justEnterRealm(h, realm)
            defer { justEnterRealm(h, previous) }
            justFormsState(h).stateDidReset = newValue
        }
    }

}

nonisolated func justImpl_HTMLInputElement_get_checked(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool {
    justDOMChecked(h, justDOMN(o))
}

nonisolated func justImpl_HTMLInputElement_set_checked(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Bool) {
    justDOMSetChecked(h, justDOMN(o), value)
}

nonisolated func justImpl_HTMLInputElement_get_indeterminate(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool {
    justDOMPage(h).forms?.entry(justDOMN(o))?.indeterminate ?? false
}

nonisolated func justImpl_HTMLInputElement_set_indeterminate(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Bool) {
    justFormsState(h).make(justDOMN(o)).indeterminate = value
}

nonisolated func justImpl_HTMLTextAreaElement_get_defaultValue(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justDOMTextContent(justDOMN(o)) ?? "")
}

nonisolated func justImpl_HTMLTextAreaElement_set_defaultValue(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    let node = justDOMN(o)
    justDOMSetTextContent(h, node, justDOMStr(h, value))
    justFormNotifyValue(h, node)
}

nonisolated func justImpl_HTMLTextAreaElement_get_textLength(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    UInt32(clamping: justFormControlValue(h, justDOMN(o)).utf16.count)
}

nonisolated func justImpl_HTMLSelectElement_get_selectedIndex(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Int32 {
    justFormSelectionIndex(h, justDOMN(o))
}

nonisolated func justFormSelectionIndex(_ h: JustHeapPtr, _ node: JustHostNode) -> Int32 {
    guard let selected = justFormSelectedOptions(justDOMPage(h).forms, node).first,
          let index = justFormOptions(node).firstIndex(where: { $0 === selected }) else { return -1 }
    return Int32(clamping: index)
}

nonisolated func justImpl_HTMLSelectElement_set_selectedIndex(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ index: Int32) {
    justFormSetSelectionIndex(h, justDOMN(o), index)
}

nonisolated func justFormSetSelectionIndex(_ h: JustHeapPtr, _ node: JustHostNode, _ index: Int32) {
    let options = justFormOptions(node)
    let target = options.indices.contains(Int(index)) ? options[Int(index)] : nil
    justFormSelectOption(h, node, target, dirty: true, exclusively: true)
    justFormNotifyValue(h, node)
}

nonisolated func justImpl_HTMLSelectElement_get_type(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justFormHas(justDOMN(o), "multiple") ? "select-multiple" : "select-one")
}

nonisolated func justImpl_HTMLOptionElement_get_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justFormOptionValue(justDOMN(o)))
}

nonisolated func justImpl_HTMLOptionElement_set_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justReflectSetString(h, o, "value", value)
}

nonisolated func justImpl_HTMLOptionElement_get_text(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justFormOptionText(justDOMN(o)))
}

nonisolated func justImpl_HTMLOptionElement_set_text(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justDOMSetTextContent(h, justDOMN(o), justDOMStr(h, value))
}

nonisolated func justImpl_HTMLOptionElement_get_label(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    let node = justDOMN(o)
    return justDOMNewStr(h, justFormAttr(node, "label") ?? justFormOptionText(node))
}

nonisolated func justImpl_HTMLOptionElement_set_label(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justReflectSetString(h, o, "label", value)
}

nonisolated func justImpl_HTMLOptionElement_get_selected(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool {
    let node = justDOMN(o)
    let state = justDOMPage(h).forms
    if let select = justFormSelectOf(node) { return justFormSelectedOptions(state, select).contains { $0 === node } }
    return justFormSelectedness(state, node)
}

nonisolated func justImpl_HTMLOptionElement_set_selected(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Bool) {
    let node = justDOMN(o)
    let entry = justFormsState(h).make(node)
    entry.dirtySelected = true
    entry.selected = value
    guard let select = justFormSelectOf(node) else { return }
    if value { justFormSelectOption(h, select, node, dirty: true) }
    else { justDOMPage(h).version &+= 1 }
    justFormNotifyValue(h, select)
}

nonisolated func justImpl_HTMLOptionElement_get_index(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Int32 {
    let node = justDOMN(o)
    guard let select = justFormSelectOf(node),
          let index = justFormOptions(select).firstIndex(where: { $0 === node }) else { return 0 }
    return Int32(clamping: index)
}

nonisolated func justImpl_HTMLOptionElement_get_form(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justFormSelectOf(justDOMN(o)).flatMap(justFormOwner))
}

nonisolated func justImpl_HTMLLabelElement_get_form(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justDOMLabeledControl(justDOMN(o)).flatMap(justFormOwner))
}

nonisolated func justImpl_HTMLFormElement_reset(_ h: JustHeapPtr, _ o: JustHTMLElementObject) {
    _ = justFormReset(h, justDOMN(o))
}

nonisolated func justFormReset(_ h: JustHeapPtr, _ form: JustHostNode) -> Bool {
    let state = justFormsState(h)
    let key = ObjectIdentifier(form)
    guard state.resetting.insert(key).inserted else { return false }
    defer { state.resetting.remove(key) }
    guard justDOMFireAt(h, form, JustHostEvent(.event, "reset", bubbles: true, cancelable: true)) else { return false }
    for node in justFormCollect(justFormRoot(form), includeRoot: false, { justFormOwner($0) === form }) {
        justFormResetControl(h, node)
        justDOMPage(h).forms?.stateDidReset?(node)
    }
    return true
}

nonisolated private func justTextControlDOMValue(_ h: JustHeapPtr, _ node: JustHostNode) -> JustValue {
    let value = justFormControlValue(h, node)
    if let forms = justDOMPage(h).forms, forms.hasRawTextCodeUnits,
       let raw = forms.entry(node)?.rawValueUnits, !raw.isEmpty {
        return raw.withUnsafeBufferPointer { justNewStringUnitsNarrowing(h, $0.baseAddress!, $0.count) }
    }
    return justDOMNewStr(h, value)
}

nonisolated func justImpl_HTMLInputElement_get_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justTextControlDOMValue(h, justDOMN(o))
}

nonisolated func justImpl_HTMLInputElement_set_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    let node = justDOMN(o)
    justSetFormControlValue(h, node, justDOMStr(h, value), rawUnits: justTextRawUnits(h, value))
}

nonisolated func justImpl_HTMLTextAreaElement_get_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justTextControlDOMValue(h, justDOMN(o))
}

nonisolated func justImpl_HTMLTextAreaElement_set_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    let node = justDOMN(o)
    justSetFormControlValue(h, node, justDOMStr(h, value), rawUnits: justTextRawUnits(h, value))
}

nonisolated func justImpl_HTMLSelectElement_get_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justFormControlValue(h, justDOMN(o)))
}

nonisolated func justImpl_HTMLSelectElement_set_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justSetFormControlValue(h, justDOMN(o), justDOMStr(h, value))
}

nonisolated func justImpl_HTMLInputElement_get_form(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justFormOwner(justDOMN(o)))
}

nonisolated func justImpl_HTMLTextAreaElement_get_form(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justFormOwner(justDOMN(o)))
}

nonisolated func justImpl_HTMLSelectElement_get_form(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justFormOwner(justDOMN(o)))
}

nonisolated func justImpl_HTMLButtonElement_get_form(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justFormOwner(justDOMN(o)))
}

nonisolated func justImpl_HTMLFieldSetElement_get_form(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justFormOwner(justDOMN(o)))
}
