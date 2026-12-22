// IntrinsicSnapshotTests — BLT-00: the golden intrinsic snapshot (D50, D51).
//
// Golden/intrinsics.jsc.txt is generated from the system JavaScriptCore by Tools/blt00/capture.sh (never by hand):
// every intrinsic reachable from globalThis plus the unreachable ones, with Reflect.ownKeys order, [W,E,C] / accessor
// attributes, function name/length/constructor-ness, typeof and [[Prototype]]. This file
//   * parses it,
//   * walks a live Just realm into the same shape (`SnapshotWalker`), and
//   * diffs: every family in `justBuiltinFamilies` must reproduce its constructor / prototype / namespace objects
//     exactly, and the global object's keys must follow the golden order.
// A package that appends a family is therefore checked against jsc automatically. JUST_SNAPSHOT_STRICT=1 also fails
// on golden objects the realm does not have yet (the end-state gate).

import XCTest
@testable import Just

// MARK: Snapshot model (shared by the golden parser and the realm walker)

enum SVal: Equatable {
    case undefined, null, num(UInt64), str(String), bool(Bool), sym(String), bigint(String)
    case fn(String, Int, Int)           // name, length, isConstructor
    case ref(String)                    // path
    static func number(_ d: Double) -> SVal { .num(d.isNaN ? Double.nan.bitPattern : d.bitPattern) }
}
struct SProp: Equatable {
    var key: String                     // JSON-quoted string, or @@Symbol.x
    var attrs: String                   // "W-C"
    var data: SVal?                     // nil for accessors
    var get: SVal?, set: SVal?
    var isSymbolKey: Bool { key.hasPrefix("@@") }
}
struct SObj {
    var path: String, typeof: String, tag: String, ctor: Int, ext: Int, proto: String?
    var props: [SProp]
}

func jsonQuote(_ s: String) -> String {
    var o = "\""
    for u in s.unicodeScalars {
        switch u {
        case "\"": o += "\\\""
        case "\\": o += "\\\\"
        case "\n": o += "\\n"
        case "\r": o += "\\r"
        case "\t": o += "\\t"
        default:
            if u.value < 0x20 { o += String(format: "\\u%04x", u.value) } else { o.unicodeScalars.append(u) }
        }
    }
    return o + "\""
}

// MARK: Golden parser

struct GoldenSnapshot {
    var globalOrder: [String] = []
    var objects: [SObj] = []
    var byPath: [String: SObj] = [:]

