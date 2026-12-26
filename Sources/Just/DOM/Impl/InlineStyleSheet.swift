import Foundation

/// Renderer updates for CSSOM changes. They do not change DOM text or produce DOM mutation records.
nonisolated public enum JustStyleSheetChange {
    case replace([String])
    case insert(String, at: Int)
    case delete(at: Int)
    case disabled(Bool)
    case remove
}

nonisolated extension JustContext {
    public var styleSheetDidChange: ((JustHostNode, JustStyleSheetChange) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.styleSheetHook }
        set { withRealm { justDOMPage(h).styleSheetHook = newValue } }
    }
}

nonisolated final class JustInlineStyleSheet: JustWrapperImpl {
    /// The owner node. Held strongly while the sheet is the element's (in `JustDOMPage.styleSheets`, cleared when
    /// forgotten) for a host whose objects are recreated (`justStateKeyIsLive`), so the map's object key, the
    /// sheet's identity, inserted rules and `disabled` stay with the element; weak otherwise
    /// (`JUST_LIVETREE_STATE_KEY_LEGACY=1`).
    var owner: JustHostNode? {
        get { pinnedOwner ?? weakOwner }
        set { weakOwner = newValue; pinnedOwner = newValue?.justStateKeyIsLive != nil ? newValue : nil }
    }
    private weak var weakOwner: JustHostNode?
    private var pinnedOwner: JustHostNode?
    let source: String
    var rules: [JustInlineCSSRule]
    fileprivate weak var ruleList: JustInlineRuleList?
    var disabled = false
    var forwardedRules = false
    let constructorDocument: JustHostNode?
    let baseURL: String?
    let media: String
    var replacing = false

    init(_ owner: JustHostNode, source: String) {
        self.source = source
        self.rules = justSplitCSSRules(source).rules.map(JustInlineCSSRule.init)
        constructorDocument = nil
        baseURL = nil
        media = ""
        super.init()
        self.owner = owner
    }

    init(document: JustHostNode, baseURL: String?, media: String, disabled: Bool) {
        constructorDocument = document
        self.baseURL = baseURL
        self.media = media
        self.disabled = disabled
        self.source = ""
        self.rules = []
    }
}

nonisolated final class JustInlineCSSRule: JustWrapperImpl {
    /// The rule's text as the host's CSS parser gets it (rewritten by CSSOM edits, CSS-RULES).
    var text: String
    /// CSS-RULES (DOM/Impl/CSSRules.swift): the sheet and parent rule (set when listed), the child rules of a
    /// grouping / keyframes rule (parsed on first use), the rule's CSSRuleList, style declaration and MediaList.
    weak var sheet: JustInlineStyleSheet?
    weak var parent: JustInlineCSSRule?
    var children: [JustInlineCSSRule]?
    weak var childList: JustInlineRuleList?
    weak var styleObject: AnyObject?
    weak var mediaList: JustCSSMediaListImpl?
    init(_ text: String) { self.text = text }
}

nonisolated final class JustInlineRuleList: JustWrapperImpl {
    let sheet: JustInlineStyleSheet?
    let rule: JustInlineCSSRule?
    init(_ sheet: JustInlineStyleSheet) { self.sheet = sheet; rule = nil }
    init(rule: JustInlineCSSRule) { sheet = nil; self.rule = rule }
    /// The listed rules, their sheet / parent links set.
    var rules: [JustInlineCSSRule] {
        if let sheet {
            for r in sheet.rules { r.sheet = sheet; r.parent = nil }
            return sheet.rules
        }
        guard let rule else { return [] }
        return justCSSRuleChildren(rule)
    }
}

nonisolated private func justIsInlineStyleElement(_ owner: JustHostNode) -> Bool {
    owner.justKind == .element && owner.justLocalName == "style" && owner.justNamespaceURI == justHTMLNamespace
}

