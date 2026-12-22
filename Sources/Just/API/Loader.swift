// Loader.swift — CORE-22: the host side of ES modules on JustContext (records and algorithms: Runtime/Module*.swift).
//
//   ctx.setModuleLoader { specifier, referrer in .source(url: ..., text: ...) }   // HostLoadImportedModule
//   ctx.setImportMetaHook { url, meta in ctx.set(meta, "url", ctx.string(url)) } // HostGetImportMetaProperties
//   let p = ctx.evaluateModule(source: text, url: "file:///main.mjs")            // promise (owned)
//   ctx.drainMicrotasks(); ctx.promiseStatus(p)                                   // .fulfilled / .rejected(reason)
//
// The loader is synchronous: it answers with the module's text (and its resolved URL, the module map key: one record
// per URL) or an error, which rejects the import / evaluation that asked. Referrer = the importing module's URL, or
// the script's filename for import() in a script (nil when it has none). The module map lives as long as the realm,
// or until `discardModules()`.

import Foundation

/// What a module loader answers.
nonisolated public enum JustModuleLoadResult {
    /// The module's source text and its resolved URL (the module map key; import.meta.url).
    case source(url: String, text: String)
    /// The request fails with a `TypeError` (jsc's kind for a failed fetch) carrying `message`.
    case failure(message: String)
    /// The request fails with a SyntaxError / RangeError / ... as the host chooses.
    case error(kind: JustModuleErrorKind, message: String)
}

nonisolated public enum JustModuleErrorKind { case error, typeError, syntaxError, rangeError, referenceError }

nonisolated public enum JustPromiseStatus { case pending, fulfilled, rejected, notAPromise }

nonisolated extension JustContext {

    /// Sets the host's module loader (nil removes it: every later load fails).
    public func setModuleLoader(_ loader: ((_ specifier: String, _ referrer: String?) -> JustModuleLoadResult)?) {
        live()
        let reg = moduleLoaderRegistry
        guard let loader else { reg.loader = nil; return }
        reg.loader = { spec, ref, _ in
            switch loader(spec, ref) {
            case .source(let url, let text): return .source(url: url, text: text)
            case .failure(let m): return .failure(type: .typeError, message: m)
            case .error(let k, let m):
                let t: JustErrorType
                switch k {
                case .error: t = .error
                case .typeError: t = .typeError
                case .syntaxError: t = .syntaxError
                case .rangeError: t = .rangeError
                case .referenceError: t = .referenceError
                }
                return .failure(type: t, message: m)
            }
        }
    }

    /// Fills a module's import.meta object (borrowed, null prototype) the first time the module reads it. Without a
    /// hook import.meta has one property, `url`.
    public func setImportMetaHook(_ hook: ((_ url: String, _ meta: JustValue) -> Void)?) {
        live()
        justModuleRegistry(realm).metaHook = hook
    }

    /// Parses `source` as the module at `url` (a URL already in the module map reuses that record), loads its graph
    /// through the loader, links and evaluates it. Returns the evaluation promise (owned): fulfilled with undefined,
    /// or rejected with the parse / load / link / evaluation error. `.exception` only for an uncatchable termination.
    public func evaluateModule(source: String, url: String) -> JustValue {
        withRealm {
            runtime.depth += 1; defer { runtime.depth -= 1 }
            let reg = moduleLoaderRegistry
            do {
                let m = try reg.byURL[url] ?? reg.compile(h, url: url, source: source)
                try reg.loadRequested(h, m)
                try reg.link(h, m)
                let p = reg.evaluate(h, m)
                return p.isException ? .exception : justDupped(p)
            } catch let e as JustModuleThrow {
                if e.value.isException { return .exception }
                let p = justNewPromiseValue(h)
                justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e.value)
                return p
            } catch {
                return justThrow(h, .error, "\(error)")
            }
        }
    }

    /// The namespace object of the module at `url` (owned), nil when no linked module has that URL.
    public func moduleNamespace(url: String) -> JustValue? {
        withRealm {
            guard let m = justModuleRegistry(realm).byURL[url], m.status.rawValue >= JustModuleStatus.linked.rawValue else { return nil }
            return justDupped(.obj(m.registry.namespace(h, m)))
        }
    }

    /// Empties the module map (every record's bindings, namespaces and promises are released; objects still
    /// reachable from JS stay alive, a later import loads the module again).
    public func discardModules() {
        live()
        guard let s = justHostStateIfAny(realm), let reg = s.modules else { return }
        reg.discard(h)
    }

    /// The state of a promise (`notAPromise` for anything else).
    public func promiseStatus(_ p: JustValue) -> JustPromiseStatus {
        guard justIsPromise(p) else { return .notAPromise }
        switch justPromiseRecord(p.objPtr).pointee.state {
        case JustPromiseState.fulfilled: return .fulfilled
        case JustPromiseState.rejected: return .rejected
        default: return .pending
        }
    }

    /// A settled promise's value or reason (owned); nil while pending or for a non-promise.
    public func promiseResult(_ p: JustValue) -> JustValue? {
        guard justIsPromise(p) else { return nil }
        let r = justPromiseRecord(p.objPtr)
        if r.pointee.state == JustPromiseState.pending { return nil }
        return justDupped(r.pointee.result)
    }
}
