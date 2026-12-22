// DOMParser and DOMImplementation create detached documents in the embedder's node representation.

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

nonisolated private let justXMLNS = "http://www.w3.org/XML/1998/namespace"
nonisolated private let justXMLNSDeclaration = "http://www.w3.org/2000/xmlns/"
nonisolated private let justSVGDocumentNS = "http://www.w3.org/2000/svg"
nonisolated private let justXMLParserErrorNS = "http://www.mozilla.org/newlayout/xml/parsererror.xml"

nonisolated final class JustDOMImplementation: JustWrapperImpl {
    let document: JustHostNode

    init(_ document: JustHostNode) {
        self.document = document
    }
}

nonisolated func justImpl_Document_get_implementation(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplNewWrapper(h, "DOMImplementation", JustDOMImplementation(justDOMN(object)))
}

nonisolated func justImpl_Document_get_defaultView(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    let doc = justDOMN(object)
    guard let realm = justDOMEventRealm(h, for: doc) else { return .null }
    return justDupped(.obj(realm.pointee.global))
}

nonisolated func justImpl_Document_get_location(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let realm = justDOMEventRealm(h, for: justDOMN(object)) else { return .null }
    return justGet(h, realm.pointee.global, justStaticAtom(h, "location"))
}

nonisolated func justImpl_Document_get_scripts(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewCollection(h, JustDOMCollection(root: justDOMN(object), kind: .scripts), list: false)
}

private nonisolated func documentElements(_ h: JustHeapPtr, _ doc: JustObjPtr, _ tags: Set<String>, requiring: String? = nil) -> JustValue {
    let collection = JustDOMCollection(root: justDOMN(doc), kind: .htmlElements(tags, requiring: requiring))
    return justDOMNewCollection(h, collection, list: false)
}
nonisolated func justImpl_Document_get_links(_ h: JustHeapPtr, _ doc: JustObjPtr) -> JustValue {
    documentElements(h, doc, ["a", "area"], requiring: "href")
}
nonisolated func justImpl_Document_get_anchors(_ h: JustHeapPtr, _ doc: JustObjPtr) -> JustValue {
    documentElements(h, doc, ["a"], requiring: "name")
}
nonisolated func justImpl_Document_get_images(_ h: JustHeapPtr, _ doc: JustObjPtr) -> JustValue {
    documentElements(h, doc, ["img"])
}
nonisolated func justImpl_Document_get_forms(_ h: JustHeapPtr, _ doc: JustObjPtr) -> JustValue {
    documentElements(h, doc, ["form"])
}
nonisolated func justImpl_Document_get_embeds(_ h: JustHeapPtr, _ doc: JustObjPtr) -> JustValue {
    documentElements(h, doc, ["embed"])
}
nonisolated func justImpl_Document_get_plugins(_ h: JustHeapPtr, _ doc: JustObjPtr) -> JustValue {
    justGet(h, doc, justStaticAtom(h, "embeds"))
}

nonisolated private func justDOMQNameParts(_ name: String) -> (prefix: String?, local: String)? {
    let parts = name.split(separator: ":", omittingEmptySubsequences: false)
    guard (1...2).contains(parts.count), parts.allSatisfy({ justDOMValidName(String($0)) }) else { return nil }
    return (parts.count == 2 ? String(parts[0]) : nil, String(parts[parts.count - 1]))
}

nonisolated func justImpl_DOMImplementation_createDocumentType(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                               _ qualifiedName: JustValue, _ publicID: JustValue,
                                                               _ systemID: JustValue) -> JustValue {
    let name = justDOMStr(h, qualifiedName)
    guard justDOMQNameParts(name) != nil else { return justThrowDOMException(h, "InvalidCharacterError", justDOMTextInvalidChar) }
    let source = justImplOf(object, JustDOMImplementation.self).document
    guard let node = source.justCreateDocumentType(name: name, publicId: justDOMStr(h, publicID),
                                                  systemId: justDOMStr(h, systemID)) else {
        return justThrowDOMException(h, "NotSupportedError", nil)
    }
    return justDOMWrap(h, node)
}

