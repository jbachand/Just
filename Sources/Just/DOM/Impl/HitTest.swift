nonisolated extension JustContext {
    /// Returns renderable elements in descending paint order at client coordinates, or nil when
    /// the point is outside the viewport or the page has no viewport available for hit testing.
    public var documentHitTest: ((Double, Double) -> [JustHostNode]?)? {
        get { justHostStateIfAny(realm)?.page?.hitTest }
        set { withRealm { justDOMPage(h).hitTest = newValue } }
    }
}

nonisolated private func justDocumentHitTest(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                           _ x: Double, _ y: Double) -> [JustHostNode] {
    let document = justDOMN(object)
    guard x >= 0, y >= 0, let realm = h.pointee.realms[Int(object.pointee.realm)],
          let page = justHostStateIfAny(realm)?.page, page.document === document,
          let hits = page.hitTest?(x, y) else { return [] }
    var elements: [JustHostNode] = []
    var seen: Set<ObjectIdentifier> = []
    for hit in hits where hit.justKind == .element {
        var target = hit
        var root = justDOMRoot(hit)
        while let host = root.justShadowHost {
            target = host
            root = justDOMRoot(host)
        }
        guard root === document, seen.insert(ObjectIdentifier(target)).inserted else { continue }
        elements.append(target)
    }
    if let root = justDOMDocumentElement(document), elements.last !== root {
        elements.append(root)
    }
    return elements
}

nonisolated func justImpl_Document_elementFromPoint(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                    _ x: Double, _ y: Double) -> JustValue {
    justDOMWrapOrNull(h, justDocumentHitTest(h, object, x, y).first)
}

nonisolated func justImpl_Document_elementsFromPoint(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                     _ x: Double, _ y: Double) -> JustValue {
    let elements = justDocumentHitTest(h, object, x, y)
    guard !elements.isEmpty else { return justNewArray(h, capacity: 0) }
    var values: [JustValue] = []
    values.reserveCapacity(elements.count)
    for element in elements {
        let value = justDOMWrap(h, element)
        if value.isException {
            for value in values { justFree(h, value) }
            return value
        }
        values.append(value)
    }
    return values.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress!, $0.count, consume: true) }
}
