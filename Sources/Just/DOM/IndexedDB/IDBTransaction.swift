// DOM/IndexedDB/IDBTransaction.swift — BRG-15: requests, connections, transactions and the connection queue
// (IDB 3.0 §2.3 connections, §2.7.1 transaction lifecycle / scheduling / commit / abort, §5.1 open, §5.3 delete).
//
// Scheduling (Just's model of the IDB event-loop rules):
//   * Each request runs in its OWN host task (kind `justIDBTaskKind`) when its transaction is started: the record
//     operation runs against the model, then `success` / `error` fires at the request with the transaction active.
//   * "Deactivate at the end of the task": a transaction made active (created, or around a request's event) becomes
//     inactive at the end of the current microtask checkpoint: ONE host job per runtime re-queues itself until the
//     microtask ring is otherwise empty, then deactivates every listed transaction. So promise continuations queued by
//     a success handler still see the transaction active (the `idb` library's await pattern works), a setTimeout
//     callback does not.
//   * Auto-commit: an inactive started transaction with no pending request commits (one task), fires `complete`.
//   * Start rule: a transaction starts when no earlier unfinished transaction with an overlapping scope exists where
//     either is not read-only (versionchange covers every store).
//   * A request whose `error` event is not canceled (or whose listener threw) aborts its transaction; abort rolls the
//     model back (scope snapshot; versionchange: the whole database incl. version), fails the remaining requests
//     with AbortError and fires their `error`, then `abort` (bubbles to the database).
// Event path: IDBRequest -> IDBTransaction -> IDBDatabase (`JustEventTargetImpl.eventParent`); `error` bubbles.
// Lifetime: a pending request, an unfinished transaction and a pending open / delete request are rooted; a connection
// is rooted while open with versionchange / close listeners (a dropped connection is closed at its finalize).

import Foundation

/// Host task kind of IndexedDB work (request processing, commits, abort events, the connection queue).
nonisolated let justIDBTaskKind: UInt16 = 0x150F

nonisolated enum JustIDBTxnState { case active, inactive, committing, finished }
nonisolated enum JustIDBMode: Int { case readonly = 0, readwrite, versionchange }

/// What a request's operation produced.
nonisolated enum JustIDBOutcome {
    case success(JustValue)                             // owned result
    case error(String, String?)                         // DOMException name, message (nil = default)
    case done                                           // internal operation: no event
    case abortTxn(String, String?)                      // internal operation failed: abort the transaction
}

nonisolated struct JustIDBPending {
    let request: JustIDBRequestImpl?
    let run: (JustHeapPtr) -> JustIDBOutcome
}

// MARK: - Request

nonisolated final class JustIDBRequestImpl: JustEventTargetImpl {
    var result: JustValue = .undefined                  // owned
    var error: JustValue = .null                        // owned DOMException or null
    var done = false
    var source: JustValue = .null                       // owned (store / index / cursor wrapper)
    var transaction: JustValue = .null                  // owned IDBTransaction wrapper
    var isOpen = false

    override func eventParent(_ h: JustHeapPtr) -> JustValue? { transaction.isObj ? justDupped(transaction) : nil }
    override func release(_ h: JustHeapPtr) {
        super.release(h)
        let a = result, b = error, c = source, d = transaction
        result = .undefined; error = .null; source = .null; transaction = .null
        justFree(h, a); justFree(h, b); justFree(h, c); justFree(h, d)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, result); justVisitValue(visit, ctx, error)
        justVisitValue(visit, ctx, source); justVisitValue(visit, ctx, transaction)
    }
    func setResult(_ h: JustHeapPtr, _ v: JustValue) { justEventSlotSet(h, &result, v) }
    func setError(_ h: JustHeapPtr, _ v: JustValue) { justEventSlotSet(h, &error, v) }
}

// MARK: - Connection

nonisolated final class JustIDBDatabaseImpl: JustEventTargetImpl {
    let model: JustIDBDatabaseModel
    var version: UInt64 = 0
    var closePending = false
    var closed = false
    var upgradeTxn: JustIDBTransactionImpl?
    var liveTxns = 0
    init(model: JustIDBDatabaseModel) { self.model = model }

    override func listenersChanged(_ h: JustHeapPtr) { updateRoot(h) }
    override func finalized(_ h: JustHeapPtr) {
        if !closed { closePending = true; justIDBConnectionMaybeClosed(h, self) }
    }
    func updateRoot(_ h: JustHeapPtr) {
        guard obj != nil else { return }
        if !closePending && (hasListeners("versionchange") || hasListeners("close")) { root(h) } else { unroot(h) }
    }
}

