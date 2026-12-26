// DOM/Impl/CSSRules.swift — CSS-RULES: CSSOM rule subclasses (Overlay/dom-css-rules.idl) over an inline sheet's
// rule text (DOM/Impl/InlineStyleSheet.swift). A rule wraps as the interface of its kind (CSSStyleRule,
// CSSMediaRule, CSSKeyframesRule, CSSKeyframeRule, CSSImportRule, ...), with WebKit's members: selectorText and a
// live `style` (CSSStyleProperties over the rule's declarations, DOM/Impl/MiscStyle.swift), grouping rules'
// `cssRules` / insertRule / deleteRule, media and condition text, keyframes' name / findRule / appendRule /
// deleteRule, keyText, import href / media, namespace prefix / URI, layer names, and the descriptors of the newer
// at-rules. `cssText` is WebKit's serialization for style-like and grouping rules (`.a { color: red; }`,
// `@media (min-width: 1px) {\n  .b { color: blue; }\n}`), the source text for the rest. A CSSOM edit rewrites the
// rule text up to its top-level rule and forwards that rule to the renderer as a delete + insert at its index.
// Not modelled: selector / media query validation and canonicalization beyond whitespace and `feature: value`
// spacing, nested style rules (`cssRules` of a style rule is empty), import sheets (`styleSheet` is null).
// `JUST_CSS_RULES_LEGACY=1` = every rule is a plain CSSRule with its source text, and none of these interfaces.

import Foundation

nonisolated let justCSSRulesLegacy = ProcessInfo.processInfo.environment["JUST_CSS_RULES_LEGACY"] == "1"
nonisolated let justCSSRulesDebug = ProcessInfo.processInfo.environment["JUST_CSS_RULES_DEBUG"] == "1"
nonisolated let justCSSRuleInterfaceNames: [String] = [
    "CSSStyleRule", "CSSGroupingRule", "CSSConditionRule", "CSSMediaRule", "CSSSupportsRule", "CSSContainerRule",
    "CSSLayerBlockRule", "CSSScopeRule", "CSSStartingStyleRule", "CSSLayerStatementRule", "CSSImportRule",
    "CSSNamespaceRule", "CSSFontFaceRule", "CSSPageRule", "CSSKeyframesRule", "CSSKeyframeRule", "CSSCounterStyleRule",
    "CSSPropertyRule", "CSSFontFeatureValuesRule", "CSSFontPaletteValuesRule", "CSSPositionTryRule",
    "CSSViewTransitionRule", "MediaList",
]

nonisolated enum JustCSSRuleKind {
    case style, importRule, media, fontFace, page, keyframes, keyframe, namespace, supports, counterStyle
    case fontFeatureValues, layerBlock, layerStatement, container, scope, startingStyle, property, fontPaletteValues
    case positionTry, viewTransition, other

    var type: UInt16 {
        switch self {
        case .style: return 1
        case .importRule: return 3
        case .media: return 4
        case .fontFace: return 5
        case .page: return 6
        case .keyframes: return 7
        case .keyframe: return 8
        case .namespace: return 10
        case .counterStyle: return 11
        case .supports: return 12
        case .fontFeatureValues: return 14
        default: return 0
        }
    }

    var interface: StaticString {
        switch self {
        case .style: return "CSSStyleRule"
        case .importRule: return "CSSImportRule"
        case .media: return "CSSMediaRule"
        case .fontFace: return "CSSFontFaceRule"
        case .page: return "CSSPageRule"
        case .keyframes: return "CSSKeyframesRule"
        case .keyframe: return "CSSKeyframeRule"
        case .namespace: return "CSSNamespaceRule"
        case .supports: return "CSSSupportsRule"
        case .counterStyle: return "CSSCounterStyleRule"
        case .fontFeatureValues: return "CSSFontFeatureValuesRule"
        case .layerBlock: return "CSSLayerBlockRule"
        case .layerStatement: return "CSSLayerStatementRule"
        case .container: return "CSSContainerRule"
        case .scope: return "CSSScopeRule"
        case .startingStyle: return "CSSStartingStyleRule"
        case .property: return "CSSPropertyRule"
        case .fontPaletteValues: return "CSSFontPaletteValuesRule"
        case .positionTry: return "CSSPositionTryRule"
        case .viewTransition: return "CSSViewTransitionRule"
        case .other: return "CSSRule"
        }
    }

    /// Rules whose children are rules (CSSGroupingRule kinds and keyframes).
    var hasChildRules: Bool {
        switch self {
        case .media, .supports, .layerBlock, .container, .scope, .startingStyle, .keyframes: return true
        default: return false
        }
    }
    /// Rules whose body is a declaration list.
    var hasDeclarations: Bool {
        switch self {
        case .style, .fontFace, .page, .keyframe, .counterStyle, .property, .fontPaletteValues, .positionTry, .viewTransition: return true
        default: return false
        }
    }
}

