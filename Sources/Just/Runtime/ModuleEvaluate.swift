// ModuleEvaluate.swift — CORE-22: Evaluate() for Cyclic Module Records (ECMA-262 16.2.1.5.3) with top-level await:
// InnerModuleEvaluation (DFS indices, [[CycleRoot]], [[EvaluationError]] kept and rethrown on every later
// evaluation), ExecuteAsyncModule, GatherAvailableAncestors, AsyncModuleExecutionFulfilled / Rejected, ordered by
// [[AsyncEvaluationOrder]] (the registry's counter; -2 = done).
//
// ExecuteModule = call the module function (this undefined). A module with top-level await was compiled as an async
// function: the call returns its evaluation promise, and a native reaction (`justModuleAsyncCont`, contData = the
// record's handle) runs the fulfilled / rejected steps — the same one-job latency as the spec's capability + then.
//
// Divergences of jsc this follows the spec over (jsc-captured in ModuleCases with notes): jsc does not keep
// [[EvaluationError]] (a re-import of a module that threw resolves); jsc resolves import() without looking up `then`
// on the namespace.

import Foundation

nonisolated extension JustModuleRegistry {

    /// Evaluate() (ES 16.2.1.5.3): the module's [[TopLevelCapability]] promise (borrowed from the record; the
    /// caller dups it to keep it). A termination leaves `.exception` pending and returns `.exception`.
    func evaluate(_ h: JustHeapPtr, _ m0: JustModuleRecord) -> JustValue {
        var m = m0
        if m.status == .evaluatingAsync || m.status == .evaluated, let root = m.cycleRoot { m = root }
        if !m.topLevelPromise.isUndefined { return m.topLevelPromise }
        var stack: [JustModuleRecord] = []
        let p = justNewPromiseValue(h)
        m.topLevelPromise = p
        do {
            _ = try innerEvaluate(h, m, &stack, 0)
            if m.asyncOrder < 0 || m.asyncOrder == -2 {
                justPromiseResolveWith(h, p.objPtr, .undefined)
            }
        } catch let e as JustModuleThrow {
            if e.value.isException { return .exception }        // termination: stays pending
            for x in stack {
                x.status = .evaluated
                if let old = x.evaluationError { justFree(h, old) }
                x.evaluationError = justDupped(e.value)
            }
            justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e.value)
        } catch { precondition(false, "module evaluate") }
        return m.topLevelPromise
    }

    /// InnerModuleEvaluation (ES 16.2.1.5.3.1).
    private func innerEvaluate(_ h: JustHeapPtr, _ m: JustModuleRecord, _ stack: inout [JustModuleRecord], _ index0: Int) throws -> Int {
        if m.status == .evaluatingAsync || m.status == .evaluated {
            if let e = m.evaluationError { throw JustModuleThrow(value: justDupped(e)) }
            return index0
        }
        if m.status == .evaluating { return index0 }
        precondition(m.status == .linked, "module evaluate: not linked")
        var index = index0
        m.status = .evaluating
        m.dfsIndex = index; m.dfsAncestorIndex = index
        m.pendingAsyncDeps = 0
        index += 1
        stack.append(m)
        for i in m.code.requests.indices {
            var r = m.loaded[i].unsafelyUnwrapped
            index = try innerEvaluate(h, r, &stack, index)
            if r.status == .evaluating {
                m.dfsAncestorIndex = min(m.dfsAncestorIndex, r.dfsAncestorIndex)
            } else {
                r = r.cycleRoot.unsafelyUnwrapped
                if let e = r.evaluationError { throw JustModuleThrow(value: justDupped(e)) }
            }
            if r.asyncOrder >= 0 {
                m.pendingAsyncDeps += 1
                r.asyncParents.append(m)
            }
        }
        if m.pendingAsyncDeps > 0 || m.hasTLA {
            m.asyncOrder = asyncCounter
            asyncCounter += 1
            if m.pendingAsyncDeps == 0 { try executeAsync(h, m) }
        } else {
            try executeSync(h, m)
        }
        if m.dfsAncestorIndex == m.dfsIndex {
            while true {
                let x = stack.removeLast()
                x.status = x.asyncOrder >= 0 ? .evaluatingAsync : .evaluated
                x.cycleRoot = m
                if x === m { break }
            }
        }
        return index
    }

    /// ExecuteModule() of a module without top-level await.
    private func executeSync(_ h: JustHeapPtr, _ m: JustModuleRecord) throws {
        if m.synthetic { return }
        let v = justCall0(h, .obj(m.fn.unsafelyUnwrapped), .undefined)
        if v.isException { throw justModuleTakeThrow(h) }
        justFree(h, v)
    }

    /// ExecuteAsyncModule (ES 16.2.1.5.3.2): run the async module function; its promise settles the module.
    private func executeAsync(_ h: JustHeapPtr, _ m: JustModuleRecord) throws {
        let v = justCall0(h, .obj(m.fn.unsafelyUnwrapped), .undefined)
        if v.isException { throw justModuleTakeThrow(h) }          // only a termination: the body rejects otherwise
        if justIsPromise(v) {
            justPerformPromiseThen(h, v.objPtr, .undefined, .undefined, result: .undefined, cont: justModuleAsyncCont,
                                   contData: .obj(m.handle))
        }
        justFree(h, v)
    }

    /// GatherAvailableAncestors (ES 16.2.1.5.3.3).
    private func gatherAncestors(_ m: JustModuleRecord, _ list: inout [JustModuleRecord]) {
        for p in m.asyncParents {
            guard !list.contains(where: { $0 === p }), p.cycleRoot?.evaluationError == nil else { continue }
            p.pendingAsyncDeps -= 1
            if p.pendingAsyncDeps == 0 {
                list.append(p)
                if !p.hasTLA { gatherAncestors(p, &list) }
            }
        }
    }

    /// AsyncModuleExecutionFulfilled (ES 16.2.1.5.3.4).
    func asyncFulfilled(_ h: JustHeapPtr, _ m: JustModuleRecord) {
        if m.status == .evaluated { return }                      // already rejected through another path
        m.asyncOrder = -2
        m.status = .evaluated
        if !m.topLevelPromise.isUndefined { justPromiseResolveWith(h, m.topLevelPromise.objPtr, .undefined) }
        var list: [JustModuleRecord] = []
        gatherAncestors(m, &list)
        list.sort { $0.asyncOrder < $1.asyncOrder }
        for x in list {
            if x.status == .evaluated { continue }
            if x.hasTLA {
                do { try executeAsync(h, x) } catch let e as JustModuleThrow {
                    if e.value.isException { return }
                    asyncRejected(h, x, e.value); justFree(h, e.value)
                } catch {}
                continue
            }
            do {
                try executeSync(h, x)
                x.asyncOrder = -2
                x.status = .evaluated
                if !x.topLevelPromise.isUndefined { justPromiseResolveWith(h, x.topLevelPromise.objPtr, .undefined) }
            } catch let e as JustModuleThrow {
                if e.value.isException { return }
                asyncRejected(h, x, e.value); justFree(h, e.value)
            } catch {}
        }
    }

    /// AsyncModuleExecutionRejected (ES 16.2.1.5.3.5). `error` borrowed.
    func asyncRejected(_ h: JustHeapPtr, _ m: JustModuleRecord, _ error: JustValue) {
        if m.status == .evaluated { return }
        m.evaluationError = justDupped(error)
        m.status = .evaluated
        m.asyncOrder = -2
        for p in m.asyncParents { asyncRejected(h, p, error) }
        if !m.topLevelPromise.isUndefined {
            justPromiseSettleAndTrigger(h, m.topLevelPromise.objPtr, rejected: true, value: justDupped(error))
        }
    }
}

/// The settlement of an async module's evaluation promise (contData = the record's handle).
nonisolated let justModuleAsyncCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    guard let m = JustModuleRecord.of(JustValue(bits: data).objPtr) else { return }
    if rejected { m.registry.asyncRejected(h, m, JustValue(bits: value)) } else { m.registry.asyncFulfilled(h, m) }
}
