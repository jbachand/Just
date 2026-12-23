// Embedding.swift — additions to the embedding API for the public release (docs/release/API.md). Everything here is
// additive: the manual calls in JustContext.swift / JustRuntime.swift / Inspect.swift keep their signatures and
// behaviour. Version constant, JS ToString, checked `set`, typed property descriptors, promises made and awaited
// from Swift, scoped ownership, and error hooks that receive a context.
//
// `JustValue`'s public constants (`.undefined`, `.null`, `.exception`), `JustValue.bool(_:)` and the type tests
// (`isUndefined`, `isNull`, `isException`, `isString`, `isNumber`, `isBool`, `isBigInt`, `isSymbol`) are declared in
// Runtime/Value.swift; `isObject` and `kind` in Inspect.swift.

import Foundation

// MARK: Version

/// The version of the Just library (semantic versioning). `just --version` prints `JustVersion.string`.
nonisolated public enum JustVersion {
    public static let major = 0
    public static let minor = 3
    public static let patch = 0
    /// `"major.minor.patch"`, for example `"0.3.0"`.
    public static let string = "\(major).\(minor).\(patch)"
}

// MARK: Value tests

nonisolated extension JustValue {
    /// `undefined` or `null`.
    public var isNullish: Bool { isUndefinedOrNull }
}

