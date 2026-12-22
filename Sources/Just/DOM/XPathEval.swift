// DOM/XPathEval.swift — DOM-25: XPath 1.0 evaluation over the host tree (port of the app's XPathGlue.swift `ev` /
// `fn` / axes / comparisons) and the XPathResult / XPathExpression / XPathEvaluator impls + Document.evaluate /
// createExpression / createNSResolver. Attribute nodes are (owner, index) pairs; handed to script as plain
// {nodeType: 2, name, ...} objects until DOM-24's Attr exists (the glue does the same). Iterator results remember the
// page version: after any DOM change `invalidIteratorState` is true and iterateNext throws InvalidStateError.
// TypeError texts are the glue's ("The expression does not evaluate to a node-set", "The result type is not a
// number.", ...).

import Foundation

nonisolated enum JustXNode {
    case n(JustHostNode)
    case attr(JustHostNode, Int)        // owner element, attribute index

    var node: JustHostNode { switch self { case .n(let x): return x; case .attr(let o, _): return o } }
    var isAttr: Bool { if case .attr = self { return true }; return false }
    var attribute: JustHostAttribute? {
        guard case .attr(let o, let i) = self else { return nil }
        let a = o.justAttributes
        return i < a.count ? a[i] : nil
    }
    func same(_ b: JustXNode) -> Bool {
        switch (self, b) {
        case (.n(let x), .n(let y)): return x === y
        case (.attr(let x, let i), .attr(let y, let j)): return x === y && i == j
        default: return false
        }
    }
}

nonisolated enum JustXVal {
    case num(Double), str(String), bool(Bool), set([JustXNode])
}

nonisolated struct JustXCtx {
    var node: JustXNode
    var pos: Int
    var size: Int
    var html: Bool
}

@inline(__always) nonisolated func justXTypeError(_ m: String) -> JustXPathError { JustXPathError(name: "TypeError", message: m, typeError: true) }
nonisolated let justXTextNotNodeSet = "The expression does not evaluate to a node-set"

// MARK: - Nodes

nonisolated func justXIsHTMLDoc(_ n: JustHostNode) -> Bool {
    guard let d = justDOMDocumentOf(n) else { return true }
    if d.justContentType == "application/xhtml+xml" { return false }
    guard let de = justDOMDocumentElement(d) else { return false }
    return de.justNamespaceURI == justHTMLNamespace
}

nonisolated func justXChildren(_ n: JustHostNode) -> [JustXNode] { justDOMChildren(n).map { .n($0) } }
nonisolated func justXDescendants(_ n: JustHostNode, _ out: inout [JustXNode]) {
    justDOMForEachDescendant(n) { out.append(.n($0)) }
}
nonisolated func justXParent(_ x: JustXNode) -> JustHostNode? {
    switch x { case .attr(let o, _): return o; case .n(let n): return n.justParent }
}

nonisolated func justXAxis(_ x: JustXNode, _ axis: String) -> [JustXNode] {
    var out: [JustXNode] = []
    switch axis {
    case "child": if case .n(let n) = x { return justXChildren(n) }; return []
    case "descendant": if case .n(let n) = x { justXDescendants(n, &out) }; return out
    case "descendant-or-self": out.append(x); if case .n(let n) = x { justXDescendants(n, &out) }; return out
    case "self": return [x]
    case "parent": return justXParent(x).map { [.n($0)] } ?? []
    case "ancestor", "ancestor-or-self":
        if axis == "ancestor-or-self" { out.append(x) }
        var p = justXParent(x)
        while let q = p { out.append(.n(q)); p = q.justParent }
        return out
    case "attribute":
        guard case .n(let n) = x, n.justKind == .element else { return [] }
        return n.justAttributes.indices.map { .attr(n, $0) }
    case "following-sibling", "preceding-sibling":
        guard case .n(let n) = x else { return [] }
        var s = axis == "following-sibling" ? n.justNextSibling : n.justPreviousSibling
        while let q = s { out.append(.n(q)); s = axis == "following-sibling" ? q.justNextSibling : q.justPreviousSibling }
        return out
    case "following":
        var cur: JustHostNode? = x.node
        if x.isAttr { justXDescendants(x.node, &out) }
        while let c = cur {
            var s = c.justNextSibling
            while let q = s { out.append(.n(q)); justXDescendants(q, &out); s = q.justNextSibling }
            cur = c.justParent
        }
        return out
    case "preceding":
        let c2 = x.node
        var anc: [JustHostNode] = []
        var q = c2.justParent
        while let a = q { anc.append(a); q = a.justParent }
        let root = justDOMRoot(c2)
        var all: [JustHostNode] = [root]
        justDOMForEachDescendant(root) { all.append($0) }
        for n in all {
            if n === c2 { break }
            if !anc.contains(where: { $0 === n }) { out.append(.n(n)) }
        }
        return out.reversed()
    default: return []
    }
}