/// Marks `c` closed once close is pending and its transactions are finished; wakes a waiting open / delete.
nonisolated func justIDBConnectionMaybeClosed(_ h: JustHeapPtr, _ c: JustIDBDatabaseImpl) {
    guard c.closePending, !c.closed, c.liveTxns == 0 else { return }
    c.closed = true
    c.model.connections.removeAll { $0 === c }
    if c.model.factoryActive != nil { justIDBPostFactory(h, c.model) }
    c.updateRoot(h)
}

// MARK: - Transaction

nonisolated final class JustIDBTransactionImpl: JustEventTargetImpl {
    let model: JustIDBDatabaseModel
    let conn: JustIDBDatabaseImpl
    var dbValue: JustValue = .null                      // owned IDBDatabase wrapper
    let mode: JustIDBMode
    var durability = 0
    var scope: [Int]                                    // store ids (versionchange: ignored, every store)
    var state = JustIDBTxnState.active
    var started = false
    var posted = false
    var requests: [JustIDBPending] = []
    var next = 0
    var error: JustValue = .null                        // owned
    var storeHandles: [Int: JustValue] = [:]            // owned IDBObjectStore wrappers
    var snapshot: [Int: JustIDBStoreData] = [:]
    var vcSnapshot: (version: UInt64, stores: [Int: JustIDBStoreData], nextStoreID: Int, exists: Bool)?
    var changes: [JustIDBChange] = []
    var openRequest: JustIDBRequestImpl?
    var openOp: JustIDBFactoryOp?

    init(model: JustIDBDatabaseModel, conn: JustIDBDatabaseImpl, mode: JustIDBMode, scope: [Int]) {
        self.model = model; self.conn = conn; self.mode = mode; self.scope = scope
    }
    override func eventParent(_ h: JustHeapPtr) -> JustValue? { dbValue.isObj ? justDupped(dbValue) : nil }
    override func release(_ h: JustHeapPtr) {
        super.release(h)
        let d = dbValue, e = error
        dbValue = .null; error = .null
        justFree(h, d); justFree(h, e)
        let hs = storeHandles; storeHandles = [:]
        for v in hs.values { justFree(h, v) }
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, dbValue); justVisitValue(visit, ctx, error)
        for v in storeHandles.values { justVisitValue(visit, ctx, v) }
    }

    var isActive: Bool { state == .active }
    var scopeAll: [Int] { mode == .versionchange ? Array(model.stores.keys) : scope }
    func inScope(_ id: Int) -> Bool { mode == .versionchange || scope.contains(id) }
    func overlaps(_ o: JustIDBTransactionImpl) -> Bool {
        if mode == .versionchange || o.mode == .versionchange { return true }
        return scope.contains { o.scope.contains($0) }
    }
}

// MARK: - Tasks

nonisolated final class JustIDBTask {
    enum Kind { case txn(JustIDBTransactionImpl), factory(JustIDBDatabaseModel), abortEvents(JustIDBTransactionImpl, [JustIDBRequestImpl]) }
    let kind: Kind
    init(_ k: Kind) { kind = k }
}

nonisolated let justIDBTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let task = Unmanaged<JustIDBTask>.fromOpaque(payload).takeRetainedValue()
    guard run else { return }
    let h = justHeap(hp)
    switch task.kind {
    case .txn(let t): justIDBTxnStep(h, t)
    case .factory(let m): m.factoryPosted = false; justIDBFactoryStep(h, m)
    case .abortEvents(let t, let reqs): justIDBAbortEvents(h, t, reqs)
    }
}

nonisolated func justIDBPost(_ h: JustHeapPtr, _ k: JustIDBTask.Kind) {
    justSetTaskHandler(h, kind: justIDBTaskKind, justIDBTaskHandler)
    justPostTask(h, kind: justIDBTaskKind, payload: Unmanaged.passRetained(JustIDBTask(k)).toOpaque())
}

