// JustC — a plain C ABI over Just's Swift embedding API, for hosts that are not Swift: the Android JNI glue
// (Sources/JustJNI, used by the Kotlin class dev.just.JustRuntime in android/kotlin), and any C / C++ / Rust caller.
//
// Contract (same as the Swift API): a runtime belongs to the thread that created it; every call on it comes from that
// thread. Strings cross as UTF-8; strings returned to the caller are malloc'ed and freed with just_string_free.
// The `_n` functions take and return lengths, so text with U+0000 in it crosses whole; the others stop at the first NUL.
// Text that is not valid UTF-8 is read with U+FFFD replacements; JS strings with lone surrogates come out the same way.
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

nonisolated func justCDup(_ s: String) -> UnsafeMutablePointer<CChar>? { justCDupN(s, nil) }

/// A malloc'ed, NUL-terminated copy of `s`'s UTF-8 (which may itself hold NULs), its byte count in *len.
nonisolated func justCDupN(_ s: String, _ len: UnsafeMutablePointer<Int>?) -> UnsafeMutablePointer<CChar>? {
    var s = s
    return s.withUTF8 { u in
        let p = malloc(u.count + 1)!.assumingMemoryBound(to: CChar.self)
        if u.count > 0 { memcpy(p, u.baseAddress!, u.count) }
        p[u.count] = 0
        len?.pointee = u.count
        return p
    }
}

/// `len` bytes of UTF-8 at `p` (NULs included); a negative length = up to the first NUL.
nonisolated func justCString(_ p: UnsafePointer<CChar>, _ len: Int) -> String {
    if len < 0 { return String(cString: p) }
    return String(decoding: UnsafeRawBufferPointer(start: p, count: len), as: UTF8.self)
}

nonisolated func justCBox(_ p: OpaquePointer?) -> JustCRuntime? {
    guard let p else { return nil }
    return Unmanaged<JustCRuntime>.fromOpaque(UnsafeRawPointer(p)).takeUnretainedValue()
}

/// The engine version, e.g. "0.3.0" (static storage; do not free).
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
    just_eval_n(rt, source, -1, filename, mode, out, nil)
}

/// just_eval with lengths: `sourceLen` bytes of source (-1 = NUL-terminated), the result's byte count in *outLen.
@_cdecl("just_eval_n")
public func just_eval_n(_ rt: OpaquePointer?, _ source: UnsafePointer<CChar>?, _ sourceLen: Int, _ filename: UnsafePointer<CChar>?,
                        _ mode: Int32, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?,
                        _ outLen: UnsafeMutablePointer<Int>?) -> Int32 {
    guard let r = justCBox(rt), let source else { return -1 }
    let c = r.context
    out?.pointee = nil; outLen?.pointee = 0
    let v = c.eval(source: justCString(source, sourceLen), filename: filename.map { String(cString: $0) } ?? "<eval>")
    return justCFinish(c, v, mode, out, outLen)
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
    nonisolated(unsafe) let ud = userData
    justCRegister(r, name) { args, _, argc, outLen, isError in
        let p = fn(ud, args, argc, isError)
        if let p { outLen.pointee = strlen(p) }
        return p
    }
    return 0
}

/// A native function with lengths: args[i] is lens[i] bytes of UTF-8 (NULL = undefined / null / symbol); the result
/// (malloc'ed, NULL = undefined) is *outLen bytes. Setting *isError = 1 throws the result's text as an Error.
public typealias JustCFunctionN = @convention(c) (
    _ userData: UnsafeMutableRawPointer?, _ args: UnsafePointer<UnsafePointer<CChar>?>?, _ lens: UnsafePointer<Int>?,
    _ argc: Int32, _ outLen: UnsafeMutablePointer<Int>?, _ isError: UnsafeMutablePointer<Int32>?) -> UnsafeMutablePointer<CChar>?

/// just_register_function with lengths, so arguments and results may hold U+0000.
@_cdecl("just_register_function_n")
public func just_register_function_n(_ rt: OpaquePointer?, _ name: UnsafePointer<CChar>?, _ fn: JustCFunctionN?,
                                     _ userData: UnsafeMutableRawPointer?) -> Int32 {
    guard let r = justCBox(rt), let name, let fn else { return -1 }
    nonisolated(unsafe) let ud = userData
    justCRegister(r, name) { args, lens, argc, outLen, isError in fn(ud, args, lens, argc, outLen, isError) }
    return 0
}