nonisolated func justXNameMatches(_ x: JustXNode, _ name: String, _ axis: String, _ html: Bool) -> Bool {
    let attrAxis = axis == "attribute"
    let nn: String
    let ns: String?
    if attrAxis {
        guard let a = x.attribute else { return false }
        nn = a.localName; ns = a.namespaceURI
    } else {
        guard case .n(let n) = x, n.justKind == .element else { return false }
        nn = n.justLocalName; ns = n.justNamespaceURI
    }
    if name == "*" { return true }
    let local = name.contains(":") ? String(name.split(separator: ":", omittingEmptySubsequences: false)[1]) : name
    if local == "*" { return true }
    if html && !attrAxis && (ns == nil || ns == justHTMLNamespace) { return nn.lowercased() == local.lowercased() }
    if html && attrAxis { return nn.lowercased() == local.lowercased() }
    return nn == local
}

nonisolated func justXTestNode(_ x: JustXNode, _ test: JustXTest, _ axis: String, _ html: Bool) -> Bool {
    switch test {
    case .node: return true
    case .text: if case .n(let n) = x { return justDOMIsTextNode(n) }; return false
    case .comment: if case .n(let n) = x { return n.justKind == .comment }; return false
    case .pi(let lit):
        guard case .n(let n) = x, n.justKind == .processingInstruction else { return false }
        return lit == nil || n.justLocalName == lit
    case .name(let nm): return justXNameMatches(x, nm, axis, html)
    }
}

/// Unique nodes in document order (attributes after their element, before its children).
nonisolated func justXDocOrder(_ nodes: [JustXNode]) -> [JustXNode] {
    if nodes.count < 2 { return nodes }
    var keyed: [([Int], JustXNode)] = []
    keyed.reserveCapacity(nodes.count)
    func path(_ n: JustHostNode) -> [Int] {
        var p: [Int] = []
        var c = n
        while let par = c.justParent { p.append(justDOMIndex(c)); c = par }
        p.append(ObjectIdentifier(c).hashValue)
        return p.reversed()
    }
    for x in nodes {
        var k = path(x.node)
        if case .attr(_, let i) = x { k.append(Int.min / 2 + i) }
        keyed.append((k, x))
    }
    keyed.sort { a, b in a.0.lexicographicallyPrecedes(b.0) }
    var out: [JustXNode] = []
    out.reserveCapacity(keyed.count)
    for (i, e) in keyed.enumerated() where i == 0 || e.0 != keyed[i - 1].0 { out.append(e.1) }
    return out
}

// MARK: - Conversions

