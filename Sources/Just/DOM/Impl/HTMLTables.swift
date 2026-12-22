// HTML table tree accessors (HTML §4.9). Collections store a filter and follow the DOM page version.

private nonisolated func justTableTag(_ node: JustHostNode) -> String {
    node.justKind == .element && justDOMIsHTML(node) ? node.justLocalName : ""
}

nonisolated enum JustTableCollection {
    case rows, bodies, sectionRows, cells

    func nodes(in root: JustHostNode) -> [JustHostNode] {
        let children = justDOMChildren(root)
        switch self {
        case .bodies:
            return children.filter { justTableTag($0) == "tbody" }
        case .sectionRows:
            return children.filter { justTableTag($0) == "tr" }
        case .cells:
            return children.filter {
                let tag = justTableTag($0)
                return tag == "td" || tag == "th"
            }
        case .rows:
            var head: [JustHostNode] = [], middle: [JustHostNode] = [], foot: [JustHostNode] = []
            for child in children {
                switch justTableTag(child) {
                case "thead": head.append(contentsOf: Self.sectionRows.nodes(in: child))
                case "tbody": middle.append(contentsOf: Self.sectionRows.nodes(in: child))
                case "tr": middle.append(child)
                case "tfoot": foot.append(contentsOf: Self.sectionRows.nodes(in: child))
                default: break
                }
            }
            return head + middle + foot
        }
    }

    func wrapper(_ h: JustHeapPtr, _ root: JustHostNode) -> JustValue {
        justDOMNewCollection(h, JustDOMCollection(root: root, kind: .table(self)), list: false)
    }
}

private nonisolated func justTableNewElement(_ h: JustHeapPtr, _ root: JustHostNode, tag: String) -> JustHostNode? {
    guard let document = justDOMDocumentOf(root),
          let node = document.justCreateElement(localName: tag, namespaceURI: justHTMLNamespace, prefix: nil) else {
        justThrowDOMException(h, "NotSupportedError")
        return nil
    }
    return node
}

private nonisolated func justTableIndex(_ node: JustHostNode, in nodes: [JustHostNode]) -> Int32 {
    guard let index = nodes.firstIndex(where: { $0 === node }) else { return -1 }
    return Int32(clamping: index)
}

private nonisolated func justTableInsertChild(_ h: JustHeapPtr, _ root: JustHostNode, collection: JustTableCollection,
                                              index: Int32, tag: String) -> JustValue {
    let nodes = collection.nodes(in: root)
    let offset = Int(index)
    guard offset >= -1, offset <= nodes.count else { return justThrowDOMException(h, "IndexSizeError") }
    guard let node = justTableNewElement(h, root, tag: tag) else { return .exception }
    justDOMInsert(h, node, into: root, before: offset == -1 || offset == nodes.count ? nil : nodes[offset])
    return justDOMWrap(h, node)
}

private nonisolated func justTableDeleteChild(_ h: JustHeapPtr, _ root: JustHostNode, collection: JustTableCollection, index: Int32) {
    let nodes = collection.nodes(in: root)
    let offset = Int(index)
    guard offset >= -1, offset < nodes.count else { justThrowDOMException(h, "IndexSizeError"); return }
    if let node = offset == -1 ? nodes.last : nodes[offset] { justDOMRemove(h, node) }
}

