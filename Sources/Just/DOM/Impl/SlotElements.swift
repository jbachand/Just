// HTML slot elements. The embedder owns distribution. Flattening walks those assignments and fallback children.
private nonisolated func justSlotIsSlottable(_ node: JustHostNode) -> Bool {
    node.justKind == .element || node.justKind == .text || node.justKind == .cdataSection
}

private nonisolated func justSlotNodes(_ slot: JustHostNode, flatten: Bool) -> [JustHostNode] {
    guard justDOMRoot(slot).justShadowHost != nil else { return [] }
    if !flatten { return slot.justSlotAssignedNodes }
    var pending = [slot]
    var visited: Set<ObjectIdentifier> = []
    var result: [JustHostNode] = []
    while let node = pending.popLast() {
        guard node.justKind == .element, node.justNamespaceURI == justHTMLNamespace, node.justLocalName == "slot",
              justDOMRoot(node).justShadowHost != nil else {
            result.append(node)
            continue
        }
        guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
        let assigned = node.justSlotAssignedNodes
        if assigned.isEmpty {
            var fallback: [JustHostNode] = []
            var child = node.justFirstChild
            while let candidate = child {
                if justSlotIsSlottable(candidate) { fallback.append(candidate) }
                child = candidate.justNextSibling
            }
            pending.append(contentsOf: fallback.reversed())
        } else {
            pending.append(contentsOf: assigned.reversed())
        }
    }
    return result
}

private nonisolated func justSlotArray(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                       flatten: Bool, elementsOnly: Bool) -> JustValue {
    let nodes = justSlotNodes(justDOMN(o), flatten: flatten)
    if nodes.isEmpty { return justNewArray(h, capacity: 0) }
    var values: [JustValue] = []
    values.reserveCapacity(nodes.count)
    for node in nodes where !elementsOnly || node.justKind == .element {
        let value = justDOMWrap(h, node)
        if value.isException {
            for owned in values { justFree(h, owned) }
            return value
        }
        values.append(value)
    }
    if values.isEmpty { return justNewArray(h, capacity: 0) }
    return values.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress!, $0.count, consume: true) }
}

nonisolated func justImpl_HTMLSlotElement_assignedNodes(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                        _ options: JustIDLDict_AssignedNodesOptions) -> JustValue {
    justSlotArray(h, o, flatten: options.flatten, elementsOnly: false)
}

nonisolated func justImpl_HTMLSlotElement_assignedElements(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                           _ options: JustIDLDict_AssignedNodesOptions) -> JustValue {
    justSlotArray(h, o, flatten: options.flatten, elementsOnly: true)
}

private nonisolated func justSlotAssignedSlot(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let slot = justDOMN(o).justAssignedSlot, !justDOMRoot(slot).justIsClosedShadowRoot else { return .null }
    return justDOMWrap(h, slot)
}

nonisolated func justImpl_Element_get_assignedSlot(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justSlotAssignedSlot(h, o)
}

nonisolated func justImpl_Text_get_assignedSlot(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justSlotAssignedSlot(h, o)
}