/// Runs `body` in the realm of wrapper `o` (the task may run in another realm).
nonisolated func justIDBInRealm(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>?, _ body: () -> Void) {
    guard let o, let realm = h.pointee.realms[Int(o.pointee.realm)] else { body(); return }
    let saved = h.pointee.realm, savedIndex = saved.pointee.index
    if realm != saved { justEnterRealm(h, realm) }
    body()
    if h.pointee.realm != saved, h.pointee.realms[Int(savedIndex)] == saved { justEnterRealm(h, saved) }
}

// MARK: - Activation

nonisolated private let justIDBDeactivateJob: JustHostJobFn = { hp, _, _, _ in
    let h = justHeap(hp)
    let st = justIDBHeapState(h)
    if justHasPendingJobs(h) { justEnqueueHostJob(h, justIDBDeactivateJob); return }
    st.deactivateQueued = false
    let list = st.deactivate
    st.deactivate = []
    for t in list {
        if t.state == .active { t.state = .inactive }
        justIDBKick(h, t)
    }
}

/// The transaction becomes inactive at the end of the current microtask checkpoint.
nonisolated func justIDBDeactivateLater(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl) {
    let st = justIDBHeapState(h)
    if !st.deactivate.contains(where: { $0 === t }) { st.deactivate.append(t) }
    if !st.deactivateQueued {
        st.deactivateQueued = true
        justEnqueueHostJob(h, justIDBDeactivateJob)
    }
}

// MARK: - Lifecycle

/// Registers a new transaction (active, rooted) and tries to start it.
nonisolated func justIDBRegister(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl) {
    t.model.transactions.append(t)
    t.conn.liveTxns += 1
    t.root(h)
    justIDBDeactivateLater(h, t)
    justIDBTryStart(h, t.model)
}

nonisolated func justIDBTryStart(_ h: JustHeapPtr, _ m: JustIDBDatabaseModel) {
    for (i, t) in m.transactions.enumerated() where !t.started && t.state != .finished {
        let blocked = m.transactions[..<i].contains { u in
            u.state != .finished && u.overlaps(t) && (u.mode != .readonly || t.mode != .readonly)
        }
        if blocked { continue }
        t.started = true
        if t.mode == .readwrite { for id in t.scope { if let s = m.stores[id] { t.snapshot[id] = s } } }
        justIDBKick(h, t)
    }
}

/// Posts the transaction's next step when it has one.
nonisolated func justIDBKick(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl) {
    guard t.started, !t.posted, t.state != .finished else { return }
    let work = t.next < t.requests.count || t.state == .inactive || t.state == .committing
    if !work { return }
    t.posted = true
    justIDBPost(h, .txn(t))
}

/// Queues an operation (with or without a request) on an active transaction.
nonisolated func justIDBQueue(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl, _ r: JustIDBRequestImpl?,
                              _ run: @escaping (JustHeapPtr) -> JustIDBOutcome) {
    t.requests.append(JustIDBPending(request: r, run: run))
    if let r { r.root(h) }
    justIDBKick(h, t)
}

/// One step: run the next request and fire its event, or commit.
nonisolated func justIDBTxnStep(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl) {
    t.posted = false
    if t.state == .finished { return }
    justIDBInRealm(h, t.obj) {
        if t.next < t.requests.count {
            let p = t.requests[t.next]
            t.next += 1
            let out = p.run(h)
            if let r = p.request { justIDBDeliver(h, t, r, out) }
            else if case .abortTxn(let n, let msg) = out { justIDBAbort(h, t, justNewDOMException(h, n, msg)) }
            justIDBKick(h, t)
        } else if t.state == .inactive || t.state == .committing {
            justIDBCommit(h, t)
        }
    }
}