nonisolated func justImpl_DOMImplementation_createDocument(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                           _ namespace: JustValue, _ qualifiedName: JustValue,
                                                           _ doctype: UnsafeMutablePointer<JustObject>?) -> JustValue {
    let ns: String? = namespace.isUndefinedOrNull ? nil : justDOMStr(h, namespace)
    let source = justImplOf(object, JustDOMImplementation.self).document
    let contentType = ns == justHTMLNamespace ? "application/xhtml+xml" : ns == justSVGDocumentNS ? "image/svg+xml" : "application/xml"
    guard let document = source.justCreateDocument(contentType: contentType, url: "about:blank") else {
        return justThrowDOMException(h, "NotSupportedError", nil)
    }
    let name = justDOMStr(h, qualifiedName)
    var root: JustHostNode?
    if !name.isEmpty {
        guard let (uri, prefix, local) = justDOMValidateAndExtract(h, ns, name, method: "createDocument", iface: "DOMImplementation") else {
            return .exception
        }
        guard let element = document.justCreateElement(localName: local, namespaceURI: uri, prefix: prefix) else {
            return justThrowDOMException(h, "NotSupportedError", nil)
        }
        root = element
    }
    if let doctype {
        let node = justDOMN(doctype)
        justDOMRemove(h, node)
        justDOMAdopt(h, node, into: document)
        document.justInsertChild(node, before: nil)
    }
    if let root { document.justInsertChild(root, before: nil) }
    return justDOMWrap(h, document)
}

nonisolated func justImpl_DOMImplementation_createHTMLDocument(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                               _ title: JustValue) -> JustValue {
    let source = justImplOf(object, JustDOMImplementation.self).document
    guard let document = source.justCreateDocument(contentType: "text/html", url: "about:blank"),
          let doctype = document.justCreateDocumentType(name: "html", publicId: "", systemId: ""),
          let html = document.justCreateElement(localName: "html", namespaceURI: justHTMLNamespace, prefix: nil),
          let head = document.justCreateElement(localName: "head", namespaceURI: justHTMLNamespace, prefix: nil),
          let body = document.justCreateElement(localName: "body", namespaceURI: justHTMLNamespace, prefix: nil) else {
        return justThrowDOMException(h, "NotSupportedError", nil)
    }
    document.justInsertChild(doctype, before: nil)
    document.justInsertChild(html, before: nil)
    html.justInsertChild(head, before: nil)
    html.justInsertChild(body, before: nil)
    if !title.isUndefined {
        guard let element = document.justCreateElement(localName: "title", namespaceURI: justHTMLNamespace, prefix: nil),
              let text = document.justCreateText(justDOMStr(h, title)) else {
            return justThrowDOMException(h, "NotSupportedError", nil)
        }
        head.justInsertChild(element, before: nil)
        element.justInsertChild(text, before: nil)
    }
    return justDOMWrap(h, document)
}

nonisolated func justImpl_DOMImplementation_hasFeature(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Bool {
    true
}

nonisolated func justImpl_DOMParser_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    justImplNewWrapper(h, "DOMParser", JustWrapperImpl(), newTarget: newTarget)
}

nonisolated func justImpl_DOMParser_parseFromString(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                   _ text: JustValue, _ type: Int) -> JustValue {
    guard let host = justDOMCurrentDocument(h),
          let doc = justDOMParseDetachedDocument(h, host: host, source: justDOMStr(h, text),
                                                mime: justIDLEnum_SupportedType[type].description,
                                                url: host.justURL, reportErrors: true) else {
        return justThrowDOMException(h, "NotSupportedError", nil)
    }
    return justDOMWrap(h, doc)
}

/// Makes a host-native tree that can be imported or adopted into the page.
nonisolated func justDOMParseDetachedDocument(_ h: JustHeapPtr, host: JustHostNode, source: String,
                                              mime: String, url: String, reportErrors: Bool) -> JustHostNode? {
    let doc: JustHostNode
    if mime == "text/html" {
        guard let parsed = host.justParseHTMLDocument(source, url: url) else { return nil }
        doc = parsed
    } else {
        guard let candidate = host.justCreateDocument(contentType: mime, url: url) else { return nil }
        let delegate = JustDetachedXMLParser(candidate)
        let parser = XMLParser(data: Data(justDOMXMLUTF8Source(source).utf8))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        if parser.parse(), delegate.sawRoot, !delegate.failed {
            doc = candidate
        } else {
            guard reportErrors, let errorDoc = host.justCreateDocument(contentType: mime, url: url),
                  let root = errorDoc.justCreateElement(localName: "parsererror", namespaceURI: justXMLParserErrorNS, prefix: nil),
                  let message = errorDoc.justCreateText(parser.parserError?.localizedDescription ?? "Invalid XML") else { return nil }
            root.justInsertChild(message, before: nil)
            errorDoc.justInsertChild(root, before: nil)
            return errorDoc
        }
    }
    justScriptMarkAlreadyStarted(h, in: [doc], onlyIfWouldStart: false)
    return doc
}

