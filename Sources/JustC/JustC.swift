// JustC — a plain C ABI over Just's Swift embedding API, for hosts that are not Swift: the Android JNI glue
// (Sources/JustJNI, used by the Kotlin class dev.just.JustRuntime in android/kotlin), and any C / C++ / Rust caller.
//
// Contract (same as the Swift API): a runtime belongs to the thread that created it; every call on it comes from that
// thread. Strings cross as UTF-8; strings returned to the caller are malloc'ed and freed with just_string_free.
import Foundation
import Just

/// A native function registered from C: gets UTF-8 argument strings (NULL for undefined / null / symbols), returns a
/// malloc'ed UTF-8 result (NULL = undefined). Setting *isError = 1 throws the result's text as an Error.
public typealias JustCFunction = @convention(c) (
    _ userData: UnsafeMutableRawPointer?, _ args: UnsafePointer<UnsafePointer<CChar>?>?, _ argc: Int32,
    _ isError: UnsafeMutablePointer<Int32>?) -> UnsafeMutablePointer<CChar>?

/// A console message from script (console.log and friends): level 0 log, 1 info, 2 warn, 3 error, 4 debug.
public typealias JustCConsole = @convention(c) (_ userData: UnsafeMutableRawPointer?, _ level: Int32,
                                                _ text: UnsafePointer<CChar>?) -> Void

nonisolated final class JustCRuntime {
    let runtime: JustRuntime
    let context: JustContext
    init(scope: Int32) {
        var o = JustOptions()
        o.globalScope = scope == 2 ? .window : (scope == 1 ? .worker : .none)
        runtime = JustRuntime(options: o)
        context = runtime.newContext()
        if !context.has(context.global, "setTimeout") { context.installTimers() }
        if scope == 0 {
            // jsc's shell surface: print(...) to stdout, as in the benchmark harness.
            context.registerNativeFunction("print", length: 1) { c, _, a in
                print(a.map { c.string(of: $0) ?? "" }.joined(separator: " "))
                return .undefined
            }
        }
    }
}

nonisolated func justCDup(_ s: String) -> UnsafeMutablePointer<CChar>? { strdup(s) }

nonisolated func justCBox(_ p: OpaquePointer?) -> JustCRuntime? {
    guard let p else { return nil }
    return Unmanaged<JustCRuntime>.fromOpaque(UnsafeRawPointer(p)).takeUnretainedValue()
}

/// The engine version, e.g. "0.2.0" (static storage; do not free).
@_cdecl("just_version")
public func just_version() -> UnsafePointer<CChar> {
    UnsafePointer(justCVersion)
}
nonisolated(unsafe) private let justCVersion: UnsafeMutablePointer<CChar> = strdup(JustVersion.string)!

/// New runtime + context on the calling thread. scope: 0 = ECMAScript only (+ print), 1 = worker, 2 = window.
@_cdecl("just_runtime_new")
public func just_runtime_new(_ scope: Int32) -> OpaquePointer {
    OpaquePointer(Unmanaged.passRetained(JustCRuntime(scope: scope)).toOpaque())
}

@_cdecl("just_runtime_free")
public func just_runtime_free(_ rt: OpaquePointer?) {
    guard let rt else { return }
    let box = Unmanaged<JustCRuntime>.fromOpaque(UnsafeRawPointer(rt))
    box.takeUnretainedValue().runtime.teardown()
    box.release()
}

/// Runs `source`. mode 0: *out = String(completion value) (NULL for undefined); mode 1: *out = JSON.stringify of it.
/// Returns 0 on success, 1 when the script threw (*out = "Name: message"), -1 on a bad handle.
@_cdecl("just_eval")
public func just_eval(_ rt: OpaquePointer?, _ source: UnsafePointer<CChar>?, _ filename: UnsafePointer<CChar>?, _ mode: Int32,
                      _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    guard let r = justCBox(rt), let source else { return -1 }
    let c = r.context
    out?.pointee = nil
    let v = c.eval(source: String(cString: source), filename: filename.map { String(cString: $0) } ?? "<eval>")
    return justCFinish(c, v, mode, out)
}

/// Runs timers, tasks and microtasks until nothing is left. Returns the number of turns run.
@_cdecl("just_run_loop")
public func just_run_loop(_ rt: OpaquePointer?) -> Int32 {
    guard let r = justCBox(rt) else { return -1 }
    return Int32(clamping: r.runtime.runLoop())
}

/// Registers a global function `name` that calls `fn(userData, args, argc, &isError)`.
@_cdecl("just_register_function")
public func just_register_function(_ rt: OpaquePointer?, _ name: UnsafePointer<CChar>?, _ fn: JustCFunction?,
                                   _ userData: UnsafeMutableRawPointer?) -> Int32 {
    guard let r = justCBox(rt), let name, let fn else { return -1 }
    r.context.registerNativeFunction(String(cString: name), length: 0) { c, _, a in
        var strings: [UnsafeMutablePointer<CChar>?] = a.map { v in v.isUndefined || v.isNull ? nil : c.string(of: v).flatMap(justCDup) }
        defer { for s in strings { free(s) } }
        var isError: Int32 = 0
        let result = strings.withUnsafeMutableBufferPointer { buf -> UnsafeMutablePointer<CChar>? in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: max(buf.count, 1)) {
                fn(userData, buf.count == 0 ? nil : UnsafePointer($0), Int32(buf.count), &isError)
            }
        }
        guard let result else { return isError != 0 ? c.throwError("Error") : .undefined }
        defer { free(result) }
        let text = String(cString: result)
        return isError != 0 ? c.throwError(text) : c.string(text)
    }
    return 0
}

