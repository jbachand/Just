// DOM/XMLSerializer.swift — XML-SERIALIZER: `XMLSerializer.serializeToString(root)` (DOM Parsing §3.2 "XML
// serialization", require well-formed = false), as WebKit's MarkupAccumulator writes it: the namespace prefix map
// with inherited default namespaces, `xmlns` declarations added where the tree needs them, generated `ns1`… prefixes,
// HTML void elements as `<br />` and other childless elements as `<c/>`, template contents for an HTML template,
// `&` `<` `>` escaped in text and `&` `"` `<` `>` in attribute values. Iterative (explicit stack): any depth.
// `JUST_XML_SERIALIZER_LEGACY=1` = no XMLSerializer interface.

import Foundation

nonisolated let justXMLSerializerLegacy = ProcessInfo.processInfo.environment["JUST_XML_SERIALIZER_LEGACY"] == "1"

nonisolated private let justXMLNS = "http://www.w3.org/2000/xmlns/"
nonisolated private let justXMLNamespace = "http://www.w3.org/XML/1998/namespace"

nonisolated private let justHTMLVoidTags: Set<String> = [
    "area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img", "input", "keygen", "link",
    "meta", "param", "source", "track", "wbr",
]

nonisolated final class JustXMLSerializerImpl: JustWrapperImpl {}

nonisolated func justImpl_XMLSerializer_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    justImplNewWrapper(h, "XMLSerializer", JustXMLSerializerImpl(), newTarget: newTarget)
}

nonisolated func justImpl_XMLSerializer_serializeToString(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                          _ root: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justXMLSerialize(justDOMN(root)))
}

nonisolated private func justXMLEscape(_ s: String, attribute: Bool) -> String {
    var out = ""
    out.reserveCapacity(s.utf8.count)
    for c in s.unicodeScalars {
        switch c {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        case "\"" where attribute: out += "&quot;"
        default: out.unicodeScalars.append(c)
        }
    }
    return out
}

/// The namespace prefix map (namespace -> prefixes, most recent last) and the generated-prefix counter.
nonisolated private struct JustXMLNSState {
    var map: [String: [String]] = [justXMLNamespace: ["xml"]]
    var contextNS: String?
}

nonisolated private final class JustXMLPrefixIndex { var next = 1 }

