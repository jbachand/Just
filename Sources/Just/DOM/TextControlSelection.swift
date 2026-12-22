/// The text selection in UTF-16 offsets, as used by the DOM and the native editor.
public nonisolated struct JustTextControlSelection: Equatable, Sendable {
    public enum Direction: String, Sendable { case none, forward, backward }
    public var start: Int
    public var end: Int
    public var direction: Direction

    public init(start: Int, end: Int, direction: Direction = .none) {
        self.start = start
        self.end = end
        self.direction = direction
    }

    func clamped(to length: Int) -> Self {
        let end = min(max(0, self.end), length)
        return Self(start: min(max(0, start), end), end: end, direction: direction)
    }
}

nonisolated func justTextSelectionApplies(_ node: JustHostNode) -> Bool {
    switch justFormTag(node) {
    case "textarea": return true
    case "input": return justTextInputSelectionApplies(justFormInputType(node))
    default: return false
    }
}

nonisolated func justTextInputSelectionApplies(_ type: String) -> Bool {
    switch type {
    case "text", "search", "tel", "url", "password": return true
    default: return false
    }
}

nonisolated func justTextSelectionUIApplies(_ node: JustHostNode) -> Bool {
    if justTextSelectionApplies(node) { return true }
    guard justFormTag(node) == "input" else { return false }
    let type = justFormInputType(node)
    return type == "email" || type == "number"
}

nonisolated private func justTextSelectionAllowed(_ h: JustHeapPtr, _ node: JustHostNode) -> Bool {
    if justTextSelectionApplies(node) { return true }
    justThrowDOMException(h, "InvalidStateError", "This input type does not support text selection.")
    return false
}

nonisolated func justTextValueLength(_ h: JustHeapPtr, _ node: JustHostNode) -> Int {
    if let raw = justDOMPage(h).forms?.entry(node)?.rawValueUnits { return raw.count }
    return justFormControlValue(h, node).utf16.count
}

nonisolated func justTextSelection(_ h: JustHeapPtr, _ node: JustHostNode) -> JustTextControlSelection {
    justDOMPage(h).forms?.entry(node)?.textSelection ?? .init(start: 0, end: 0)
}

nonisolated private let justTextSelectionTaskKind: UInt16 = 0x0809

nonisolated private final class JustTextSelectionTask {
    weak var page: JustDOMPage?
    let node: JustHostNode
    let realm: UInt8
    let selectionChange: Bool

    init(_ h: JustHeapPtr, node: JustHostNode, selectionChange: Bool) {
        page = justDOMPage(h)
        self.node = node
        realm = h.pointee.realm.pointee.index
        self.selectionChange = selectionChange
    }
}

nonisolated private let justTextSelectionTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let task = Unmanaged<JustTextSelectionTask>.fromOpaque(payload).takeRetainedValue()
    guard run, let page = task.page else { return }
    let h = justHeap(hp)
    guard let r = h.pointee.realms[Int(task.realm)], justHostStateIfAny(r)?.page === page else { return }
    let previous = h.pointee.realm
    justEnterRealm(h, r)
    defer { justEnterRealm(h, previous) }
    if task.selectionChange { page.forms?.entry(task.node)?.selectionChangePending = false }
    justDOMFireAt(h, task.node, JustHostEvent(.event, task.selectionChange ? "selectionchange" : "select", bubbles: true))
}

nonisolated private func justQueueTextSelectionEvent(_ h: JustHeapPtr, _ node: JustHostNode, change: Bool) {
    justSetTaskHandler(h, kind: justTextSelectionTaskKind, justTextSelectionTaskHandler)
    let task = JustTextSelectionTask(h, node: node, selectionChange: change)
    justPostTask(h, kind: justTextSelectionTaskKind, payload: Unmanaged.passRetained(task).toOpaque())
}

nonisolated func justSetTextSelection(_ h: JustHeapPtr, _ node: JustHostNode, _ range: JustTextControlSelection,
                                      length: Int, selectEvent: Bool = true, notifyHost: Bool = true,
                                      refreshHost: Bool = false, establishesSelection: Bool = true) {
    let forms = justFormsState(h)
    justStoreTextSelection(h, node, range.clamped(to: length), forms: forms, entry: forms.make(node),
                           selectEvent: selectEvent, notifyHost: notifyHost, refreshHost: refreshHost,
                           establishesSelection: establishesSelection)
}

