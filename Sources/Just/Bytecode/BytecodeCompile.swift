// BytecodeCompile.swift — AOT: the public API (docs/JUST_BYTECODE.md).
//
//   let file = try JustBytecode.compile(source: text, options: .init(filename: "sdk.js"))   // build time
//   let v = try ctx.eval(bytecode: file)                                                     // run time: no parse
//
// `compile` needs no runtime of the caller's: it makes its own scratch heaps, runs the ordinary compile driver
// (parser -> scope analysis -> emitter -> the lowering passes) with eager function bodies, writes the file and
// proves it (loads it into a fresh heap and compares the result, record by record, with a direct compile there).
// `eval(bytecode:)` is `eval(source:)` minus the front end: same global declaration instantiation, same completion
// value, same exceptions, same `Function.prototype.toString`, stacks and error excerpts (when the source is kept).

import Foundation

nonisolated public enum JustBytecode {
    /// The conventional file extension.
    public static let fileExtension = "justbc"
    /// Layout version of the container this build writes and reads.
    public static var formatVersion: UInt32 { justBCFormatVersion }
    /// The instruction set this build writes and runs, "major.minor" (docs/isa/README.md). It runs a file whose
    /// `Info.isa` has the same major and a minor no newer than this one.
    public static var isa: String { justISAString }

    public struct CompileOptions: Sendable {
        /// Names the script in stacks and diagnostics (a URL for a web SDK). `eval(bytecode:filename:)` can replace it.
        public var filename = "<input>"
        /// Compile as a strict script (`JustContext.Kind.strict`).
        public var strict = false
        /// Compile as an ES module. The file is for a host's module loader (`JustScriptCodeCache`), not
        /// `eval(bytecode:)`; it always keeps its source (import.meta and import() find their module by it).
        public var module = false
        /// The lowering passes (all on by default, as a runtime's).
        public var passes = JustPassSwitches()
        /// Keep the source text in the file. Without it the file is smaller and holds no readable source, but
        /// `Function.prototype.toString`, the quoted expression in error messages and line / column numbers in
        /// stacks have nothing to read: only strip a script that does not depend on them.
        public var includeSource = true
        /// Load the written file into a fresh heap and compare it with a direct compile before returning it.
        public var verify = true
        /// The oldest instruction set the file must run on, "major.minor" (nil: this build's). `compile` throws
        /// `.unsupported` when the script needs a newer op than that, so a file shared by apps on different Just
        /// releases can be checked against the oldest one.
        public var targetISA: String? = nil
        public init() {}
        public init(filename: String, strict: Bool = false) { self.filename = filename; self.strict = strict }
    }

    /// What a file says about itself (no runtime needed).
    public struct Info: Sendable, Equatable {
        public var formatVersion: UInt32
        /// The instruction set the file needs, "major.minor".
        public var isa: String
        /// The Just release that wrote it ("0.2.0").
        public var compilerVersion: String
        /// This build can load it (`incompatibility` says why not).
        public var isCompatible: Bool
        public var incompatibility: JustBytecodeError?
        public var filename: String
        public var strict: Bool
        public var module: Bool
        public var hasSource: Bool
        public var sourceLength: Int
        /// FNV-1a 64 of the source text it was compiled from (`JustBytecode.sourceHash`).
        public var sourceHash: UInt64
        public var functionCount: Int
        public var nameCount: Int
        public var passes: JustPassSwitches
        public var byteCount: Int
    }

    /// The first bytes are the bytecode magic (cheap: use it to tell a `.justbc` from JavaScript text).
    public static func isBytecode(_ data: Data) -> Bool {
        data.count >= justBCMagic.count && data.prefix(justBCMagic.count).elementsEqual(justBCMagic)
    }

    /// The hash `Info.sourceHash` holds for `source`: a build step can skip recompiling an unchanged script.
    public static func sourceHash(_ source: String) -> UInt64 {
        var s = source
        return s.withUTF8 { justBCSourceHash($0) }
    }

    /// Reads the header. Throws for something that is not a bytecode file of this container layout.
    public static func info(of data: Data) throws(JustBytecodeError) -> Info {
        try justBCWithBytes(data) { (p: UnsafeRawBufferPointer) throws(JustBytecodeError) -> Info in
            let hd = try JustBCHeader.read(p)
            let name = try JustBytecodeLoader.filename(p)
            var why: JustBytecodeError? = nil
            do throws(JustBytecodeError) { try justBCCheckISA(hd) } catch { why = error }
            return Info(formatVersion: hd.formatVersion, isa: "\(hd.isaMajor).\(hd.isaMinor)",
                        compilerVersion: hd.compiler == 0 ? "unknown" : justBCVersionString(hd.compiler),
                        isCompatible: why == nil, incompatibility: why,
                        filename: name, strict: hd.flags & JustBCFlag.strict != 0,
                        module: hd.flags & JustBCFlag.isModule != 0,
                        hasSource: hd.flags & JustBCFlag.hasSource != 0, sourceLength: Int(hd.sourceLength),
                        sourceHash: hd.sourceHash, functionCount: Int(hd.codeCount), nameCount: Int(hd.atomCount),
                        passes: JustPassSwitches(borrow: hd.passes & 1 != 0, fuse: hd.passes & 2 != 0,
                                                 escape: hd.passes & 4 != 0, register: hd.passes & 8 != 0),
                        byteCount: Int(hd.totalLength))
        }
    }

    /// Checks that this build can load the file: container, instruction set, checksum. Nothing is built.
    public static func validate(_ data: Data) throws(JustBytecodeError) {
        try justBCWithBytes(data) { (p: UnsafeRawBufferPointer) throws(JustBytecodeError) in _ = try JustBytecodeLoader.check(p) }
    }

    /// Compiles a classic script (or, `options.module`, an ES module) to a bytecode file. Any thread; uses no runtime of the caller's.
    public static func compile(source: String, options: CompileOptions = CompileOptions()) throws(JustBytecodeError) -> Data {
        let bytes = Array(source.utf8)
        // Two compiles whose dynamic atom ids differ by `pad` (BytecodeWrite.swift).
        let pad: UInt32 = 3
        let a = try Scratch(bytes, options, pad: 0)
        defer { a.close() }
        let b = try Scratch(bytes, options, pad: Int(pad))
        defer { b.close() }
        let builder = JustBCImageBuilder(heap: a.heap, pad: pad, includeSource: options.includeSource || options.module)
        try builder.add(a.code, b.code)
        if let m = a.module { try builder.addModule(m) }
        if let t = options.targetISA {
            let p = t.split(separator: ".").map { UInt16($0) }
            guard p.count == 2, let tMajor = p[0], let tMinor = p[1] else { throw .unsupported("target instruction set \"\(t)\" (want major.minor)") }
            let need = max(builder.isaMinor, builder.atomISAMinor)
            guard tMajor == justISAMajor, need <= tMinor else {
                let ops = builder.isaNewest.isEmpty ? "" : " (" + builder.isaNewest.joined(separator: ", ") + ")"
                throw .unsupported("the script needs instruction set \(justISAMajor).\(need)\(ops), the target is \(t)")
            }
        }
        let file = Data(bytes.withUnsafeBufferPointer { builder.finish(filename: options.filename, strict: options.strict, sourceBytes: $0) })
        if options.verify { try verify(file, bytes, options) }
        return file
    }

    /// One scratch heap with the script compiled on it.
    private final class Scratch {
        let runtime: JustRuntime
        let code: UnsafeMutablePointer<JustCode>
        let module: JustModuleCode?
        var heap: JustHeapPtr { runtime.heap }

        init(_ bytes: [UInt8], _ options: CompileOptions, pad: Int, compile: Bool = true) throws(JustBytecodeError) {
            var o = JustOptions()
            o.passes = options.passes
            runtime = JustBytecode.makeRuntime(o, pad: pad)
            if !compile {
                code = UnsafeMutablePointer(bitPattern: 8)!; module = nil
            } else if options.module {
                let m = try JustBytecode.compileModuleOn(runtime.heap, bytes, options)
                code = m.code; module = m
            } else {
                code = try JustBytecode.compileOn(runtime.heap, bytes, options); module = nil
            }
        }
        func close() { runtime.teardown() }
    }

    /// A runtime whose atom table starts its dynamic ids `pad` later (Runtime/Atoms.swift).
    private static func makeRuntime(_ o: JustOptions, pad: Int) -> JustRuntime {
        guard pad > 0 else { return JustRuntime(options: o) }
        let td = Thread.current.threadDictionary
        justAtomPadLock.lock(); justAtomPadArmed += 1; justAtomPadLock.unlock()
        td[justAtomPadKey] = pad
        defer {
            td.removeObject(forKey: justAtomPadKey)
            justAtomPadLock.lock(); justAtomPadArmed -= 1; justAtomPadLock.unlock()
        }
        return JustRuntime(options: o)
    }

    private static func compileOn(_ h: JustHeapPtr, _ bytes: [UInt8], _ options: CompileOptions) throws(JustBytecodeError) -> UnsafeMutablePointer<JustCode> {
        var d = JustDriverOptions(goal: .script, strict: options.strict, filename: options.filename)
        d.lazy = false
        d.registerSource = false
        do {
            return try JustDriver.compile(bytes, heap: h, options: d).code
        } catch let e as JustDriverError {
            if case .unsupported(let w) = e { throw .unsupported(w) }
            throw .syntax(message: e.description, line: e.line, column: e.column)
        } catch {
            throw .unsupported("\(error)")
        }
    }

    private static func compileModuleOn(_ h: JustHeapPtr, _ bytes: [UInt8], _ options: CompileOptions) throws(JustBytecodeError) -> JustModuleCode {
        var d = JustDriverOptions(goal: .module, filename: options.filename)
        d.registerSource = false
        do {
            return try JustDriver.compileModule(String(decoding: bytes, as: UTF8.self), heap: h, options: d)
        } catch let e as JustDriverError {
            if case .unsupported(let w) = e { throw .unsupported(w) }
            throw .syntax(message: e.description, line: e.line, column: e.column)
        } catch {
            throw .unsupported("\(error)")
        }
    }

    /// The file, loaded into a heap with yet another atom numbering, must be the code a direct compile makes there.
    private static func verify(_ file: Data, _ bytes: [UInt8], _ options: CompileOptions) throws(JustBytecodeError) {
        let c = try Scratch(bytes, options, pad: 5, compile: false)
        defer { c.close() }
        if options.module {
            let l: JustModuleCode
            do throws(JustBytecodeError) {
                l = try justBCWithBytes(file) { (p: UnsafeRawBufferPointer) throws(JustBytecodeError) in
                    try JustBytecodeLoader.loadModule(p, heap: c.heap, url: options.filename, register: false)
                }
            } catch { throw .verificationFailed(error.description) }
            let d = try compileModuleOn(c.heap, bytes, options)
            var seen = Set<UnsafeMutablePointer<JustCode>>()
            if let why = justBCModuleDifference(l, d) ?? justBCDifference(l.code, d.code, sameSource: true, path: "module", &seen) {
                throw .verificationFailed(why)
            }
            return
        }
        let loaded: UnsafeMutablePointer<JustCode>
        do throws(JustBytecodeError) {
            loaded = try justBCWithBytes(file) { (p: UnsafeRawBufferPointer) throws(JustBytecodeError) in
                try JustBytecodeLoader.load(p, heap: c.heap, register: false)
            }
        } catch { throw .verificationFailed(error.description) }
        let direct = try compileOn(c.heap, bytes, options)
        var seen = Set<UnsafeMutablePointer<JustCode>>()
        if let why = justBCDifference(loaded, direct, sameSource: options.includeSource, path: "script", &seen) {
            throw .verificationFailed(why)
        }
    }
}

