// DOM/Impl/StyleSheetList.swift — STYLE-SHEET-LIST: `document.styleSheets` / `shadowRoot.styleSheets` (CSSOM §6.3,
// dom-style-sheet-list.idl). A live StyleSheetList over the HTML <style> elements of the root in tree order (not
// inside other shadow trees), each element's CSSStyleSheet (the same object `style.sheet` answers). <link
// rel=stylesheet> sheets are not listed: Just has no sheet object for them yet. [SameObject] per root.
// `JUST_STYLE_SHEET_LIST_LEGACY=1` = no StyleSheetList interface and no styleSheets members.

import Foundation

nonisolated let justStyleSheetListLegacy = ProcessInfo.processInfo.environment["JUST_STYLE_SHEET_LIST_LEGACY"] == "1"

nonisolated final class JustStyleSheetListImpl: JustWrapperImpl {
    weak var root: JustHostNode?
    init(_ root: JustHostNode) { self.root = root }

    /// The <style> elements with a sheet, in tree order.
    func owners() -> [JustHostNode] {
        guard let root else { return [] }
        var out: [JustHostNode] = []
        justDOMForEachDescendant(root) { n in
            if n.justKind == .element, n.justLocalName == "style", n.justNamespaceURI == justHTMLNamespace,
               justInlineStyleSource(n) != nil { out.append(n) }
        }
        return out
    }
}

nonisolated private func justStyleSheetList(_ h: JustHeapPtr, _ root: JustHostNode) -> JustValue {
    let page = justDOMPage(h)
    let key = ObjectIdentifier(root)
    if let list = page.styleSheetLists[key], list.root === root, list.obj != nil { return list.value() }
    let list = JustStyleSheetListImpl(root)
    let value = justImplNewWrapper(h, "StyleSheetList", list)
    if value.isObj { page.styleSheetLists[key] = list }
    return value
}

nonisolated func justImpl_Document_get_styleSheets(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justStyleSheetList(h, justDOMN(o))
}
nonisolated func justImpl_ShadowRoot_get_styleSheets(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justStyleSheetList(h, justDOMN(o))
}
nonisolated func justImpl_StyleSheetList_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(clamping: justImplOf(o, JustStyleSheetListImpl.self).owners().count)
}
nonisolated func justImpl_StyleSheetList_item(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ index: UInt32) -> JustValue {
    let owners = justImplOf(o, JustStyleSheetListImpl.self).owners()
    guard Int(index) < owners.count else { return .null }
    return justInlineStyleValue(h, owners[Int(index)])
}
nonisolated func justImpl_StyleSheetList_indexedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ index: UInt32) -> JustValue {
    let v = justImpl_StyleSheetList_item(h, o, index)
    return v.isNull ? .undefined : v
}
nonisolated func justImpl_StyleSheetList_indexedLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    justImpl_StyleSheetList_get_length(h, o)
}