    init(text: String) {
        var cur: SObj? = nil
        func flush(_ s: inout GoldenSnapshot) { if let c = cur { s.objects.append(c); s.byPath[c.path] = c }; cur = nil }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("G ") { globalOrder.append(String(line.dropFirst(2))); continue }
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("@") { flush(&self); cur = GoldenSnapshot.parseHeader(String(line)); continue }
            if line.hasPrefix("  ") { cur?.props.append(GoldenSnapshot.parseProp(String(line.dropFirst(2)))) }
        }
        flush(&self)
    }

    static func parseHeader(_ l: String) -> SObj {
        func field(_ k: String, until: String?) -> String {
            let r = l.range(of: " \(k)=")!
            let rest = l[r.upperBound...]
            if let u = until, let e = rest.range(of: " \(u)=") { return String(rest[..<e.lowerBound]) }
            return String(rest)
        }
        let path = String(l.dropFirst().prefix(while: { $0 != " " }))
        var proto = field("proto", until: nil)
        proto = proto == "null" ? "" : String(proto.dropFirst())
        return SObj(path: path, typeof: field("typeof", until: "tag"), tag: field("tag", until: "ctor"),
                    ctor: Int(field("ctor", until: "ext"))!, ext: Int(field("ext", until: "proto"))!,
                    proto: proto.isEmpty ? nil : proto, props: [])
    }

    struct Scanner {
        let s: [Character]; var i = 0
        init(_ str: String) { s = Array(str) }
        mutating func quoted() -> String {            // JSON string at i
            var out = "", j = i + 1
            var raw = "\""
            while s[j] != "\"" { if s[j] == "\\" { raw.append(s[j]); j += 1 }; raw.append(s[j]); j += 1 }
            raw += "\""; i = j + 1
            let d = raw.data(using: .utf8)!
            out = (try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) as? String) ?? raw
            return out
        }
        mutating func rawQuoted() -> String {
            let st = i; _ = quoted(); return String(s[st..<i])
        }
        mutating func word(_ stops: Set<Character>) -> String {
            let st = i; while i < s.count, !stops.contains(s[i]) { i += 1 }; return String(s[st..<i])
        }
        mutating func value() -> SVal {
            func eat(_ p: String) -> Bool {
                if String(s[i...]).hasPrefix(p) { i += p.count; return true }; return false
            }
            if eat("undefined") { return .undefined }
            if eat("null") { return .null }
            if eat("num:") {
                let w = word([" "])
                return .number(w == "-0" ? -0.0 : (w == "NaN" ? .nan : (w == "Infinity" ? .infinity : (w == "-Infinity" ? -.infinity : Double(w)!))))
            }
            if eat("str:") { return .str(quoted()) }
            if eat("bool:") { return .bool(word([" "]) == "true") }
            if eat("sym:") { return .sym(word([" "])) }
            if eat("bigint:") { return .bigint(word([" "])) }
            if eat("fn(") {
                let n = quoted(); i += 1                                  // ,
                let len = Int(word([","]))!; i += 1
                let c = Int(word([")"]))!; i += 1
                return .fn(n, len, c)
            }
            if eat("ref(@") { let p = word([")"]); i += 1; return .ref(p) }
            fatalError("golden: cannot parse value at \(String(s[i...]))")
        }
    }

    static func parseProp(_ l: String) -> SProp {
        var sc = Scanner(l)
        let key: String
        if l.hasPrefix("@@") { key = sc.word([" "]) } else { key = sc.rawQuoted() }
        sc.i += 1
        let attrs = sc.word([" "]); sc.i += 1
        let kind = sc.word([" "]); sc.i += 1
        if kind == "data" { return SProp(key: key, attrs: attrs, data: sc.value(), get: nil, set: nil) }
        precondition(kind == "acc")
        sc.i += 4; let g = sc.value(); sc.i += 5; let s = sc.value()
        return SProp(key: key, attrs: attrs, data: nil, get: g, set: s)
    }
}

// MARK: Realm walker (the Swift twin of capture_intrinsics.js)

final class SnapshotWalker {
    let h: JustHeapPtr
    var names: [UnsafeMutablePointer<JustObject>: String] = [:]
    var queue: [UnsafeMutablePointer<JustObject>] = []
    var pendingProtos: [(UnsafeMutablePointer<JustObject>, String)] = []
    var out: [UnsafeMutablePointer<JustObject>: SObj] = [:]
    var symbolKeysSeen = 0

    init(_ h: JustHeapPtr) { self.h = h }

    /// Every object in the current realm, named like the golden: slot paths first, then property paths from the global.
    func run() -> [String: SObj] {
        let g = justGlobal(h)
        register(g, "globalThis")
        // capture_intrinsics.js registers these right after the global (so e.g. Array.prototype.toString, shared with
        // %TypedArray%.prototype, is first met under %TypedArray%.prototype); the other slots follow.
        for (i, p) in [(JustIntrinsic.typedArrayCtor, "%TypedArray%"), (.typedArrayProto, "%TypedArray%.prototype"),
                       (.asyncIteratorProto, "%AsyncIteratorPrototype%")] {
            if let o = justIntrinsicObject(h, i) { register(o, p) }
        }
        justForEachIntrinsic { i in
            // A plain builtin function in a slot (%Array.prototype.values%) is recorded inline where the walk meets it.
            if let o = justIntrinsicObject(self.h, i), let p = justIntrinsicPath(i), self.names[o] == nil, !self.plainFn(o) {
                self.register(o, p.description)
            }
        }
        drain()
        var res: [String: SObj] = [:]
        for (o, so) in out { _ = o; res[so.path] = so }
        return res
    }

    func register(_ o: UnsafeMutablePointer<JustObject>, _ path: String) {
        if names[o] != nil { return }
        names[o] = path; queue.append(o)
    }
    func drain() {
        while true {
            while !queue.isEmpty { record(queue.removeFirst()) }
            if pendingProtos.isEmpty { break }
            let (p, path) = pendingProtos.removeFirst()
            register(p, path)
        }
    }