nonisolated func justXStrVal(_ x: JustXNode) -> String {
    if let a = x.attribute { return a.value }
    let n = x.node
    switch n.justKind {
    case .document: return justDOMDocumentElement(n).flatMap { justDOMTextContent($0) } ?? ""
    case .element, .documentFragment: return justDOMTextContent(n) ?? ""
    case .documentType: return ""
    default: return n.justData
    }
}
nonisolated func justXToStr(_ v: JustXVal) -> String {
    switch v {
    case .str(let s): return s
    case .num(let d):
        if d.isNaN { return "NaN" }
        if d == .infinity { return "Infinity" }
        if d == -.infinity { return "-Infinity" }
        if d == 0 { return "0" }
        return justNumberToString(d)
    case .bool(let b): return b ? "true" : "false"
    case .set(let s): return s.first.map(justXStrVal) ?? ""
    }
}
nonisolated func justXParseNumber(_ s0: String) -> Double {
    let s = s0.trimmingCharacters(in: .whitespacesAndNewlines)
    var u = Array(s.utf8)
    var neg = false
    if u.first == UInt8(ascii: "-") { neg = true; u.removeFirst() }
    var digits = 0, dots = 0
    for c in u {
        if c >= 48 && c <= 57 { digits += 1 } else if c == UInt8(ascii: ".") { dots += 1 } else { return .nan }
    }
    if digits == 0 || dots > 1 { return .nan }
    if u.first == UInt8(ascii: ".") { u.insert(UInt8(ascii: "0"), at: 0) }
    if u.last == UInt8(ascii: ".") { u.append(UInt8(ascii: "0")) }
    let d = Double(String(decoding: u, as: UTF8.self)) ?? .nan
    return neg ? -d : d
}
nonisolated func justXToNum(_ v: JustXVal) -> Double {
    switch v {
    case .num(let d): return d
    case .bool(let b): return b ? 1 : 0
    default: return justXParseNumber(justXToStr(v))
    }
}
nonisolated func justXToBool(_ v: JustXVal) -> Bool {
    switch v {
    case .bool(let b): return b
    case .num(let d): return d != 0 && !d.isNaN
    case .str(let s): return !s.isEmpty
    case .set(let s): return !s.isEmpty
    }
}

nonisolated func justXCompare(_ op: String, _ a: JustXVal, _ b: JustXVal) -> Bool {
    func cmp(_ x: JustXVal, _ y: JustXVal) -> Bool {
        if op == "=" || op == "!=" {
            let eq: Bool
            switch (x, y) {
            case (.bool, _), (_, .bool): eq = justXToBool(x) == justXToBool(y)
            case (.num, _), (_, .num): eq = justXToNum(x) == justXToNum(y)
            default: eq = justXToStr(x) == justXToStr(y)
            }
            return op == "=" ? eq : !eq
        }
        let p = justXToNum(x), q = justXToNum(y)
        switch op { case "<": return p < q; case ">": return p > q; case "<=": return p <= q; default: return p >= q }
    }
    switch (a, b) {
    case (.set(let l), .set(let r)):
        let rs = r.map(justXStrVal)
        for x in l { let xs = justXStrVal(x); for y in rs where cmp(.str(xs), .str(y)) { return true } }
        return false
    case (.set(let l), _):
        if case .bool = b { return cmp(.bool(justXToBool(a)), b) }
        for x in l {
            let xv: JustXVal = { if case .num = b { return .num(justXParseNumber(justXStrVal(x))) }; return .str(justXStrVal(x)) }()
            if cmp(xv, b) { return true }
        }
        return false
    case (_, .set(let r)):
        if case .bool = a { return cmp(a, .bool(justXToBool(b))) }
        for y in r {
            let yv: JustXVal = { if case .num = a { return .num(justXParseNumber(justXStrVal(y))) }; return .str(justXStrVal(y)) }()
            if cmp(a, yv) { return true }
        }
        return false
    default: return cmp(a, b)
    }
}

// MARK: - Evaluation

nonisolated func justXEvalSteps(_ ctx: [JustXNode], _ steps: [JustXStep], _ html: Bool) throws(JustXPathError) -> [JustXNode] {
    var nodes = ctx
    for st in steps {
        var next: [JustXNode] = []
        for x in nodes {
            var cand = justXAxis(x, st.axis).filter { justXTestNode($0, st.test, st.axis, html) }
            for p in st.preds { cand = try justXFilterPred(cand, p, html) }
            next.append(contentsOf: cand)
        }
        nodes = justXDocOrder(next)
    }
    return nodes
}

