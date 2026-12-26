import Foundation

// Autonomous custom elements in the Window's registry (HTML §4.13).
private nonisolated let justCustomCallbackNames: [StaticString] = [
    "connectedCallback", "disconnectedCallback", "adoptedCallback", "attributeChangedCallback"
]

nonisolated final class JustCustomElementDefinition {
    let name: String
    let constructor: JustValue
    let callbacks: [String: JustValue]
    let observedAttributes: Set<String>
    // A nil entry records that HTMLElement's constructor already consumed the current upgrade.
    var construction = [JustHostNode?]()

    init(name: String, constructor: JustValue, callbacks: [String: JustValue], observedAttributes: Set<String>) {
        self.name = name
        self.constructor = justDupped(constructor)
        self.callbacks = callbacks
        self.observedAttributes = observedAttributes
    }

    func release(_ h: JustHeapPtr) {
        justFree(h, constructor)
        for value in callbacks.values { justFree(h, value) }
    }
}

nonisolated final class JustCustomElementRegistry {
    var definitions: [String: JustCustomElementDefinition] = [:]
    var constructors: [UInt64: JustCustomElementDefinition] = [:]
    var pending: [String: JustValue] = [:]
    var defining = false
    var hasAdoptedElements = false
    var hasElements: Bool { hasAdoptedElements || !definitions.isEmpty }
    private var reactions: [() -> Void]?

    func scope<T>(_ body: () -> T) -> T {
        if reactions != nil { return body() }
        reactions = []
        let result = body()
        let batch = reactions ?? []
        reactions = nil
        for reaction in batch { reaction() }
        return result
    }

    func enqueue(_ reaction: @escaping () -> Void) {
        if reactions != nil { reactions?.append(reaction) }
        else { reaction() }
    }

    func release(_ h: JustHeapPtr) {
        for record in definitions.values { record.release(h) }
        for promise in pending.values { justFree(h, promise) }
        definitions.removeAll()
        constructors.removeAll()
        pending.removeAll()
        reactions = nil
    }
}

@inline(__always) private nonisolated func justCustomRegistryIfAny(_ h: JustHeapPtr) -> JustCustomElementRegistry? {
    justHostStateIfAny(h.pointee.realm)?.page?.customElements
}

@inline(__always) nonisolated func justCustomElementsDefined(_ h: JustHeapPtr) -> Bool {
    justCustomRegistryIfAny(h)?.hasElements == true
}

private nonisolated func justCustomRegistry(_ h: JustHeapPtr) -> JustCustomElementRegistry {
    let page = justDOMPage(h)
    if let registry = page.customElements { return registry }
    let registry = JustCustomElementRegistry()
    page.customElements = registry
    return registry
}

@inline(__always) nonisolated func justCustomReactions<T>(_ h: JustHeapPtr, _ body: () -> T) -> T {
    guard let registry = justCustomRegistryIfAny(h), registry.hasElements else { return body() }
    return registry.scope(body)
}

private nonisolated func justCustomTree(_ root: JustHostNode) -> [JustHostNode] {
    var elements: [JustHostNode] = [], stack = [root]
    while let node = stack.popLast() {
        if node.justKind == .element && justDOMIsHTML(node) && node.justLocalName.contains("-") {
            elements.append(node)
        }
        stack.append(contentsOf: justDOMChildren(node).reversed())
        if let shadow = node.justAttachedShadowRoot { stack.append(shadow) }
    }
    return elements
}

private nonisolated func justCustomBox(_ h: JustHeapPtr, _ node: JustHostNode) -> JustDOMNodeBox? {
    guard node.justKind == .element, justDOMIsHTML(node), node.justLocalName.contains("-") else { return nil }
    if let bits = justDOMPage(h).wrappers[ObjectIdentifier(node)] {
        return justImplOf(JustValue(bits: bits).objPtr, JustDOMNodeBox.self)
    }
    guard let value = justDOMWrapperInOtherRealm(h, ObjectIdentifier(node)) else { return nil }
    defer { justFree(h, value) }
    return justImplOf(value.objPtr, JustDOMNodeBox.self)
}