/// Sets the request's outcome and fires `success` / `error` with the transaction active.
nonisolated func justIDBDeliver(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl, _ r: JustIDBRequestImpl, _ out: JustIDBOutcome) {
    let keep = r.value()
    defer {
        // A cursor continued by a success listener is already pending again.
        if r.done { r.unroot(h) }
        justFree(h, keep)
    }
    r.done = true
    switch out {
    case .success(let v):
        r.setResult(h, v)
        r.setError(h, .null)
        if t.state == .inactive { t.state = .active }
        guard let (ev, e) = justNewTrustedEvent(h, "success") else { return }
        _ = justDispatchEvent(h, r, ev, e)
        justFree(h, ev)
        if e.listenerThrew && t.state != .finished { justIDBAbort(h, t, justNewDOMException(h, "AbortError")) }
        else if t.state != .finished { justIDBDeactivateLater(h, t) }
    case .error(let n, let msg), .abortTxn(let n, let msg):
        r.setResult(h, .undefined)
        let err = justNewDOMException(h, n, msg)
        r.setError(h, justDupped(err))
        if t.state == .inactive { t.state = .active }
        guard let (ev, e) = justNewTrustedEvent(h, "error", bubbles: true, cancelable: true) else { justFree(h, err); return }
        _ = justDispatchEvent(h, r, ev, e)
        justFree(h, ev)
        if t.state == .finished { justFree(h, err) }
        else if e.listenerThrew { justFree(h, err); justIDBAbort(h, t, justNewDOMException(h, "AbortError")) }
        else if !e.canceled { justIDBAbort(h, t, err) }
        else { justFree(h, err); justIDBDeactivateLater(h, t) }
    case .done:
        break
    }
}

/// Commits: changes to the backend, `complete`, then the open request's `success` for an upgrade.
nonisolated func justIDBCommit(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl) {
    let m = t.model
    if !t.changes.isEmpty {
        do {
            m.revision = try m.backend.commit(origin: m.origin, name: m.name,
                                                                    expectedRevision: m.revision, changes: t.changes)
        } catch {
            justIDBAbort(h, t, justNewDOMException(h, error is JustIDBStorageError ? "AbortError" : "UnknownError"))
            return
        }
        t.changes = []
    }
    t.state = .finished
    let keep = t.value()
    defer { justFree(h, keep) }
    justFireSimpleEvent(h, t, "complete")
    justIDBFinish(h, t, aborted: false)
}

/// Abort a transaction (`err` consumed; .null = abort() without error). Rollback now; events in a task.
nonisolated func justIDBAbort(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl, _ err: JustValue) {
    if t.state == .finished { justFree(h, err); return }
    let m = t.model
    if t.mode == .versionchange, let s = t.vcSnapshot {
        m.version = s.version; m.stores = s.stores; m.nextStoreID = s.nextStoreID; m.exists = s.exists
        t.conn.version = s.version
    } else if t.mode == .readwrite {
        for (id, s) in t.snapshot { m.stores[id] = s }
    }
    t.changes = []
    t.state = .finished
    justEventSlotSet(h, &t.error, err)
    var failed: [JustIDBRequestImpl] = []
    while t.next < t.requests.count {
        let p = t.requests[t.next]
        t.next += 1
        guard let r = p.request else { continue }
        r.done = true
        r.setResult(h, .undefined)
        r.setError(h, justNewDOMException(h, "AbortError"))
        failed.append(r)
    }
    justIDBPost(h, .abortEvents(t, failed))
}

nonisolated func justIDBAbortEvents(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl, _ reqs: [JustIDBRequestImpl]) {
    justIDBInRealm(h, t.obj) {
        let keep = t.value()
        defer { justFree(h, keep) }
        for r in reqs {
            if r.obj != nil, let (ev, e) = justNewTrustedEvent(h, "error", bubbles: true, cancelable: true) {
                _ = justDispatchEvent(h, r, ev, e)
                justFree(h, ev)
            }
            r.unroot(h)
        }
        if let (ev, e) = justNewTrustedEvent(h, "abort", bubbles: true) {
            _ = justDispatchEvent(h, t, ev, e)
            justFree(h, ev)
        }
        justIDBFinish(h, t, aborted: true)
    }
}

/// Unregisters a finished transaction and lets the queue move on.
nonisolated func justIDBFinish(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl, aborted: Bool) {
    let m = t.model
    m.transactions.removeAll { $0 === t }
    t.conn.liveTxns -= 1
    if t.mode == .versionchange {
        t.conn.upgradeTxn = nil
        if let r = t.openRequest, let op = t.openOp {
            justEventSlotSet(h, &r.transaction, .null)
            t.openRequest = nil; t.openOp = nil
            if aborted || t.conn.closePending {
                if !t.conn.closePending { t.conn.closePending = true }
                if aborted, m.vcSnapshotExistsWasFalse(t) { m.exists = false }
                r.setResult(h, .undefined)
                r.setError(h, justNewDOMException(h, "AbortError"))
                justIDBConnectionMaybeClosed(h, t.conn)
                justIDBFireOpenError(h, r)
            } else {
                justIDBFireOpenSuccess(h, r)
            }
            justIDBFactoryDone(h, m, op)
        }
    }
    justIDBConnectionMaybeClosed(h, t.conn)
    justIDBTryStart(h, m)
    t.unroot(h)
}