// MARK: - Text model

/// The at-keyword of `text`, lowercased ("" for a qualified rule).
nonisolated private func justCSSAtKeyword(_ text: String) -> String {
    let t = text.drop { $0.isWhitespace }
    guard t.first == "@" else { return "" }
    return t.prefix { !$0.isWhitespace && $0 != "{" && $0 != ";" && $0 != "(" && $0 != "\"" && $0 != "'" }.lowercased()
}

nonisolated func justCSSRuleKind(_ rule: JustInlineCSSRule) -> JustCSSRuleKind {
    if let p = rule.parent, justCSSRuleKind(p) == .keyframes { return .keyframe }
    switch justCSSAtKeyword(rule.text) {
    case "": return .style
    case "@import": return .importRule
    case "@media": return .media
    case "@font-face": return .fontFace
    case "@page": return .page
    case "@keyframes", "@-webkit-keyframes": return .keyframes
    case "@namespace": return .namespace
    case "@supports": return .supports
    case "@counter-style": return .counterStyle
    case "@font-feature-values": return .fontFeatureValues
    case "@layer": return justCSSRuleSplit(rule.text).body == nil ? .layerStatement : .layerBlock
    case "@container": return .container
    case "@scope": return .scope
    case "@starting-style": return .startingStyle
    case "@property": return .property
    case "@font-palette-values": return .fontPaletteValues
    case "@position-try": return .positionTry
    case "@view-transition": return .viewTransition
    default: return .other
    }
}

/// The prelude (before the block, trimmed) and the block's contents (nil for a statement rule).
nonisolated func justCSSRuleSplit(_ text: String) -> (prelude: String, body: String?) {
    var quote: Character? = nil
    var escaped = false
    for i in text.indices {
        let c = text[i]
        if escaped { escaped = false; continue }
        if c == "\\" { escaped = true; continue }
        if let q = quote { if c == q { quote = nil }; continue }
        if c == "\"" || c == "'" { quote = c; continue }
        if c == "{" {
            let prelude = String(text[..<i]).trimmingCharacters(in: .whitespacesAndNewlines)
            var end = text.endIndex
            if let close = text.lastIndex(of: "}"), close > i { end = close }
            return (prelude, String(text[text.index(after: i)..<end]))
        }
    }
    var p = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if p.hasSuffix(";") { p.removeLast() }
    return (p.trimmingCharacters(in: .whitespacesAndNewlines), nil)
}

nonisolated func justCSSRuleBody(_ rule: JustInlineCSSRule) -> String? { justCSSRuleSplit(rule.text).body }

/// The prelude without the at-keyword, whitespace collapsed.
nonisolated private func justCSSRuleParams(_ rule: JustInlineCSSRule) -> String {
    let prelude = justCSSRuleSplit(rule.text).prelude
    let kw = justCSSAtKeyword(prelude)
    return justCSSCollapse(String(prelude.dropFirst(kw.count)))
}