private nonisolated func justCustomCall(_ h: JustHeapPtr, _ definition: JustCustomElementDefinition,
                                       _ node: JustHostNode, _ name: String, args: [JustValue] = []) {
    defer { for value in args { justFree(h, value) } }
    guard let callback = definition.callbacks[name] else { return }
    let receiver = justDOMWrap(h, node)
    guard receiver.isObj else { justLoopReport(h); return }
    defer { justFree(h, receiver) }
    let result = args.withUnsafeBufferPointer { justCall(h, callback, receiver, $0.baseAddress, $0.count) }
    if result.isException { justLoopReport(h) }
    else { justFree(h, result) }
}

private nonisolated func justCustomAttribute(_ h: JustHeapPtr, _ record: JustCustomElementDefinition,
                                            _ node: JustHostNode, _ attribute: JustHostAttribute,
                                            was: String?, now: String?) {
    guard record.observedAttributes.contains(attribute.localName) else { return }
    justCustomCall(h, record, node, "attributeChangedCallback", args: [
        justNewString(h, attribute.localName), was.map { justNewString(h, $0) } ?? .null,
        now.map { justNewString(h, $0) } ?? .null, attribute.namespaceURI.map { justNewString(h, $0) } ?? .null
    ])
}

nonisolated func justCustomAttributeChanged(_ h: JustHeapPtr, _ node: JustHostNode,
                                            _ attribute: JustHostAttribute, oldValue: String?, removed: Bool) {
    guard let registry = justCustomRegistryIfAny(h), let record = justCustomBox(h, node)?.customElement,
          record.observedAttributes.contains(attribute.localName) else { return }
    registry.enqueue { justCustomAttribute(h, record, node, attribute, was: oldValue, now: removed ? nil : attribute.value) }
}

nonisolated func justCustomDisconnected(_ h: JustHeapPtr, _ node: JustHostNode) {
    guard let registry = justCustomRegistryIfAny(h), registry.hasElements else { return }
    for child in justCustomTree(node) {
        guard let record = justCustomBox(h, child)?.customElement, record.callbacks["disconnectedCallback"] != nil else { continue }
        registry.enqueue { justCustomCall(h, record, child, "disconnectedCallback") }
    }
}

nonisolated func justCustomConnected(_ h: JustHeapPtr, _ root: JustHostNode) {
    guard let registry = justCustomRegistryIfAny(h), registry.hasElements,
          justDOMRoot(root, composed: true).justKind == .document else { return }
    for node in justCustomTree(root) {
        if let record = justCustomBox(h, node)?.customElement {
            if record.callbacks["connectedCallback"] != nil {
                registry.enqueue { justCustomCall(h, record, node, "connectedCallback") }
            }
        } else if let record = registry.definitions[node.justLocalName], justDOMCurrentDocument(h) === node.justOwnerDocument {
            registry.enqueue { _ = justCustomUpgrade(h, record, node, synchronousCreation: false) }
        }
    }
}

/// HTML "create an element for a token" with a definition (§13.2.6.1, "will execute script"): the parser's elements
/// whose name has a definition are upgraded. The app's parser builds the tree without the runtime, so they are found
/// when its insertions are replayed (`justScriptNoteParserInsertions`, before each parser-inserted script and when
/// parsing finishes): an element defined before it was parsed is constructed (its shadow root attached, its
/// callbacks run) before the next script sees it. Before, only `define()` after the parse (or a script insertion)
/// upgraded, so such elements were never constructed. `JUST_CUSTOM_PARSER_UPGRADE_LEGACY=1` = old;
/// `JUST_CUSTOM_PARSER_UPGRADE_DEBUG=1` prints each upgrade.
nonisolated let justCustomParserUpgradeLegacy = ProcessInfo.processInfo.environment["JUST_CUSTOM_PARSER_UPGRADE_LEGACY"] == "1"
nonisolated let justCustomParserUpgradeDebug = ProcessInfo.processInfo.environment["JUST_CUSTOM_PARSER_UPGRADE_DEBUG"] == "1"

