// JustContext.swift — JUST_PORT.md §2.15 (Core v2 contract; owner after CORE-00: HOST-01).
// A realm seen from the host: eval, values in and out, calls, properties, host functions
// (HostFunctions.swift) and the inspection API (Inspect.swift).
//
// Ownership (D52), the one rule for every method here: arguments are borrowed, results are owned (release
// them with `release`), `set`/`define` consume the value they are given, and anything documented
// "borrowed" is valid only while its owner is alive.

import Foundation

nonisolated public final class JustContext {
    public enum Kind { case global, module, strict }
    public let id: UInt32
    let runtime: JustRuntime
    let realm: JustRealmPtr
    var h: JustHeapPtr { runtime.heap }
    /// Closures this context registered; invalidated when it goes away.
    var hostFunctions: [JustHostFunction] = []

    init(runtime: JustRuntime, id: UInt32, realm: JustRealmPtr) {
        self.runtime = runtime; self.id = id; self.realm = realm
    }

    deinit {
        for f in hostFunctions { f.body = nil; f.ctx = nil }
        runtime.forget(id)
    }

    /// Called by `JustRuntime.teardown`: every later call traps with a clear message.
    func invalidate() { for f in hostFunctions { f.body = nil; f.ctx = nil } }

    @inline(__always) func live() {
        precondition(!runtime.isTornDown, "JustContext used after JustRuntime.teardown()")
        justAssertOwner(h)
    }

    /// Host entries can nest while JavaScript is running in a different realm.
    @inline(__always) func withRealm<T>(_ body: () throws -> T) rethrows -> T {
        live()
        let previous = h.pointee.realm
        if previous != realm { justEnterRealm(h, realm) }
        defer { if h.pointee.realm != previous { justEnterRealm(h, previous) } }
        return try body()
    }

    /// The runtime this context belongs to.
    public var owner: JustRuntime { runtime }

    // MARK: G1 Eval, exceptions, microtasks

    /// owned; `.exception` means `takeException()` has the error. `filename` names the script in stacks.
    public func eval(source: String, filename: String, kind: Kind = .global) -> JustValue {
        eval(source: source, filename: filename, kind: kind, mutedErrors: false)
    }

    func eval(source: String, filename: String, kind: Kind = .global, mutedErrors: Bool) -> JustValue {
        withRealm {
            if kind == .module { return evaluateModule(source: source, url: filename) }   // CORE-22: the evaluation promise
            runtime.depth += 1; defer { runtime.depth -= 1 }
            if justNewFront,
               let v = evalNewFront(source: source, filename: filename, kind: kind, mutedErrors: mutedErrors) { return v }
            let program: Node
            do {
                program = try Parser(kind == .strict ? "'use strict';\n" + source : source).parseProgram()
            } catch let e as ParseError {
                if justNewFront { return justThrow(h, .error, "Just: unsupported construct (\(e.message))") }   // see JustEngine
                return justThrow(h, .syntaxError, e.message)
            } catch {
                return justThrow(h, .syntaxError, "\(error)")
            }
            let compiler = JustCompiler(heap: h, atoms: justAtomTable(h), flags: h.pointee.lowerFlags)
            let entry: UnsafeMutablePointer<JustCode>
            do {
                entry = try compiler.compileScript(program)
            } catch JustCompileError.syntax(let m) {
                return justThrow(h, .syntaxError, m)
            } catch {
                return justThrow(h, .error, "Just: unsupported \(error)")
            }
            if mutedErrors { justSetClassicScriptMuted(entry) }
            let v = justRun(h, entry)
            if v.isException && h.pointee.unsupportedOp != -1 {
                // An engine abort reaches the host as an Error (the text JustEngine prints).
                let text = justExceptionText(h)
                return justThrow(h, .error, text)
            }
            return v
        }
    }

    /// PARSE-22: `eval` through the new front end (`JustDriver`): a strict context starts strict (no prepended
    /// directive, so lines and columns stay the caller's); the REPL/script goal reports the top-level let/const names.
    /// nil: not compilable by the new front end yet and the transitional prototype fallback is on.
    private func evalNewFront(source: String, filename: String, kind: Kind, mutedErrors: Bool) -> JustValue? {
        var o = JustDriverOptions(goal: .script, strict: kind == .strict, filename: filename)
        o.dump = false
        let out: JustDriver.Output
        do {
            out = try JustDriver.compile(source, heap: h, options: o)
        } catch let e as JustDriverError {
            if case .unsupported = e { return justFrontFallback ? nil : justThrow(h, .error, e.message) }
            return justThrow(h, e.errorType, e.message)
        } catch {
            return justThrow(h, .error, "Just: \(error)")
        }
        if mutedErrors { justSetClassicScriptMuted(out.code) }
        let v = justRun(h, out.code)
        if v.isException && h.pointee.unsupportedOp != -1 {
            return justThrow(h, .error, justExceptionText(h))
        }
        return v
    }

    /// owned; clears the pending exception. `.undefined` when none is pending.
    public func takeException() -> JustValue { live(); return justTakeException(h) }
    /// CORE-15: for a host function that catches: nil (nothing taken) when the pending exception is an uncatchable
    /// termination, which the function must let through by returning `.exception`.
    public func takeCatchableException() -> JustValue? { live(); return justTakeCatchableException(h) }
    public var hasException: Bool { justHasException(h) }

    /// `name: message` (plus nothing else) of a thrown value, or its ToString: the text a host logs.
    public func errorText(_ exception: JustValue) -> String? { string(of: exception) }

    /// Microtask checkpoint; returns the number of jobs run.
    @discardableResult
    public func drainMicrotasks() -> Int { live(); return runtime.drainMicrotasks() }
    public var hasPendingJobs: Bool { runtime.hasPendingJobs }
    /// No script on the stack (G1 `currentFrame == nil`).
    public var isIdle: Bool { runtime.isIdle }
    public var callDepth: Int { runtime.callDepth }

    /// Drops this realm's script-level let, const and class bindings and releases their values.
    /// Host test runners can use this between independent scripts that reuse a context.
    public func resetGlobalLexicals() { live(); justRealmResetGlobalLexicals(h, realm) }

    // MARK: Throwing (return the result from a host function)

    public func throwError(_ message: String) -> JustValue {
        withRealm { justThrow(h, .error, message) }
    }
    public func throwTypeError(_ message: String) -> JustValue {
        withRealm { justThrow(h, .typeError, message) }
    }
    public func throwRangeError(_ message: String) -> JustValue {
        withRealm { justThrow(h, .rangeError, message) }
    }
    public func throwSyntaxError(_ message: String) -> JustValue {
        withRealm { justThrow(h, .syntaxError, message) }
    }
    /// Throws an arbitrary value (consumed).
    public func `throw`(_ value: JustValue) -> JustValue { justThrowValue(h, value) }

    // MARK: G2 Values and conversions

    public var undefined: JustValue { .undefined }
    public var null: JustValue { .null }
    public func bool(_ b: Bool) -> JustValue { .bool(b) }
    /// An int32 when integral and in range (not -0), else a double.
    public func number(_ d: Double) -> JustValue { justNumber(d) }
    public func number(_ i: Int) -> JustValue { justNumberFromInt64(Int64(i)) }
    /// owned
    public func string(_ s: String) -> JustValue { live(); return justNewString(h, s) }
    /// JS ToString of a primitive, or the display text of an object/error; nil for symbols and on failure.
    public func string(of v: JustValue) -> String? {
        live()
        if v.isObj { return v.objPtr.pointee.classID == JustClass.error.rawValue ? justErrorText(h, v) : justDisplay(v) }
        return justToSwiftString(h, v)
    }
    /// JS ToNumber; nil if it threw (see `takeException`).
    public func toDouble(_ v: JustValue) -> Double? {
        withRealm { justToNumber(h, v) }
    }
    public func toInt32(_ v: JustValue) -> Int32? {
        withRealm { justToInt32(h, v) }
    }
    /// JS ToBoolean.
    public func toBool(_ v: JustValue) -> Bool {
        if v.isBool { return v.boolValue }
        if v.isInt { return v.int32 != 0 }
        if v.isDouble { let d = v.dbl; return !(d == 0 || d.isNaN) }
        if v.isUndefinedOrNull { return false }
        if v.isString { return v.strPtr.pointee.length != 0 }
        return true
    }
    /// +1 on a cell; returns `v` for expression position. The host's `dup`.
    public func retain(_ v: JustValue) -> JustValue { justDupped(v) }
    /// -1; frees at zero. The host's `free`. Accepts immediates.
    public func release(_ v: JustValue) { justFree(h, v) }

    public func makeObject() -> JustValue {
        withRealm { justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto)) }
    }
    /// `proto` borrowed; null or non-object gives a null-prototype object.
    public func makeObject(proto: JustValue) -> JustValue {
        withRealm { justNewObjectValue(h, proto: proto.isObj ? proto.objPtr : nil) }
    }
    /// An empty array. (Element storage lands with CORE-16.)
    public func makeArray(capacity: Int = 0) -> JustValue {
        withRealm { justNewArray(h, capacity: capacity) }
    }
    /// An array of `values` (consumed).
    public func makeArray(_ values: [JustValue]) -> JustValue {
        withRealm { values.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress ?? UnsafePointer(bitPattern: 8)!, $0.count, consume: true) } }
    }
    public func isArray(_ v: JustValue) -> Bool { justIsArray(h, v) == 1 }
    public func isCallable(_ v: JustValue) -> Bool { justIsCallable(h, v) }
    public func isConstructor(_ v: JustValue) -> Bool { justIsConstructor(h, v) }
    /// `length` of an array-like as an integer; nil if not an object or it threw.
    public func arrayLength(_ v: JustValue) -> Int? {
        withRealm {
            guard v.isObj else { return nil }
            let l = justGetV(h, v, JA.length)
            defer { justFree(h, l) }
            guard l.isNumber else { return nil }
            return Int(exactly: l.number)
        }
    }

    // MARK: G3 Properties and calls

    /// borrowed
    public var global: JustValue { .obj(realm.pointee.global) }

    /// owned (`.exception` if a getter threw)
    public func get(_ o: JustValue, _ name: String) -> JustValue {
        withRealm { justGetV(h, o, justAtom(h, name)) }
    }
    public func get(_ o: JustValue, index: UInt32) -> JustValue {
        withRealm {
            guard o.isObj else { return justGetV(h, o, justAtom(h, String(index))) }
            return justGetIndex(h, o.objPtr, index)
        }
    }
    /// consumes v; no-op (frees v) when `o` is not an object. Throws per [[Set]] semantics (strict-mode off).
    public func set(_ o: JustValue, _ name: String, _ v: JustValue) {
        withRealm {
            guard o.isObj else { justFree(h, v); return }
            _ = justSet(h, o.objPtr, justAtom(h, name), v, flags: 0)
        }
    }
    public func set(_ o: JustValue, index: UInt32, _ v: JustValue) {
        withRealm {
            guard o.isObj else { justFree(h, v); return }
            _ = justSetIndex(h, o.objPtr, index, v, flags: 0)
        }
    }
    /// Defines an own data property; consumes v. Returns false on failure.
    @discardableResult
    public func define(_ o: JustValue, _ name: String, _ v: JustValue, attributes: JustPropertyAttributes = .all) -> Bool {
        withRealm {
            guard o.isObj else { justFree(h, v); return false }
            return justDefineValue(h, o.objPtr, justAtom(h, name), v, flags: UInt32(attributes.rawValue)) >= 0
        }
    }
    /// Defines an own accessor property; getter/setter consumed (`.undefined` for none).
    @discardableResult
    public func defineAccessor(_ o: JustValue, _ name: String, getter: JustValue, setter: JustValue,
                               attributes: JustPropertyAttributes = [.configurable]) -> Bool {
        withRealm {
            guard o.isObj else { justFree(h, getter); justFree(h, setter); return false }
            return justDefineAccessor(h, o.objPtr, justAtom(h, name), getter: getter, setter: setter,
                                      flags: UInt32(attributes.rawValue & ~JustPropertyAttributes.writable.rawValue)) >= 0
        }
    }
    @discardableResult
    public func delete(_ o: JustValue, _ name: String) -> Bool {
        withRealm {
            guard o.isObj else { return true }
            return justDelete(h, o.objPtr, justAtom(h, name)) == 1
        }
    }
    public func has(_ o: JustValue, _ name: String) -> Bool {
        withRealm {
            guard o.isObj else { return false }
            return justHas(h, o.objPtr, justAtom(h, name)) == 1
        }
    }
    /// owned prototype value (`.null` for none)
    public func getPrototype(_ o: JustValue) -> JustValue {
        withRealm {
            guard o.isObj else { return .null }
            return justGetPrototypeOf(h, o.objPtr)
        }
    }
    @discardableResult
    public func setPrototype(_ o: JustValue, _ proto: JustValue) -> Bool {
        withRealm {
            guard o.isObj else { return false }
            return justSetPrototypeOf(h, o.objPtr, proto, throwOnFail: false) == 1
        }
    }

    /// host boundary; args borrowed; result owned (`.exception` = `takeException()`)
    public func call(_ f: JustValue, this: JustValue, args: [JustValue]) -> JustValue {
        withRealm {
            runtime.depth += 1; defer { runtime.depth -= 1 }
            return args.withUnsafeBufferPointer { justCall(h, f, this, $0.baseAddress, $0.count) }
        }
    }
    /// `f()` with `this` undefined and no arguments.
    public func call(_ f: JustValue) -> JustValue { call(f, this: .undefined, args: []) }
    /// `new f(...args)`; `newTarget` defaults to `f`.
    public func construct(_ f: JustValue, args: [JustValue]) -> JustValue { construct(f, args: args, newTarget: nil) }
    public func construct(_ f: JustValue, args: [JustValue], newTarget: JustValue?) -> JustValue {
        withRealm {
            runtime.depth += 1; defer { runtime.depth -= 1 }
            return args.withUnsafeBufferPointer { justConstruct(h, f, newTarget: newTarget ?? f, $0.baseAddress, $0.count) }
        }
    }

    // MARK: G5 Realms

    /// A fresh realm (own global and intrinsics) on the same heap, e.g. for an iframe.
    public func newRealm() -> JustContext {
        live()
        if let r = runtime.takePrewarmedRealm() { return runtime.makeContext(realm: r) }   // DOM-16
        return runtime.makeContext(realm: justRuntimeMakeRealm(runtime))
    }

    /// BRG-03: where this realm's console messages go (nil = dropped). Defaults to `JustRuntime.consoleSink`.
    public var consoleSink: JustConsoleSink? {
        get { justHostStateIfAny(realm)?.consoleState?.sink }
        set { live(); justSetConsoleSink(realm, newValue) }
    }

    /// BRG-05b: this realm's blob URL store (URL.createObjectURL / revokeObjectURL). nil = createObjectURL throws
    /// WebKit's "Type error", revokeObjectURL does nothing.
    public var blobURLHost: JustBlobURLHost? {
        get { justHostStateIfAny(realm)?.blobURLHost }
        set { live(); if newValue != nil || justHostStateIfAny(realm) != nil { justHostState(realm).blobURLHost = newValue } }
    }
}

/// Own-property attributes (ES descriptor bits): `[.writable, .enumerable, .configurable]` is `.all`.
nonisolated public struct JustPropertyAttributes: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let configurable = JustPropertyAttributes(rawValue: 1)
    public static let writable = JustPropertyAttributes(rawValue: 2)
    public static let enumerable = JustPropertyAttributes(rawValue: 4)
    public static let all: JustPropertyAttributes = [.configurable, .writable, .enumerable]
    /// What `obj.x = v` creates and what builtin methods have: writable + configurable.
    public static let method: JustPropertyAttributes = [.configurable, .writable]
}