nonisolated let justAtomPadLock = NSLock()

/// The first difference between a loaded module record and a directly compiled one on the same heap (the code apart).
nonisolated func justBCModuleDifference(_ a: JustModuleCode, _ b: JustModuleCode) -> String? {
    guard a.hasTopLevelAwait == b.hasTopLevelAwait else { return "module: top-level await" }
    guard a.requests == b.requests else { return "module: requests" }
    for i in a.requests.indices {
        let x = i < a.requestAttributes.count ? a.requestAttributes[i] : [], y = i < b.requestAttributes.count ? b.requestAttributes[i] : []
        guard x.count == y.count, zip(x, y).allSatisfy({ $0.key == $1.key && $0.value == $1.value }) else { return "module: attributes of request \(i)" }
    }
    guard a.cells.count == b.cells.count,
          zip(a.cells, b.cells).allSatisfy({ $0.name == $1.name && $0.kind == $1.kind && $0.child == $1.child }) else { return "module: cells" }
    guard a.imports.count == b.imports.count, zip(a.imports, b.imports).allSatisfy({
        $0.request == $1.request && $0.importName == $1.importName && $0.localName == $1.localName && $0.cell == $1.cell
    }) else { return "module: imports" }
    for (x, y, what) in [(a.localExports, b.localExports, "local"), (a.indirectExports, b.indirectExports, "indirect")] {
        guard x.count == y.count, zip(x, y).allSatisfy({
            $0.exportName == $1.exportName && $0.localName == $1.localName && $0.cell == $1.cell
                && $0.request == $1.request && $0.importName == $1.importName
        }) else { return "module: \(what) exports" }
    }
    return a.starExports == b.starExports ? nil : "module: star exports"
}