nonisolated func justStoreTextSelection(_ h: JustHeapPtr, _ node: JustHostNode, _ bounded: JustTextControlSelection,
                                        forms: JustFormsState, entry: JustFormControlState, selectEvent: Bool,
                                        notifyHost: Bool, refreshHost: Bool, establishesSelection: Bool = true) {
    let newlyEstablished = establishesSelection && !entry.hasEstablishedTextSelection
    if newlyEstablished { entry.hasEstablishedTextSelection = true }
    guard entry.textSelection != bounded else {
        if notifyHost, refreshHost || newlyEstablished { forms.selectionDidChange?(node, bounded) }
        return
    }
    entry.textSelection = bounded
    if selectEvent { justQueueTextSelectionEvent(h, node, change: false) }
    if !entry.selectionChangePending {
        entry.selectionChangePending = true
        justQueueTextSelectionEvent(h, node, change: true)
    }
    if notifyHost { forms.selectionDidChange?(node, bounded) }
}

nonisolated func justTextControlClampSelection(_ h: JustHeapPtr, _ node: JustHostNode) {
    guard let entry = justDOMPage(h).forms?.entry(node), justTextSelectionUIApplies(node) else { return }
    justSetTextSelection(h, node, entry.textSelection, length: justTextValueLength(h, node), selectEvent: false,
                         establishesSelection: false)
}

nonisolated extension JustContext {
    public var formTextSelectionDidChange: ((JustHostNode, JustTextControlSelection) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.forms?.selectionDidChange }
        set {
            live()
            withRealm { justFormsState(h).selectionDidChange = newValue }
        }
    }

    public func formTextSelection(_ node: JustHostNode) -> JustTextControlSelection? {
        live()
        return withRealm { justTextSelectionApplies(node) ? justTextSelection(h, node) : nil }
    }

    /// Selection to apply to a new native editor. An untouched control leaves the initial caret to its editor.
    public func formTextSelectionForNativeEditor(_ node: JustHostNode) -> JustTextControlSelection? {
        live()
        return withRealm {
            guard justTextSelectionUIApplies(node), let entry = justDOMPage(h).forms?.entry(node),
                  entry.hasEstablishedTextSelection else { return nil }
            return entry.textSelection
        }
    }

    public func hostTextSelectionChanged(_ node: JustHostNode, _ selection: JustTextControlSelection,
                                         initial: Bool = false) {
        live()
        withRealm {
            guard justTextSelectionUIApplies(node) else { return }
            let forms = justFormsState(h)
            let entry = forms.make(node)
            guard !initial || !entry.hasEstablishedTextSelection else { return }
            let before = entry.textSelection
            var after = selection.clamped(to: justTextValueLength(h, node))
            if after.direction == .none, before.start == after.start, before.end == after.end {
                after.direction = before.direction
            }
            justStoreTextSelection(h, node, after, forms: forms, entry: entry, selectEvent: !initial,
                                   notifyHost: false, refreshHost: false)
        }
    }
}

nonisolated private func justTextSelectionDirection(_ h: JustHeapPtr, _ value: JustValue) -> JustTextControlSelection.Direction {
    if value.isUndefinedOrNull { return .none }
    return .init(rawValue: justDOMStr(h, value)) ?? .none
}

nonisolated private func justTextSetEndpoint(_ h: JustHeapPtr, _ node: JustHostNode, _ value: UInt32?, start: Bool) {
    guard justTextSelectionAllowed(h, node) else { return }
    var selection = justTextSelection(h, node)
    let offset = Int(value ?? 0)
    if start {
        selection.start = offset
        selection.end = max(selection.end, offset)
    } else {
        selection.end = offset
    }
    justSetTextSelection(h, node, selection, length: justTextValueLength(h, node))
}

nonisolated private func justTextSelect(_ h: JustHeapPtr, _ node: JustHostNode) {
    // Email and number have no DOM offsets and only expose selectable text
    // while the app presents their native editor.
    guard justTextSelectionApplies(node) ||
          (justDOMFocused(h) === node && justTextSelectionUIApplies(node)) else { return }
    let length = justTextValueLength(h, node)
    justSetTextSelection(h, node, .init(start: 0, end: length), length: length)
}