    func isLazyFn(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
        o.pointee.classID == JustClass.nativeFunction.rawValue && o.pointee.flags & JustObjFlags.lazyNameLength != 0
    }
    func fnRepr(_ o: UnsafeMutablePointer<JustObject>) -> SVal {
        .fn(justAtomToSwiftString(h, o.pointee.u32), Int(justNativeMetaOf(o).length), justIsConstructor(h, .obj(o)) ? 1 : 0)
    }
    func plainFn(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
        isLazyFn(o) && o.pointee.shape.pointee.count == 0 && o.pointee.shape.pointee.proto == justIntrinsicObject(h, .functionProto)
    }
    func valRepr(_ v: JustValue, _ path: String) -> SVal {
        if v.isUndefined { return .undefined }
        if v.isNull { return .null }
        if v.isBool { return .bool(v.bits == JustValue.trueValue.bits) }
        if v.isNumber { return .number(v.number) }
        if v.isString { return .str(justStringCellToSwift(v.strPtr)) }
        if v.isObj {
            let o = v.objPtr
            if let n = names[o] { return .ref(n) }
            if plainFn(o) { names[o] = path; return fnRepr(o) }
            register(o, path); return .ref(path)
        }
        if v.isSymbol { return .sym(justStringCellToSwift(v.symPtr.pointee.description.strPtr)) }   // well-known: "Symbol.iterator"
        return .sym("?")
    }
    func attrString(_ f: UInt8) -> String {
        (f & 2 != 0 ? "W" : "-") + (f & 4 != 0 ? "E" : "-") + (f & 1 != 0 ? "C" : "-")
    }

    func record(_ o: UnsafeMutablePointer<JustObject>) {
        let path = names[o]!
        let shape = o.pointee.shape
        var props: [SProp] = []
        if isLazyFn(o) {          // D29: length, name are synthesised on first own-key observation
            props.append(SProp(key: "\"length\"", attrs: "--C", data: .number(Double(justNativeMetaOf(o).length)), get: nil, set: nil))
            props.append(SProp(key: "\"name\"", attrs: "--C", data: .str(justAtomToSwiftString(h, o.pointee.u32)), get: nil, set: nil))
        }
        if o.pointee.classID == JustClass.array.rawValue {   // BLT-10: Array exotic `length` lives in the elements header
            props.append(SProp(key: "\"length\"", attrs: justElemLengthReadOnly(o) ? "---" : "W--",
                               data: .number(Double(o.pointee.u32)), get: nil, set: nil))
        }
        let n = Int(shape.pointee.count)
        var idx: [Int] = [], strs: [Int] = []
        for i in 0..<n { justAtomIsIndex(shape.pointee.atoms![i]) ? idx.append(i) : strs.append(i) }
        idx.sort { justAtomIndex(shape.pointee.atoms![$0]) < justAtomIndex(shape.pointee.atoms![$1]) }
        for i in idx + strs {
            let a = shape.pointee.atoms![i], f = shape.pointee.propFlags![i]
            if justAtomKind(h, a) == .symbol { symbolKeysSeen += 1 }
            let isSym = justAtomKind(h, a) == .symbol
            let name = justAtomToSwiftString(h, a)
            let key = isSym ? "@@" + name : jsonQuote(name)
            let kp = path + "." + (isSym ? "[" + name + "]" : name)
            let slot = justSlot(o, i).pointee
            if UInt32(f) & JP.kindMask == JP.kindAccessor {
                let acc = UnsafeMutablePointer<JustAccessor>(bitPattern: UInt(slot.bits))!
                let g = acc.pointee.getter.isUndefined ? SVal.undefined : valRepr(acc.pointee.getter, kp + ".[[get]]")
                let s = acc.pointee.setter.isUndefined ? SVal.undefined : valRepr(acc.pointee.setter, kp + ".[[set]]")
                props.append(SProp(key: key, attrs: "-" + String(attrString(f).dropFirst()), data: nil, get: g, set: s))
            } else {
                props.append(SProp(key: key, attrs: attrString(f), data: valRepr(slot, kp), get: nil, set: nil))
            }
        }
        var proto: String? = nil
        if let p = shape.pointee.proto {
            if names[p] == nil { pendingProtos.append((p, path + ".[[Prototype]]")) }
            proto = names[p] ?? ("{" + path + ".[[Prototype]]}")
        }
        let callable = h.pointee.classes[Int(o.pointee.classID)].flags.contains(.callable)
        out[o] = SObj(path: path, typeof: callable ? "function" : "object", tag: "", ctor: justIsConstructor(h, .obj(o)) ? 1 : 0,
                      ext: shape.pointee.flags & JustShapeFlags.nonExtensible == 0 ? 1 : 0, proto: proto, props: props)
    }
}