nonisolated private func justCSSCollapse(_ s: String) -> String {
    s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

/// Media / container query text with WebKit's spacing: `(min-width: 1px)`.
nonisolated func justCSSNormalizeCondition(_ s: String) -> String {
    var out = ""
    var depth = 0
    var pendingSpace = false
    for c in justCSSCollapse(s) {
        if c == " " { pendingSpace = true; continue }
        if c == "(" {
            if pendingSpace, !out.isEmpty { out.append(" ") }
            pendingSpace = false; depth += 1; out.append(c); continue
        }
        if c == ")" { pendingSpace = false; depth = max(0, depth - 1); out.append(c); continue }
        if c == ":" && depth > 0 { pendingSpace = false; out.append(": "); continue }
        if c == "," { pendingSpace = false; out.append(", "); continue }
        if pendingSpace, !out.isEmpty, out.last != "(", !out.hasSuffix(": "), !out.hasSuffix(", ") { out.append(" ") }
        pendingSpace = false
        out.append(c)
    }
    return out
}

/// A keyframe selector list with WebKit's spelling: from -> 0%, to -> 100%, ", " between.
nonisolated private func justCSSKeyText(_ s: String) -> String {
    s.split(separator: ",").map { part -> String in
        let k = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return k == "from" ? "0%" : k == "to" ? "100%" : k
    }.joined(separator: ", ")
}

/// A descriptor of a declaration-list body, raw (last declaration wins).
nonisolated private func justCSSDescriptor(_ rule: JustInlineCSSRule, _ name: String) -> String? {
    guard let body = justCSSRuleBody(rule) else { return nil }
    var found: String? = nil
    for decl in body.split(separator: ";") {
        guard let colon = decl.firstIndex(of: ":") else { continue }
        let n = decl[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if n == name { found = decl[decl.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    return found
}

nonisolated private func justCSSUnquote(_ s: String) -> String {
    guard s.count >= 2, let f = s.first, f == "\"" || f == "'", s.last == f else { return s }
    return String(s.dropFirst().dropLast())
}

/// The child rules of a grouping / keyframes rule, parsed from its body on first use.
nonisolated func justCSSRuleChildren(_ rule: JustInlineCSSRule) -> [JustInlineCSSRule] {
    guard justCSSRuleKind(rule).hasChildRules else { return [] }
    if let c = rule.children { return c }
    let c = justSplitCSSRules(justCSSRuleBody(rule) ?? "").rules.map(JustInlineCSSRule.init)
    for r in c { r.parent = rule }
    rule.children = c
    return c
}

/// WebKit's cssText for style-like and grouping rules; the source text for the others.
nonisolated func justCSSRuleSerialize(_ rule: JustInlineCSSRule) -> String {
    let kind = justCSSRuleKind(rule)
    func decls() -> String {
        let text = JustCSSBlock(parsing: justCSSRuleBody(rule) ?? "").cssText
        return text.isEmpty ? "{ }" : "{ " + text + " }"
    }
    func group(_ head: String) -> String {
        let kids = justCSSRuleChildren(rule).map { "  " + justCSSRuleSerialize($0) }
        return kids.isEmpty ? head + " {\n}" : head + " {\n" + kids.joined(separator: "\n") + "\n}"
    }
    switch kind {
    case .style: return justCSSCollapse(justCSSRuleSplit(rule.text).prelude) + " " + decls()
    case .keyframe: return justCSSKeyText(justCSSRuleSplit(rule.text).prelude) + " " + decls()
    case .fontFace: return "@font-face " + decls()
    case .page:
        let sel = justCSSRuleParams(rule)
        return "@page " + (sel.isEmpty ? "" : sel + " ") + decls()
    case .media: return group("@media " + justCSSNormalizeCondition(justCSSRuleParams(rule)))
    case .supports: return group("@supports " + justCSSNormalizeCondition(justCSSRuleParams(rule)))
    case .container: return group("@container " + justCSSNormalizeCondition(justCSSRuleParams(rule)))
    case .layerBlock:
        let name = justCSSRuleParams(rule)
        return group(name.isEmpty ? "@layer" : "@layer " + name)
    case .startingStyle: return group("@starting-style")
    case .keyframes: return group("@keyframes " + justCSSRuleParams(rule))
    default: return justCSSCollapse(rule.text)
    }
}

/// Regenerates the text of a grouping rule from its children.
nonisolated private func justCSSRegenerate(_ rule: JustInlineCSSRule) {
    guard let kids = rule.children else { return }
    let prelude = justCSSRuleSplit(rule.text).prelude
    rule.text = prelude + " {\n" + kids.map { "  " + $0.text }.joined(separator: "\n") + "\n}"
}

/// After an edit of `rule`: rewrites its ancestors and forwards the top-level rule to the renderer.
nonisolated func justCSSRuleChanged(_ h: JustHeapPtr, _ rule: JustInlineCSSRule) {
    var top = rule
    while let p = top.parent { justCSSRegenerate(p); top = p }
    guard let sheet = top.sheet, let i = sheet.rules.firstIndex(where: { $0 === top }) else { return }
    if justCSSRulesDebug { print("[JustCSSRules] rewrite rule \(i): \(top.text.prefix(120))") }
    justForwardSheetEdit(h, sheet, .delete(at: i))
    justForwardSheetEdit(h, sheet, .insert(top.text, at: i))
}

nonisolated func justCSSRuleSetBody(_ h: JustHeapPtr, _ rule: JustInlineCSSRule, _ body: String) {
    let prelude = justCSSRuleSplit(rule.text).prelude
    rule.text = prelude + " { " + body + " }"
    justCSSRuleChanged(h, rule)
}

nonisolated private func justCSSRuleSetPrelude(_ h: JustHeapPtr, _ rule: JustInlineCSSRule, _ prelude: String) {
    let parts = justCSSRuleSplit(rule.text)
    if let body = parts.body {
        if rule.children != nil {
            rule.text = prelude + " {}"
            justCSSRegenerate(rule)
        } else {
            rule.text = prelude + " {" + body + "}"
        }
    } else {
        rule.text = prelude + ";"
    }
    justCSSRuleChanged(h, rule)
}

// MARK: - Wrappers

/// The rule's wrapper (owned), made on first use with its kind's interface.
nonisolated func justCSSRuleValue(_ h: JustHeapPtr, _ rule: JustInlineCSSRule) -> JustValue {
    if rule.obj != nil { return rule.value() }
    return justImplNewWrapper(h, justCSSRulesLegacy ? "CSSRule" : justCSSRuleKind(rule).interface, rule)
}

@inline(__always) nonisolated private func rule(_ o: UnsafeMutablePointer<JustObject>) -> JustInlineCSSRule {
    justImplOf(o, JustInlineCSSRule.self)
}

nonisolated func justImpl_CSSRule_get_parentRule(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let p = rule(o).parent else { return .null }
    return justCSSRuleValue(h, p)
}
nonisolated func justImpl_CSSRule_get_parentStyleSheet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    var top = rule(o)
    while let p = top.parent { top = p }
    return top.sheet?.value() ?? .null
}

nonisolated private func justCSSRuleListValue(_ h: JustHeapPtr, _ r: JustInlineCSSRule) -> JustValue {
    if let list = r.childList, list.obj != nil { return list.value() }
    let list = JustInlineRuleList(rule: r)
    let v = justImplNewWrapper(h, "CSSRuleList", list)
    if v.isObj { r.childList = list }
    return v
}

nonisolated private func justCSSRuleInsert(_ h: JustHeapPtr, _ r: JustInlineCSSRule, _ text: JustValue, _ index: UInt32) -> UInt32 {
    let parts = justSplitCSSRules(justDOMStr(h, text))
    guard parts.valid, parts.rules.count == 1, let t = parts.rules.first else { justThrowDOMException(h, "SyntaxError"); return 0 }
    var kids = justCSSRuleChildren(r)
    guard Int(index) <= kids.count else { justThrowDOMException(h, "IndexSizeError"); return 0 }
    let child = JustInlineCSSRule(t)
    child.parent = r
    kids.insert(child, at: Int(index))
    r.children = kids
    justCSSRegenerate(r)
    justCSSRuleChanged(h, r)
    return index
}

nonisolated private func justCSSRuleDelete(_ h: JustHeapPtr, _ r: JustInlineCSSRule, _ index: UInt32) {
    var kids = justCSSRuleChildren(r)
    guard Int(index) < kids.count else { justThrowDOMException(h, "IndexSizeError"); return }
    kids.remove(at: Int(index)).parent = nil
    r.children = kids
    justCSSRegenerate(r)
    justCSSRuleChanged(h, r)
}

// MARK: - CSSStyleRule / CSSPageRule / declaration rules

nonisolated func justImpl_CSSStyleRule_get_selectorText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justCSSCollapse(justCSSRuleSplit(rule(o).text).prelude))
}
nonisolated func justImpl_CSSStyleRule_set_selectorText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    let sel = justCSSCollapse(justDOMStr(h, v))
    guard !sel.isEmpty, !sel.contains("{"), !sel.contains("}"), !sel.hasPrefix("@") else { return }
    justCSSRuleSetPrelude(h, rule(o), sel)
}
nonisolated func justImpl_CSSStyleRule_get_style(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCSSRuleStyleValue(h, rule(o)) }
nonisolated func justImpl_CSSStyleRule_get_cssRules(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCSSRuleListValue(h, rule(o)) }
nonisolated func justImpl_CSSStyleRule_insertRule(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ t: JustValue, _ i: UInt32) -> UInt32 {
    justThrowDOMException(h, "HierarchyRequestError", "The operation would yield an incorrect node tree.")
    return 0
}
nonisolated func justImpl_CSSStyleRule_deleteRule(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) {
    justThrowDOMException(h, "IndexSizeError", "The index is not in the allowed range.")
}

nonisolated func justImpl_CSSPageRule_get_selectorText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justCSSRuleParams(rule(o))) }
nonisolated func justImpl_CSSPageRule_set_selectorText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    let sel = justCSSCollapse(justDOMStr(h, v))
    justCSSRuleSetPrelude(h, rule(o), sel.isEmpty ? "@page" : "@page " + sel)
}
nonisolated func justImpl_CSSPageRule_get_style(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCSSRuleStyleValue(h, rule(o)) }
nonisolated func justImpl_CSSFontFaceRule_get_style(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCSSRuleStyleValue(h, rule(o)) }
nonisolated func justImpl_CSSPositionTryRule_get_style(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCSSRuleStyleValue(h, rule(o)) }
nonisolated func justImpl_CSSPositionTryRule_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justCSSRuleParams(rule(o))) }