/// `JustContext.customElementDefinedHook` (HostDOM.swift): `JUST_CUSTOM_DEFINED_HOOK_LEGACY=1` = never called.
nonisolated let justCustomDefinedHookLegacy = ProcessInfo.processInfo.environment["JUST_CUSTOM_DEFINED_HOOK_LEGACY"] == "1"

nonisolated func justCustomParserUpgradesWanted(_ h: JustHeapPtr) -> Bool {
    !justCustomParserUpgradeLegacy && justCustomRegistryIfAny(h)?.definitions.isEmpty == false
}

nonisolated func justCustomParserCreated(_ h: JustHeapPtr, _ nodes: [JustHostNode]) {
    guard let registry = justCustomRegistryIfAny(h), !registry.definitions.isEmpty else { return }
    if justCustomParserUpgradeDebug { print("[JustCustomElements] parser-created check \(nodes.map { $0.justLocalName }) cur=\(justDOMCurrentDocument(h) != nil)") }
    registry.scope {
        for node in nodes where node.justKind == .element && justDOMIsHTML(node) && node.justLocalName.contains("-") {
            guard let record = registry.definitions[node.justLocalName], justCustomBox(h, node)?.customElement == nil,
                  justDOMCurrentDocument(h) === node.justOwnerDocument else { continue }
            if justCustomParserUpgradeDebug { print("[JustCustomElements] parser-created <\(node.justLocalName)> upgraded") }
            registry.enqueue { _ = justCustomUpgrade(h, record, node, synchronousCreation: false) }
        }
    }
}

nonisolated func justCustomAdopted(_ h: JustHeapPtr, _ root: JustHostNode, oldDocument: JustHostNode, newDocument: JustHostNode) {
    guard justCustomElementsDefined(h) || justDOMEventPage(h, for: oldDocument)?.customElements?.hasElements == true else { return }
    for node in justCustomTree(root) {
        guard let definition = justCustomBox(h, node)?.customElement else { continue }
        let registry = justCustomRegistry(h)
        registry.hasAdoptedElements = true
        if definition.callbacks["adoptedCallback"] != nil {
            registry.enqueue {
                justCustomCall(h, definition, node, "adoptedCallback",
                               args: [justDOMWrap(h, oldDocument), justDOMWrap(h, newDocument)])
            }
        }
    }
}

private nonisolated func justCustomUpgrade(_ h: JustHeapPtr, _ record: JustCustomElementDefinition,
                                          _ node: JustHostNode, synchronousCreation: Bool) -> Bool {
    let wrapper = justDOMWrap(h, node)
    guard wrapper.isObj else { justLoopReport(h); return false }
    defer { justFree(h, wrapper) }
    let box = justImplOf(wrapper.objPtr, JustDOMNodeBox.self)
    guard box.customElement == nil, !box.customElementUpgradeAttempted else { return true }
    box.customElementUpgradeAttempted = true

    let initialAttributes = node.justAttributes
    let connected = justDOMRoot(node, composed: true).justKind == .document
    let owner = node.justOwnerDocument
    record.construction.append(node)
    let constructed = justConstruct(h, record.constructor, newTarget: record.constructor, nil, 0)
    let consumed = record.construction.removeLast() == nil
    guard !constructed.isException else { justLoopReport(h); return false }
    defer { justFree(h, constructed) }
    guard consumed, constructed.bits == wrapper.bits else {
        _ = justThrow(h, .typeError, "The custom element constructor did not return the element being upgraded.")
        justLoopReport(h)
        return false
    }
    if synchronousCreation && (!node.justAttributes.isEmpty || node.justFirstChild != nil ||
                                node.justParent != nil || node.justOwnerDocument !== owner) {
        _ = justThrowDOMException(h, "NotSupportedError")
        justLoopReport(h)
        return false
    }

    box.customElement = record
    for attribute in initialAttributes {
        justCustomAttribute(h, record, node, attribute, was: nil, now: attribute.value)
    }
    if connected { justCustomCall(h, record, node, "connectedCallback") }
    return true
}