/// The first difference between a loaded function and a directly compiled one on the same heap (nil: identical).
nonisolated func justBCDifference(_ l: UnsafeMutablePointer<JustCode>, _ d: UnsafeMutablePointer<JustCode>, sameSource: Bool,
                                  path: String, _ seen: inout Set<UnsafeMutablePointer<JustCode>>) -> String? {
    if !seen.insert(l).inserted { return nil }
    let a = l.pointee, b = d.pointee
    func no(_ what: String) -> String { "\(path): \(what)" }
    guard a.opCount == b.opCount else { return no("word count \(a.opCount) / \(b.opCount)") }
    guard a.argCount == b.argCount, a.varCount == b.varCount, a.stackSize == b.stackSize, a.icCount == b.icCount,
          a.isStrict == b.isStrict, a.hasPrototype == b.hasPrototype, a.nameAtom == b.nameAtom else { return no("frame facts") }
    for i in 0..<Int(a.opCount) where a.ops[i] != b.ops[i] { return no("word \(i): \(a.ops[i]) / \(b.ops[i])") }
    for i in 0..<Int(a.icCount) {
        let x = a.ics[i], y = b.ics[i]
        guard x.shape == y.shape, x.holder == y.holder, x.holderShape == y.holderShape, x.newShape == y.newShape,
              x.slot == y.slot, x.polyCount == y.polyCount else { return no("inline cache \(i)") }
    }
    guard a.closureVarCount == b.closureVarCount else { return no("closure variable count") }
    for i in 0..<Int(a.closureVarCount) {
        let x = a.closureVars[i], y = b.closureVars[i]
        guard x.isLocal == y.isLocal, x.isArg == y.isArg, x.index == y.index else { return no("closure variable \(i)") }
    }
    let ia = a.info, ib = b.info
    guard ia.kind == ib.kind, ia.flags == ib.flags, ia.length == ib.length, ia.nameAtom == ib.nameAtom,
          ia.fileAtom == ib.fileAtom, ia.srcStart == ib.srcStart, ia.srcEnd == ib.srcEnd else { return no("function info") }
    guard ia.posCount == ib.posCount else { return no("position count") }
    for i in 0..<Int(ia.posCount) {
        let x = ia.positions.unsafelyUnwrapped[i], y = ib.positions.unsafelyUnwrapped[i]
        guard x.op == y.op, x.offset == y.offset else { return no("position \(i)") }
    }
    guard ia.constCount == ib.constCount else { return no("constant count") }
    for i in 0..<Int(ia.constCount) where ia.consts.unsafelyUnwrapped[i].bits != ib.consts.unsafelyUnwrapped[i].bits { return no("constant \(i)") }
    guard ia.templateSiteCount == ib.templateSiteCount else { return no("template site count") }
    for i in 0..<ia.templateSiteCount {
        let x = ia.templateSites.unsafelyUnwrapped[i], y = ib.templateSites.unsafelyUnwrapped[i]
        guard x.count == y.count else { return no("template site \(i)") }
        for j in 0..<x.count where x.elements[j].cooked != y.elements[j].cooked || x.elements[j].raw != y.elements[j].raw {
            return no("template site \(i), string \(j)")
        }
    }
    guard (ia.scriptBindings == nil) == (ib.scriptBindings == nil) else { return no("script declarations") }
    if let x = ia.scriptBindings?.pointee, let y = ib.scriptBindings?.pointee {
        guard x.functions == y.functions, x.vars == y.vars, x.lexicals.count == y.lexicals.count else { return no("script declarations") }
        for (p, q) in zip(x.lexicals, y.lexicals) where p.name != q.name || p.writable != q.writable { return no("script declarations") }
    }
    guard (ia.lazy == nil) == (ib.lazy == nil) else { return no("lazy record") }
    if sameSource {
        guard (ia.source == nil) == (ib.source == nil) else { return no("source") }
        if let x = ia.source?.pointee, let y = ib.source?.pointee {
            guard x.count == y.count, x.url == y.url, memcmp(x.bytes, y.bytes, x.count) == 0 else { return no("source text") }
        }
    }
    guard (a.eh == nil) == (b.eh == nil) else { return no("exception record") }
    if let x = a.eh?.pointee, let y = b.eh?.pointee {
        guard x.handlerCount == y.handlerCount, x.markCount == y.markCount else { return no("exception record") }
        for i in 0..<Int(x.handlerCount) {
            let p = x.handlers[i], q = y.handlers[i]
            guard p.start == q.start, p.end == q.end, p.target == q.target, p.depth == q.depth, p.kind == q.kind, p.slot == q.slot else { return no("try region \(i)") }
        }
        for i in 0..<Int(x.markCount) where x.marks[i].word != y.marks[i].word || x.marks[i].mask != y.marks[i].mask { return no("borrow mark \(i)") }
    }
    guard a.childCount == b.childCount else { return no("child count") }
    for i in 0..<Int(a.childCount) {
        guard let x = a.children[i], let y = b.children[i] else { return no("child \(i) missing") }
        if let why = justBCDifference(x, y, sameSource: sameSource, path: "\(path).\(i)", &seen) { return why }
    }
    return nil
}