// MARK: - Grouping rules

nonisolated func justImpl_CSSGroupingRule_get_cssRules(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCSSRuleListValue(h, rule(o)) }
nonisolated func justImpl_CSSGroupingRule_insertRule(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ t: JustValue, _ i: UInt32) -> UInt32 {
    justCSSRuleInsert(h, rule(o), t, i)
}
nonisolated func justImpl_CSSGroupingRule_deleteRule(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) { justCSSRuleDelete(h, rule(o), i) }
nonisolated func justImpl_CSSConditionRule_get_conditionText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justCSSNormalizeCondition(justCSSRuleParams(rule(o))))
}
nonisolated func justImpl_CSSMediaRule_get_media(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCSSMediaListValue(h, rule(o)) }

/// `@container [name] query`: the name is a leading identifier that is not a query keyword.
nonisolated private func justCSSContainerParts(_ r: JustInlineCSSRule) -> (name: String, query: String) {
    let params = justCSSRuleParams(r)
    guard let first = params.split(separator: " ").first, !first.hasPrefix("("),
          !["not", "style", "scroll-state"].contains(where: { first.lowercased().hasPrefix($0) }) else {
        return ("", justCSSNormalizeCondition(params))
    }
    return (String(first), justCSSNormalizeCondition(String(params.dropFirst(first.count))))
}
nonisolated func justImpl_CSSContainerRule_get_containerName(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justCSSContainerParts(rule(o)).name) }
nonisolated func justImpl_CSSContainerRule_get_containerQuery(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justCSSContainerParts(rule(o)).query) }
nonisolated func justImpl_CSSLayerBlockRule_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justCSSRuleParams(rule(o))) }

