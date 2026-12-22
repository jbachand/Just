// HTML form submission, form entry construction and the native event bindings.

import Foundation

/// One entry for a form navigation. A File contributes its filename to a text encoding.
public nonisolated struct JustFormSubmissionEntry: Sendable {
    public let name: String
    public let value: String
}

public nonisolated enum JustImplicitFormSubmission: String, Sendable {
    case none, activated, prevented
}

nonisolated func justFormIsSubmitButton(_ node: JustHostNode) -> Bool {
    switch justFormTag(node) {
    case "button":
        let type = justFormLower(justFormAttr(node, "type") ?? "")
        return type != "reset" && type != "button"
    case "input":
        let type = justFormInputType(node)
        return type == "submit" || type == "image"
    default:
        return false
    }
}

nonisolated func justFormControls(_ form: JustHostNode) -> [JustHostNode] {
    justFormCollect(justFormRoot(form), includeRoot: false) { justFormListed.contains(justFormTag($0)) && justFormOwner($0) === form }
}

nonisolated private func justFormValidateSubmitter(_ h: JustHeapPtr, _ form: JustHostNode,
                                                  _ submitter: JustHostNode?, operation: String) -> Bool {
    guard let submitter else { return true }
    guard justFormIsSubmitButton(submitter) else {
        _ = justThrow(h, .typeError, operation + "The specified element is not a submit button.")
        return false
    }
    guard justFormOwner(submitter) === form else {
        justThrowDOMException(h, "NotFoundError", operation + "The specified element is not owned by this form element.")
        return false
    }
    return true
}

nonisolated private func justFormDataList(_ h: JustHeapPtr, _ form: JustHostNode, _ submitter: JustHostNode?) -> JustFormDataList? {
    let state = justDOMPage(h).forms
    let data = JustFormDataList()
    for control in justFormControls(form) {
        if justFormIsDisabled(control) || justFormHasAncestor(control, "datalist") { continue }
        let tag = justFormTag(control)
        let type = tag == "input" ? justFormInputType(control) : ""
        let name = justFormAttr(control, "name") ?? ""
        if type == "image" {
            if control === submitter {
                let prefix = name.isEmpty ? "" : name + "."
                data.entries.append((prefix + "x", .string("0")))
                data.entries.append((prefix + "y", .string("0")))
            }
            continue
        }
        if name.isEmpty { continue }
        switch tag {
        case "input":
            switch type {
            case "checkbox", "radio":
                guard justFormCheckedness(state, control) else { continue }
            case "submit":
                guard control === submitter else { continue }
            case "button", "reset":
                continue
            case "file":
                let empty = justNewBlobValue(h, JustBlobData(bytes: [], type: "application/octet-stream", name: "", lastModified: justFetchNowMs()))
                if empty.isException {
                    for entry in data.entries { if case .file(let file) = entry.value { justFree(h, file) } }
                    return nil
                }
                data.entries.append((name, .file(empty)))
                continue
            default:
                break
            }
            let value = type == "hidden" && justFormLower(name) == "_charset_" ? "UTF-8" : justFormInputValue(state, control)
            data.entries.append((name, .string(value)))
        case "textarea":
            data.entries.append((name, .string(justFormAPIValue(justFormTextareaRaw(state, control)))))
        case "select":
            for option in justFormSelectedOptions(state, control) where !justFormIsDisabled(option) {
                data.entries.append((name, .string(justFormOptionValue(option))))
            }
        case "button":
            if control === submitter { data.entries.append((name, .string(justFormAttr(control, "value") ?? ""))) }
        default:
            break
        }
    }
    return data
}