nonisolated func justXFilterPred(_ nodes: [JustXNode], _ pred: JustXExpr, _ html: Bool) throws(JustXPathError) -> [JustXNode] {
    var out: [JustXNode] = []
    for (i, x) in nodes.enumerated() {
        let r = try justXEval(pred, JustXCtx(node: x, pos: i + 1, size: nodes.count, html: html))
        if case .num(let d) = r { if d == Double(i + 1) { out.append(x) } } else if justXToBool(r) { out.append(x) }
    }
    return out
}

nonisolated func justXEval(_ e: JustXExpr, _ c: JustXCtx) throws(JustXPathError) -> JustXVal {
    switch e {
    case .lit(let s): return .str(s)
    case .num(let d): return .num(d)
    case .neg(let x): return .num(-justXToNum(try justXEval(x, c)))
    case .bin(let op, let l, let r):
        switch op {
        case "or":
            if justXToBool(try justXEval(l, c)) { return .bool(true) }
            return .bool(justXToBool(try justXEval(r, c)))
        case "and":
            if !justXToBool(try justXEval(l, c)) { return .bool(false) }
            return .bool(justXToBool(try justXEval(r, c)))
        case "=", "!=", "<", ">", "<=", ">=": return .bool(justXCompare(op, try justXEval(l, c), try justXEval(r, c)))
        case "|":
            guard case .set(let a) = try justXEval(l, c), case .set(let b) = try justXEval(r, c) else { throw justXTypeError(justXTextNotNodeSet) }
            return .set(justXDocOrder(a + b))
        default:
            let a = justXToNum(try justXEval(l, c)), b = justXToNum(try justXEval(r, c))
            switch op {
            case "+": return .num(a + b)
            case "-": return .num(a - b)
            case "*": return .num(a * b)
            case "div": return .num(a / b)
            default: return .num(a.truncatingRemainder(dividingBy: b))
            }
        }
    case .path(let abs, let steps):
        var start = c.node
        if abs { start = .n(justDOMRoot(c.node.node)) }
        return .set(try justXEvalSteps([start], steps, c.html))
    case .filter(let fe, let pred):
        guard case .set(let ns) = try justXEval(fe, c) else { throw justXTypeError(justXTextNotNodeSet) }
        return .set(try justXFilterPred(ns, pred, c.html))
    case .pathFrom(let fe, let steps):
        guard case .set(let ns) = try justXEval(fe, c) else { throw justXTypeError(justXTextNotNodeSet) }
        return .set(try justXEvalSteps(ns, steps, c.html))
    case .variable:
        throw JustXPathError(name: "SyntaxError", message: "Variables are not supported")
    case .fn(let name, let args):
        return try justXFunction(name, args, c)
    }
}

nonisolated func justXRound(_ d: Double) -> Double { d.isNaN || d.isInfinite ? d : (d + 0.5).rounded(.down) }