/// `@scope (start) to (end)`.
nonisolated private func justCSSScopePart(_ r: JustInlineCSSRule, end: Bool) -> String? {
    let params = justCSSRuleParams(r)
    let pieces = params.components(separatedBy: " to ")
    let piece = end ? (pieces.count > 1 ? pieces[1] : nil) : (pieces.first.flatMap { $0.hasPrefix("(") ? $0 : nil })
    guard var p = piece?.trimmingCharacters(in: .whitespaces), p.hasPrefix("("), p.hasSuffix(")") else { return nil }
    p = String(p.dropFirst().dropLast())
    return p.trimmingCharacters(in: .whitespaces)
}
nonisolated func justImpl_CSSScopeRule_get_start(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justCSSScopePart(rule(o), end: false).map { justNewString(h, $0) } ?? .null
}
nonisolated func justImpl_CSSScopeRule_get_end(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justCSSScopePart(rule(o), end: true).map { justNewString(h, $0) } ?? .null
}

nonisolated private func justCSSFrozenStrings(_ h: JustHeapPtr, _ items: [String]) -> JustValue {
    var vals = items.map { justNewString(h, $0) }
    let a = vals.withUnsafeMutableBufferPointer { justNewArrayFrom(h, $0.baseAddress!, $0.count, consume: true) }
    vals.removeAll()
    if a.isObj { _ = justSetIntegrity(h, a.objPtr, .frozen) }
    return a
}
nonisolated func justImpl_CSSLayerStatementRule_get_nameList(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justCSSFrozenStrings(h, justCSSRuleParams(rule(o)).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
}

// MARK: - @import / @namespace

/// `url("x") rest` or `"x" rest`: the URL and the rest.
nonisolated private func justCSSURLAndRest(_ params: String) -> (url: String, rest: String) {
    var s = Substring(params)
    var url = ""
    if s.lowercased().hasPrefix("url(") {
        s = s.dropFirst(4)
        let close = s.firstIndex(of: ")") ?? s.endIndex
        url = justCSSUnquote(s[..<close].trimmingCharacters(in: .whitespaces))
        s = close < s.endIndex ? s[s.index(after: close)...] : ""
    } else if let q = s.first, q == "\"" || q == "'" {
        let rest = s.dropFirst()
        let close = rest.firstIndex(of: q) ?? rest.endIndex
        url = String(rest[..<close])
        s = close < rest.endIndex ? rest[rest.index(after: close)...] : ""
    }
    return (url, s.trimmingCharacters(in: .whitespaces))
}
nonisolated func justImpl_CSSImportRule_get_href(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justCSSURLAndRest(justCSSRuleParams(rule(o))).url)
}
nonisolated func justImpl_CSSImportRule_get_media(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCSSMediaListValue(h, rule(o)) }
nonisolated func justImpl_CSSImportRule_get_styleSheet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { .null }
nonisolated func justImpl_CSSImportRule_get_layerName(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let rest = justCSSURLAndRest(justCSSRuleParams(rule(o))).rest
    if rest.lowercased().hasPrefix("layer(") {
        let inner = rest.dropFirst(6).prefix { $0 != ")" }
        return justNewString(h, inner.trimmingCharacters(in: .whitespaces))
    }
    if rest.lowercased() == "layer" || rest.lowercased().hasPrefix("layer ") { return justNewString(h, "") }
    return .null
}
nonisolated func justImpl_CSSImportRule_get_supportsText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let rest = justCSSURLAndRest(justCSSRuleParams(rule(o))).rest
    guard let r = rest.lowercased().range(of: "supports(") else { return .null }
    let start = rest.index(rest.startIndex, offsetBy: rest.lowercased().distance(from: rest.lowercased().startIndex, to: r.upperBound))
    var depth = 1, end = start
    while end < rest.endIndex {
        if rest[end] == "(" { depth += 1 } else if rest[end] == ")" { depth -= 1; if depth == 0 { break } }
        end = rest.index(after: end)
    }
    return justNewString(h, String(rest[start..<end]))
}
/// The media query part of an @import's prelude (after the URL, layer and supports).
nonisolated private func justCSSImportMedia(_ r: JustInlineCSSRule) -> String {
    var rest = justCSSURLAndRest(justCSSRuleParams(r)).rest
    for kw in ["layer(", "supports("] {
        if let range = rest.lowercased().range(of: kw), rest.lowercased().distance(from: rest.lowercased().startIndex, to: range.lowerBound) == 0 {
            var depth = 0
            var idx = rest.startIndex
            while idx < rest.endIndex {
                if rest[idx] == "(" { depth += 1 } else if rest[idx] == ")" { depth -= 1; if depth == 0 { break } }
                idx = rest.index(after: idx)
            }
            rest = idx < rest.endIndex ? String(rest[rest.index(after: idx)...]).trimmingCharacters(in: .whitespaces) : ""
        }
    }
    if rest.lowercased() == "layer" { rest = "" } else if rest.lowercased().hasPrefix("layer ") { rest = String(rest.dropFirst(6)) }
    return rest
}