// MARK: Running a file

nonisolated extension JustContext {

    /// Runs a bytecode file made by `JustBytecode.compile` as `eval(source:filename:)` runs its source: owned result,
    /// `.exception` means `takeException()` has the error. `filename` (nil: the name it was compiled under) names
    /// the script in stacks. Throws, before anything runs, when the file cannot be loaded by this build (a host
    /// that also ships the source can fall back to it).
    public func eval(bytecode: Data, filename: String? = nil) throws(JustBytecodeError) -> JustValue {
        try justBCWithBytes(bytecode) { (p: UnsafeRawBufferPointer) throws(JustBytecodeError) -> JustValue in
            try eval(bytecode: p, filename: filename)
        }
    }

    /// The same over borrowed bytes (a memory-mapped file); they are not kept after the call returns.
    ///
    /// A file this build cannot run because of its version (another instruction set, a recalled compiler, a
    /// format-2 file of an unreleased build) runs from the source text stored in it, compiled here, instead:
    /// `JustRuntime.bytecodeSourceFallbacks` counts those and `lastBytecodeFallback` says why. Without stored
    /// source (`--strip-source`) the error is thrown. Damaged files always throw.
    public func eval(bytecode p: UnsafeRawBufferPointer, filename: String? = nil) throws(JustBytecodeError) -> JustValue {
        do throws(JustBytecodeError) {
            return try eval(bytecode: p, filename: filename, mutedErrors: false)
        } catch {
            switch error {
            case .isaMismatch, .compilerRecalled, .unknownBuild:
                guard let text = try JustBytecodeLoader.sourceText(p) else { throw error }
                let hd = try JustBCHeader.read(p)
                var name = filename ?? ""
                if filename == nil { name = try JustBytecodeLoader.filename(p) }
                runtime.bytecodeSourceFallbacks += 1
                runtime.lastBytecodeFallback = error
                return eval(source: text, filename: name, kind: hd.flags & JustBCFlag.strict != 0 ? .strict : .global)
            default:
                throw error
            }
        }
    }

    func eval(bytecode p: UnsafeRawBufferPointer, filename: String?, mutedErrors: Bool) throws(JustBytecodeError) -> JustValue {
        live()
        let previous = h.pointee.realm
        if previous != realm { justEnterRealm(h, realm) }
        defer { if h.pointee.realm != previous { justEnterRealm(h, previous) } }
        runtime.depth += 1; defer { runtime.depth -= 1 }
        let code = try JustBytecodeLoader.load(p, heap: h, filename: filename)
        if mutedErrors { justSetClassicScriptMuted(code) }
        let v = justRun(h, code)
        if v.isException && h.pointee.unsupportedOp != -1 {
            return justThrow(h, .error, justExceptionText(h))
        }
        return v
    }
}