nonisolated func justXFunction(_ name: String, _ args: [JustXExpr], _ c: JustXCtx) throws(JustXPathError) -> JustXVal {
    func a(_ i: Int) throws(JustXPathError) -> JustXVal {
        guard i < args.count else { return .str("") }
        return try justXEval(args[i], c)
    }
    func s(_ i: Int) throws(JustXPathError) -> String { args.count > i ? justXToStr(try a(i)) : justXStrVal(c.node) }
    func firstNode() throws(JustXPathError) -> JustXNode? {
        if args.isEmpty { return c.node }
        if case .set(let ns) = try a(0) { return ns.first }
        return nil
    }
    switch name {
    case "last": return .num(Double(c.size))
    case "position": return .num(Double(c.pos))
    case "count": if case .set(let ns) = try a(0) { return .num(Double(ns.count)) }; return .num(0)
    case "id":
        let v = try a(0)
        let text: String
        if case .set(let ns) = v { text = ns.map(justXStrVal).joined(separator: " ") } else { text = justXToStr(v) }
        guard let d = justDOMDocumentOf(c.node.node) else { return .set([]) }
        var out: [JustXNode] = []
        for id in justDOMSplitSpaces(text) { if let el = justDOMGetElementById(d, id) { out.append(.n(el)) } }
        return .set(justXDocOrder(out))
    case "local-name":
        guard let x = try firstNode() else { return .str("") }
        if let at = x.attribute { return .str(at.localName) }
        let n = x.node
        return .str(n.justKind == .element || n.justKind == .processingInstruction ? n.justLocalName : "")
    case "name":
        guard let x = try firstNode() else { return .str("") }
        if let at = x.attribute { return .str(at.name) }
        let n = x.node
        if n.justKind == .element { return .str(c.html ? justDOMNodeName(n).lowercased() : justDOMNodeName(n)) }
        return .str(n.justKind == .processingInstruction ? n.justLocalName : "")
    case "namespace-uri":
        guard let x = try firstNode() else { return .str("") }
        if let at = x.attribute { return .str(at.namespaceURI ?? "") }
        return .str(x.node.justKind == .element ? (x.node.justNamespaceURI ?? "") : "")
    case "string": return .str(try s(0))
    case "concat":
        var r = ""
        for i in 0..<args.count { r += justXToStr(try a(i)) }
        return .str(r)
    case "starts-with": return .bool((try s(0)).hasPrefix(try s(1)))
    case "contains":
        let x = try s(0), y = try s(1)
        return .bool(y.isEmpty || x.contains(y))
    case "substring-before":
        let x = try s(0), y = try s(1)
        guard let r = x.range(of: y) else { return .str("") }
        return .str(String(x[..<r.lowerBound]))
    case "substring-after":
        let x = try s(0), y = try s(1)
        if y.isEmpty { return .str(x) }
        guard let r = x.range(of: y) else { return .str("") }
        return .str(String(x[r.upperBound...]))
    case "substring":
        let str = Array((try s(0)).utf16)
        let st = justXRound(justXToNum(try a(1)))
        let len = args.count > 2 ? justXRound(justXToNum(try a(2))) : .infinity
        var out: [UInt16] = []
        for (q, u) in str.enumerated() {
            let pos = Double(q + 1)
            if pos >= st && pos < st + len { out.append(u) }
        }
        return .str(String(decoding: out, as: UTF16.self))
    case "string-length": return .num(Double((try s(0)).utf16.count))
    case "normalize-space":
        let parts = (try s(0)).split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
        return .str(parts.joined(separator: " "))
    case "translate":
        let src = Array((try s(0)).utf16), from = Array((try s(1)).utf16), to = Array((try s(2)).utf16)
        var res: [UInt16] = []
        for u in src {
            if let ix = from.firstIndex(of: u) { if ix < to.count { res.append(to[ix]) } } else { res.append(u) }
        }
        return .str(String(decoding: res, as: UTF16.self))
    case "boolean": return .bool(justXToBool(try a(0)))
    case "not": return .bool(!justXToBool(try a(0)))
    case "true": return .bool(true)
    case "false": return .bool(false)
    case "lang":
        let want = (try s(0)).lowercased()
        var n: JustHostNode? = c.node.node
        while let e = n, e.justKind == .element {
            if let l0 = justDOMAttr(e, "xml:lang") ?? justDOMAttr(e, "lang"), !l0.isEmpty {
                let l = l0.lowercased()
                return .bool(l == want || l.hasPrefix(want + "-"))
            }
            n = e.justParent
        }
        return .bool(false)
    case "number": return .num(args.isEmpty ? justXParseNumber(justXStrVal(c.node)) : justXToNum(try a(0)))
    case "sum":
        guard case .set(let ns) = try a(0) else { return .num(0) }
        return .num(ns.reduce(0) { $0 + justXParseNumber(justXStrVal($1)) })
    case "floor": return .num(justXToNum(try a(0)).rounded(.down))
    case "ceiling": return .num(justXToNum(try a(0)).rounded(.up))
    case "round": return .num(justXRound(justXToNum(try a(0))))
    default: throw JustXPathError()
    }
}