private nonisolated enum JustTableSection {
    case caption, head, foot

    var tag: String {
        switch self {
        case .caption: return "caption"
        case .head: return "thead"
        case .foot: return "tfoot"
        }
    }

    func first(in table: JustHostNode) -> JustHostNode? {
        justDOMChildren(table).first { justTableTag($0) == tag }
    }

    func reference(in table: JustHostNode, excluding previous: JustHostNode? = nil) -> JustHostNode? {
        switch self {
        case .caption:
            let first = table.justFirstChild
            return first === previous ? first?.justNextSibling : first
        case .head:
            return justDOMChildren(table).first { child in
                child !== previous && child.justKind == .element &&
                    justTableTag(child) != "caption" && justTableTag(child) != "colgroup"
            }
        case .foot:
            return nil
        }
    }

    func set(_ h: JustHeapPtr, _ table: JustHostNode, to replacement: JustHostNode?) {
        let previous = first(in: table)
        if let replacement {
            guard justTableTag(replacement) == tag else { justThrowDOMException(h, "HierarchyRequestError"); return }
            guard justDOMEnsureValidity(h, "insertBefore", node: replacement, parent: table,
                                        child: reference(in: table, excluding: previous), replacing: false) else { return }
        }
        if let previous { justDOMRemove(h, previous) }
        if let replacement {
            let next = reference(in: table)
            justDOMInsert(h, replacement, into: table, before: next === replacement ? replacement.justNextSibling : next)
        }
    }

    func create(_ h: JustHeapPtr, _ table: JustHostNode) -> JustValue {
        if let previous = first(in: table) { return justDOMWrap(h, previous) }
        guard let node = justTableNewElement(h, table, tag: tag) else { return .exception }
        justDOMInsert(h, node, into: table, before: reference(in: table))
        return justDOMWrap(h, node)
    }
}

nonisolated func justImpl_HTMLTableElement_get_caption(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, JustTableSection.caption.first(in: justDOMN(object)))
}
nonisolated func justImpl_HTMLTableElement_set_caption(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ value: JustHTMLElementObject?) {
    JustTableSection.caption.set(h, justDOMN(object), to: value.map { justDOMN($0) })
}
nonisolated func justImpl_HTMLTableElement_createCaption(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    JustTableSection.caption.create(h, justDOMN(object))
}
nonisolated func justImpl_HTMLTableElement_deleteCaption(_ h: JustHeapPtr, _ object: JustHTMLElementObject) {
    JustTableSection.caption.set(h, justDOMN(object), to: nil)
}

nonisolated func justImpl_HTMLTableElement_get_tHead(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, JustTableSection.head.first(in: justDOMN(object)))
}
nonisolated func justImpl_HTMLTableElement_set_tHead(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ value: JustHTMLElementObject?) {
    JustTableSection.head.set(h, justDOMN(object), to: value.map { justDOMN($0) })
}
nonisolated func justImpl_HTMLTableElement_createTHead(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    JustTableSection.head.create(h, justDOMN(object))
}
nonisolated func justImpl_HTMLTableElement_deleteTHead(_ h: JustHeapPtr, _ object: JustHTMLElementObject) {
    JustTableSection.head.set(h, justDOMN(object), to: nil)
}

nonisolated func justImpl_HTMLTableElement_get_tFoot(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, JustTableSection.foot.first(in: justDOMN(object)))
}
nonisolated func justImpl_HTMLTableElement_set_tFoot(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ value: JustHTMLElementObject?) {
    JustTableSection.foot.set(h, justDOMN(object), to: value.map { justDOMN($0) })
}
nonisolated func justImpl_HTMLTableElement_createTFoot(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    JustTableSection.foot.create(h, justDOMN(object))
}
nonisolated func justImpl_HTMLTableElement_deleteTFoot(_ h: JustHeapPtr, _ object: JustHTMLElementObject) {
    JustTableSection.foot.set(h, justDOMN(object), to: nil)
}

nonisolated func justImpl_HTMLTableElement_get_tBodies(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    JustTableCollection.bodies.wrapper(h, justDOMN(object))
}
nonisolated func justImpl_HTMLTableElement_createTBody(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    let table = justDOMN(object)
    guard let body = justTableNewElement(h, table, tag: "tbody") else { return .exception }
    let reference = JustTableCollection.bodies.nodes(in: table).last?.justNextSibling
    justDOMInsert(h, body, into: table, before: reference)
    return justDOMWrap(h, body)
}

