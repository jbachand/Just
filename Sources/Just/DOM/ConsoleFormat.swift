// DOM/ConsoleFormat.swift — BRG-03: the text a console message carries. WebKit's console (WebCore/JavaScriptCore
// ConsoleClient + the Web Inspector front end) is the reference. Safari's exact on-screen rendering is an interactive
// tree that cannot be captured offline, so these are the RULES CHOSEN (documented in Sources/Just/CLAUDE.md, BRG-03):
//
//   * Arguments are joined with one space. A string at top level prints raw; nested strings are quoted "x".
//   * Substitutions apply only when the FIRST argument is a string (WebKit / Console Standard "Formatter"):
//       %s  the next argument: a string raw, anything else as its preview
//       %d %i  the next argument as an integer: numbers truncated toward zero, BigInt as digits, anything else NaN
//       %f  the next argument as a number: numbers / BigInt as written, anything else NaN
//       %o %O  the next argument's preview
//       %c  consumes the next argument (CSS); nothing printed
//       %%  a literal %
//     An unknown directive or a directive without an argument stays as written. Remaining arguments follow.
//   * Formatting NEVER runs script (no toString, no getters, no Proxy traps): previews read own data properties only.
//   * Previews: -0 prints "-0"; BigInt "1n"; symbols "Symbol(desc)"; functions at top level = their source text
//     (Function.prototype.toString), nested = "function name"; class instances "Foo {a: 1}" (name from the prototype's
//     own data `constructor`); plain objects "{a: 1, b: "x"}" (first 5 properties, then "…"); arrays "[1, 2, 3]"
//     (first 100 elements, holes "empty", then "…"); accessor properties "Getter" / "Setter" / "Getter/Setter";
//     nesting deeper than 2 prints "Object" / "Array (n)"; Error "Name: message" (WebKit's message text, stack not
//     repeated); DOMException likewise; Map "Map {k => v}", Set "Set {v}" (first 5); Date its toString text; RegExp
//     "/source/flags"; Promise "Promise {status: "pending"}" (result shown when settled); boxed primitives
//     "Number {1}"; typed arrays "Uint8Array [1, 2]"; ArrayBuffer "ArrayBuffer {byteLength: n}"; Proxy "Proxy";
//     other host objects "<Interface> {}" from the @@toStringTag of the prototype chain.

import Foundation