nonisolated extension JustIDBDatabaseModel {
    func vcSnapshotExistsWasFalse(_ t: JustIDBTransactionImpl) -> Bool { t.vcSnapshot.map { !$0.exists } ?? false }
}

// MARK: - Connection queue (open / deleteDatabase)

nonisolated final class JustIDBFactoryOp {
    let isDelete: Bool
    let version: UInt64?
    let request: JustIDBRequestImpl
    var stage = 0
    var conn: JustIDBDatabaseImpl?
    var connValue: JustValue = .null                    // owned while the op runs
    var oldVersion: UInt64 = 0
    init(isDelete: Bool, version: UInt64?, request: JustIDBRequestImpl) {
        self.isDelete = isDelete; self.version = version; self.request = request
    }
}

nonisolated func justIDBPostFactory(_ h: JustHeapPtr, _ m: JustIDBDatabaseModel) {
    if m.factoryPosted { return }
    m.factoryPosted = true
    justIDBPost(h, .factory(m))
}

nonisolated func justIDBFactoryEnqueue(_ h: JustHeapPtr, _ m: JustIDBDatabaseModel, _ op: JustIDBFactoryOp) {
    op.request.root(h)
    m.factoryQueue.append(op)
    if m.factoryActive == nil { justIDBPostFactory(h, m) }
}

nonisolated func justIDBFactoryDone(_ h: JustHeapPtr, _ m: JustIDBDatabaseModel, _ op: JustIDBFactoryOp) {
    if m.factoryActive === op { m.factoryActive = nil }
    let cv = op.connValue; op.connValue = .null; justFree(h, cv)
    op.request.unroot(h)
    if !m.factoryQueue.isEmpty { justIDBPostFactory(h, m) }
}

nonisolated func justIDBFactoryStep(_ h: JustHeapPtr, _ m: JustIDBDatabaseModel) {
    if m.factoryActive == nil {
        guard !m.factoryQueue.isEmpty else { return }
        m.factoryActive = m.factoryQueue.removeFirst()
    }
    guard let op = m.factoryActive else { return }
    let r = op.request
    justIDBInRealm(h, r.obj) {
        let keep = r.value()
        defer { justFree(h, keep) }
        if op.stage == 0 {
            do { try justIDBLoadModel(h, m) }
            catch { justIDBStorageFailed(h, m, op); return }
            op.oldVersion = m.exists ? m.version : 0
            if op.isDelete {
                if !m.exists {
                    justIDBFireDeleteSuccess(h, r, old: 0)
                    justIDBFactoryDone(h, m, op)
                    return
                }
            } else {
                let target = op.version ?? (m.exists ? m.version : 1)
                if m.exists && target < m.version {
                    r.done = true
                    r.setError(h, justNewDOMException(h, "VersionError"))
                    justIDBFireOpenError(h, r)
                    justIDBFactoryDone(h, m, op)
                    return
                }
                let c = JustIDBDatabaseImpl(model: m)
                c.version = m.exists ? m.version : 0
                let cv = justImplNewWrapper(h, "IDBDatabase", c)
                if cv.isException { justLoopReport(h); justIDBFactoryDone(h, m, op); return }
                op.conn = c; op.connValue = cv
                m.connections.append(c)
                if m.exists && target == m.version {
                    r.done = true
                    r.setResult(h, justDupped(cv))
                    justIDBFireOpenSuccess(h, r)
                    justIDBFactoryDone(h, m, op)
                    return
                }
            }
            // Version change: tell the other connections, maybe `blocked`.
            let newVersion: UInt64? = op.isDelete ? nil : (op.version ?? 1)
            for c in m.connections where c !== op.conn && !c.closePending {
                guard c.obj != nil else { continue }
                let ev = justIDBNewVersionChangeEvent(h, "versionchange", old: m.version, new: newVersion)
                if ev.isObj { _ = justDispatchEvent(h, c, ev, justImplOf(ev.objPtr, JustEventImpl.self)); justFree(h, ev) }
            }
            op.stage = 1
            if m.connections.contains(where: { $0 !== op.conn && !$0.closed }) {
                let ev = justIDBNewVersionChangeEvent(h, "blocked", old: m.version, new: newVersion)
                if ev.isObj { _ = justDispatchEvent(h, r, ev, justImplOf(ev.objPtr, JustEventImpl.self)); justFree(h, ev) }
            }
        }
        if op.stage == 1 {
            if m.connections.contains(where: { $0 !== op.conn && !$0.closed }) { return }      // wait for closes
            op.stage = 2
            if op.isDelete {
                let old = m.version
                do { try m.backend.delete(origin: m.origin, name: m.name, expectedRevision: m.revision) }
                catch { justIDBStorageFailed(h, m, op); return }
                m.revision = nil
                m.exists = false; m.version = 0; m.stores = [:]; m.nextStoreID = 1
                justIDBFireDeleteSuccess(h, r, old: old)
                justIDBFactoryDone(h, m, op)
            } else {
                justIDBRunUpgrade(h, m, op)
            }
        }
    }
}