/// DOM Parsing §3.2.1.1 "serialize an element", without the well-formed checks.
nonisolated private func justXMLOpenTag(_ el: JustHostNode, _ state: inout JustXMLNSState, _ index: JustXMLPrefixIndex) -> (open: String, close: String?, childState: JustXMLNSState) {
    var map = state.map
    let ns = el.justNamespaceURI
    var localPrefixes: [String: String] = [:]
    var localDefaultNS: String?? = nil
    // "Record the namespace information".
    for a in el.justAttributes where a.namespaceURI == justXMLNS {
        if a.prefix == nil && a.localName == "xmlns" { localDefaultNS = .some(a.value); continue }
        if a.prefix == "xmlns" {
            if a.value == justXMLNamespace { continue }
            if map[a.value]?.contains(a.localName) != true { map[a.value, default: []].append(a.localName) }
            localPrefixes[a.localName] = a.value
        }
    }
    var inherited = state.contextNS
    var qname = ""
    var declarations = ""
    var ignoreNamespaceDefinitionAttr = false
    if inherited == ns {
        if localDefaultNS != nil { ignoreNamespaceDefinitionAttr = true }
        qname = ns == justXMLNamespace ? "xml:" + el.justLocalName : el.justLocalName
    } else {
        let prefix = el.justPrefix
        // "retrieving a preferred prefix string"
        var candidate: String? = nil
        if let ns, let list = map[ns] {
            if let prefix, list.contains(prefix) { candidate = prefix } else { candidate = list.last }
        }
        if prefix == "xmlns" {
            qname = "xmlns:" + el.justLocalName
        } else if let candidate {
            qname = candidate + ":" + el.justLocalName
        } else if let prefix, let ns {
            var p = prefix
            if localPrefixes[p] != nil {
                p = "ns\(index.next)"; index.next += 1
            }
            map[ns, default: []].append(p)
            qname = p + ":" + el.justLocalName
            declarations += " xmlns:" + p + "=\"" + justXMLEscape(ns, attribute: true) + "\""
        } else if localDefaultNS == nil || localDefaultNS! != ns {
            ignoreNamespaceDefinitionAttr = true
            qname = el.justLocalName
            inherited = ns
            declarations += " xmlns=\"" + justXMLEscape(ns ?? "", attribute: true) + "\""
        } else {
            qname = el.justLocalName
            inherited = ns
        }
    }
    var open = "<" + qname + declarations
    // "serializing an element's attributes"
    for a in el.justAttributes {
        var aname = a.localName
        if let ans = a.namespaceURI {
            if ans == justXMLNS {
                if a.prefix == nil && a.localName == "xmlns" && ignoreNamespaceDefinitionAttr { continue }
                if a.prefix == "xmlns", localPrefixes[a.localName] == nil { continue }
                aname = a.prefix == nil ? "xmlns" : "xmlns:" + a.localName
            } else if ans == justXMLNamespace {
                aname = "xml:" + a.localName
            } else {
                var p = map[ans]?.last
                if let ap = a.prefix, map[ans]?.contains(ap) == true { p = ap }
                if p == nil || p == "xmlns" {
                    var gen = a.prefix ?? ""
                    if gen.isEmpty || localPrefixes[gen] != nil || map.values.contains(where: { $0.contains(gen) }) {
                        gen = "ns\(index.next)"; index.next += 1
                    }
                    map[ans, default: []].append(gen)
                    open += " xmlns:" + gen + "=\"" + justXMLEscape(ans, attribute: true) + "\""
                    p = gen
                }
                aname = p! + ":" + a.localName
            }
        }
        open += " " + aname + "=\"" + justXMLEscape(a.value, attribute: true) + "\""
    }
    let isHTML = ns == justHTMLNamespace
    let hasChildren = el.justFirstChild != nil || (isHTML && el.justLocalName == "template" && el.justTemplateContent?.justFirstChild != nil)
    if isHTML && !hasChildren && justHTMLVoidTags.contains(el.justLocalName) {
        return (open + " />", nil, JustXMLNSState(map: map, contextNS: inherited))
    }
    if !isHTML && !hasChildren {
        return (open + "/>", nil, JustXMLNSState(map: map, contextNS: inherited))
    }
    return (open + ">", "</" + qname + ">", JustXMLNSState(map: map, contextNS: inherited))
}

/// XML serialization of `root` (require well-formed false), iterative.
nonisolated func justXMLSerialize(_ root: JustHostNode) -> String {
    enum Item { case node(JustHostNode, JustXMLNSState), raw(String) }
    var out = ""
    let index = JustXMLPrefixIndex()
    var stack: [Item] = [.node(root, JustXMLNSState())]
    func pushChildren(_ parent: JustHostNode, _ state: JustXMLNSState) {
        var kids: [JustHostNode] = []
        var c = parent.justFirstChild
        while let n = c { kids.append(n); c = n.justNextSibling }
        for k in kids.reversed() { stack.append(.node(k, state)) }
    }
    while let item = stack.popLast() {
        switch item {
        case .raw(let s): out += s
        case .node(let n, var state):
            switch n.justKind {
            case .element:
                let tag = justXMLOpenTag(n, &state, index)
                out += tag.open
                guard let close = tag.close else { continue }
                stack.append(.raw(close))
                let isTemplate = n.justNamespaceURI == justHTMLNamespace && n.justLocalName == "template"
                if isTemplate, let content = n.justTemplateContent { pushChildren(content, tag.childState) }
                else { pushChildren(n, tag.childState) }
            case .document, .documentFragment:
                pushChildren(n, state)
            case .text:
                out += justXMLEscape(n.justData, attribute: false)
            case .cdataSection:
                out += "<![CDATA[" + n.justData + "]]>"
            case .comment:
                out += "<!--" + n.justData + "-->"
            case .processingInstruction:
                out += "<?" + n.justLocalName + " " + n.justData + "?>"
            case .documentType:
                var s = "<!DOCTYPE " + n.justLocalName
                if !n.justPublicId.isEmpty { s += " PUBLIC \"" + n.justPublicId + "\"" }
                else if !n.justSystemId.isEmpty { s += " SYSTEM" }
                if !n.justSystemId.isEmpty { s += " \"" + n.justSystemId + "\"" }
                out += s + ">"
            case .attribute:
                break
            }
        }
    }
    return out
}