nonisolated private func justCRegister(_ r: JustCRuntime, _ name: UnsafePointer<CChar>,
    _ call: @escaping (UnsafePointer<UnsafePointer<CChar>?>?, UnsafePointer<Int>?, Int32, UnsafeMutablePointer<Int>,
                       UnsafeMutablePointer<Int32>) -> UnsafeMutablePointer<CChar>?) {
    r.context.registerNativeFunction(String(cString: name), length: 0) { c, _, a in
        var lens = [Int](repeating: 0, count: a.count)
        var strings: [UnsafeMutablePointer<CChar>?] = a.indices.map { i in
            let v = a[i]
            return v.isUndefined || v.isNull ? nil : c.string(of: v).flatMap { justCDupN($0, &lens[i]) }
        }
        defer { for s in strings { free(s) } }
        var isError: Int32 = 0, outLen = 0
        let result = strings.withUnsafeMutableBufferPointer { buf -> UnsafeMutablePointer<CChar>? in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: max(buf.count, 1)) { args in
                lens.withUnsafeBufferPointer { l in
                    call(buf.count == 0 ? nil : UnsafePointer(args), l.baseAddress, Int32(buf.count), &outLen, &isError)
                }
            }
        }
        guard let result else { return isError != 0 ? c.throwError("Error") : .undefined }
        defer { free(result) }
        let text = justCString(result, outLen)
        return isError != 0 ? c.throwError(text) : c.string(text)
    }
}

/// Sends console messages to `fn` (replaces the previous sink; NULL removes it).
@_cdecl("just_set_console")
public func just_set_console(_ rt: OpaquePointer?, _ fn: JustCConsole?, _ userData: UnsafeMutableRawPointer?) -> Int32 {
    guard let r = justCBox(rt) else { return -1 }
    guard let fn else { r.runtime.consoleSink = nil; return 0 }
    nonisolated(unsafe) let ud = userData
    justCSetConsole(r) { level, text in text.withCString { fn(ud, level, $0) } }
    return 0
}

/// A console message with its byte count, so text with U+0000 in it arrives whole.
public typealias JustCConsoleN = @convention(c) (_ userData: UnsafeMutableRawPointer?, _ level: Int32,
                                                 _ text: UnsafePointer<CChar>?, _ len: Int) -> Void

/// just_set_console with lengths.
@_cdecl("just_set_console_n")
public func just_set_console_n(_ rt: OpaquePointer?, _ fn: JustCConsoleN?, _ userData: UnsafeMutableRawPointer?) -> Int32 {
    guard let r = justCBox(rt) else { return -1 }
    guard let fn else { r.runtime.consoleSink = nil; return 0 }
    nonisolated(unsafe) let ud = userData
    justCSetConsole(r) { level, text in
        var t = text
        t.withUTF8 { u in u.withMemoryRebound(to: CChar.self) { b in
            if let base = b.baseAddress { fn(ud, level, base, b.count) } else { "".withCString { fn(ud, level, $0, 0) } }
        } }
    }
    return 0
}

nonisolated private func justCSetConsole(_ r: JustCRuntime, _ send: @escaping (Int32, String) -> Void) {
    r.runtime.consoleSink = { m in
        let level: Int32
        switch m.level {
        case .log: level = 0
        case .info: level = 1
        case .warning: level = 2
        case .error: level = 3
        case .debug: level = 4
        }
        send(level, m.text)
    }
}

@_cdecl("just_string_free")
public func just_string_free(_ s: UnsafeMutablePointer<CChar>?) { free(s) }

// MARK: - Ahead-of-time bytecode (.justbc)

/// Compiles `source` to a `.justbc` image (`just --compile`). Returns 0 and *out / *outLen (malloc'ed, free with
/// just_string_free), or 1 and *out = the error text (a SyntaxError or why it cannot be compiled).
@_cdecl("just_compile")
public func just_compile(_ source: UnsafePointer<CChar>?, _ filename: UnsafePointer<CChar>?, _ strict: Int32,
                         _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ outLen: UnsafeMutablePointer<Int>?) -> Int32 {
    just_compile_n(source, -1, filename, strict, out, outLen)
}