nonisolated func justInlineStyleSource(_ owner: JustHostNode) -> String? {
    guard justDOMRoot(owner, composed: true).justKind == .document else { return nil }
    let type = justDOMAttrByNS(owner, nil, "type")?.value ?? ""
    guard type.isEmpty || type.lowercased() == "text/css" else { return nil }
    return justDOMChildren(owner).reduce(into: "") { text, child in
        if child.justKind == .text || child.justKind == .cdataSection { text += child.justData }
    }
}

nonisolated private func justInlineStyleForget(_ h: JustHeapPtr, _ page: JustDOMPage, _ owner: JustHostNode) {
    guard let sheet = page.styleSheets.removeValue(forKey: ObjectIdentifier(owner)) else { return }
    sheet.owner = nil
    if sheet.forwardedRules || sheet.disabled { page.styleSheetHook?(owner, .remove) }
    sheet.unroot(h)
}

nonisolated func justInlineStyleDOMChanged(_ h: JustHeapPtr, _ page: JustDOMPage, _ kind: JustDOMMutation.Kind,
                                         _ target: JustHostNode, attribute: JustHostAttribute?) {
    guard !page.styleSheets.isEmpty else { return }
    switch kind {
    case .attributes:
        let type = attribute?.localName == "type" && attribute?.namespaceURI == nil
        if type, page.styleSheets[ObjectIdentifier(target)] != nil, justInlineStyleSource(target) == nil {
            justInlineStyleForget(h, page, target)
        }
    case .childList:
        justInlineStyleForget(h, page, target)
    case .characterData:
        if let parent = target.justParent { justInlineStyleForget(h, page, parent) }
    case .shadowRoot: break
    }
}

nonisolated func justInlineStyleWillRemove(_ h: JustHeapPtr, _ node: JustHostNode) {
    let page = justDOMPage(h)
    guard !page.styleSheets.isEmpty,
          justIsInlineStyleElement(node) || node.justFirstChild != nil || node.justAttachedShadowRoot != nil else { return }
    for sheet in Array(page.styleSheets.values) {
        if let owner = sheet.owner, justDOMIsInclusiveAncestor(node, of: owner, includingShadowHosts: true) {
            justInlineStyleForget(h, page, owner)
        }
    }
}

nonisolated func justInlineStyleValue(_ h: JustHeapPtr, _ owner: JustHostNode) -> JustValue {
    let page = justDOMPage(h)
    let key = ObjectIdentifier(owner)
    let source = justInlineStyleSource(owner)
    if let previous = page.styleSheets[key] {
        if previous.owner === owner, previous.source == source { return previous.value() }
        justInlineStyleForget(h, page, owner)
    }
    guard let source else { return .null }
    let sheet = JustInlineStyleSheet(owner, source: source)
    let value = justImplNewWrapper(h, "CSSStyleSheet", sheet)
    if !value.isException { sheet.root(h); page.styleSheets[key] = sheet }
    return value
}

nonisolated private func justInlineStyleSheet(_ object: UnsafeMutablePointer<JustObject>) -> JustInlineStyleSheet {
    justImplOf(object, JustInlineStyleSheet.self)
}

nonisolated func justForwardSheetEdit(_ h: JustHeapPtr, _ sheet: JustInlineStyleSheet, _ edit: JustStyleSheetChange) {
    if sheet.constructorDocument != nil {
        justAdoptedStyleSheetChanged(h, sheet)
        return
    }
    guard let owner = sheet.owner, let hook = justDOMPage(h).styleSheetHook else { return }
    if sheet.forwardedRules {
        hook(owner, edit)
    } else {
        sheet.forwardedRules = true
        hook(owner, .replace(sheet.rules.map(\.text)))
    }
}

nonisolated func justImpl_HTMLStyleElement_get_sheet(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justInlineStyleValue(h, justDOMN(object))
}

nonisolated func justImpl_HTMLStyleElement_get_disabled(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMPage(h).styleSheets[ObjectIdentifier(justDOMN(object))]?.disabled ?? false
}