/// Owned FormData from the successful controls. A formdata listener can change that same entry list.
nonisolated private func justFormConstructData(_ h: JustHeapPtr, _ form: JustHostNode, _ submitter: JustHostNode?,
                                              newTarget: JustValue = .undefined) -> JustValue {
    let state = justFormsState(h)
    let key = ObjectIdentifier(form)
    guard state.constructingData.insert(key).inserted else {
        return justThrowDOMException(h, "InvalidStateError", "The form is already constructing its entry list.")
    }
    defer { state.constructingData.remove(key) }
    guard let list = justFormDataList(h, form, submitter) else { return .exception }
    let data = justNewFormDataValue(h, list, newTarget: newTarget)
    guard data.isObj, justIDLInterfaceId(h, "FormDataEvent") != nil, let target = justDOMWrapIfAny(h, form) else { return data }
    defer { justFree(h, target) }
    let event = JustFormDataEventImpl()
    event.data = justDupped(data)
    let type = justNewStringASCII(h, "formdata")
    justEventInit(h, event, type: type, bubbles: true, cancelable: false, trusted: true)
    justFree(h, type)
    let value = justImplNewWrapper(h, "FormDataEvent", event)
    if value.isException { justFree(h, data); return value }
    defer { justFree(h, value) }
    _ = justDispatchHostEvent(h, target: target, event: value)
    return data
}

nonisolated func justFormDataFromConstructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ formValue: JustValue,
                                            _ submitterValue: JustValue) -> JustValue {
    guard let form = justDOMHostNode(h, formValue), justFormTag(form) == "form" else {
        return justThrow(h, .typeError, "Argument 1 ('form') to the FormData constructor must be an instance of HTMLFormElement")
    }
    let submitter = justDOMHostNode(h, submitterValue)
    if !submitterValue.isUndefinedOrNull && submitter == nil {
        return justThrow(h, .typeError, "Argument 2 ('submitter') to the FormData constructor must be an instance of HTMLElement")
    }
    guard justFormValidateSubmitter(h, form, submitter, operation: "Failed to construct 'FormData': ") else { return .exception }
    return justFormConstructData(h, form, submitter, newTarget: newTarget)
}

nonisolated private func justFormCanNavigate(_ h: JustHeapPtr, _ form: JustHostNode) -> Bool {
    guard let document = form.justOwnerDocument, justDOMRoot(form) === document else { return false }
    return justDOMEventPage(h, for: document) != nil
}

nonisolated private func justFormFireSubmit(_ h: JustHeapPtr, _ form: JustHostNode, _ submitter: JustHostNode?) -> Bool {
    guard let target = justDOMWrapIfAny(h, form) else { return false }
    defer { justFree(h, target) }
    let e = JustSubmitEventImpl()
    e.submitter = justDOMWrapOrNull(h, submitter)
    let type = justNewStringASCII(h, "submit")
    justEventInit(h, e, type: type, bubbles: true, cancelable: true, trusted: true)
    justFree(h, type)
    let event = justImplNewWrapper(h, "SubmitEvent", e)
    if event.isException { justLoopReport(h); return false }
    defer { justFree(h, event) }
    return justDispatchHostEvent(h, target: target, event: event) == true
}

nonisolated func justFormSubmit(_ h: JustHeapPtr, _ form: JustHostNode, submitter: JustHostNode?, legacy: Bool = false) {
    let state = justFormsState(h)
    let key = ObjectIdentifier(form)
    guard justFormCanNavigate(h, form), !state.constructingData.contains(key),
          legacy || state.submitting.insert(key).inserted else { return }
    defer { if !legacy { state.submitting.remove(key) } }
    if !legacy {
        let noValidate = justFormHas(form, "novalidate") || submitter.map { justFormHas($0, "formnovalidate") } == true
        guard (noValidate || justFormCheckValidity(h, form, report: true)),
              justFormFireSubmit(h, form, submitter), !justLoopTerminated(h), justFormCanNavigate(h, form) else { return }
    }
    let method = justFormLower(submitter.flatMap { justFormAttr($0, "formmethod") } ?? justFormAttr(form, "method") ?? "")
    if method == "dialog" {
        var parent = form.justParent
        while let node = parent {
            if justFormTag(node) == "dialog" {
                if justFormHas(node, "open") {
                    justFormSetAttr(h, node, "open", nil)
                    justDOMFireAt(h, node, JustHostEvent(.event, "close"))
                }
                return
            }
            parent = node.justParent
        }
        return
    }
    var entries: [JustFormSubmissionEntry] = []
    if justIDLInterfaceId(h, "FormData") != nil {
        let data = justFormConstructData(h, form, submitter)
        defer { justFree(h, data) }
        guard !data.isException else { justLoopReport(h); return }
        if let data = justFormDataIfFormData(h, data) {
            entries = data.entries.map { entry in
                let text: String
                switch entry.value {
                case .string(let string): text = string
                case .file(let file): text = justBlobDataOf(file.objPtr).name ?? ""
                }
                return JustFormSubmissionEntry(name: entry.name, value: text)
            }
        }
    }
    guard !justLoopTerminated(h), justFormCanNavigate(h, form) else { return }
    _ = justInteractionStateIfAny(h)?.host?.justSubmitForm(form, submitter: submitter, entries: entries)
}

