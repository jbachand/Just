// DOM/XPath.swift — DOM-25: XPath 1.0 tokenizer + parser, ported from the host app's XPathGlue.swift (the
// JS implementation a maps site needed, `document.evaluate("//link[@as='fetch' and
// @rel='preload']", …)`): location paths (all axes, abbreviations, node tests, predicates), union, boolean /
// comparison / arithmetic operators, the core function library. Namespaces are ignored (HTML documents: names match
// case-insensitively for HTML elements, as WebKit does). Evaluation and the XPath* interfaces: DOM/XPathEval.swift.
// Error: DOMException SyntaxError "The string did not match the expected pattern." (the glue's text).

import Foundation

nonisolated struct JustXPathError: Error {
    var name = "SyntaxError"
    var message = justDOMTextBadSelector
    var typeError = false
}

nonisolated enum JustXTok: Equatable {
    case str(String), num(Double), op(String), name(String)
}

nonisolated indirect enum JustXTest {
    case node, text, comment, pi(String?)
    case name(String)
}

nonisolated struct JustXStep {
    var axis: String
    var test: JustXTest
    var preds: [JustXExpr]
}

nonisolated indirect enum JustXExpr {
    case lit(String), num(Double)
    case bin(String, JustXExpr, JustXExpr)       // or and = != < > <= >= + - * div mod |
    case neg(JustXExpr)
    case path(abs: Bool, steps: [JustXStep])
    case filter(JustXExpr, JustXExpr)
    case pathFrom(JustXExpr, [JustXStep])
    case variable(String)
    case fn(String, [JustXExpr])
}

// MARK: - Tokenizer

nonisolated func justXPathTokenize(_ src: String) throws(JustXPathError) -> [JustXTok] {
    let s = Array(src.unicodeScalars)
    var t: [JustXTok] = []
    var i = 0
    let n = s.count
    func isDigit(_ c: Unicode.Scalar) -> Bool { c >= "0" && c <= "9" }
    func nameStart(_ c: Unicode.Scalar) -> Bool {
        (c >= "A" && c <= "Z") || (c >= "a" && c <= "z") || c == "_" || (c.value >= 0xC0 && c.value <= 0xFFFF)
    }
    func nameChar(_ c: Unicode.Scalar) -> Bool {
        nameStart(c) || isDigit(c) || c == "." || c == "-" || c == "\u{B7}"
    }
    while i < n {
        let c = s[i]
        if c == " " || c == "\t" || c == "\n" || c == "\r" { i += 1; continue }
        if c == "\"" || c == "'" {
            var j = i + 1
            while j < n && s[j] != c { j += 1 }
            if j >= n { throw JustXPathError() }
            var str = String.UnicodeScalarView(); str.append(contentsOf: s[(i + 1)..<j])
            t.append(.str(String(str))); i = j + 1; continue
        }
        if isDigit(c) || (c == "." && i + 1 < n && isDigit(s[i + 1])) {
            var j = i
            while j < n && isDigit(s[j]) { j += 1 }
            if j < n && s[j] == "." { j += 1 }
            while j < n && isDigit(s[j]) { j += 1 }
            var str = String.UnicodeScalarView(); str.append(contentsOf: s[i..<j])
            t.append(.num(Double(String(str)) ?? .nan)); i = j; continue
        }
        if i + 1 < n {
            let two = String(c) + String(s[i + 1])
            if ["//", "::", "..", "!=", "<=", ">="].contains(two) { t.append(.op(two)); i += 2; continue }
        }
        if "/()[]@,|+-=<>*.$".unicodeScalars.contains(c) { t.append(.op(String(c))); i += 1; continue }
        if nameStart(c) {
            var j = i + 1
            while j < n && nameChar(s[j]) { j += 1 }
            // optional ":local" or ":*"
            if j + 1 < n && s[j] == ":" {
                if s[j + 1] == "*" { j += 2 }
                else if nameStart(s[j + 1]) { j += 2; while j < n && nameChar(s[j]) { j += 1 } }
            }
            var str = String.UnicodeScalarView(); str.append(contentsOf: s[i..<j])
            t.append(.name(String(str))); i = j; continue
        }
        throw JustXPathError()
    }
    return t
}