nonisolated func justImpl_CSSNamespaceRule_get_namespaceURI(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let params = justCSSRuleParams(rule(o))
    let parts = params.split(separator: " ", maxSplits: 1).map(String.init)
    let urlPart = parts.count == 2 && !parts[0].lowercased().hasPrefix("url(") && parts[0].first != "\"" && parts[0].first != "'" ? parts[1] : params
    return justNewString(h, justCSSURLAndRest(urlPart).url)
}
nonisolated func justImpl_CSSNamespaceRule_get_prefix(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let params = justCSSRuleParams(rule(o))
    guard let first = params.split(separator: " ").first, params.contains(" "),
          !first.lowercased().hasPrefix("url("), first.first != "\"", first.first != "'" else { return justNewString(h, "") }
    return justNewString(h, String(first))
}

// MARK: - @keyframes / keyframe

nonisolated func justImpl_CSSKeyframesRule_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justCSSUnquote(justCSSRuleParams(rule(o))))
}
nonisolated func justImpl_CSSKeyframesRule_set_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    let r = rule(o)
    let kw = justCSSAtKeyword(r.text)
    _ = justCSSRuleChildren(r)
    justCSSRuleSetPrelude(h, r, kw + " " + justDOMStr(h, v))
}
nonisolated func justImpl_CSSKeyframesRule_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(justCSSRuleChildren(rule(o)).count) }
nonisolated func justImpl_CSSKeyframesRule_get_cssRules(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCSSRuleListValue(h, rule(o)) }
nonisolated func justImpl_CSSKeyframesRule_appendRule(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ t: JustValue) {
    let r = rule(o)
    let parts = justSplitCSSRules(justDOMStr(h, t))
    guard parts.valid, parts.rules.count == 1 else { return }
    _ = justCSSRuleInsert(h, r, t, UInt32(justCSSRuleChildren(r).count))
}
nonisolated private func justCSSFindKeyframe(_ h: JustHeapPtr, _ r: JustInlineCSSRule, _ select: JustValue) -> Int? {
    let key = justCSSKeyText(justDOMStr(h, select))
    return justCSSRuleChildren(r).lastIndex { justCSSKeyText(justCSSRuleSplit($0.text).prelude) == key }
}
nonisolated func justImpl_CSSKeyframesRule_deleteRule(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ select: JustValue) {
    let r = rule(o)
    if let i = justCSSFindKeyframe(h, r, select) { justCSSRuleDelete(h, r, UInt32(i)) }
}
nonisolated func justImpl_CSSKeyframesRule_findRule(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ select: JustValue) -> JustValue {
    let r = rule(o)
    guard let i = justCSSFindKeyframe(h, r, select) else { return .null }
    return justCSSRuleValue(h, justCSSRuleChildren(r)[i])
}
nonisolated func justImpl_CSSKeyframeRule_get_keyText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justCSSKeyText(justCSSRuleSplit(rule(o).text).prelude))
}
nonisolated func justImpl_CSSKeyframeRule_set_keyText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    let keys = justCSSKeyText(justDOMStr(h, v))
    let ok = !keys.isEmpty && keys.components(separatedBy: ", ").allSatisfy { k in
        k.hasSuffix("%") && Double(k.dropLast()).map { $0 >= 0 && $0 <= 100 } == true
    }
    guard ok else { justThrowDOMException(h, "SyntaxError", "The string did not match the expected pattern."); return }
    justCSSRuleSetPrelude(h, rule(o), keys)
}
nonisolated func justImpl_CSSKeyframeRule_get_style(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCSSRuleStyleValue(h, rule(o)) }