nonisolated func justTextRawUnits(_ h: JustHeapPtr, _ value: JustValue) -> [UInt16]? {
    let units = justStringUnits(h, value)
    guard let wide = units.utf16 else { return nil }
    let source = UnsafeBufferPointer(start: wide, count: units.count)
    var awaitingLow = false
    for unit in source {
        if awaitingLow {
            if !(0xDC00...0xDFFF).contains(unit) { return Array(source) }
            awaitingLow = false
        } else if (0xD800...0xDBFF).contains(unit) {
            awaitingLow = true
        } else if (0xDC00...0xDFFF).contains(unit) {
            return Array(source)
        }
    }
    return awaitingLow ? Array(source) : nil
}

nonisolated func justTextSanitizedUnits(_ node: JustHostNode, _ units: [UInt16]) -> [UInt16] {
    if justFormTag(node) == "textarea" {
        var result: [UInt16] = []
        result.reserveCapacity(units.count)
        var afterCR = false
        for unit in units {
            if unit != 10 || !afterCR { result.append(unit == 13 ? 10 : unit) }
            afterCR = unit == 13
        }
        return result
    }
    let singleLine = units.filter { $0 != 10 && $0 != 13 }
    if justFormInputType(node) == "url" {
        let asciiSpace: Set<UInt16> = [9, 10, 12, 13, 32]
        guard let first = singleLine.firstIndex(where: { !asciiSpace.contains($0) }),
              let last = singleLine.lastIndex(where: { !asciiSpace.contains($0) }) else { return [] }
        return Array(singleLine[first...last])
    }
    return singleLine
}

nonisolated private func justTextReplace(_ h: JustHeapPtr, _ node: JustHostNode, _ replacement: JustValue,
                                         _ startArg: UInt32?, _ endArg: UInt32?, _ mode: Int) {
    guard justTextSelectionAllowed(h, node) else { return }
    let forms = justFormsState(h)
    let entry = forms.make(node)
    let oldValue = justFormControlValue(h, node)
    var units = entry.rawValueUnits ?? Array(oldValue.utf16)
    let selection = entry.textSelection
    let requestedStart = startArg.map(Int.init) ?? selection.start
    let requestedEnd = endArg.map(Int.init) ?? selection.end
    entry.dirtyValue = true
    entry.value = oldValue
    if justFormTag(node) == "input" { entry.valueType = justFormInputType(node) }
    guard requestedStart <= requestedEnd else {
        justThrowDOMException(h, "IndexSizeError", "The replacement range ends before it starts.")
        return
    }
    let start = min(requestedStart, units.count)
    let end = min(requestedEnd, units.count)
    let added = justStringUnits(h, replacement)
    units.replaceSubrange(start..<end, with: (0..<added.count).map { added[$0] })
    units = justTextSanitizedUnits(node, units)
    let result = String(decoding: units, as: UTF16.self)
    entry.value = result
    entry.rawValueUnits = result.utf16.elementsEqual(units) ? nil : units
    if entry.rawValueUnits != nil { forms.hasRawTextCodeUnits = true }
    entry.userEdited = false
    entry.badInput = false

    let insertedEnd = start + added.count
    let next: JustTextControlSelection
    switch mode {
    case 0: next = .init(start: start, end: insertedEnd)
    case 1: next = .init(start: start, end: start)
    case 2: next = .init(start: insertedEnd, end: insertedEnd)
    default:
        let delta = added.count - (end - start)
        let left = selection.start > end ? selection.start + delta : min(selection.start, start)
        let right = selection.end > end ? selection.end + delta : (selection.end > start ? insertedEnd : selection.end)
        next = .init(start: left, end: right)
    }
    justFormNotifyValue(h, node)
    justSetTextSelection(h, node, next, length: units.count, refreshHost: true)
}

// MARK: - HTMLInputElement bindings