/// The realm an object was created in (the current realm when its slot is gone).
nonisolated func justRealmOfObject(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustRealmPtr {
    h.pointee.realms[Int(o.pointee.realm)] ?? h.pointee.realm
}

// MARK: Property descriptors

/// One own property as listed by `JustContext.properties(of:)`.
nonisolated public struct JustOwnProperty: Sendable, Equatable {
    public var name: String
    public var attributes: JustPropertyAttributes
    public init(name: String, attributes: JustPropertyAttributes) { self.name = name; self.attributes = attributes }
}

/// An own property as read by `JustContext.descriptor(of:_:)`. A data property has `value`; an accessor property has
/// `getter` and / or `setter`. The values are owned: release each, or pass the descriptor to
/// `JustContext.releaseDescriptor(_:)`.
nonisolated public struct JustPropertyDescriptor {
    /// The value of a data property (owned); nil for an accessor property.
    public var value: JustValue?
    /// The getter of an accessor property (owned); nil when there is none.
    public var getter: JustValue?
    /// The setter of an accessor property (owned); nil when there is none.
    public var setter: JustValue?
    /// `writable` is never set for an accessor property.
    public var attributes: JustPropertyAttributes
    /// True for an accessor property (also one with neither getter nor setter).
    public var isAccessor: Bool { value == nil }
}

nonisolated extension JustContext {
    /// `ownProperties(_:)` with typed attributes: own string-keyed properties in creation order. No getters run;
    /// array elements, symbols and private names are not listed.
    public func properties(of o: JustValue) -> [JustOwnProperty] {
        ownProperties(o).map { JustOwnProperty(name: $0.name, attributes: JustPropertyAttributes(rawValue: $0.flags)) }
    }

    /// `getOwnDescriptor(_:_:)` with typed attributes: the own property `name` without running getters; nil when
    /// `o` has no such own property. The descriptor's values are owned (`releaseDescriptor(_:)`).
    public func descriptor(of o: JustValue, _ name: String) -> JustPropertyDescriptor? {
        guard let d = getOwnDescriptor(o, name) else { return nil }
        return JustPropertyDescriptor(value: d.value, getter: d.getter, setter: d.setter,
                                      attributes: JustPropertyAttributes(rawValue: d.flags))
    }

    /// Releases the values a descriptor from `descriptor(of:_:)` holds.
    public func releaseDescriptor(_ d: JustPropertyDescriptor) {
        if let v = d.value { release(v) }
        if let g = d.getter { release(g) }
        if let s = d.setter { release(s) }
    }
}

// MARK: Conversions and checked assignment

nonisolated extension JustContext {
    /// JavaScript's ToString, as `String(v)` does it except that a symbol throws: an object's `toString` /
    /// `valueOf` / `Symbol.toPrimitive` run. nil when the conversion threw (a symbol, or script that threw); the
    /// exception is then pending, take it with `takeException()`. Use `string(of:)` for a display text that
    /// never runs script.
    public func toString(_ v: JustValue) -> String? {
        withRealm {
            runtime.depth += 1; defer { runtime.depth -= 1 }
            return justToSwiftString(h, v)
        }
    }

    /// `set(_:_:_:)` that reports the outcome. Consumes `v`. True when the assignment happened. False when it did
    /// not: a setter threw (the exception is pending: check `hasException`), the property is read-only or the
    /// object refuses new properties (nothing pending unless `strict`), or `o` is not an object. With
    /// `strict: true` a refused assignment throws a TypeError, as assignment in strict code does.
    public func setChecked(_ o: JustValue, _ name: String, _ v: JustValue, strict: Bool = false) -> Bool {
        withRealm {
            guard o.isObj else { justFree(h, v); return false }
            runtime.depth += 1; defer { runtime.depth -= 1 }
            return justSet(h, o.objPtr, justAtom(h, name), v, flags: strict ? JP.throwFlag : 0) == 1
        }
    }

    /// `set(_:index:_:)` that reports the outcome; see `setChecked(_:_:_:strict:)`.
    public func setChecked(_ o: JustValue, index: UInt32, _ v: JustValue, strict: Bool = false) -> Bool {
        withRealm {
            guard o.isObj else { justFree(h, v); return false }
            runtime.depth += 1; defer { runtime.depth -= 1 }
            return justSetIndex(h, o.objPtr, index, v, flags: strict ? JP.throwFlag : 0) == 1
        }
    }
}

// MARK: Promises

/// A promise made by `JustContext.makePromise()` with the two functions that settle it. All three values are owned:
/// release them with `JustContext.releaseCapability(_:)` (the promise stays alive while JavaScript holds it).
nonisolated public struct JustPromiseCapability {
    /// The promise to hand to JavaScript.
    public let promise: JustValue
    /// `resolve(value)`: a JavaScript function. Only the first call to `resolve` or `reject` has an effect.
    public let resolve: JustValue
    /// `reject(reason)`: a JavaScript function.
    public let reject: JustValue
}

nonisolated extension JustContext {
    /// True for a promise object (a thenable that is not a promise is false).
    public func isPromise(_ v: JustValue) -> Bool { justIsPromise(v) }

    /// A new pending promise of this context's realm with its resolve and reject functions (`new Promise(...)`
    /// without script). To finish a Swift operation later: return `retain(capability.promise)` from a native
    /// function, keep the capability, and call `resolvePromise` / `rejectPromise` from a task posted with
    /// `JustRuntime.taskPort`.
    public func makePromise() -> JustPromiseCapability {
        withRealm {
            let p = justNewPromiseValue(h)
            let (res, rej) = justCreateResolvingFunctions(h, p.objPtr)
            return JustPromiseCapability(promise: p, resolve: res, reject: rej)
        }
    }

    /// Calls the capability's `resolve` with `value` (borrowed). Resolving with a promise or thenable adopts its
    /// state. The reactions run at the next job checkpoint (`drainMicrotasks`, `tick`, `runLoop`, `settle`).
    public func resolvePromise(_ capability: JustPromiseCapability, with value: JustValue) {
        release(call(capability.resolve, this: .undefined, args: [value]))
    }

    /// Calls the capability's `reject` with `reason` (borrowed).
    public func rejectPromise(_ capability: JustPromiseCapability, with reason: JustValue) {
        release(call(capability.reject, this: .undefined, args: [reason]))
    }

    /// Rejects with a new Error object whose message is `message`.
    public func rejectPromise(_ capability: JustPromiseCapability, message: String) {
        let error = withRealm { justNewError(h, .error, message: justNewString(h, message)) }
        rejectPromise(capability, with: error)
        release(error)
    }

    /// Releases the three values of a capability.
    public func releaseCapability(_ capability: JustPromiseCapability) {
        release(capability.promise); release(capability.resolve); release(capability.reject)
    }

    /// Runs jobs, and event-loop turns, until `promise` is settled or `maxTurns` turns have run; returns the
    /// promise's status then (`.pending` when the bound was reached or nothing is left that could settle it,
    /// `.notAPromise` for another value). Read the outcome with `promiseResult(_:)`.
    ///
    /// One turn is one `JustRuntime.tick()` (one posted task or due timer, then all jobs). When nothing is
    /// runnable and a timer is pending, the call waits on the runtime's clock for that timer, which counts as a
    /// turn; when no timer and no task is pending it returns at once instead of waiting for a post from another
    /// thread (use `runLoop(until: .condition)` for that). It also returns, with the exception pending, when an
    /// interrupt or the memory limit ended a job. Call it with no script running; inside a native function it
    /// only runs the queued jobs.
    @discardableResult
    public func settle(_ promise: JustValue, maxTurns: Int = 10_000) -> JustPromiseStatus {
        live()
        guard justIsPromise(promise) else { return .notAPromise }
        runtime.drainMicrotasks()
        var turns = 0
        while promiseStatus(promise) == .pending, turns < maxTurns, runtime.depth == 0, !runtime.isTornDown {
            if justLoopTerminated(h) { break }   // an interrupt or the memory limit stopped a job: it is pending
            turns += 1
            if runtime.tick() { continue }
            if runtime.pendingTaskCount > 0 { continue }
            guard let next = runtime.nextTimerDeadline else { break }
            let heap = h
            runtime.clock.idle(until: next) { seconds in justLoopWait(heap, seconds) }
        }
        return promiseStatus(promise)
    }
}

// MARK: Scoped ownership

/// Collects owned values and releases them together when `JustContext.withScope` returns, so a function with
/// several results needs no `release` calls. The manual `retain` / `release` API is unchanged and can be mixed in.
nonisolated public final class JustScope {
    /// The context the scope releases through.
    public let context: JustContext
    private var values: [JustValue] = []
    private var open = true
    init(_ context: JustContext) { self.context = context }

    /// Hands an owned value to the scope, which releases it when the scope ends. Returns the same value for use
    /// inside the scope: `let x = scope.own(context.get(o, "x"))`. Do not also `release` it, and do not pass it to
    /// a call that consumes its argument (`set`, `define`, `makeArray(_:)`, `throw(_:)`) without `retain`.
    @discardableResult
    public func own(_ value: JustValue) -> JustValue {
        precondition(open, "JustScope.own after the scope ended")
        if value.isCell { values.append(value) }
        return value
    }

    /// Hands every value of a promise capability to the scope.
    @discardableResult
    public func own(_ capability: JustPromiseCapability) -> JustPromiseCapability {
        own(capability.promise); own(capability.resolve); own(capability.reject)
        return capability
    }

    /// The number of reference-counted values the scope holds.
    public var count: Int { values.count }

    func close() {
        open = false
        guard !context.owner.isTornDown else { values.removeAll(); return }
        for v in values.reversed() { context.release(v) }
        values.removeAll()
    }
}

nonisolated extension JustContext {
    /// Runs `body` with a scope and releases everything the scope owns when `body` returns or throws. A
    /// `JustValue` that must outlive the scope is returned as `retain(value)` (the caller then owns it); Swift
    /// values (`String`, `Int`, ...) need nothing. The scope must not be used after `body` returns.
    public func withScope<R>(_ body: (JustScope) throws -> R) rethrows -> R {
        let scope = JustScope(self)
        defer { scope.close() }
        return try body(scope)
    }

    /// Runs `body` with one owned value (consumed) and releases it afterwards:
    /// `context.withValue(context.eval(...)) { $0.asInt32 }`.
    public func withValue<R>(_ value: JustValue, _ body: (JustValue) throws -> R) rethrows -> R {
        defer { release(value) }
        return try body(value)
    }
}

// MARK: Hooks that receive a context

nonisolated extension JustRuntime {
    /// `onError` with a context: an exception that a timer callback, a posted task or a job did not catch. The
    /// context is one for the realm the error object was created in (the realm that was running for a thrown
    /// primitive): a context the host still holds when there is one, else a temporary handle. Both arguments are
    /// borrowed for the call. Independent of `onError`; when both are set, `onError` is called first. The closure
    /// is stored by the runtime: it must not capture the runtime or a context strongly.
    public var onUncaughtError: ((_ context: JustContext, _ error: JustValue) -> Void)? {
        get { errorContextHookStorage }
        set {
            precondition(!isTornDown, "JustRuntime.onUncaughtError after teardown")
            errorContextHookStorage = newValue
            refreshErrorHook()
        }
    }

    /// `onPromiseRejection` with a context for the promise's realm: `handled == false` when a promise is rejected
    /// with no handler, `true` when one is attached later. All arguments are borrowed for the call. Independent of
    /// `onPromiseRejection`; when both are set, that one is called first. The closure must not capture the runtime
    /// or a context strongly.
    public var onUnhandledRejection: ((_ context: JustContext, _ promise: JustValue, _ reason: JustValue, _ handled: Bool) -> Void)? {
        get { rejectionContextHookStorage }
        set {
            precondition(!isTornDown, "JustRuntime.onUnhandledRejection after teardown")
            rejectionContextHookStorage = newValue
            refreshPromiseRejectionHook()
        }
    }
}