// MARK: - Descriptor rules

nonisolated private func desc(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: String) -> JustValue {
    justNewString(h, justCSSDescriptor(rule(o), name) ?? "")
}
nonisolated func justImpl_CSSCounterStyleRule_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justCSSRuleParams(rule(o))) }
nonisolated func justImpl_CSSCounterStyleRule_get_system(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "system") }
nonisolated func justImpl_CSSCounterStyleRule_get_symbols(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "symbols") }
nonisolated func justImpl_CSSCounterStyleRule_get_additiveSymbols(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "additive-symbols") }
nonisolated func justImpl_CSSCounterStyleRule_get_negative(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "negative") }
nonisolated func justImpl_CSSCounterStyleRule_get_prefix(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "prefix") }
nonisolated func justImpl_CSSCounterStyleRule_get_suffix(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "suffix") }
nonisolated func justImpl_CSSCounterStyleRule_get_range(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "range") }
nonisolated func justImpl_CSSCounterStyleRule_get_pad(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "pad") }
nonisolated func justImpl_CSSCounterStyleRule_get_speakAs(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "speak-as") }
nonisolated func justImpl_CSSCounterStyleRule_get_fallback(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "fallback") }

nonisolated func justImpl_CSSPropertyRule_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justCSSRuleParams(rule(o))) }
nonisolated func justImpl_CSSPropertyRule_get_syntax(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justCSSUnquote(justCSSDescriptor(rule(o), "syntax") ?? ""))
}
nonisolated func justImpl_CSSPropertyRule_get_inherits(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justCSSDescriptor(rule(o), "inherits")?.lowercased() == "true"
}
nonisolated func justImpl_CSSPropertyRule_get_initialValue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justCSSDescriptor(rule(o), "initial-value").map { justNewString(h, $0) } ?? .null
}
nonisolated func justImpl_CSSFontFeatureValuesRule_get_fontFamily(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justCSSRuleParams(rule(o))) }
nonisolated func justImpl_CSSFontPaletteValuesRule_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justCSSRuleParams(rule(o))) }
nonisolated func justImpl_CSSFontPaletteValuesRule_get_fontFamily(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "font-family") }
nonisolated func justImpl_CSSFontPaletteValuesRule_get_basePalette(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "base-palette") }
nonisolated func justImpl_CSSFontPaletteValuesRule_get_overrideColors(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "override-colors") }
nonisolated func justImpl_CSSViewTransitionRule_get_navigation(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { desc(h, o, "navigation") }
nonisolated func justImpl_CSSViewTransitionRule_get_types(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justCSSFrozenStrings(h, (justCSSDescriptor(rule(o), "types") ?? "").split(separator: " ").map(String.init).filter { $0 != "none" })
}

// MARK: - MediaList

nonisolated final class JustCSSMediaListImpl: JustWrapperImpl {
    weak var rule: JustInlineCSSRule?
    init(rule: JustInlineCSSRule) { self.rule = rule }

    var text: String {
        guard let rule else { return "" }
        return justCSSNormalizeCondition(justCSSRuleKind(rule) == .importRule ? justCSSImportMedia(rule) : justCSSRuleParams(rule))
    }
    var media: [String] {
        let t = text
        guard !t.isEmpty else { return [] }
        return t.components(separatedBy: ", ")
    }
    func set(_ h: JustHeapPtr, _ media: [String]) {
        guard let rule else { return }
        let joined = media.joined(separator: ", ")
        if justCSSRuleKind(rule) == .importRule {
            let params = justCSSRuleParams(rule)
            let mediaPart = justCSSImportMedia(rule)
            let head = mediaPart.isEmpty ? params : String(params.dropLast(mediaPart.count)).trimmingCharacters(in: .whitespaces)
            justCSSRuleSetPrelude(h, rule, "@import " + head + (joined.isEmpty ? "" : " " + joined))
        } else {
            _ = justCSSRuleChildren(rule)
            justCSSRuleSetPrelude(h, rule, "@media " + (joined.isEmpty ? "all" : joined))
        }
    }
}

nonisolated func justCSSMediaListValue(_ h: JustHeapPtr, _ r: JustInlineCSSRule) -> JustValue {
    if let m = r.mediaList, m.obj != nil { return m.value() }
    let m = JustCSSMediaListImpl(rule: r)
    let v = justImplNewWrapper(h, "MediaList", m)
    if v.isObj { r.mediaList = m }
    return v
}
@inline(__always) nonisolated private func mlist(_ o: UnsafeMutablePointer<JustObject>) -> JustCSSMediaListImpl {
    justImplOf(o, JustCSSMediaListImpl.self)
}
nonisolated func justImpl_MediaList_get_mediaText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, mlist(o).text) }
nonisolated func justImpl_MediaList_set_mediaText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    let t = justCSSNormalizeCondition(justDOMStr(h, v))
    mlist(o).set(h, t.isEmpty ? [] : t.components(separatedBy: ", "))
}
nonisolated func justImpl_MediaList_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(mlist(o).media.count) }
nonisolated func justImpl_MediaList_item(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    let m = mlist(o).media
    return Int(i) < m.count ? justNewString(h, m[Int(i)]) : .null
}
nonisolated func justImpl_MediaList_indexedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    let m = mlist(o).media
    return Int(i) < m.count ? justNewString(h, m[Int(i)]) : .uninitialized
}
nonisolated func justImpl_MediaList_indexedLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(mlist(o).media.count) }
nonisolated func justImpl_MediaList_appendMedium(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    let m = mlist(o), add = justCSSNormalizeCondition(justDOMStr(h, v))
    guard !add.isEmpty, !m.media.contains(add) else { return }
    m.set(h, m.media + [add])
}
nonisolated func justImpl_MediaList_deleteMedium(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    let m = mlist(o), del = justCSSNormalizeCondition(justDOMStr(h, v))
    guard m.media.contains(del) else { justThrowDOMException(h, "NotFoundError", "The object can not be found here."); return }
    m.set(h, m.media.filter { $0 != del })
}