/// just_compile with the source's byte count (-1 = NUL-terminated); an error's byte count is in *outLen.
@_cdecl("just_compile_n")
public func just_compile_n(_ source: UnsafePointer<CChar>?, _ sourceLen: Int, _ filename: UnsafePointer<CChar>?, _ strict: Int32,
                           _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ outLen: UnsafeMutablePointer<Int>?) -> Int32 {
    guard let source else { return -1 }
    var o = JustBytecode.CompileOptions()
    if let filename { o.filename = String(cString: filename) }
    o.strict = strict != 0
    do {
        let data = try JustBytecode.compile(source: justCString(source, sourceLen), options: o)
        let p = malloc(max(data.count, 1))!.assumingMemoryBound(to: CChar.self)
        data.withUnsafeBytes { memcpy(p, $0.baseAddress!, data.count) }
        out?.pointee = p; outLen?.pointee = data.count
        return 0
    } catch {
        out?.pointee = justCDupN("\(error)", outLen)
        return 1
    }
}

/// Runs a `.justbc` image (from just_compile or `just --compile`). Same results as just_eval. A file of another
/// instruction set runs the source stored in it; with its source stripped it returns 1 with "Just bytecode: the file
/// needs instruction set ...".
@_cdecl("just_eval_bytecode")
public func just_eval_bytecode(_ rt: OpaquePointer?, _ bytes: UnsafeRawPointer?, _ len: Int, _ filename: UnsafePointer<CChar>?,
                               _ mode: Int32, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    just_eval_bytecode_n(rt, bytes, len, filename, mode, out, nil)
}

/// just_eval_bytecode with the result's byte count in *outLen.
@_cdecl("just_eval_bytecode_n")
public func just_eval_bytecode_n(_ rt: OpaquePointer?, _ bytes: UnsafeRawPointer?, _ len: Int, _ filename: UnsafePointer<CChar>?,
                                 _ mode: Int32, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?,
                                 _ outLen: UnsafeMutablePointer<Int>?) -> Int32 {
    guard let r = justCBox(rt), let bytes else { return -1 }
    let c = r.context
    out?.pointee = nil; outLen?.pointee = 0
    let v: JustValue
    do {
        v = try c.eval(bytecode: UnsafeRawBufferPointer(start: bytes, count: len), filename: filename.map { String(cString: $0) })
    } catch {
        out?.pointee = justCDupN(error.description, outLen); return 1
    }
    return justCFinish(c, v, mode, out, outLen)
}

/// The instruction set this build runs, "major.minor" (static storage). A `.justbc` file runs here when its ISA has
/// the same major and a minor no newer than this.
@_cdecl("just_bytecode_isa")
public func just_bytecode_isa() -> UnsafePointer<CChar> { UnsafePointer(justCISA) }
nonisolated(unsafe) private let justCISA: UnsafeMutablePointer<CChar> = strdup(JustBytecode.isa)!

/// Shared tail of just_eval / just_eval_bytecode: exception text, or the value as String / JSON (byte count in *outLen).
nonisolated func justCFinish(_ c: JustContext, _ v: JustValue, _ mode: Int32,
                             _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ outLen: UnsafeMutablePointer<Int>? = nil) -> Int32 {
    if v.isException {
        let e = c.takeException()
        out?.pointee = justCDupN(c.errorText(e) ?? "Error", outLen)
        c.release(e)
        return 1
    }
    defer { c.release(v) }
    if mode == 1 {
        let json = c.get(c.global, "JSON"), stringify = c.get(json, "stringify")
        let s = c.call(stringify, this: json, args: [v])
        c.release(stringify); c.release(json)
        if s.isException {
            let e = c.takeException(); out?.pointee = justCDupN(c.errorText(e) ?? "Error", outLen); c.release(e)
            return 1
        }
        if !s.isUndefined { out?.pointee = justCDupN(c.string(of: s) ?? "", outLen) }
        c.release(s)
        return 0
    }
    if !v.isUndefined, let t = c.string(of: v) { out?.pointee = justCDupN(t, outLen) }
    return 0
}