nonisolated func justImpl_HTMLInputElement_get_selectionStart(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32? {
    let node = justDOMN(o)
    return justTextSelectionApplies(node) ? UInt32(clamping: justTextSelection(h, node).start) : nil
}
nonisolated func justImpl_HTMLInputElement_set_selectionStart(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: UInt32?) {
    justTextSetEndpoint(h, justDOMN(o), value, start: true)
}
nonisolated func justImpl_HTMLInputElement_get_selectionEnd(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32? {
    let node = justDOMN(o)
    return justTextSelectionApplies(node) ? UInt32(clamping: justTextSelection(h, node).end) : nil
}
nonisolated func justImpl_HTMLInputElement_set_selectionEnd(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: UInt32?) {
    justTextSetEndpoint(h, justDOMN(o), value, start: false)
}
nonisolated func justImpl_HTMLInputElement_get_selectionDirection(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    let node = justDOMN(o)
    return justTextSelectionApplies(node) ? justDOMNewStr(h, justTextSelection(h, node).direction.rawValue) : .null
}
nonisolated func justImpl_HTMLInputElement_set_selectionDirection(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    let node = justDOMN(o)
    guard justTextSelectionAllowed(h, node) else { return }
    var range = justTextSelection(h, node)
    range.direction = justTextSelectionDirection(h, value)
    justSetTextSelection(h, node, range, length: justTextValueLength(h, node))
}
nonisolated func justImpl_HTMLInputElement_select(_ h: JustHeapPtr, _ o: JustHTMLElementObject) {
    justTextSelect(h, justDOMN(o))
}
nonisolated func justImpl_HTMLInputElement_setSelectionRange(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ start: UInt32, _ end: UInt32, _ direction: JustValue) {
    let node = justDOMN(o)
    guard justTextSelectionAllowed(h, node) else { return }
    let range = JustTextControlSelection(start: Int(start), end: Int(end), direction: justTextSelectionDirection(h, direction))
    justSetTextSelection(h, node, range, length: justTextValueLength(h, node))
}
nonisolated func justImpl_HTMLInputElement_setRangeText_0(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ replacement: JustValue) {
    justTextReplace(h, justDOMN(o), replacement, nil, nil, 3)
}
nonisolated func justImpl_HTMLInputElement_setRangeText_1(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ replacement: JustValue, _ start: UInt32, _ end: UInt32, _ mode: Int) {
    justTextReplace(h, justDOMN(o), replacement, start, end, mode)
}

// MARK: - HTMLTextAreaElement bindings

nonisolated func justImpl_HTMLTextAreaElement_get_selectionStart(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32? {
    let node = justDOMN(o)
    return justTextSelectionApplies(node) ? UInt32(clamping: justTextSelection(h, node).start) : nil
}
nonisolated func justImpl_HTMLTextAreaElement_set_selectionStart(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: UInt32?) {
    justTextSetEndpoint(h, justDOMN(o), value, start: true)
}
nonisolated func justImpl_HTMLTextAreaElement_get_selectionEnd(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32? {
    let node = justDOMN(o)
    return justTextSelectionApplies(node) ? UInt32(clamping: justTextSelection(h, node).end) : nil
}
nonisolated func justImpl_HTMLTextAreaElement_set_selectionEnd(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: UInt32?) {
    justTextSetEndpoint(h, justDOMN(o), value, start: false)
}
nonisolated func justImpl_HTMLTextAreaElement_get_selectionDirection(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    let node = justDOMN(o)
    return justTextSelectionApplies(node) ? justDOMNewStr(h, justTextSelection(h, node).direction.rawValue) : .null
}
nonisolated func justImpl_HTMLTextAreaElement_set_selectionDirection(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    let node = justDOMN(o)
    guard justTextSelectionAllowed(h, node) else { return }
    var range = justTextSelection(h, node)
    range.direction = justTextSelectionDirection(h, value)
    justSetTextSelection(h, node, range, length: justTextValueLength(h, node))
}
nonisolated func justImpl_HTMLTextAreaElement_select(_ h: JustHeapPtr, _ o: JustHTMLElementObject) {
    justTextSelect(h, justDOMN(o))
}
nonisolated func justImpl_HTMLTextAreaElement_setSelectionRange(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ start: UInt32, _ end: UInt32, _ direction: JustValue) {
    let node = justDOMN(o)
    guard justTextSelectionAllowed(h, node) else { return }
    let range = JustTextControlSelection(start: Int(start), end: Int(end), direction: justTextSelectionDirection(h, direction))
    justSetTextSelection(h, node, range, length: justTextValueLength(h, node))
}
nonisolated func justImpl_HTMLTextAreaElement_setRangeText_0(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ replacement: JustValue) {
    justTextReplace(h, justDOMN(o), replacement, nil, nil, 3)
}
nonisolated func justImpl_HTMLTextAreaElement_setRangeText_1(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ replacement: JustValue, _ start: UInt32, _ end: UInt32, _ mode: Int) {
    justTextReplace(h, justDOMN(o), replacement, start, end, mode)
}