/// "Run an upgrade transaction".
nonisolated private func justIDBRunUpgrade(_ h: JustHeapPtr, _ m: JustIDBDatabaseModel, _ op: JustIDBFactoryOp) {
    guard let c = op.conn else { justIDBFactoryDone(h, m, op); return }
    let r = op.request
    let newVersion = op.version ?? 1
    let t = JustIDBTransactionImpl(model: m, conn: c, mode: .versionchange, scope: [])
    t.vcSnapshot = (m.version, m.stores, m.nextStoreID, m.exists)
    let tv = justImplNewWrapper(h, "IDBTransaction", t)
    if tv.isException { justLoopReport(h); justIDBFactoryDone(h, m, op); return }
    defer { justFree(h, tv) }
    t.dbValue = justDupped(op.connValue)
    let old = m.exists ? m.version : 0
    m.version = newVersion; m.exists = true
    c.version = newVersion
    t.changes.append(.setVersion(newVersion))
    c.upgradeTxn = t
    t.openRequest = r; t.openOp = op
    r.done = true
    r.setResult(h, justDupped(op.connValue))
    justEventSlotSet(h, &r.transaction, justDupped(tv))
    justIDBRegister(h, t)
    t.state = .active
    let ev = justIDBNewVersionChangeEvent(h, "upgradeneeded", old: old, new: newVersion)
    guard ev.isObj else { return }
    let e = justImplOf(ev.objPtr, JustEventImpl.self)
    _ = justDispatchEvent(h, r, ev, e)
    justFree(h, ev)
    if e.listenerThrew && t.state != .finished { justIDBAbort(h, t, justNewDOMException(h, "AbortError")) }
}

nonisolated func justIDBFireOpenSuccess(_ h: JustHeapPtr, _ r: JustIDBRequestImpl) {
    r.done = true
    guard r.obj != nil, let (ev, e) = justNewTrustedEvent(h, "success") else { return }
    _ = justDispatchEvent(h, r, ev, e)
    justFree(h, ev)
}
nonisolated func justIDBFireOpenError(_ h: JustHeapPtr, _ r: JustIDBRequestImpl) {
    r.done = true
    guard r.obj != nil, let (ev, e) = justNewTrustedEvent(h, "error", bubbles: true, cancelable: true) else { return }
    _ = justDispatchEvent(h, r, ev, e)
    justFree(h, ev)
}
nonisolated private func justIDBFireDeleteSuccess(_ h: JustHeapPtr, _ r: JustIDBRequestImpl, old: UInt64) {
    r.done = true
    r.setResult(h, .undefined)
    guard r.obj != nil else { return }
    let ev = justIDBNewVersionChangeEvent(h, "success", old: old, new: nil)
    guard ev.isObj else { return }
    _ = justDispatchEvent(h, r, ev, justImplOf(ev.objPtr, JustEventImpl.self))
    justFree(h, ev)
}

nonisolated private func justIDBStorageFailed(_ h: JustHeapPtr, _ model: JustIDBDatabaseModel, _ op: JustIDBFactoryOp) {
    let request = op.request
    request.done = true
    request.setError(h, justNewDOMException(h, "UnknownError"))
    justIDBFireOpenError(h, request)
    justIDBFactoryDone(h, model, op)
}
