// The HTML content-attribute reflection used by the generated WebIDL thunks.
import Foundation

typealias JustHTMLElementObject = UnsafeMutablePointer<JustObject>

nonisolated func justReflectGetString(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String) -> JustValue {
    justDOMNewStr(h, justDOMAttrByNS(justDOMN(object), nil, name)?.value ?? "")
}

nonisolated func justReflectGetNullableString(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String) -> JustValue {
    guard let value = justDOMAttrByNS(justDOMN(object), nil, name)?.value else { return .null }
    return justDOMNewStr(h, value)
}

nonisolated func justReflectSetString(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String, _ value: JustValue) {
    justDOMSetAttr(h, justDOMN(object), JustHostAttribute(name, justDOMStr(h, value)))
}

nonisolated func justReflectSetNullableString(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String, _ value: JustValue) {
    if value.isNull {
        let node = justDOMN(object)
        if let attribute = justDOMAttrByNS(node, nil, name) { justDOMRemoveAttr(h, node, attribute) }
    } else {
        justReflectSetString(h, object, name, value)
    }
}

/// `JUST_BASE_URL_WALK_LEGACY=1`: find the `<base href>` with a node-by-node walk through the host protocol (old).
nonisolated let justBaseURLWalkLegacy = ProcessInfo.processInfo.environment["JUST_BASE_URL_WALK_LEGACY"] == "1"

/// The first HTML `<base>` with an `href` in tree order. A host that runs selectors itself answers in one call; the
/// walk made one host call per node, on every reflected URL read (`a.href`, `img.src`), which on a large document
/// without a `<base>` visited every node each time.
nonisolated func justDOMFirstBaseWithHref(_ document: JustHostNode) -> JustHostNode? {
    if !justBaseURLWalkLegacy, case .nodes(let found) = document.justQuerySelectorAll("base[href]", firstOnly: false) {
        return found.first { justDOMIsHTML($0) }
    }
    return justDOMFirstDescendant(document, {
        $0.justLocalName == "base" && justDOMIsHTML($0) && justDOMAttrByNS($0, nil, "href") != nil
    })
}

nonisolated func justDOMDocumentBaseURL(_ node: JustHostNode) -> String {
    guard let document = justDOMDocumentOf(node) else { return "about:blank" }
    let fallback = document.justURL
    guard let base = justDOMFirstBaseWithHref(document), let href = justDOMAttrByNS(base, nil, "href")?.value,
       let url = WHATWGURL.parse(href, base: fallback),
       url.scheme != "data", url.scheme != "javascript" else { return fallback }
    return url.href
}

nonisolated func justReflectGetURL(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String) -> JustValue {
    let node = justDOMN(object)
    guard let raw = justDOMAttrByNS(node, nil, name)?.value else { return justDOMNewStr(h, "") }
    let base = node.justLocalName == "base" && name == "href"
        ? justDOMDocumentOf(node)?.justURL
        : justDOMDocumentBaseURL(node)
    return justDOMNewStr(h, WHATWGURL.parse(raw, base: base)?.href ?? raw)
}

nonisolated func justReflectGetEnum(
    _ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String, _ keywords: [String],
    missing: String?, invalid: String?, empty: String?, nullable: Bool
) -> JustValue {
    let result: String?
    if let value = justDOMAttrByNS(justDOMN(object), nil, name)?.value {
        let keyword = String(decoding: value.utf8.map(justASCIILower), as: UTF8.self)
        if keyword.isEmpty, let empty { result = empty }
        else { result = keywords.first { $0 == keyword } ?? invalid }
    } else {
        result = missing
    }
    if let result { return justDOMNewStr(h, result) }
    return nullable ? .null : justDOMNewStr(h, "")
}

nonisolated func justReflectGetBool(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String) -> Bool {
    justDOMAttrByNS(justDOMN(object), nil, name) != nil
}

nonisolated func justReflectSetBool(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String, _ value: Bool) {
    let node = justDOMN(object)
    if value {
        justDOMSetAttr(h, node, JustHostAttribute(name, ""))
    } else if let attribute = justDOMAttrByNS(node, nil, name) {
        justDOMRemoveAttr(h, node, attribute)
    }
}

/// HTML integer parsing consumes the initial ASCII digit run and ignores trailing text.
nonisolated func justReflectParseInteger(_ value: String, allowNegative: Bool) -> Int32? {
    var bytes = value.utf8.drop(while: { $0 == 9 || $0 == 10 || $0 == 12 || $0 == 13 || $0 == 32 })
    let negative = bytes.first == 45
    if negative || bytes.first == 43 { bytes = bytes.dropFirst() }
    var count = 0
    var result: Int64 = 0
    let limit = negative ? -Int64(Int32.min) : Int64(Int32.max)
    for byte in bytes {
        guard byte >= 48 && byte <= 57 else { break }
        result = result * 10 + Int64(byte - 48)
        guard result <= limit else { return nil }
        count += 1
    }
    guard count > 0, allowNegative || !negative || result == 0 else { return nil }
    return Int32(negative ? -result : result)
}

nonisolated func justReflectGetLong(
    _ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String, _ fallback: Int32, nonNegative: Bool
) -> Int32 {
    guard let raw = justDOMAttrByNS(justDOMN(object), nil, name)?.value else { return fallback }
    return justReflectParseInteger(raw, allowNegative: !nonNegative) ?? fallback
}

nonisolated func justReflectSetLong(
    _ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String, _ value: Int32, nonNegative: Bool
) {
    guard !nonNegative || value >= 0 else {
        justThrowDOMException(h, "IndexSizeError", "The value is less than zero.")
        return
    }
    justDOMSetAttr(h, justDOMN(object), JustHostAttribute(name, String(value)))
}

nonisolated enum JustReflectUnsignedMode { case plain, positive, positiveWithFallback }

nonisolated func justReflectGetULong(
    _ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String, _ fallback: UInt32, _ mode: JustReflectUnsignedMode
) -> UInt32 {
    guard let raw = justDOMAttrByNS(justDOMN(object), nil, name)?.value,
          let value = justReflectParseInteger(raw, allowNegative: false),
          value != 0 || mode == .plain else { return fallback }
    return UInt32(value)
}

nonisolated func justReflectSetULong(
    _ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: String, _ value: UInt32, _ fallback: UInt32,
    _ mode: JustReflectUnsignedMode
) {
    if value == 0 && mode == .positive {
        justThrowDOMException(h, "IndexSizeError", "The value is zero.")
        return
    }
    let reflected = value > UInt32(Int32.max) || (value == 0 && mode != .plain) ? fallback : value
    justDOMSetAttr(h, justDOMN(object), JustHostAttribute(name, String(reflected)))
}