nonisolated enum JustConsoleFormat {
    static let maxProps = 5, maxIndexes = 100, maxDepth = 2

    /// The message text of `args` (borrowed), with substitutions when args[0] is a string.
    static func message(_ h: JustHeapPtr, _ args: UnsafeBufferPointer<JustValue>) -> String {
        guard !args.isEmpty else { return "" }
        var out = ""
        var next = 1
        if args[0].isString {
            let fmt = Array((justToSwiftString(h, args[0]) ?? "").unicodeScalars)
            var i = 0
            while i < fmt.count {
                let c = fmt[i]
                if c == "%" && i + 1 < fmt.count {
                    let d = fmt[i + 1]
                    if d == "%" { out += "%"; i += 2; continue }
                    if "sdifoOc".unicodeScalars.contains(d) && next < args.count {
                        let v = args[next]; next += 1
                        switch d {
                        case "s": out += v.isString ? (justToSwiftString(h, v) ?? "") : preview(h, v, depth: 0, top: true)
                        case "d", "i": out += integer(h, v)
                        case "f": out += float(h, v)
                        case "o", "O": out += preview(h, v, depth: 0, top: true)
                        default: break    // %c
                        }
                        i += 2; continue
                    }
                }
                out.unicodeScalars.append(c); i += 1
            }
        } else {
            out = preview(h, args[0], depth: 0, top: true)
        }
        while next < args.count {
            out += " " + preview(h, args[next], depth: 0, top: true)
            next += 1
        }
        return out
    }

    static func integer(_ h: JustHeapPtr, _ v: JustValue) -> String {
        if v.isInt { return String(v.int32) }
        if v.isNumber {
            let d = v.number
            if !d.isFinite { return d.isNaN ? "NaN" : (d < 0 ? "-Infinity" : "Infinity") }
            return number(h, d.rounded(.towardZero) == 0 ? 0 : d.rounded(.towardZero))
        }
        if v.isBigInt { return bigint(h, v) }
        return "NaN"
    }
    static func float(_ h: JustHeapPtr, _ v: JustValue) -> String {
        if v.isNumber { return number(h, v.number) }
        if v.isBigInt { return bigint(h, v) }
        return "NaN"
    }
    static func number(_ h: JustHeapPtr, _ d: Double) -> String {
        if d == 0 && d.sign == .minus { return "-0" }
        let s = justNumberString(h, d); defer { justFree(h, s) }
        return justToSwiftString(h, s) ?? ""
    }
    static func bigint(_ h: JustHeapPtr, _ v: JustValue) -> String {
        let s = justBigIntToString(h, v, radix: 10); defer { justFree(h, s) }
        return justToSwiftString(h, s) ?? ""
    }
    static func quoted(_ s: String) -> String {
        var o = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case "\n": o += "\\n"
            default: o.unicodeScalars.append(c)
            }
        }
        return o + "\""
    }

    /// The preview of one value (never runs script).
    static func preview(_ h: JustHeapPtr, _ v: JustValue, depth: Int, top: Bool = false) -> String {
        if v.isString { return top ? (justToSwiftString(h, v) ?? "") : quoted(justToSwiftString(h, v) ?? "") }
        if v.isInt { return String(v.int32) }
        if v.isNumber { return number(h, v.number) }
        if v.isUndefined { return "undefined" }
        if v.isNull { return "null" }
        if v.isBool { return v.boolValue ? "true" : "false" }
        if v.isBigInt { return bigint(h, v) + "n" }
        if v.isSymbol {
            let s = justSymbolDescriptiveString(h, v); defer { justFree(h, s) }
            return justToSwiftString(h, s) ?? "Symbol()"
        }
        guard v.isObj else { return "" }
        return object(h, v.objPtr, depth: depth, top: top)
    }

    static func functionName(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> String {
        switch o.pointee.classID {
        case JustClass.bytecodeFunction.rawValue:
            let a = o.pointee.u32 != 0 ? o.pointee.u32 : justFnCode(o).pointee.info.nameAtom
            return a == JA.null || justAtomKind(h, a) != .string ? "" : justAtomToSwiftString(h, a)
        case JustClass.nativeFunction.rawValue:
            let a = o.pointee.u32
            return a == JA.null || justAtomKind(h, a) != .string ? "" : justAtomToSwiftString(h, a)
        default:
            if let s = ownData(h, o, JA.name), s.isString { return justToSwiftString(h, s) ?? "" }
            return ""
        }
    }

    /// An own data property's value (borrowed), nil when absent, an accessor or lazy.
    static func ownData(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> JustValue? {
        let s = o.pointee.shape
        let i = justShapeFind(s, a)
        guard i >= 0, UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindData else { return nil }
        return justSlot(o, Int(i)).pointee
    }

    /// The class name a preview prefixes: the prototype's own data `constructor`'s name, else its @@toStringTag.
    static func className(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> String {
        guard let p = o.pointee.shape.pointee.proto else { return "" }
        if let c = ownData(h, p, JA.constructor), c.isObj, justIsCallable(h, c) {
            let n = functionName(h, c.objPtr)
            if !n.isEmpty { return n }
        }
        var q: UnsafeMutablePointer<JustObject>? = p
        while let x = q {
            if let t = ownData(h, x, JA.symToStringTag), t.isString { return justToSwiftString(h, t) ?? "" }
            q = x.pointee.shape.pointee.proto
        }
        return ""
    }

    static func errorText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> String {
        if let r = justDOMExceptionSerializeObject(h, o) { return r.message.isEmpty ? r.name : "\(r.name): \(r.message)" }
        var name = "Error"
        var q: UnsafeMutablePointer<JustObject>? = o
        while let x = q { if let n = ownData(h, x, JA.name) { if n.isString { name = justToSwiftString(h, n) ?? name }; break }; q = x.pointee.shape.pointee.proto }
        var msg = ""
        if let m = ownData(h, o, JA.message), m.isString { msg = justToSwiftString(h, m) ?? "" }
        return msg.isEmpty ? name : "\(name): \(msg)"
    }

    /// `{a: 1, b: "x"}` — the own string-keyed properties (data values previewed, accessors named).
    static func props(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, depth: Int, skipIndexLike: Bool = false) -> [String] {
        var parts: [String] = []
        let s = o.pointee.shape
        var shown = 0, more = false
        for i in 0..<Int(s.pointee.count) {
            let a = justShapeKeyAt(s, Int32(i))
            guard a != 0, justAtomKind(h, a) == .string else { continue }
            let f = UInt32(justShapePropFlags(s, Int32(i)))
            if f & JP.kindMask == JP.kindLazy || f & JP.enumerable == 0 { continue }
            if skipIndexLike && justAtomIsIndex(a) { continue }
            if shown == maxProps { more = true; break }
            let key = justAtomToSwiftString(h, a)
            if f & JP.kindMask == JP.kindAccessor {
                let acc = justAccessorCell(justSlot(o, i).pointee).pointee
                let g = !acc.getter.isUndefined, st = !acc.setter.isUndefined
                parts.append("\(key): " + (g && st ? "Getter/Setter" : g ? "Getter" : "Setter"))
            } else {
                parts.append("\(key): " + preview(h, justSlot(o, i).pointee, depth: depth + 1))
            }
            shown += 1
        }
        if more { parts.append("…") }
        return parts
    }

    static func object(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, depth: Int, top: Bool) -> String {
        let cid = o.pointee.classID
        let v = JustValue.obj(o)
        if cid == JustClass.proxy.rawValue { return "Proxy" }
        if justIsCallable(h, v) {
            if top {
                let s = justFunctionToStringValue(h, v)
                if s.isException { justFree(h, justTakeException(h)); return "function" }
                defer { justFree(h, s) }
                return justToSwiftString(h, s) ?? "function"
            }
            let n = functionName(h, o)
            return n.isEmpty ? "function" : "function \(n)"
        }
        if cid == JustClass.array.rawValue {
            let len = Int(clamping: o.pointee.u32)   // arm64_32: lengths past Int32.max
            if depth >= maxDepth || justElemIsDict(o) { return "Array (\(o.pointee.u32))" }
            var parts: [String] = []
            let n = min(len, maxIndexes)
            for i in 0..<n {
                let e = i < Int(justElemCount(o)) ? justElemPtr(o).unsafelyUnwrapped[i] : .uninitialized
                parts.append(e.isUninitialized ? "empty" : preview(h, e, depth: depth + 1))
            }
            if len > n { parts.append("…") }
            let extra = props(h, o, depth: depth, skipIndexLike: true).filter { !$0.hasPrefix("length:") }
            return "[" + (parts + extra).joined(separator: ", ") + "]"
        }
        if cid == JustClass.error.rawValue { return errorText(h, o) }
        if justIsDOMExceptionObject(h, o) { return errorText(h, o) }
        if depth >= maxDepth { return className(h, o).isEmpty ? "Object" : className(h, o) }
        switch cid {
        case JustClass.date.rawValue:
            let s = justDateString(h, justDateTime(o), magic: 0); defer { justFree(h, s) }
            return justToSwiftString(h, s) ?? "Invalid Date"
        case JustClass.regexp.rawValue:
            let r = justRegExpRecord(o)
            return "/" + (justToSwiftString(h, r.pointee.source) ?? "") + "/" + (justToSwiftString(h, r.pointee.flagsText) ?? "")
        case JustClass.number.rawValue, JustClass.string.rawValue, JustClass.boolean.rawValue, JustClass.symbol.rawValue, JustClass.bigint.rawValue:
            let name = cid == JustClass.number.rawValue ? "Number" : cid == JustClass.string.rawValue ? "String"
                : cid == JustClass.boolean.rawValue ? "Boolean" : cid == JustClass.symbol.rawValue ? "Symbol" : "BigInt"
            return "\(name) {\(preview(h, justBoxedValue(o), depth: depth + 1))}"
        case JustClass.map.rawValue, JustClass.set.rawValue:
            let isSet = cid == JustClass.set.rawValue
            let t = justMapTable(o)
            var parts: [String] = []
            var i = 0
            while i < Int(t.pointee.used) {
                let e = t.pointee.entries.unsafelyUnwrapped[i]; i += 1
                if e.key.isUninitialized { continue }
                if parts.count == maxProps { parts.append("…"); break }
                parts.append(isSet ? preview(h, e.key, depth: depth + 1)
                             : preview(h, e.key, depth: depth + 1) + " => " + preview(h, e.value, depth: depth + 1))
            }
            return (isSet ? "Set" : "Map") + " {" + parts.joined(separator: ", ") + "}"
        case JustClass.promise.rawValue:
            let r = justPromiseRecord(o)
            switch r.pointee.state {
            case JustPromiseState.fulfilled: return "Promise {status: \"fulfilled\", result: \(preview(h, r.pointee.result, depth: depth + 1))}"
            case JustPromiseState.rejected: return "Promise {status: \"rejected\", result: \(preview(h, r.pointee.result, depth: depth + 1))}"
            default: return "Promise {status: \"pending\"}"
            }
        case JustClass.arrayBuffer.rawValue, JustClass.sharedArrayBuffer.rawValue:
            let n = justBufferBytes(o)?.count ?? 0
            return (cid == JustClass.arrayBuffer.rawValue ? "ArrayBuffer" : "SharedArrayBuffer") + " {byteLength: \(n)}"
        default:
            break
        }
        if justIsTypedArrayClass(cid) {
            let k = justTAKind(o)
            let len = justTALen(o)
            var parts: [String] = []
            if len > 0 {
                for i in 0..<min(len, maxIndexes) {
                    let e = justElemGetIndexForPreview(h, o, i)
                    parts.append(preview(h, e, depth: depth + 1)); justFree(h, e)
                }
                if len > maxIndexes { parts.append("…") }
            }
            return "\(JustTAKind.names[k]) [" + parts.joined(separator: ", ") + "]"
        }
        let name = className(h, o)
        let body = "{" + props(h, o, depth: depth).joined(separator: ", ") + "}"
        return name.isEmpty || name == "Object" ? body : "\(name) \(body)"
    }

    /// Element `i` of a typed array (owned; in bounds; no script).
    static func justElemGetIndexForPreview(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: Int) -> JustValue {
        justTAGet(h, o, i)
    }
}

/// DOMException check / text for a raw object (console previews).
nonisolated func justIsDOMExceptionObject(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justIsDOMException(h, .obj(o))
}
nonisolated func justDOMExceptionSerializeObject(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> (name: String, message: String)? {
    justDOMExceptionSerialize(h, .obj(o))
}