// MARK: Tests

private let dummyNative: JustNativeFn = { _, _, _, _, _ in JustValue.undefined.bits }

final class IntrinsicSnapshotTests: XCTestCase {
    static let golden: GoldenSnapshot = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/intrinsics.jsc.txt")
        return GoldenSnapshot(text: try! String(contentsOf: url, encoding: .utf8))
    }()

    /// Global keys the registered families already installed at heap creation (BLT-01 onwards): the installer tests
    /// below look only at what they install themselves.
    func baseGlobalKeys() -> Set<String> {
        let h = makeBareHeap(); defer { justHeapDestroy(h) }
        return Set(SnapshotWalker(h).run()["globalThis"]!.props.map { $0.key })
    }
    func makeHeap(pristine: Bool = false) -> JustHeapPtr {
        var o = JustOptions()
        justSkipBuiltinFamilies = pristine
        defer { justSkipBuiltinFamilies = false }
        return withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    /// A heap whose realm has none of the registered families (the installer tests install their own tables).
    func makeBareHeap() -> JustHeapPtr {
        justInstallRegisteredBuiltins = false
        defer { justInstallRegisteredBuiltins = true }
        return makeHeap()
    }

    // ---- the golden itself

    func testGoldenParsesAndIsComplete() {
        let g = Self.golden
        XCTAssertGreaterThan(g.objects.count, 140)
        for p in ["globalThis", "globalThis.Object.prototype", "globalThis.Function.prototype", "globalThis.Array.prototype",
                  "globalThis.Math", "globalThis.Reflect", "%TypedArray%", "%GeneratorFunction%.prototype", "%ThrowTypeError%",
                  "%ArrayIteratorPrototype%", "globalThis.Intl", "globalThis.WebAssembly.Memory.prototype"] {
            XCTAssertNotNil(g.byPath[p], "golden lacks \(p)")
        }
        // spot facts that prove the capture is real jsc data, not a template
        XCTAssertEqual(g.byPath["globalThis.Array"]!.props.map { $0.key }.prefix(4).joined(separator: ","),
                       "\"from\",\"length\",\"name\",\"prototype\"")          // JSC's own quirk: `from` first
        XCTAssertEqual(g.byPath["globalThis.Math"]!.props.first!.key, "\"E\"")
        XCTAssertEqual(g.byPath["globalThis.Object.prototype"]!.proto, nil)
        XCTAssertEqual(g.byPath["globalThis.Number"]!.props.first(where: { $0.key == "\"MAX_VALUE\"" })!.attrs, "---")
    }

    func testGlobalOrderNamesMatchGolden() {
        XCTAssertEqual(justGlobalOrderNames.map { $0.description }, Self.golden.globalOrder,
                       "Builtins/GlobalOrder.generated.swift is stale: run Tools/blt00/capture.sh")
        let g = Self.golden.byPath["globalThis"]!
        XCTAssertEqual(g.props.map { $0.key }, Self.golden.globalOrder.map { jsonQuote($0) })
    }

    func testEveryIntrinsicSlotHasAGoldenPath() {
        var missing: [String] = []
        justForEachIntrinsic { i in
            guard let p = justIntrinsicPath(i)?.description else { return XCTFail("no path for \(i)") }
            // a slot may name a property value that the golden stores inline (e.g. eval, Array.prototype.values)
            let parent = p.split(separator: ".").dropLast().joined(separator: ".")
            if Self.golden.byPath[p] == nil && Self.golden.byPath[parent] == nil { missing.append(p) }
        }
        // %AsyncFromSyncIteratorPrototype% is engine-internal: no JS expression reaches it, so jsc cannot capture it.
        XCTAssertEqual(missing, ["%AsyncFromSyncIteratorPrototype%"])
    }

    // ---- the live realm against the golden

    /// Paths owned by the registered families: their constructor, prototype and namespace objects.
    func familyPaths() -> [String] {
        var ps: [String] = []
        for f in justBuiltinFamilies {
            if let s = f.protoSlot, let p = justIntrinsicPath(s) { ps.append(p.description) }
            if let s = f.ctorSlot, let p = justIntrinsicPath(s) { ps.append(p.description) }
            else if let gn = f.globalName, case .name(let n) = gn { ps.append("globalThis." + n.description) }
        }
        ps.append("globalThis.Array.prototype.[Symbol.unscopables]")    // BLT-11's link step (no family of its own)
        return ps
    }

    /// Global props the registered families put on every realm (justRealmInit); tests of the installer itself ignore them.
    func ownGlobalProps(_ o: SObj) -> [SProp] {
        var reg = Set<String>()
        for f in justBuiltinFamilies { if let gn = f.globalName, case .name(let n) = gn { reg.insert(jsonQuote(n.description)) } }
        return o.props.filter { !reg.contains($0.key) }
    }

    func testRealmMatchesGolden() {
        let h = makeHeap(pristine: false); defer { justHeapDestroy(h) }
        justLazyMaterializeAll(h, h.pointee.realm.pointee.global)   // BLT-33: Intl is a lazy global; the walker reads slots
        let w = SnapshotWalker(h)
        let live = w.run()
        var mismatches: [String] = []
        let paths = familyPaths()
        for p in paths {
            guard var g = Self.golden.byPath[p] else { mismatches.append("\(p): not in golden"); continue }
            guard let r = live[p] else { mismatches.append("\(p): not installed"); continue }
            // Known gap: Intl.DurationFormat is not implemented yet (BLT-33 follow-up); remove this when it lands.
            if p == "globalThis.Intl" { g.props.removeAll { $0.key == "\"DurationFormat\"" } }
            mismatches += Self.diff(r, g, symbolKeys: true)
        }
        // The global object: the keys present must follow the golden order (all of them under STRICT).
        let strict = ProcessInfo.processInfo.environment["JUST_SNAPSHOT_STRICT"] == "1"
        let gKeys = Self.golden.byPath["globalThis"]!.props.map { $0.key }
        let rKeys = live["globalThis"]!.props.map { $0.key }
        var gi = 0
        for k in rKeys {
            guard let at = gKeys[gi...].firstIndex(of: k) else { mismatches.append("globalThis key \(k) out of golden order or unknown"); continue }
            gi = at + 1
        }
        // Global functions (families without a constructor/namespace object): attributes, length and name per key.
        let gProps = Dictionary(uniqueKeysWithValues: Self.golden.byPath["globalThis"]!.props.map { ($0.key, $0) })
        for p in live["globalThis"]!.props {
            guard case .some(.fn) = p.data, let g = gProps[p.key] else { continue }
            if p != g { mismatches.append("globalThis.\(p.key): \(p) != \(g)") }
        }
        if strict {
            for g in Self.golden.objects where live[g.path] == nil { mismatches.append("\(g.path): missing (strict)") }
            if gKeys != rKeys { mismatches.append("globalThis keys differ (strict)") }
        }
        XCTAssertEqual(mismatches, [], "realm differs from the jsc golden")
        print("IntrinsicSnapshot: \(justBuiltinFamilies.count) registered families, \(paths.count) checked paths, " +
              "\(live.count) live objects of \(Self.golden.objects.count) golden")
    }

    /// Differences between a live object and the golden record (symbol keys/accessors are compared when `symbolKeys`).
    static func diff(_ r: SObj, _ g: SObj, symbolKeys: Bool) -> [String] {
        var d: [String] = []
        // Members whose owner package has not landed yet: one line per package, remove a line when it merges.
        let pendingList: [String] = []   // "<path>|<key>" of members whose package has not landed (none)
        let pending = Set(pendingList)
        func filt(_ ps: [SProp]) -> [SProp] {
            (symbolKeys ? ps : ps.filter { !$0.isSymbolKey }).filter { !pending.contains(g.path + "|" + $0.key) }
        }
        if r.typeof != g.typeof { d.append("\(g.path): typeof \(r.typeof) != \(g.typeof)") }
        if r.ctor != g.ctor { d.append("\(g.path): ctor \(r.ctor) != \(g.ctor)") }
        if r.ext != g.ext { d.append("\(g.path): extensible \(r.ext) != \(g.ext)") }
        // BLT-07: the function constructors inherit Function.prototype until BLT-03 installs %Function%.
        let protoPending = g.proto == "globalThis.Function" && r.proto == "globalThis.Function.prototype"
            && ["%GeneratorFunction%", "%AsyncGeneratorFunction%", "%AsyncFunction%"].contains(g.path)
        if r.proto != g.proto && !protoPending { d.append("\(g.path): [[Prototype]] \(r.proto ?? "null") != \(g.proto ?? "null")") }
        let rp = filt(r.props), gp = filt(g.props)
        if rp.map({ $0.key }) != gp.map({ $0.key }) {
            d.append("\(g.path): own keys \(rp.map { $0.key }) != \(gp.map { $0.key })")
        } else {
            for (a, b) in zip(rp, gp) where a != b { d.append("\(g.path).\(b.key): \(a) != \(b)") }
        }
        return d
    }

    // ---- the installer, driven by rows derived from the golden

    /// Rows that reproduce `g`'s own string-keyed data properties, and the golden records they should produce.
    func rows(for g: SObj, h: JustHeapPtr) -> (rows: [JustMember], expected: [SProp])? {
        var rows: [JustMember] = [], expected: [SProp] = [], defined: Set<String> = []
        for p in g.props where !p.isSymbolKey {
            guard let v = p.data else { continue }
            let name = String(p.key.dropFirst().dropLast())
            if name.contains("\\") { continue }
            let key = JustKey.atom(justAtom(h, name))
            var attrs: JustAttr = []
            if p.attrs.contains("W") { attrs.insert(.w) }; if p.attrs.contains("E") { attrs.insert(.e) }; if p.attrs.contains("C") { attrs.insert(.c) }
            switch v {
            case .fn(let n, let len, let c) where n == name && c == 0 && len < 256:
                rows.append(.method(key, len: UInt8(len), dummyNative, attrs: attrs)); expected.append(p)
            case .ref(let target) where target.hasPrefix(g.path + ".") && defined.contains(String(target.dropFirst(g.path.count + 1))):
                let of = String(target.dropFirst(g.path.count + 1))
                rows.append(.alias(key, of: .atom(justAtom(h, of)))); expected.append(p)
            case .num(let bits):
                let d = Double(bitPattern: bits)
                rows.append(.constant(key, d.isNaN ? .double(.nan) : .double(d), attrs: attrs)); expected.append(p)
            case .bool(let b):
                rows.append(.constant(key, .bool(b), attrs: attrs)); expected.append(p)
            case .undefined:
                rows.append(.constant(key, .undefined, attrs: attrs)); expected.append(p)
            default: continue
            }
            defined.insert(name)
        }
        return rows.isEmpty ? nil : (rows, expected)
    }

    func testInstallerReproducesEveryPlainGoldenObject() {
        let h = makeBareHeap(); defer { justHeapDestroy(h) }
        var checked = 0, props = 0
        for g in Self.golden.objects where g.typeof == "object" || g.typeof == "function" {
            guard let (rows, expected) = rows(for: g, h: h) else { continue }
            let target = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
            justDefineMembers(h, target, rows)
            let w = SnapshotWalker(h)
            w.register(target, g.path); w.register(justGlobal(h), "globalThis"); w.drain()
            let live = w.out[target]!
            // the fn(...) inline reprs name functions by their own key; aliases come back as ref(@path)
            XCTAssertEqual(live.props.map { $0.key }, expected.map { $0.key }, g.path)
            for (a, b) in zip(live.props, expected) { XCTAssertEqual(a, b, "\(g.path).\(b.key)") }
            checked += 1; props += expected.count
        }
        XCTAssertGreaterThan(checked, 60)
        XCTAssertGreaterThan(props, 600)
        print("IntrinsicSnapshot: installer round-tripped \(checked) golden objects, \(props) properties")
    }

    /// The global's own properties minus those of the registered families (the installer tests below install their
    /// own rows into a realm that already holds every family in `justBuiltinFamilies`).
    func testOnlyGlobals(_ g: SObj) -> [SProp] {
        var reg: Set<String> = []
        for f in justBuiltinFamilies { if let gn = f.globalName, case .name(let n) = gn { reg.insert(jsonQuote(n.description)) } }
        return g.props.filter { !reg.contains($0.key) }
    }

    // ---- installer semantics on a real family

    func testFamilyInstallation() {
        let h = makeBareHeap(); defer { justHeapDestroy(h) }
        let fam = JustFamily(
            protoSlot: .mapProto, ctorSlot: .mapCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .map,
            ctor: (name: "Map", len: 0, fn: dummyNative, flags: [.constructor]), globalName: .name("Map"),
            statics: [.method(.name("groupBy"), len: 2, dummyNative), .constant(.name("PI_ISH"), .double(3.5))],
            protoMembers: [.method(.name("get"), len: 1, dummyNative),
                           .method(.name("values"), len: 0, dummyNative),
                           .alias(.name("entries"), of: .name("values")),
                           .constant(.name("n"), .int(7), attrs: [.w, .e, .c])],
            species: false)
        let ns = JustFamily(protoSlot: nil, ctorSlot: .mathObject, protoProto: nil, ctorProto: .objectProto, instanceClass: nil,
                            ctor: nil, globalName: .name("Math"),
                            statics: [.method(.name("abs"), len: 1, dummyNative), .constant(.name("E"), .double(2.718281828459045))],
                            protoMembers: [], species: false)
        // given in the "wrong" order; the global must come out in `order`
        justInstallFamilies(h, [ns, fam], order: ["Map", "Math"])
        let w = SnapshotWalker(h)
        let live = w.run()
        // global keys: Map then Math (D51), each W|C
        let mine = live["globalThis"]!.props.filter { !baseGlobalKeys().contains($0.key) }
        XCTAssertEqual(mine.map { $0.key }, ["\"Map\"", "\"Math\""])
        XCTAssertEqual(mine.map { $0.attrs }, ["W-C", "W-C"])
        // constructor: length, name, prototype first, then statics in table order
        let ctor = live["globalThis.Map"]!
        XCTAssertEqual(ctor.props.map { $0.key }, ["\"length\"", "\"name\"", "\"prototype\"", "\"groupBy\"", "\"PI_ISH\""])
        XCTAssertEqual(ctor.props.map { $0.attrs }, ["--C", "--C", "---", "W-C", "---"])
        XCTAssertEqual(ctor.ctor, 1); XCTAssertEqual(ctor.typeof, "function")
        XCTAssertEqual(ctor.props[1].data, .str("Map"))
        XCTAssertEqual(ctor.props[2].data, .ref("globalThis.Map.prototype"))
        // prototype: constructor first (auto), table order, alias is the same function object
        let proto = live["globalThis.Map.prototype"]!
        XCTAssertEqual(proto.props.map { $0.key }, ["\"constructor\"", "\"get\"", "\"values\"", "\"entries\"", "\"n\""])
        XCTAssertEqual(proto.props[0].data, .ref("globalThis.Map"))
        XCTAssertEqual(proto.props[3].data, .ref("globalThis.Map.prototype.values"))
        XCTAssertEqual(proto.props[3].attrs, "W-C")
        XCTAssertEqual(proto.props[4].attrs, "WEC")
        XCTAssertEqual(proto.proto, "globalThis.Object.prototype")
        XCTAssertEqual(ctor.proto, "globalThis.Function.prototype")
        // namespace object
        let math = live["globalThis.Math"]!
        XCTAssertEqual(math.props.map { $0.key }, ["\"abs\"", "\"E\""])
        XCTAssertEqual(math.proto, "globalThis.Object.prototype"); XCTAssertEqual(math.ctor, 0)
        // intrinsic slots and the class table
        XCTAssertTrue(justIntrinsic(h, .mapCtor).isObj && justIntrinsic(h, .mapProto).isObj && justIntrinsic(h, .mathObject).isObj)
        XCTAssertEqual(h.pointee.classes[Int(JustClass.map.rawValue)].protoSlot, JustIntrinsic.mapProto.rawValue)
        // 0 B for untouched: a method owns no property slots and carries the lazy name/length flag (D29)
        let get = justGet(h, justIntrinsic(h, .mapProto).objPtr, justAtom(h, "get"))
        XCTAssertTrue(get.isObj)
        XCTAssertEqual(get.objPtr.pointee.shape.pointee.count, 0)
        XCTAssertNil(get.objPtr.pointee.slots)
        XCTAssertNotEqual(get.objPtr.pointee.flags & JustObjFlags.lazyNameLength, 0)
        XCTAssertEqual(justNativeMetaOf(get.objPtr).length, 1)
        justFree(h, get)
    }

    func testPrototypeObjectsOfWrapperClasses() {
        let h = makeBareHeap(); defer { justHeapDestroy(h) }
        let num = JustFamily(protoSlot: .numberProto, ctorSlot: .numberCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .number,
                             ctor: (name: "Number", len: 1, fn: dummyNative, flags: [.ctorOrFunc]), globalName: .name("Number"),
                             statics: [], protoMembers: [], species: false)
        justInstallFamilies(h, [num], order: [])
        let p = justIntrinsic(h, .numberProto).objPtr
        XCTAssertEqual(p.pointee.classID, JustClass.number.rawValue)     // Number.prototype is a Number object (ES 21.1.3)
        XCTAssertEqual(p.pointee.a, JustValue.int(0).bits)
    }

    func testUnrankedGlobalsFollowRankedOnesInTableOrder() {
        let h = makeBareHeap(); defer { justHeapDestroy(h) }
        func ns(_ n: StaticString) -> JustFamily {
            JustFamily(protoSlot: nil, ctorSlot: nil, protoProto: nil, ctorProto: .objectProto, instanceClass: nil, ctor: nil,
                       globalName: .name(n), statics: [], protoMembers: [], species: false)
        }
        justInstallFamilies(h, [ns("hostB"), ns("OrdB"), ns("hostA"), ns("OrdA")], order: ["OrdA", "OrdB"])   // fake names: registered families own JSON/Math/...
        let w = SnapshotWalker(h)
        let base = baseGlobalKeys()
        XCTAssertEqual(w.run()["globalThis"]!.props.map { $0.key }.filter { !base.contains($0) }, ["\"OrdA\"", "\"OrdB\"", "\"hostB\"", "\"hostA\""])
    }

    func testGlobalMembersFamilyDefinesOnTheGlobalInOrder() {
        let h = makeBareHeap(); defer { justHeapDestroy(h) }
        let g = JustFamily(protoSlot: nil, ctorSlot: nil, protoProto: nil, ctorProto: .objectProto, instanceClass: nil, ctor: nil,
                           globalName: nil,
                           statics: [.method(.name("zParseFloat"), len: 1, dummyNative), .constant(.name("zNaN"), .double(.nan)),
                                     .method(.name("zIsNaN"), len: 1, dummyNative)],
                           protoMembers: [], species: false)
        justInstallFamilies(h, [g], order: ["zNaN", "zIsNaN", "zParseFloat"])
        let w = SnapshotWalker(h)
        let gl = w.run()["globalThis"]!
        let base = baseGlobalKeys()
        let mine = gl.props.filter { !base.contains($0.key) }
        XCTAssertEqual(mine.map { $0.key }, ["\"zNaN\"", "\"zIsNaN\"", "\"zParseFloat\""])
        XCTAssertEqual(mine[0].attrs, "---")
        XCTAssertEqual(mine[1].attrs, "W-C")
    }

    /// End to end through the family installer: Math rebuilt from the golden rows, installed as a namespace family,
    /// then diffed against the golden record with the same `diff` the registered families go through.
    func testGoldenDerivedNamespaceFamilyMatchesGoldenAndDiffDetectsDamage() {
        let h = makeBareHeap(); defer { justHeapDestroy(h) }
        let g = Self.golden.byPath["globalThis.Math"]!
        let (rows, _) = rows(for: g, h: h)!
        let fam = JustFamily(protoSlot: nil, ctorSlot: .mathObject, protoProto: nil, ctorProto: .objectProto, instanceClass: nil,
                             ctor: nil, globalName: .atom(justAtom(h, "Math")), statics: rows, protoMembers: [], species: false)
        justInstallFamilies(h, [fam], order: [])
        let live = SnapshotWalker(h).run()
        let r = live[justIntrinsicPath(.mathObject)!.description]!
        XCTAssertEqual(Self.diff(r, g, symbolKeys: false), [])          // @@toStringTag awaits CORE-02's symbol atoms
        XCTAssertEqual(r.props.count, g.props.filter { !$0.isSymbolKey }.count)
        // negative controls: the diff must notice reordering, attribute and value damage
        var bad = r; bad.props.swapAt(0, 1)
        XCTAssertFalse(Self.diff(bad, g, symbolKeys: false).isEmpty)
        var bad2 = r; bad2.props[0].attrs = "WEC"
        XCTAssertFalse(Self.diff(bad2, g, symbolKeys: false).isEmpty)
        var bad3 = r; bad3.proto = nil
        XCTAssertFalse(Self.diff(bad3, g, symbolKeys: false).isEmpty)
    }

    func testEmptyTableInstallsNothing() {
        let h = makeBareHeap(); defer { justHeapDestroy(h) }
        let before = h.pointee.liveObjects
        justInstallFamilies(h, [], order: justGlobalOrderNames)
        XCTAssertEqual(h.pointee.liveObjects, before)
    }
}