nonisolated func justImpl_HTMLFormElement_submit(_ h: JustHeapPtr, _ object: JustHTMLElementObject) {
    justFormSubmit(h, justDOMN(object), submitter: nil, legacy: true)
}
nonisolated func justImpl_HTMLFormElement_requestSubmit(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ submitter: JustHTMLElementObject?) {
    let form = justDOMN(object)
    let node = submitter.map(justDOMN)
    guard justFormValidateSubmitter(h, form, node, operation: "Failed to execute 'requestSubmit' on 'HTMLFormElement': ") else { return }
    justFormSubmit(h, form, submitter: node)
}

nonisolated extension JustContext {
    /// Handles Enter's default action after keyboard listeners allowed it.
    public func implicitlySubmitForm(for control: JustHostNode) -> JustImplicitFormSubmission {
        live()
        let saved = h.pointee.realm
        justEnterRealm(h, realm)
        runtime.depth += 1
        defer { runtime.depth -= 1; justEnterRealm(h, saved) }
        guard let form = justFormOwner(control), justFormCanNavigate(h, form) else { return .none }
        let controls = justFormControls(form)
        if let button = controls.first(where: justFormIsSubmitButton) {
            guard !justFormIsDisabled(button) else { return .none }
            var click = JustHostEvent(.pointer, "click", bubbles: true, cancelable: true, composed: true)
            click.view = global
            click.pointerId = -1
            return justDOMFireAt(h, button, click) ? .activated : .prevented
        }
        let blocking = controls.filter { justFormTag($0) == "input" && justFormImplicitBlockingTypes.contains(justFormInputType($0)) }
        guard blocking.count <= 1 else { return .none }
        justFormSubmit(h, form, submitter: nil)
        return .activated
    }
}

nonisolated private let justFormImplicitBlockingTypes: Set<String> = [
    "text", "search", "url", "tel", "email", "password", "date", "month", "week", "time", "datetime-local", "number",
]

nonisolated private final class JustSubmitEventImpl: JustEventImpl {
    var submitter: JustValue = .null
    override func release(_ h: JustHeapPtr) { justFree(h, submitter); super.release(h) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, submitter)
        super.trace(visit, ctx)
    }
}

nonisolated private final class JustFormDataEventImpl: JustEventImpl {
    var data: JustValue = .undefined
    override func release(_ h: JustHeapPtr) { justFree(h, data); super.release(h) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, data)
        super.trace(visit, ctx)
    }
}

nonisolated func justImpl_SubmitEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                 _ init_: JustIDLDict_SubmitEventInit) -> JustValue {
    let e = JustSubmitEventImpl()
    e.submitter = init_.submitter.map { justDupped(.obj($0)) } ?? .null
    justEventInit(h, e, type: type, bubbles: init_.bubbles, cancelable: init_.cancelable, composed: init_.composed, trusted: false)
    return justImplNewWrapper(h, "SubmitEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_SubmitEvent_get_submitter(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justDupped(justImplOf(object, JustSubmitEventImpl.self).submitter)
}

nonisolated func justImpl_FormDataEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                   _ init_: JustIDLDict_FormDataEventInit) -> JustValue {
    let e = JustFormDataEventImpl()
    e.data = init_.formData.map { justDupped(.obj($0)) } ?? .undefined
    justEventInit(h, e, type: type, bubbles: init_.bubbles, cancelable: init_.cancelable, composed: init_.composed, trusted: false)
    return justImplNewWrapper(h, "FormDataEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_FormDataEvent_get_formData(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justDupped(justImplOf(object, JustFormDataEventImpl.self).data)
}