nonisolated func justCustomCreateElement(_ h: JustHeapPtr, _ node: JustHostNode) -> JustValue {
    if let registry = justCustomRegistryIfAny(h), !registry.definitions.isEmpty,
       justDOMIsHTML(node), let record = registry.definitions[node.justLocalName],
       justDOMCurrentDocument(h) === node.justOwnerDocument {
        _ = justCustomUpgrade(h, record, node, synchronousCreation: true)
    }
    return justDOMWrap(h, node)
}

nonisolated func justImpl_HTMLElement_constructor(_ h: JustHeapPtr, _ target: JustValue) -> JustValue {
    guard let definition = justCustomRegistryIfAny(h)?.constructors[target.bits] else {
        return JustValue(bits: justIDLThrowIllegalConstructor(h))
    }
    if let entry = definition.construction.indices.last {
        guard let node = definition.construction[entry] else { return justThrowDOMException(h, "InvalidStateError") }
        let wrapper = justDOMWrap(h, node)
        guard wrapper.isObj else { return wrapper }
        let proto = justGet(h, target.objPtr, JA.prototype)
        if proto.isException { justFree(h, wrapper); return proto }
        defer { justFree(h, proto) }
        if proto.isObj, justSetPrototypeOf(h, wrapper.objPtr, proto, throwOnFail: true) < 0 {
            justFree(h, wrapper)
            return .exception
        }
        definition.construction[entry] = nil
        return wrapper
    }
    guard let document = justDOMCurrentDocument(h),
          let node = document.justCreateElement(localName: definition.name, namespaceURI: justHTMLNamespace, prefix: nil) else {
        return justThrowDOMException(h, "NotSupportedError")
    }
    let wrapper = justDOMWrap(h, node, newTarget: target)
    if wrapper.isObj {
        let box = justImplOf(wrapper.objPtr, JustDOMNodeBox.self)
        box.customElement = definition
        box.customElementUpgradeAttempted = true
    }
    return wrapper
}

nonisolated func justImpl_Window_get_customElements(_ h: JustHeapPtr, _: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplNewWrapper(h, "CustomElementRegistry", JustWrapperImpl())
}

nonisolated func justImpl_CustomElementRegistry_define(_ h: JustHeapPtr, _: UnsafeMutablePointer<JustObject>,
                                                       _ nameValue: JustValue, _ constructor: JustValue, _ options: JustIDLDict_ElementDefinitionOptions) {
    let name = justDOMStr(h, nameValue)
    guard justIsConstructor(h, constructor) else { _ = justThrow(h, .typeError, "A custom element definition requires a constructor."); return }
    guard justPotentialCustomElementName(name) else { justThrowDOMException(h, "SyntaxError"); return }
    let registry = justCustomRegistry(h)
    guard registry.definitions[name] == nil, registry.constructors[constructor.bits] == nil, !registry.defining,
          options.extends.isUndefined else {
        justThrowDOMException(h, "NotSupportedError")
        return
    }

    // Reading callbacks and observed attributes can execute arbitrary JS. Hold the define guard until extracted.
    registry.defining = true
    let definition = justCustomReadDefinition(h, name: name, constructor: constructor)
    registry.defining = false
    guard let definition else { return }
    registry.definitions[name] = definition
    registry.constructors[constructor.bits] = definition
    if let promise = registry.pending.removeValue(forKey: name) {
        justPromiseResolveWith(h, promise.objPtr, constructor)
        justFree(h, promise)
    }
    if !justCustomDefinedHookLegacy, let hook = justHostStateIfAny(h.pointee.realm)?.page?.customElementDefinedHook {
        if justCustomParserUpgradeDebug { print("[JustCustomElements] defined <\(name)> reported to the host") }
        hook(name)
    }
    if let document = justDOMCurrentDocument(h) {
        registry.scope {
            for node in justCustomTree(document) where node.justLocalName == name {
                registry.enqueue { _ = justCustomUpgrade(h, definition, node, synchronousCreation: false) }
            }
        }
    }
}

