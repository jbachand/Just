// Module.swift — CORE-22: module records, loading and linking (ECMA-262 16.2.1.5 Cyclic Module Records over PARSE-20's
// compiled `JustModuleCode`). Evaluation (incl. top-level await) is ModuleEvaluate.swift, namespace objects
// ModuleNamespace.swift, import() / import.meta ModuleDynamic.swift, the public API API/Loader.swift.
//
// Records are host-side (D71): a `JustModuleRecord` (Swift class) per module, owned by its realm's registry
// (`JustModuleRegistry`, on the realm's JustHostState) for the realm's lifetime — the module map is never pruned
// except by `JustContext.discardModules()` / teardown. A record owns (one count each): its environment cells
// (detached var refs, PARSE-20's `justNewModuleCell`; an import cell IS the exporter's cell, so bindings are live),
// the module function, its namespace object + the var ref holding it (for `import * as` re-exported by name), its
// import.meta object, its [[EvaluationError]], its [[TopLevelCapability]] promise and its handle (a `.module` class
// object whose word `a` is the record, unretained: the value a promise continuation carries).
//
// Loading is synchronous: the host loader (`JustModuleRegistry.loader`) returns source text or an error, so
// LoadRequestedModules completes (or fails) before it returns; the spec's promise-shaped steps are kept where they
// are observable (import(): the load promise is then-ed, so link + evaluate run one job later, as with a host that
// answers at once). Own cells (every kind but `.imported`) are made when the record is created, so an importer can
// share an exporter's cell before the exporter's InitializeEnvironment ran (cycles); hoisted functions and the
// module function are made by InitializeEnvironment.

import Foundation

nonisolated enum JustModuleStatus: UInt8 { case new = 0, unlinked, linking, linked, evaluating, evaluatingAsync, evaluated }

/// A thrown completion inside the module algorithms: `value` owned (`.exception` = an uncatchable termination,
/// left pending on the heap).
nonisolated struct JustModuleThrow: Error { let value: JustValue }

/// The pending exception as a thrown completion (a termination stays pending: `.exception`).
nonisolated func justModuleTakeThrow(_ h: JustHeapPtr) -> JustModuleThrow {
    JustModuleThrow(value: justTakeCatchableException(h) ?? .exception)
}
/// A fresh error object of `type` as a thrown completion.
nonisolated func justModuleError(_ h: JustHeapPtr, _ type: JustErrorType, _ text: String) -> JustModuleThrow {
    _ = justThrow(h, type, text)
    return justModuleTakeThrow(h)
}

/// What the host's loader answered (API/Loader.swift maps the public result onto this).
nonisolated enum JustModuleFetch {
    case source(url: String, text: String)
    case failure(type: JustErrorType, message: String)
}

nonisolated final class JustModuleRecord {
    let url: String
    let urlAtom: JustAtom
    let code: JustModuleCode
    unowned(unsafe) let registry: JustModuleRegistry
    var status = JustModuleStatus.new
    /// [[Environment]]: the module function's closure variables, by cell index (owned; imports filled at link).
    var cells: [UnsafeMutablePointer<JustVarRef>?]
    /// [[LoadedModules]] by request index.
    var loaded: [JustModuleRecord?]
    var fn: UnsafeMutablePointer<JustObject>? = nil
    var dfsIndex = -1, dfsAncestorIndex = -1
    var cycleRoot: JustModuleRecord? = nil
    /// [[AsyncEvaluationOrder]]: -1 unset, -2 done, else the order.
    var asyncOrder = -1
    var asyncParents: [JustModuleRecord] = []
    var pendingAsyncDeps = 0
    var evaluationError: JustValue? = nil
    var topLevelPromise: JustValue = .undefined
    var namespace: UnsafeMutablePointer<JustObject>? = nil
    var nsRef: UnsafeMutablePointer<JustVarRef>? = nil
    var meta: JustValue = .undefined
    /// A JSON module: no module function, its cell is filled at load.
    var synthetic = false
    let handle: UnsafeMutablePointer<JustObject>
    var hasTLA: Bool { code.hasTopLevelAwait }

    init(_ h: JustHeapPtr, registry: JustModuleRegistry, url: String, code: JustModuleCode) {
        self.url = url
        self.urlAtom = justAtom(h, url)
        self.code = code
        self.registry = registry
        cells = Array(repeating: nil, count: code.cells.count)
        loaded = Array(repeating: nil, count: code.requests.count)
        for (k, c) in code.cells.enumerated() {
            switch c.kind {
            case .imported: break
            case .undefined, .function: cells[k] = justNewModuleCell(h, .undefined)
            case .uninitialized, .namespace: cells[k] = justNewModuleCell(h, .uninitialized)
            }
        }
        handle = justNewObject(h, proto: nil, class: .module)
        handle.pointee.a = UInt64(UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque()))
    }

    /// The record a `.module` handle names (nil once the registry dropped it).
    static func of(_ handle: UnsafeMutablePointer<JustObject>) -> JustModuleRecord? {
        guard handle.pointee.a != 0, let p = UnsafeRawPointer(bitPattern: UInt(handle.pointee.a)) else { return nil }
        return Unmanaged<JustModuleRecord>.fromOpaque(p).takeUnretainedValue()
    }

    func specifier(_ h: JustHeapPtr, _ request: Int) -> String { justAtomToSwiftString(h, code.requests[request]) }

    /// Releases everything the record owns (registry discard / teardown).
    func release(_ h: JustHeapPtr) {
        handle.pointee.a = 0
        justFree(h, .obj(handle))
        if let f = fn { justFree(h, .obj(f)); fn = nil }
        for k in cells.indices { if let r = cells[k] { justReleaseVarRef(h, r); cells[k] = nil } }
        if let ns = namespace { justFree(h, .obj(ns)); namespace = nil }
        if let r = nsRef { justReleaseVarRef(h, r); nsRef = nil }
        justFree(h, meta); meta = .undefined
        if let e = evaluationError { justFree(h, e); evaluationError = nil }
        justFree(h, topLevelPromise); topLevelPromise = .undefined
        loaded = []; asyncParents = []; cycleRoot = nil
    }
}

