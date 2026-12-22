// ModuleDynamic.swift — CORE-22: the `moduleOp` op (import.meta, import(), assignment to an import binding; reached
// through VM/Ops16.swift's cold arm), EvaluateImportCall + ContinueDynamicImport (ES 13.3.10, 16.2.1.11), import
// attributes (`type: "json"` = a JSON module, ES 16.2.1.7 / jsc), and import.meta (ES 13.3.12, host-populated).
//
// The running module is found from the executing code's JustSource (`justModuleOfCode`): every function compiled
// with a module shares its source. Code that is not a module (scripts, eval, Function) imports with the script's
// URL (`JustSource.url`, from the filename) as the referrer; requests from scripts are cached per (URL, specifier).
//
// import() timing (spec, with a host that answers at once): the specifier and options are converted first (a throw
// rejects the promise); the load happens inside the call (a load or parse error rejects at once); the graph's load
// promise is then-ed, so linking and evaluation run one job later; the namespace resolves the promise one job after
// the evaluation promise settles (a `then` export is honoured, as the spec says; jsc skips it).

import Foundation

nonisolated enum JustModuleSub {
    // Carried by `classOp` (subs >= 100 go to justModuleOp): a case added to justLoop's cold-arm list for a new op
    // moved the register allocation of the hot arms (+8.9% propgetset, +2% calls/allocobjs), so no new op word.
    static let meta: Int32 = 100          // push the running module's import.meta object
    static let dynamicImport: Int32 = 101 // [specifier options] -> [promise]
    static let assignImport: Int32 = 102  // a = cell; pop v: TypeError (an import binding is immutable)
}

/// The `moduleOp sub a b` step (Ops16 contract: (sp, 0) = throw with the operands left in place; else the advance).
nonisolated func justModuleOp(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                              _ sp0: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    var sp = sp0
    let code = fp.pointee.code
    switch ip[1] {
    case JustModuleSub.meta:
        guard let m = justModuleOfCode(h, code) else {
            _ = justThrow(h, .syntaxError, "import.meta is only valid inside modules")   // unreachable: a parse error
            return (sp, 0)
        }
        sp.pointee = justDupped(justModuleMeta(h, m)); sp += 1
        return (sp, 4)
    case JustModuleSub.dynamicImport:
        let spec = (sp - 2).pointee, opts = (sp - 1).pointee
        let p = justDynamicImport(h, code, spec, opts)
        if p.isException { return (sp, 0) }
        justFreeOperand(h, fp, ip, sp - 1); justFreeOperand(h, fp, ip, sp - 2)
        sp -= 2
        sp.pointee = p; sp += 1
        return (sp, 4)
    default:                                                       // assignImport
        _ = justThrow(h, .typeError, .readOnlyProperty)
        return (sp, 0)
    }
}

// MARK: import.meta

/// The module's import.meta object (borrowed): made on first use, null prototype, filled by the host hook
/// (default: `url`).
nonisolated func justModuleMeta(_ h: JustHeapPtr, _ m: JustModuleRecord) -> JustValue {
    if m.meta.isObj { return m.meta }
    let o = justNewObjectValue(h, proto: nil)
    m.meta = o
    if let hook = m.registry.metaHook {
        hook(m.url, o)
    } else {
        _ = justDefineValue(h, o.objPtr, justAtom(h, "url"), justNewString(h, m.url), flags: JP.cwe)
    }
    return m.meta
}

// MARK: import()