private nonisolated func justCustomReadDefinition(_ h: JustHeapPtr, name: String, constructor: JustValue) -> JustCustomElementDefinition? {
    let prototype = justGet(h, constructor.objPtr, JA.prototype)
    guard !prototype.isException else { return nil }
    defer { justFree(h, prototype) }
    guard prototype.isObj else { _ = justThrow(h, .typeError, "The custom element prototype must be an object."); return nil }
    var callbacks: [String: JustValue] = [:]
    defer { for value in callbacks.values { justFree(h, value) } }
    for name in justCustomCallbackNames {
        let callback = justGet(h, prototype.objPtr, justStaticAtom(h, name))
        if callback.isException { return nil }
        if callback.isUndefined { continue }
        guard justIsCallable(h, callback) else { justFree(h, callback); _ = justThrow(h, .typeError, "A custom element lifecycle callback must be a function."); return nil }
        callbacks[name.description] = callback
    }

    var names = Set<String>()
    if callbacks["attributeChangedCallback"] != nil {
        let value = justGet(h, constructor.objPtr, justStaticAtom(h, "observedAttributes"))
        if value.isException { return nil }
        defer { justFree(h, value) }
        if !value.isUndefined {
            var sequence = JustValueList(ptr: nil, count: 0, cap: 0)
            defer { justListFree(h, &sequence) }
            guard justIDLToSequence(h, value, &sequence) else { return nil }
            for index in 0..<sequence.count {
                let string = justToString(h, sequence.ptr![index])
                if string.isException { return nil }
                names.insert(justDOMStr(h, string))
                justFree(h, string)
            }
        }
    }
    let definition = JustCustomElementDefinition(name: name, constructor: constructor, callbacks: callbacks,
                                                 observedAttributes: names)
    callbacks.removeAll()
    return definition
}

nonisolated func justImpl_CustomElementRegistry_get(_ h: JustHeapPtr, _: UnsafeMutablePointer<JustObject>, _ name: JustValue) -> JustValue {
    guard let record = justCustomRegistryIfAny(h)?.definitions[justDOMStr(h, name)] else { return .undefined }
    return justDupped(record.constructor)
}

nonisolated func justImpl_CustomElementRegistry_getName(_ h: JustHeapPtr, _: UnsafeMutablePointer<JustObject>, _ constructor: JustValue) -> JustValue {
    guard let record = justCustomRegistryIfAny(h)?.constructors[constructor.bits] else { return .null }
    return justNewString(h, record.name)
}

nonisolated func justImpl_CustomElementRegistry_whenDefined(_ h: JustHeapPtr, _: UnsafeMutablePointer<JustObject>, _ nameValue: JustValue) -> JustValue {
    let name = justDOMStr(h, nameValue)
    guard justPotentialCustomElementName(name) else { return justThrowDOMException(h, "SyntaxError") }
    let registry = justCustomRegistry(h)
    if let record = registry.definitions[name] { return justPromiseResolve(h, record.constructor) }
    if let promise = registry.pending[name] { return justDupped(promise) }
    let promise = justNewPromiseValue(h)
    registry.pending[name] = justDupped(promise)
    return promise
}

nonisolated func justImpl_CustomElementRegistry_upgrade(_ h: JustHeapPtr, _: UnsafeMutablePointer<JustObject>, _ root: UnsafeMutablePointer<JustObject>) {
    guard let registry = justCustomRegistryIfAny(h), !registry.definitions.isEmpty else { return }
    registry.scope {
        for node in justCustomTree(justDOMN(root)) {
            guard let record = registry.definitions[node.justLocalName] else { continue }
            registry.enqueue { _ = justCustomUpgrade(h, record, node, synchronousCreation: false) }
        }
    }
}