// MARK: - Interfaces

nonisolated final class JustXPathResultImpl: JustWrapperImpl {
    var type: UInt16
    var value: JustXVal
    var index = 0
    var version: UInt64
    init(_ t: UInt16, _ v: JustXVal, _ version: UInt64) { type = t; value = v; self.version = version }
    var nodes: [JustXNode] { if case .set(let s) = value { return s }; return [] }
}
nonisolated final class JustXPathExpressionImpl: JustWrapperImpl {
    let expr: JustXExpr
    init(_ e: JustXExpr) { expr = e }
}
nonisolated final class JustXPathEvaluatorImpl: JustWrapperImpl {}

/// Throws the JS error for an XPath failure; returns .exception.
@discardableResult
nonisolated func justXThrow(_ h: JustHeapPtr, _ e: JustXPathError) -> JustValue {
    if e.typeError { return justThrow(h, .typeError, e.message) }
    return justThrowDOMException(h, e.name, e.message)
}

nonisolated func justXCompileValue(_ h: JustHeapPtr, _ src: JustValue) -> JustValue {
    do {
        let e = try justXPathCompile(justDOMStr(h, src))
        return justImplNewWrapper(h, "XPathExpression", JustXPathExpressionImpl(e))
    } catch {
        return justXThrow(h, error)
    }
}

nonisolated func justXRun(_ h: JustHeapPtr, _ expr: JustXExpr, _ node: JustHostNode, _ type: UInt16) -> JustValue {
    if type > 9 { return justThrowDOMException(h, "NotSupportedError", nil) }
    let v: JustXVal
    do { v = try justXEval(expr, JustXCtx(node: .n(node), pos: 1, size: 1, html: justXIsHTMLDoc(node))) }
    catch { return justXThrow(h, error) }
    var t = type
    var conv = v
    switch type {
    case 0:
        switch v { case .num: t = 1; case .str: t = 2; case .bool: t = 3; case .set: t = 4 }
    case 1: conv = .num(justXToNum(v))
    case 2: conv = .str(justXToStr(v))
    case 3: conv = .bool(justXToBool(v))
    default:
        guard case .set = v else {
            return justThrow(h, .typeError, "The result is not a node set, and therefore cannot be converted to the desired type.")
        }
    }
    return justImplNewWrapper(h, "XPathResult", JustXPathResultImpl(t, conv, justDOMPage(h).version))
}

nonisolated func justXEvaluate(_ h: JustHeapPtr, _ src: JustValue, _ ctx: UnsafeMutablePointer<JustObject>, _ type: UInt16) -> JustValue {
    let e: JustXExpr
    do { e = try justXPathCompile(justDOMStr(h, src)) } catch { return justXThrow(h, error) }
    return justXRun(h, e, justDOMN(ctx), type)
}

nonisolated func justImpl_Document_evaluate(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: UnsafeMutablePointer<JustObject>, _ p3: JustValue, _ p4: UInt16, _ p5: UnsafeMutablePointer<JustObject>?) -> JustValue {
    justXEvaluate(h, p1, p2, p4)
}
nonisolated func justImpl_Document_createExpression(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) -> JustValue {
    justXCompileValue(h, p1)
}
nonisolated func justImpl_Document_createNSResolver(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(.obj(p1))
}
nonisolated func justImpl_XPathEvaluator_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    justImplNewWrapper(h, "XPathEvaluator", JustXPathEvaluatorImpl(), newTarget: newTarget)
}
nonisolated func justImpl_XPathEvaluator_evaluate(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: UnsafeMutablePointer<JustObject>, _ p3: JustValue, _ p4: UInt16, _ p5: UnsafeMutablePointer<JustObject>?) -> JustValue {
    justXEvaluate(h, p1, p2, p4)
}
nonisolated func justImpl_XPathEvaluator_createExpression(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) -> JustValue {
    justXCompileValue(h, p1)
}
nonisolated func justImpl_XPathEvaluator_createNSResolver(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(.obj(p1))
}
nonisolated func justImpl_XPathExpression_evaluate(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UInt16, _ p3: UnsafeMutablePointer<JustObject>?) -> JustValue {
    justXRun(h, justImplOf(p0, JustXPathExpressionImpl.self).expr, justDOMN(p1), p2)
}