/// DOMParser receives Unicode text. An XML declaration cannot reinterpret it as a legacy byte encoding.
nonisolated private func justDOMXMLUTF8Source(_ source: String) -> String {
    let body = source.unicodeScalars.first == "\u{FEFF}" ? String(source.unicodeScalars.dropFirst()) : source
    guard body.hasPrefix("<?xml"), let separator = body.utf8.dropFirst(5).first,
          [9, 10, 13, 32].contains(separator), let end = body.range(of: "?>") else { return body }
    var header = String(body[..<end.lowerBound])
    if let encoding = header.range(of: #"(?<=\s)encoding\s*=\s*(?:"[^"]*"|'[^']*')"#, options: .regularExpression) {
        header.replaceSubrange(encoding, with: #"encoding="UTF-8""#)
    }
    return header + body[end.lowerBound...]
}

nonisolated final class JustDetachedXMLParser: NSObject, XMLParserDelegate {
    private struct Frame {
        let node: JustHostNode
        var namespaces: [String: String]
    }

    let document: JustHostNode
    private var frames: [Frame]
    private(set) var sawRoot = false
    private(set) var failed = false

    init(_ document: JustHostNode) {
        self.document = document
        frames = [Frame(node: document, namespaces: ["xml": justXMLNS])]
    }

    private func reject(_ parser: XMLParser) {
        failed = true
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes values: [String: String]) {
        guard let parent = frames.last, let name = justDOMQNameParts(elementName) else { reject(parser); return }
        var namespaces = parent.namespaces
        // Foundation returns qualified attribute names when namespace processing is disabled.
        for (attribute, value) in values {
            if attribute == "xmlns" {
                if value == justXMLNS || value == justXMLNSDeclaration { reject(parser); return }
                namespaces[""] = value.isEmpty ? nil : value
            } else if attribute.hasPrefix("xmlns:") {
                let prefix = String(attribute.dropFirst(6))
                guard !value.isEmpty, prefix != "xmlns", value != justXMLNSDeclaration,
                      (prefix == "xml") == (value == justXMLNS) else { reject(parser); return }
                namespaces[prefix] = value
            }
        }
        if let prefix = name.prefix, prefix == "xmlns" || namespaces[prefix] == nil {
            reject(parser)
            return
        }
        let uri = namespaces[name.prefix ?? ""]
        guard let node = document.justCreateElement(localName: name.local, namespaceURI: uri, prefix: name.prefix) else {
            reject(parser)
            return
        }
        var expandedNames: Set<ExpandedAttribute> = []
        for attr in values.keys.sorted() {
            guard let key = justDOMQNameParts(attr), let value = values[attr] else { reject(parser); return }
            var uri: String?
            if attr == "xmlns" || key.prefix == "xmlns" { uri = justXMLNSDeclaration }
            else if let prefix = key.prefix {
                guard let bound = namespaces[prefix] else { reject(parser); return }
                uri = bound
            }
            guard expandedNames.insert(ExpandedAttribute(namespaceURI: uri, localName: key.local)).inserted else {
                reject(parser)
                return
            }
            node.justSetAttribute(JustHostAttribute(namespaceURI: uri, prefix: key.prefix, localName: key.local, value: value))
        }
        if frames.count == 1 {
            guard !sawRoot else { reject(parser); return }
            sawRoot = true
        }
        parent.node.justInsertChild(node, before: nil)
        frames.append(Frame(node: node, namespaces: namespaces))
    }

    private struct ExpandedAttribute: Hashable {
        let namespaceURI: String?
        let localName: String
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if frames.count > 1 { frames.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard frames.count > 1, let node = frames.last?.node else { return }
        if let previous = node.justLastChild, previous.justKind == .text {
            previous.justData += string
        } else if let text = document.justCreateText(string) {
            node.justInsertChild(text, before: nil)
        } else {
            reject(parser)
        }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, foundComment comment: String) {
        guard let container = frames.last?.node, let node = document.justCreateComment(comment) else { reject(parser); return }
        container.justInsertChild(node, before: nil)
    }
}