/// Sends console messages to `fn` (replaces the previous sink; NULL removes it).
@_cdecl("just_set_console")
public func just_set_console(_ rt: OpaquePointer?, _ fn: JustCConsole?, _ userData: UnsafeMutableRawPointer?) -> Int32 {
    guard let r = justCBox(rt) else { return -1 }
    guard let fn else { r.runtime.consoleSink = nil; return 0 }
    nonisolated(unsafe) let ud = userData
    r.runtime.consoleSink = { m in
        let level: Int32
        switch m.level {
        case .log: level = 0
        case .info: level = 1
        case .warning: level = 2
        case .error: level = 3
        case .debug: level = 4
        }
        m.text.withCString { fn(ud, level, $0) }
    }
    return 0
}

@_cdecl("just_string_free")
public func just_string_free(_ s: UnsafeMutablePointer<CChar>?) { free(s) }

// MARK: - Ahead-of-time bytecode (.justbc)

/// Compiles `source` to a `.justbc` image (`just --compile`). Returns 0 and *out / *outLen (malloc'ed, free with
/// just_string_free), or 1 and *out = the error text (a SyntaxError or why it cannot be compiled).
@_cdecl("just_compile")
public func just_compile(_ source: UnsafePointer<CChar>?, _ filename: UnsafePointer<CChar>?, _ strict: Int32,
                         _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ outLen: UnsafeMutablePointer<Int>?) -> Int32 {
    guard let source else { return -1 }
    var o = JustBytecode.CompileOptions()
    if let filename { o.filename = String(cString: filename) }
    o.strict = strict != 0
    do {
        let data = try JustBytecode.compile(source: String(cString: source), options: o)
        let p = malloc(max(data.count, 1))!.assumingMemoryBound(to: CChar.self)
        data.withUnsafeBytes { memcpy(p, $0.baseAddress!, data.count) }
        out?.pointee = p; outLen?.pointee = data.count
        return 0
    } catch {
        out?.pointee = justCDup("\(error)"); outLen?.pointee = 0
        return 1
    }
}

/// Runs a `.justbc` image (from just_compile or `just --compile`, same engine build only). Same results as just_eval;
/// a file from another engine build returns 1 with "Just bytecode: compiled by engine build ...".
@_cdecl("just_eval_bytecode")
public func just_eval_bytecode(_ rt: OpaquePointer?, _ bytes: UnsafeRawPointer?, _ len: Int, _ filename: UnsafePointer<CChar>?,
                               _ mode: Int32, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    guard let r = justCBox(rt), let bytes else { return -1 }
    let c = r.context
    out?.pointee = nil
    let v: JustValue
    do {
        v = try c.eval(bytecode: UnsafeRawBufferPointer(start: bytes, count: len), filename: filename.map { String(cString: $0) })
    } catch {
        out?.pointee = justCDup(error.description); return 1
    }
    return justCFinish(c, v, mode, out)
}

/// The engine build a `.justbc` file must come from, as 16 hex digits (static storage).
@_cdecl("just_bytecode_engine_identity")
public func just_bytecode_engine_identity() -> UnsafePointer<CChar> { UnsafePointer(justCIdentity) }
nonisolated(unsafe) private let justCIdentity: UnsafeMutablePointer<CChar> =
    strdup(String(JustBytecode.engineIdentity, radix: 16))!

/// Shared tail of just_eval / just_eval_bytecode: exception text, or the value as String / JSON.
nonisolated func justCFinish(_ c: JustContext, _ v: JustValue, _ mode: Int32,
                             _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    if v.isException {
        let e = c.takeException()
        out?.pointee = justCDup2(c.errorText(e) ?? "Error")
        c.release(e)
        return 1
    }
    defer { c.release(v) }
    if mode == 1 {
        let json = c.get(c.global, "JSON"), stringify = c.get(json, "stringify")
        let s = c.call(stringify, this: json, args: [v])
        c.release(stringify); c.release(json)
        if s.isException {
            let e = c.takeException(); out?.pointee = justCDup2(c.errorText(e) ?? "Error"); c.release(e)
            return 1
        }
        if !s.isUndefined { out?.pointee = justCDup2(c.string(of: s) ?? "") }
        c.release(s)
        return 0
    }
    if !v.isUndefined { out?.pointee = c.string(of: v).flatMap(justCDup2) }
    return 0
}
nonisolated func justCDup2(_ s: String) -> UnsafeMutablePointer<CChar>? { strdup(s) }