// MARK: - XPathResult

@inline(__always) nonisolated func justXResOf(_ o: UnsafeMutablePointer<JustObject>) -> JustXPathResultImpl { justImplOf(o, JustXPathResultImpl.self) }

/// A result node as a JS value: the node's wrapper, or a plain attribute object (owned).
nonisolated func justXNodeValue(_ h: JustHeapPtr, _ x: JustXNode?) -> JustValue {
    guard let x else { return .null }
    guard case .attr(let owner, _) = x, let a = x.attribute else { return justDOMWrap(h, x.node) }
    let o = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
    func put(_ k: StaticString, _ v: JustValue) { _ = justDefineValue(h, o.objPtr, justStaticAtom(h, k), v, flags: JP.cwe) }
    put("nodeType", .int(2))
    put("name", justNewString(h, a.name)); put("nodeName", justNewString(h, a.name))
    put("localName", justNewString(h, a.localName))
    put("value", justNewString(h, a.value)); put("nodeValue", justNewString(h, a.value)); put("textContent", justNewString(h, a.value))
    put("ownerElement", justDOMWrap(h, owner))
    return o
}

nonisolated func justImpl_XPathResult_get_resultType(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt16 { justXResOf(p0).type }
nonisolated func justImpl_XPathResult_get_numberValue(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double {
    let r = justXResOf(p0)
    guard r.type == 1 else { justThrow(h, .typeError, "The result type is not a number."); return 0 }
    return justXToNum(r.value)
}
nonisolated func justImpl_XPathResult_get_stringValue(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justXResOf(p0)
    guard r.type == 2 else { return justThrow(h, .typeError, "The result type is not a string.") }
    return justNewString(h, justXToStr(r.value))
}
nonisolated func justImpl_XPathResult_get_booleanValue(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    let r = justXResOf(p0)
    guard r.type == 3 else { justThrow(h, .typeError, "The result type is not a boolean."); return false }
    return justXToBool(r.value)
}
nonisolated func justImpl_XPathResult_get_singleNodeValue(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justXResOf(p0)
    guard r.type == 8 || r.type == 9 else { return justThrow(h, .typeError, "The result type is not a single node.") }
    return justXNodeValue(h, r.nodes.first)
}
nonisolated func justImpl_XPathResult_get_invalidIteratorState(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    let r = justXResOf(p0)
    return (r.type == 4 || r.type == 5) && r.version != justDOMPage(h).version
}
nonisolated func justImpl_XPathResult_get_snapshotLength(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    let r = justXResOf(p0)
    guard r.type == 6 || r.type == 7 else { justThrow(h, .typeError, "The result type is not a snapshot."); return 0 }
    return UInt32(r.nodes.count)
}
nonisolated func justImpl_XPathResult_iterateNext(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justXResOf(p0)
    guard r.type == 4 || r.type == 5 else { return justThrow(h, .typeError, "The result type is not an iterator.") }
    if r.version != justDOMPage(h).version { return justThrowDOMException(h, "InvalidStateError", nil) }
    let ns = r.nodes
    guard r.index < ns.count else { return .null }
    r.index += 1
    return justXNodeValue(h, ns[r.index - 1])
}
nonisolated func justImpl_XPathResult_snapshotItem(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32) -> JustValue {
    let r = justXResOf(p0)
    guard r.type == 6 || r.type == 7 else { return justThrow(h, .typeError, "The result type is not a snapshot.") }
    let ns = r.nodes
    return Int(p1) < ns.count ? justXNodeValue(h, ns[Int(p1)]) : .null
}