/// EvaluateImportCall: a new promise (owned) settled by the load / link / evaluation of `spec` requested by the
/// code `code`. Only a termination returns `.exception`.
nonisolated func justDynamicImport(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>, _ spec: JustValue,
                                   _ options: JustValue) -> JustValue {
    let p = justNewPromiseValue(h)
    func reject(_ e: JustModuleThrow) -> JustValue {
        if e.value.isException { justFree(h, p); return .exception }
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e.value)
        return p
    }
    func rejectPending() -> JustValue { reject(justModuleTakeThrow(h)) }
    let sv = justToString(h, spec)
    if sv.isException { return rejectPending() }
    let specifier = justToSwiftString(h, sv) ?? ""
    justFree(h, sv)
    var json = false
    if !options.isUndefined {
        guard options.isObj else { _ = justThrow(h, .typeError, .importOptionsNotObject); return rejectPending() }
        let with = justGet(h, options.objPtr, justAtom(h, "with"))
        if with.isException { return rejectPending() }
        defer { justFree(h, with) }
        if !with.isUndefined {
            guard with.isObj else { _ = justThrow(h, .typeError, .importWithNotObject); return rejectPending() }
            var keys = JustValueList(ptr: nil, count: 0, cap: 0)
            defer { justListFree(h, &keys) }
            if !justOwnKeys(h, with.objPtr, [.strings, .enumerableOnly], &keys) { return rejectPending() }
            var attrs: [(String, String)] = []
            for k in 0..<keys.count {
                let key = keys.ptr.unsafelyUnwrapped[k]
                let v = justGet(h, with.objPtr, justToPropertyKey(h, key))
                if v.isException { return rejectPending() }
                defer { justFree(h, v) }
                guard v.isString else { _ = justThrow(h, .typeError, .importWithNonString); return rejectPending() }
                attrs.append((justToSwiftString(h, key) ?? "", justToSwiftString(h, v) ?? ""))
            }
            for (key, value) in attrs {
                guard key == "type" else {
                    _ = justThrow(h, .typeError, justJscImportUnsupportedAttributeText(key)); return rejectPending()
                }
                guard value == "json" else {
                    _ = justThrow(h, .typeError, justJscImportTypeInvalidText(value)); return rejectPending()
                }
                json = true
            }
        }
    }
    let reg = justModuleRegistry(h.pointee.realm)
    let referrer = justModuleOfCode(h, code)
    let m: JustModuleRecord
    do {
        let sa = justAtom(h, specifier)
        if let r = referrer, !json,
           let i = r.code.requests.indices.first(where: { r.code.requests[$0] == sa && (r.code.requestAttributes.count <= $0 || r.code.requestAttributes[$0].isEmpty) }),
           let l = r.loaded[i] {
            m = l                                                  // the same (referrer, specifier) as a static import
        } else {
            let refURL = referrer?.url ?? code.pointee.info.source.flatMap { s in
                s.pointee.url == JA.null ? nil : justAtomToSwiftString(h, s.pointee.url) }
            if let hook = reg.asyncImport {                        // BRG-17: the HTML loader fetches asynchronously
                hook(specifier, refURL, json ? "json" : nil, p)
                return p
            }
            let key = (refURL ?? "") + "\u{0}" + specifier + (json ? "\u{0}json" : "")
            if let c = reg.scriptRequests[key] { m = c } else {
                m = try reg.hostLoad(h, specifier: specifier, referrerURL: refURL, json: json)
                reg.scriptRequests[key] = m
            }
        }
    } catch let e as JustModuleThrow {
        return reject(e)
    } catch { return p }
    justContinueDynamicImport(h, p, m)
    return p
}

/// ContinueDynamicImport (ES 16.2.1.11) with a loaded record: LoadRequestedModules, then (one job later) link,
/// evaluate, and resolve `p` (borrowed) with the namespace.
nonisolated func justContinueDynamicImport(_ h: JustHeapPtr, _ p: JustValue, _ m: JustModuleRecord) {
    let lp = justNewPromiseValue(h)
    do {
        try m.registry.loadRequested(h, m)
        justPromiseSettleAndTrigger(h, lp.objPtr, rejected: false, value: .undefined)
    } catch let e as JustModuleThrow {
        if e.value.isException { justFree(h, lp); return }
        justPromiseSettleAndTrigger(h, lp.objPtr, rejected: true, value: e.value)
    } catch {}
    let data = justNative2(h, justModuleHolderFn, length: 0, justDupped(p), justDupped(.obj(m.handle)))
    justPerformPromiseThen(h, lp.objPtr, .undefined, .undefined, result: .undefined, cont: justDynamicLoadedCont, contData: data)
    justFree(h, data)
    justFree(h, lp)
}

/// A never-called native whose two data slots carry (promise, module handle) through a promise reaction.
nonisolated let justModuleHolderFn: JustNativeFn = { _, _, _, _, _ in JustValue.undefined.bits }

/// Load promise settled: link and evaluate (rejections settle the import() promise).
nonisolated let justDynamicLoadedCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let holder = JustValue(bits: data).objPtr
    let p = justDataSlot(holder, 0).pointee
    guard let m = JustModuleRecord.of(justDataSlot(holder, 1).pointee.objPtr) else { return }
    if rejected {
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justDupped(JustValue(bits: value)))
        return
    }
    do { try m.registry.link(h, m) } catch let e as JustModuleThrow {
        if !e.value.isException { justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e.value) }
        return
    } catch { return }
    let ep = m.registry.evaluate(h, m)
    if ep.isException { return }
    justPerformPromiseThen(h, ep.objPtr, .undefined, .undefined, result: .undefined, cont: justDynamicEvaluatedCont,
                           contData: JustValue(bits: data))
}

/// Evaluation promise settled: resolve with the namespace (Get "then" included) or reject.
nonisolated let justDynamicEvaluatedCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let holder = JustValue(bits: data).objPtr
    let p = justDataSlot(holder, 0).pointee
    guard let m = JustModuleRecord.of(justDataSlot(holder, 1).pointee.objPtr) else { return }
    if rejected {
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justDupped(JustValue(bits: value)))
        return
    }
    let ns = m.registry.namespace(h, m)
    justPromiseResolveWith(h, p.objPtr, .obj(ns))
}