// MARK: - Parser (XPath 1.0 §3)

nonisolated let justXAxes: Set<String> = ["ancestor", "ancestor-or-self", "attribute", "child", "descendant", "descendant-or-self",
                                          "following", "following-sibling", "namespace", "parent", "preceding", "preceding-sibling", "self"]
nonisolated let justXNodeTypes: Set<String> = ["node", "text", "comment", "processing-instruction"]

nonisolated struct JustXPathParser {
    let t: [JustXTok]
    var p = 0
    init(_ t: [JustXTok]) { self.t = t }

    func peek(_ o: Int = 0) -> JustXTok? { p + o < t.count ? t[p + o] : nil }
    func isOp(_ v: String, _ o: Int = 0) -> Bool { if case .op(let x)? = peek(o) { return x == v }; return false }
    func isName(_ v: String, _ o: Int = 0) -> Bool { if case .name(let x)? = peek(o) { return x == v }; return false }
    mutating func next() -> JustXTok? { defer { p += 1 }; return peek() }
    mutating func expect(_ v: String) throws(JustXPathError) { if !isOp(v) { throw JustXPathError() }; p += 1 }

    /// An operator name (and/or/div/mod) only where an operator can stand (§3.7 disambiguation).
    func opName(_ v: String) -> Bool {
        guard isName(v), p > 0 else { return false }
        switch t[p - 1] {
        case .op(let o): return !["@", "::", "(", "[", ",", "/", "//", "|", "+", "-", "=", "!=", "<", "<=", ">", ">="].contains(o)
        case .name(let o): return !(["and", "or", "div", "mod"].contains(o) && p >= 2)
        default: return true
        }
    }

    mutating func parse() throws(JustXPathError) -> JustXExpr {
        let e = try or()
        if p < t.count { throw JustXPathError() }
        return e
    }
    mutating func or() throws(JustXPathError) -> JustXExpr {
        var l = try and()
        while opName("or") { p += 1; l = .bin("or", l, try and()) }
        return l
    }
    mutating func and() throws(JustXPathError) -> JustXExpr {
        var l = try eq()
        while opName("and") { p += 1; l = .bin("and", l, try eq()) }
        return l
    }
    mutating func eq() throws(JustXPathError) -> JustXExpr {
        var l = try rel()
        while isOp("=") || isOp("!=") { guard case .op(let o)? = next() else { break }; l = .bin(o, l, try rel()) }
        return l
    }
    mutating func rel() throws(JustXPathError) -> JustXExpr {
        var l = try add()
        while isOp("<") || isOp(">") || isOp("<=") || isOp(">=") { guard case .op(let o)? = next() else { break }; l = .bin(o, l, try add()) }
        return l
    }
    mutating func add() throws(JustXPathError) -> JustXExpr {
        var l = try mul()
        while isOp("+") || isOp("-") { guard case .op(let o)? = next() else { break }; l = .bin(o, l, try mul()) }
        return l
    }
    mutating func mul() throws(JustXPathError) -> JustXExpr {
        var l = try unary()
        while true {
            if isOp("*") && p > 0 {
                var operandBefore = true
                if case .op(let o) = t[p - 1], ["@", "::", "(", "[", ",", "/", "//", "|"].contains(o) { operandBefore = false }
                if operandBefore { p += 1; l = .bin("*", l, try unary()); continue }
            }
            if opName("div") { p += 1; l = .bin("div", l, try unary()); continue }
            if opName("mod") { p += 1; l = .bin("mod", l, try unary()); continue }
            return l
        }
    }
    mutating func unary() throws(JustXPathError) -> JustXExpr {
        if isOp("-") { p += 1; return .neg(try unary()) }
        return try union()
    }
    mutating func union() throws(JustXPathError) -> JustXExpr {
        var l = try path()
        while isOp("|") { p += 1; l = .bin("|", l, try path()) }
        return l
    }
    mutating func path() throws(JustXPathError) -> JustXExpr {
        guard let x = peek() else { throw JustXPathError() }
        var isFn = false
        if case .name(let nm) = x, isOp("(", 1), !justXNodeTypes.contains(nm) { isFn = true }
        var primaryStart = isFn || isOp("(") || isOp("$")
        if case .str = x { primaryStart = true }
        if case .num = x { primaryStart = true }
        if primaryStart {
            var f = try primary()
            while isOp("[") { p += 1; f = .filter(f, try or()); try expect("]") }
            if isOp("/") || isOp("//") { return .pathFrom(f, try relSteps()) }
            return f
        }
        if isOp("/") {
            p += 1
            guard let nx = peek() else { return .path(abs: true, steps: []) }
            switch nx {
            case .op(let o) where ![".", "..", "@", "*"].contains(o): return .path(abs: true, steps: [])
            case .str, .num: return .path(abs: true, steps: [])
            default: return .path(abs: true, steps: try relStepsAfterSlash())
            }
        }
        if isOp("//") {
            p += 1
            return .path(abs: true, steps: [JustXStep(axis: "descendant-or-self", test: .node, preds: [])] + (try relStepsAfterSlash()))
        }
        return .path(abs: false, steps: try relStepsAfterSlash())
    }
    mutating func relSteps() throws(JustXPathError) -> [JustXStep] {
        var steps: [JustXStep] = []
        while isOp("/") || isOp("//") {
            if case .op("//")? = next() { steps.append(JustXStep(axis: "descendant-or-self", test: .node, preds: [])) }
            steps.append(try step())
        }
        return steps
    }
    mutating func relStepsAfterSlash() throws(JustXPathError) -> [JustXStep] {
        let first = try step()
        return [first] + (try relSteps())
    }
    mutating func step() throws(JustXPathError) -> JustXStep {
        if isOp(".") { p += 1; return JustXStep(axis: "self", test: .node, preds: []) }
        if isOp("..") { p += 1; return JustXStep(axis: "parent", test: .node, preds: []) }
        var axis = "child"
        if isOp("@") { p += 1; axis = "attribute" }
        else if case .name(let a)? = peek(), isOp("::", 1) {
            p += 2
            axis = a
            if !justXAxes.contains(axis) { throw JustXPathError() }
        }
        guard let x = next() else { throw JustXPathError() }
        let test: JustXTest
        switch x {
        case .op("*"): test = .name("*")
        case .name(let nm) where justXNodeTypes.contains(nm) && isOp("("):
            p += 1
            var lit: String? = nil
            if case .str(let s)? = peek() { lit = s; p += 1 }
            try expect(")")
            switch nm {
            case "node": test = .node
            case "text": test = .text
            case "comment": test = .comment
            default: test = .pi(lit)
            }
        case .name(let nm): test = .name(nm)
        default: throw JustXPathError()
        }
        var preds: [JustXExpr] = []
        while isOp("[") { p += 1; preds.append(try or()); try expect("]") }
        return JustXStep(axis: axis, test: test, preds: preds)
    }
    mutating func primary() throws(JustXPathError) -> JustXExpr {
        guard let x = next() else { throw JustXPathError() }
        switch x {
        case .str(let s): return .lit(s)
        case .num(let d): return .num(d)
        case .op("("): let e = try or(); try expect(")"); return e
        case .op("$"):
            if case .name(let nm)? = next() { return .variable(nm) }
            return .variable("")
        case .name(let nm):
            try expect("(")
            var args: [JustXExpr] = []
            if !isOp(")") {
                args.append(try or())
                while isOp(",") { p += 1; args.append(try or()) }
            }
            try expect(")")
            return .fn(nm, args)
        default: throw JustXPathError()
        }
    }
}

nonisolated func justXPathCompile(_ src: String) throws(JustXPathError) -> JustXExpr {
    var parser = JustXPathParser(try justXPathTokenize(src))
    return try parser.parse()
}