nonisolated func justImpl_HTMLTableElement_get_rows(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    JustTableCollection.rows.wrapper(h, justDOMN(object))
}
nonisolated func justImpl_HTMLTableElement_insertRow(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ index: Int32) -> JustValue {
    let table = justDOMN(object)
    let rows = JustTableCollection.rows.nodes(in: table)
    let offset = Int(index)
    guard offset >= -1, offset <= rows.count else { return justThrowDOMException(h, "IndexSizeError") }
    guard let row = justTableNewElement(h, table, tag: "tr") else { return .exception }
    if rows.isEmpty {
        if let body = JustTableCollection.bodies.nodes(in: table).last {
            justDOMInsert(h, row, into: body, before: nil)
        } else {
            guard let body = justTableNewElement(h, table, tag: "tbody") else { return .exception }
            justDOMInsert(h, row, into: body, before: nil)
            justDOMInsert(h, body, into: table, before: nil)
        }
    } else if offset == -1 || offset == rows.count {
        justDOMInsert(h, row, into: rows.last?.justParent ?? table, before: nil)
    } else {
        let reference = rows[offset]
        justDOMInsert(h, row, into: reference.justParent ?? table, before: reference)
    }
    return justDOMWrap(h, row)
}
nonisolated func justImpl_HTMLTableElement_deleteRow(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ index: Int32) {
    justTableDeleteChild(h, justDOMN(object), collection: .rows, index: index)
}

nonisolated func justImpl_HTMLTableSectionElement_get_rows(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    JustTableCollection.sectionRows.wrapper(h, justDOMN(object))
}
nonisolated func justImpl_HTMLTableSectionElement_insertRow(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ index: Int32) -> JustValue {
    justTableInsertChild(h, justDOMN(object), collection: .sectionRows, index: index, tag: "tr")
}
nonisolated func justImpl_HTMLTableSectionElement_deleteRow(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ index: Int32) {
    justTableDeleteChild(h, justDOMN(object), collection: .sectionRows, index: index)
}

nonisolated func justImpl_HTMLTableRowElement_get_rowIndex(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Int32 {
    let row = justDOMN(object)
    guard let parent = row.justParent else { return -1 }
    if justTableTag(parent) == "table" { return justTableIndex(row, in: JustTableCollection.rows.nodes(in: parent)) }
    guard ["tbody", "thead", "tfoot"].contains(justTableTag(parent)), let table = parent.justParent,
          justTableTag(table) == "table" else { return -1 }
    return justTableIndex(row, in: JustTableCollection.rows.nodes(in: table))
}
nonisolated func justImpl_HTMLTableRowElement_get_sectionRowIndex(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Int32 {
    let row = justDOMN(object)
    guard let parent = row.justParent else { return -1 }
    switch justTableTag(parent) {
    case "table": return justTableIndex(row, in: JustTableCollection.rows.nodes(in: parent))
    case "tbody", "thead", "tfoot": return justTableIndex(row, in: JustTableCollection.sectionRows.nodes(in: parent))
    default: return -1
    }
}
nonisolated func justImpl_HTMLTableRowElement_get_cells(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    JustTableCollection.cells.wrapper(h, justDOMN(object))
}
nonisolated func justImpl_HTMLTableRowElement_insertCell(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ index: Int32) -> JustValue {
    justTableInsertChild(h, justDOMN(object), collection: .cells, index: index, tag: "td")
}
nonisolated func justImpl_HTMLTableRowElement_deleteCell(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ index: Int32) {
    justTableDeleteChild(h, justDOMN(object), collection: .cells, index: index)
}
nonisolated func justImpl_HTMLTableCellElement_get_cellIndex(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Int32 {
    let cell = justDOMN(object)
    guard let row = cell.justParent, justTableTag(row) == "tr" else { return -1 }
    return justTableIndex(cell, in: JustTableCollection.cells.nodes(in: row))
}