/// The module map of one realm plus the host hooks (D106: lives on the realm's JustHostState).
nonisolated final class JustModuleRegistry {
    /// (specifier, referrer URL or nil for a script without one, `type` import attribute or nil) -> source or error.
    var loader: ((String, String?, String?) -> JustModuleFetch)?
    /// BRG-17: an asynchronous host (Host/ModuleLoader.swift) takes over import(): (specifier, referrer URL, `type`
    /// attribute, the import() promise (borrowed)). It settles the promise later (justContinueDynamicImport).
    var asyncImport: ((String, String?, String?, JustValue) -> Void)?
    /// Populates a module's import.meta object (borrowed) on first access; nil = `url` only.
    var metaHook: ((String, JustValue) -> Void)?
    /// The owning runtime's code cache and passes (set by the host-facing entry points; nil = always compile).
    var codeCache: (() -> (JustScriptCodeCache, JustPassSwitches)?)?
    var byURL: [String: JustModuleRecord] = [:]
    /// The record of each compiled module's JustSource (import.meta / import() find the running module by its code).
    var bySource: [UnsafeMutableRawPointer: JustModuleRecord] = [:]
    /// import() from scripts: (referrer URL, specifier) -> record, so the same pair loads once.
    var scriptRequests: [String: JustModuleRecord] = [:]
    var records: [JustModuleRecord] = []
    var asyncCounter = 0

    /// Frees every record's values (the module map is emptied).
    func discard(_ h: JustHeapPtr) {
        let all = records
        records = []; byURL = [:]; bySource = [:]; scriptRequests = [:]
        for r in all { r.release(h) }
    }

    // MARK: HostLoadImportedModule

    /// The record for `specifier` requested by `referrerURL` (a new one is compiled and registered). Throws the load
    /// or parse error (owned).
    func hostLoad(_ h: JustHeapPtr, specifier: String, referrerURL: String?, json: Bool = false) throws -> JustModuleRecord {
        guard let loader else {
            throw justModuleError(h, .error, "Could not load module '\(specifier)': no module loader is registered")
        }
        switch loader(specifier, referrerURL, json ? "json" : nil) {
        case .failure(let type, let message):
            throw justModuleError(h, type, message)
        case .source(let url, let text):
            return try record(h, url: url, text: text, json: json)
        }
    }

    /// The record of the module at `url` (one per URL and type): the registered one, else `text` compiled.
    func record(_ h: JustHeapPtr, url: String, text: String, json: Bool) throws -> JustModuleRecord {
        if let m = byURL[json ? url + "\u{0}json" : url] { return m }
        return json ? try compileJSON(h, url: url, source: text) : try compile(h, url: url, source: text)
    }

    /// A JSON module (ParseJSONModule, ES 16.2.1.7 via a Synthetic Module Record): one `default` export holding
    /// JSON.parse(source) (parse errors throw at load, as jsc's SyntaxError "JSON Parse error: ..."). It has no body:
    /// the module function is the empty module's.
    func compileJSON(_ h: JustHeapPtr, url: String, source: String) throws -> JustModuleRecord {
        let sv = justNewString(h, source)
        let v = justJSONParseUnits(h, justStringUnits(h, sv), raw: false, nil)
        justFree(h, sv)
        if v.isException { throw justModuleTakeThrow(h) }
        var code: JustModuleCode
        do { code = try JustDriver.compileModule("", heap: h, options: JustDriverOptions(goal: .module, filename: url)) }
        catch { justFree(h, v); throw justModuleError(h, .syntaxError, "\(error)") }
        code.cells = [JustModuleCell(name: justAtom(h, "*default*"), kind: .undefined)]
        code.localExports = [JustModuleExport(exportName: JA.default_, localName: justAtom(h, "*default*"), cell: 0)]
        let m = JustModuleRecord(h, registry: self, url: url, code: code)
        m.synthetic = true
        m.cells[0].unsafelyUnwrapped.pointee.value = v
        byURL[url + "\u{0}json"] = m
        records.append(m)
        return m
    }

    /// ParseModule: compile `source` as the module at `url` and register it (`register` false: kept out of the module
    /// map, as an inline module script is; it is still released with the registry).
    func compile(_ h: JustHeapPtr, url: String, source: String, register: Bool = true) throws -> JustModuleRecord {
        let code: JustModuleCode
        do {
            code = try justModuleCompileCached(h, codeCache?(), url: url, source: source)   // API/ScriptCodeCache.swift
        } catch let e as JustDriverError {
            throw justModuleError(h, e.errorType, e.message)
        } catch {
            throw justModuleError(h, .syntaxError, "\(error)")
        }
        let m = JustModuleRecord(h, registry: self, url: url, code: code)
        if register { byURL[url] = m }
        records.append(m)
        if let s = code.code.pointee.info.source { bySource[UnsafeMutableRawPointer(s)] = m }
        return m
    }

    // MARK: LoadRequestedModules (synchronous host)

    /// InnerModuleLoading over the graph of `root`; throws the first load error. On success every visited `new`
    /// module becomes `unlinked`.
    func loadRequested(_ h: JustHeapPtr, _ root: JustModuleRecord) throws {
        var visited: [JustModuleRecord] = []
        var seen = Set<ObjectIdentifier>()
        var work: [JustModuleRecord] = [root]
        while let m = work.popLast() {
            guard m.status == .new, seen.insert(ObjectIdentifier(m)).inserted else { continue }
            visited.append(m)
            var next: [JustModuleRecord] = []
            for i in m.code.requests.indices {
                if let l = m.loaded[i] { next.append(l); continue }
                let l = try hostLoad(h, specifier: m.specifier(h, i), referrerURL: m.url, json: try requestIsJSON(h, m, i))
                m.loaded[i] = l
                next.append(l)
            }
            work.append(contentsOf: next.reversed())         // source order
        }
        for v in visited where v.status == .new { v.status = .unlinked }
    }

    /// BRG-17: request `i`'s `with { … }` attributes (HTML HostLoadImportedModule): only `type`, and only "json"
    /// (true) or none (false). Texts are jsc's (`jsc -m`).
    func requestIsJSON(_ h: JustHeapPtr, _ m: JustModuleRecord, _ i: Int) throws -> Bool {
        guard i < m.code.requestAttributes.count else { return false }
        var json = false
        for (k, v) in m.code.requestAttributes[i] {
            let key = justAtomToSwiftString(h, k), value = justAtomToSwiftString(h, v)
            guard key == "type" else { throw justModuleError(h, .syntaxError, "Import attribute \"\(key)\" is not supported") }
            guard value == "json" else { throw justModuleError(h, .typeError, justJscImportTypeInvalidText(value)) }
            json = true
        }
        return json
    }

    // MARK: Link

    /// Link() (ES 16.2.1.5.1): throws the link error (owned); every module left `linking` returns to `unlinked`.
    func link(_ h: JustHeapPtr, _ m: JustModuleRecord) throws {
        var stack: [JustModuleRecord] = []
        do {
            _ = try innerLink(h, m, &stack, 0)
        } catch {
            for x in stack { x.status = .unlinked }
            throw error
        }
    }

    private func innerLink(_ h: JustHeapPtr, _ m: JustModuleRecord, _ stack: inout [JustModuleRecord], _ index0: Int) throws -> Int {
        switch m.status {
        case .linking, .linked, .evaluatingAsync, .evaluated: return index0
        default: break
        }
        precondition(m.status == .unlinked, "module link: not loaded")
        var index = index0
        m.status = .linking
        m.dfsIndex = index; m.dfsAncestorIndex = index
        index += 1
        stack.append(m)
        for i in m.code.requests.indices {
            let r = m.loaded[i].unsafelyUnwrapped
            index = try innerLink(h, r, &stack, index)
            if r.status == .linking { m.dfsAncestorIndex = min(m.dfsAncestorIndex, r.dfsAncestorIndex) }
        }
        try initializeEnvironment(h, m)
        if m.dfsAncestorIndex == m.dfsIndex {
            while true {
                let x = stack.removeLast()
                x.status = .linked
                if x === m { break }
            }
        }
        return index
    }

    // MARK: ResolveExport / GetExportedNames

    enum Resolution {
        case binding(JustModuleRecord, Int)        // the module and its cell index
        case namespace(JustModuleRecord)           // `export * as ns` / NAMESPACE
        case notFound(starDefault: Bool)           // starDefault: "default" not found where star exports cannot help
        case ambiguous
    }

    /// ResolveExport (ES 16.2.1.6.3) with its resolveSet.
    func resolveExport(_ m: JustModuleRecord, _ name: JustAtom) -> Resolution {
        var set: [(ObjectIdentifier, JustAtom)] = []
        return resolve(m, name, &set)
    }

    private func resolve(_ m: JustModuleRecord, _ name: JustAtom, _ set: inout [(ObjectIdentifier, JustAtom)]) -> Resolution {
        let id = ObjectIdentifier(m)
        if set.contains(where: { $0.0 == id && $0.1 == name }) { return .notFound(starDefault: false) }   // circular
        set.append((id, name))
        for e in m.code.localExports where e.exportName == name { return .binding(m, Int(e.cell)) }
        for e in m.code.indirectExports where e.exportName == name {
            let target = m.loaded[Int(e.request)].unsafelyUnwrapped
            if e.importName == 0 { return .namespace(target) }
            return resolve(target, e.importName, &set)
        }
        if name == JA.default_ { return .notFound(starDefault: true) }
        var star: Resolution? = nil
        for r in m.code.starExports {
            let target = m.loaded[Int(r)].unsafelyUnwrapped
            let res = resolve(target, name, &set)
            switch res {
            case .ambiguous: return .ambiguous
            case .notFound: continue
            case .binding(let tm, let tc):
                guard let s = star else { star = res; continue }
                guard case .binding(let sm, let sc) = s, sm === tm, sc == tc else { return .ambiguous }
            case .namespace(let tm):
                guard let s = star else { star = res; continue }
                guard case .namespace(let sm) = s, sm === tm else { return .ambiguous }
            }
        }
        return star ?? .notFound(starDefault: false)
    }

    /// GetExportedNames (ES 16.2.1.6.2).
    func exportedNames(_ m: JustModuleRecord) -> [JustAtom] {
        var starSet = Set<ObjectIdentifier>()
        var out: [JustAtom] = []
        var seenNames = Set<JustAtom>()
        func walk(_ m: JustModuleRecord, top: Bool) {
            guard starSet.insert(ObjectIdentifier(m)).inserted else { return }
            var local: [JustAtom] = []
            for e in m.code.localExports { local.append(e.exportName) }
            for e in m.code.indirectExports { local.append(e.exportName) }
            for n in local where top || n != JA.default_ {
                if seenNames.insert(n).inserted { out.append(n) }
            }
            for r in m.code.starExports { walk(m.loaded[Int(r)].unsafelyUnwrapped, top: false) }
        }
        walk(m, top: true)
        return out
    }

    // MARK: InitializeEnvironment

    private func resolutionText(_ h: JustHeapPtr, _ name: JustAtom, _ r: Resolution, indirect: Bool) -> String {
        let n = justAtomToSwiftString(h, name)
        switch r {
        case .ambiguous: return justJscModuleResolveText(n, indirect: indirect, 1)
        case .notFound(let sd): return justJscModuleResolveText(n, indirect: indirect, sd ? 2 : 0)
        default: return ""
        }
    }

    /// The var ref an import of `r` shares (+0: the caller adds its count).
    private func refFor(_ h: JustHeapPtr, _ r: Resolution) -> UnsafeMutablePointer<JustVarRef>? {
        switch r {
        case .binding(let x, let k): return x.cells[k]
        case .namespace(let x): return namespaceRef(h, x)
        default: return nil
        }
    }

    /// InitializeEnvironment (ES 16.2.1.6.4): indirect exports resolve, imports bind to the exporters' cells, the
    /// module function and the hoisted functions are made. Re-runnable after a failed link.
    private func initializeEnvironment(_ h: JustHeapPtr, _ m: JustModuleRecord) throws {
        for e in m.code.indirectExports {
            let r = resolveExport(m, e.exportName)
            switch r {
            case .binding, .namespace: continue
            default: throw justModuleError(h, .syntaxError, resolutionText(h, e.exportName, r, indirect: true))
            }
        }
        for imp in m.code.imports {
            let target = m.loaded[Int(imp.request)].unsafelyUnwrapped
            let cell = Int(imp.cell)
            if imp.importName == 0 {
                let ns = namespace(h, target)
                let ref = m.cells[cell].unsafelyUnwrapped
                justFree(h, ref.pointee.value)
                ref.pointee.value = justDupped(.obj(ns))
                continue
            }
            let r = resolveExport(target, imp.importName)
            guard let ref = refFor(h, r) else {
                throw justModuleError(h, .syntaxError, resolutionText(h, imp.importName, r, indirect: false))
            }
            ref.pointee.rc &+= 1
            if let old = m.cells[cell] { justReleaseVarRef(h, old) }
            m.cells[cell] = ref
        }
        if m.synthetic { return }
        if let f = m.fn { justFree(h, .obj(f)); m.fn = nil }
        let saved = h.pointee.realm
        let fn = justNewModuleFunction(h, m.code.code, m.cells.map { $0.unsafelyUnwrapped })
        m.fn = fn
        for (k, c) in m.code.cells.enumerated() where c.kind == .function {
            let f = justNewModuleHoistedFunction(h, fn, c.child)
            let ref = m.cells[k].unsafelyUnwrapped
            justFree(h, ref.pointee.value)
            ref.pointee.value = .obj(f)
        }
        if h.pointee.realm != saved { justEnterRealm(h, saved) }
    }

    // MARK: Namespaces

    /// GetModuleNamespace (ES 16.2.1.10): made once per module (ModuleNamespace.swift). Borrowed.
    func namespace(_ h: JustHeapPtr, _ m: JustModuleRecord) -> UnsafeMutablePointer<JustObject> {
        if let ns = m.namespace { return ns }
        let ns = justNewModuleNamespaceObject(h, m)
        m.namespace = ns
        let ref = namespaceRef(h, m)
        if ref.pointee.value.isUninitialized { ref.pointee.value = justDupped(.obj(ns)) }
        var entries: [(String, JustAtom, UnsafeMutablePointer<JustVarRef>)] = []
        for name in exportedNames(m) {
            let r = resolveExport(m, name)
            guard let ref = refFor(h, r) else { continue }       // ambiguous / unresolvable names are left out
            entries.append((justAtomToSwiftString(h, name), name, ref))
        }
        entries.sort { Array($0.0.utf16).lexicographicallyPrecedes(Array($1.0.utf16)) }
        justModuleNamespaceSetEntries(h, ns, entries.map { ($0.1, $0.2) })
        return ns
    }

    /// The var ref holding `m`'s namespace object (made on first need; filled when the namespace exists).
    func namespaceRef(_ h: JustHeapPtr, _ m: JustModuleRecord) -> UnsafeMutablePointer<JustVarRef> {
        if let r = m.nsRef { return r }
        let r = justNewModuleCell(h, .uninitialized)
        m.nsRef = r
        _ = namespace(h, m)
        return r
    }
}

/// The module registry of `realm` (made on first use).
nonisolated func justModuleRegistry(_ realm: JustRealmPtr) -> JustModuleRegistry {
    let s = justHostState(realm)
    if let r = s.modules { return r }
    let r = JustModuleRegistry()
    s.modules = r
    return r
}

/// The module whose code is running in `code` (nil: script code).
nonisolated func justModuleOfCode(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>) -> JustModuleRecord? {
    guard let src = code.pointee.info.source, let st = h.pointee.realm.pointee.host else { return nil }
    let s = Unmanaged<JustHostState>.fromOpaque(st).takeUnretainedValue()
    return s.modules?.bySource[UnsafeMutableRawPointer(src)]
}

/// `.module` handles carry no payload of their own (the record is owned by the registry).
nonisolated func justInitModuleClasses(_ t: UnsafeMutablePointer<JustClassInfo>) {
    justInitModuleNamespaceClass(t)
}