// MARK: just-cli

nonisolated extension JustEngine {
    /// `just <file.justbc>`: `run(source:filename:shell:loop:)` for a bytecode file (same heap setup, same output).
    public static func run(bytecode: Data, filename: String?, shell: Bool, loop: Bool) -> (result: String?, error: String?, stats: String) {
        var options = baseOptions
        if options.maxCallDepth == JustOptions().maxCallDepth { options.maxCallDepth = 1 << 16 }
        let h = withUnsafePointer(to: &options) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        let entry: UnsafeMutablePointer<JustCode>
        do throws(JustBytecodeError) {
            entry = try justBCWithBytes(bytecode) { (p: UnsafeRawBufferPointer) throws(JustBytecodeError) in
                try JustBytecodeLoader.load(p, heap: h, filename: filename)
            }
        } catch {
            // As eval(bytecode:): a file of another instruction set runs the source stored in it.
            switch error {
            case .isaMismatch, .compilerRecalled, .unknownBuild:
                if let text = try? justBCWithBytes(bytecode, { (p: UnsafeRawBufferPointer) throws(JustBytecodeError) in try JustBytecodeLoader.sourceText(p) }) ?? nil {
                    FileHandle.standardError.write(Data("just: \(error.description); running the source stored in the file\n".utf8))
                    let name = filename ?? (try? justBCWithBytes(bytecode, { (p: UnsafeRawBufferPointer) throws(JustBytecodeError) in try JustBytecodeLoader.filename(p) })) ?? "<bytecode>"
                    return run(source: text, filename: name, shell: shell, loop: loop)
                }
            default: break
            }
            return (nil, error.description, "")
        }
        justInstallMath(h)
        justInstallWebSurface(h, scope: options.globalScope, sink: consoleSink, features: options.effectiveWebFeatures)
        if shell { installShell(h) }
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return (nil, justExceptionText(h), "") }
        let text = justDisplay(v)
        justFree(h, v)
        let loopErr = loop ? runShellLoop(h) : nil
        return (text, loopErr, "live objects at exit \(h.pointee.liveObjects)")
    }
}