nonisolated func justImpl_HTMLStyleElement_set_disabled(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ disabled: Bool) {
    let value = justInlineStyleValue(h, justDOMN(object))
    defer { justFree(h, value) }
    if value.isObj { justImpl_StyleSheet_set_disabled(h, value.objPtr, disabled) }
}

nonisolated func justImpl_StyleSheet_get_type(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, "text/css")
}
nonisolated func justImpl_StyleSheet_get_href(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue { .null }
nonisolated func justImpl_StyleSheet_get_parentStyleSheet(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue { .null }
nonisolated func justImpl_StyleSheet_get_ownerNode(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justInlineStyleSheet(object).owner)
}
nonisolated func justImpl_StyleSheet_get_title(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let owner = justInlineStyleSheet(object).owner, let title = justDOMAttrByNS(owner, nil, "title")?.value else { return .null }
    return justNewString(h, title)
}
nonisolated func justImpl_StyleSheet_get_disabled(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Bool {
    justInlineStyleSheet(object).disabled
}
nonisolated func justImpl_StyleSheet_set_disabled(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ disabled: Bool) {
    let sheet = justInlineStyleSheet(object)
    guard sheet.disabled != disabled else { return }
    sheet.disabled = disabled
    if let owner = sheet.owner { justDOMPage(h).styleSheetHook?(owner, .disabled(disabled)) }
    if sheet.constructorDocument != nil { justAdoptedStyleSheetChanged(h, sheet) }
}

nonisolated func justImpl_CSSStyleSheet_get_ownerRule(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue { .null }
nonisolated func justImpl_CSSStyleSheet_get_cssRules(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    let sheet = justInlineStyleSheet(object)
    if let list = sheet.ruleList, list.obj != nil { return list.value() }
    let list = JustInlineRuleList(sheet)
    let result = justImplNewWrapper(h, "CSSRuleList", list)
    if result.isObj { sheet.ruleList = list }
    return result
}
nonisolated func justImpl_CSSStyleSheet_get_rules(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_CSSStyleSheet_get_cssRules(h, object)
}
nonisolated func justImpl_CSSStyleSheet_insertRule(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                  _ rule: JustValue, _ index: UInt32) -> UInt32 {
    let sheet = justInlineStyleSheet(object)
    guard !sheet.replacing else { justThrowDOMException(h, "NotAllowedError"); return 0 }
    let parts = justSplitCSSRules(justDOMStr(h, rule))
    guard parts.valid, parts.rules.count == 1, let text = parts.rules.first, !text.lowercased().hasPrefix("@charset") else {
        justThrowDOMException(h, "SyntaxError"); return 0
    }
    if sheet.constructorDocument != nil, justCSSRuleIsImport(text) {
        justThrowDOMException(h, "SyntaxError")
        return 0
    }
    let offset = Int(index)
    guard offset <= sheet.rules.count else { justThrowDOMException(h, "IndexSizeError"); return 0 }
    sheet.rules.insert(JustInlineCSSRule(text), at: offset)
    justForwardSheetEdit(h, sheet, .insert(text, at: offset))
    return index
}
nonisolated func justImpl_CSSStyleSheet_deleteRule(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ index: UInt32) {
    let sheet = justInlineStyleSheet(object), offset = Int(index)
    guard !sheet.replacing else { justThrowDOMException(h, "NotAllowedError"); return }
    guard offset < sheet.rules.count else { justThrowDOMException(h, "IndexSizeError"); return }
    sheet.rules.remove(at: offset)
    justForwardSheetEdit(h, sheet, .delete(at: offset))
}

nonisolated func justImpl_CSSRuleList_get_length(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(clamping: justImplOf(object, JustInlineRuleList.self).rules.count)
}
nonisolated func justImpl_CSSRuleList_item(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ index: UInt32) -> JustValue {
    let rules = justImplOf(object, JustInlineRuleList.self).rules
    guard Int(index) < rules.count else { return .null }
    return justCSSRuleValue(h, rules[Int(index)])
}
nonisolated func justImpl_CSSRuleList_indexedGet(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ index: UInt32) -> JustValue {
    let value = justImpl_CSSRuleList_item(h, object, index)
    return value.isNull ? .undefined : value
}
nonisolated func justImpl_CSSRuleList_indexedLength(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> UInt32 {
    justImpl_CSSRuleList_get_length(h, object)
}
nonisolated func justImpl_CSSRule_get_cssText(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    let rule = justImplOf(object, JustInlineCSSRule.self)
    return justNewString(h, justCSSRulesLegacy ? rule.text : justCSSRuleSerialize(rule))
}
nonisolated func justImpl_CSSRule_set_cssText(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ text: JustValue) {}
nonisolated func justImpl_CSSRule_get_type(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> UInt16 {
    if !justCSSRulesLegacy { return justCSSRuleKind(justImplOf(object, JustInlineCSSRule.self)).type }
    let atRule = justImplOf(object, JustInlineCSSRule.self).text.prefix { !$0.isWhitespace && $0 != "{" && $0 != ";" }
    switch atRule.lowercased() {
    case "@import": return 3
    case "@media": return 4
    case "@font-face": return 5
    case "@page": return 6
    case "@keyframes", "@-webkit-keyframes": return 7
    case "@namespace": return 10
    case "@supports": return 12
    default: return atRule.hasPrefix("@") ? 0 : 1
    }
}

/// Locates top-level rules while preserving their spelling for the host's CSS parser.
nonisolated func justSplitCSSRules(_ text: String) -> (rules: [String], valid: Bool) {
    let bytes = Array(text.utf8)
    var index = 0, start = 0
    var ruleStarted = false
    var closes: [UInt8] = []
    var rules: [String] = []
    var valid = true
    while index < bytes.count {
        let byte = bytes[index]
        let next = index + 1 < bytes.count ? bytes[index + 1] : 0
        if byte == 47, next == 42 {
            index += 2
            while index + 1 < bytes.count && !(bytes[index] == 42 && bytes[index + 1] == 47) { index += 1 }
            if index + 1 >= bytes.count { return (rules, !ruleStarted) }
            index += 2
            continue
        }
        if !ruleStarted {
            if byte == 32 || (9...13).contains(byte) { index += 1; continue }
            start = index
            ruleStarted = true
        }
        if byte == 34 || byte == 39 {
            index += 1
            while index < bytes.count, bytes[index] != byte {
                if bytes[index] == 10 || bytes[index] == 13 { return (rules, false) }
                index += bytes[index] == 92 ? 2 : 1
            }
            if index >= bytes.count { return (rules, false) }
        } else if byte == 92 && index + 1 < bytes.count {
            index += 1
        } else {
            switch byte {
            case 40: closes.append(41)
            case 91: closes.append(93)
            case 123:
                if closes.isEmpty, index == start { valid = false }
                closes.append(125)
            case 41, 93, 125:
                guard closes.last == byte else { return (rules, false) }
                closes.removeLast()
                if closes.isEmpty && byte == 125 {
                    rules.append(String(decoding: bytes[start...index], as: UTF8.self))
                    ruleStarted = false
                }
            case 59 where closes.isEmpty:
                if bytes[start] == 64 { rules.append(String(decoding: bytes[start...index], as: UTF8.self)) }
                else { valid = false }
                ruleStarted = false
            default: break
            }
        }
        index += 1
    }
    return (rules, valid && !ruleStarted)
}

nonisolated func justCSSRuleIsImport(_ text: String) -> Bool {
    text.prefix { !$0.isWhitespace && $0 != ";" && $0 != "\"" && $0 != "'" && $0 != "(" }
        .lowercased() == "@import"
}
