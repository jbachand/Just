// ScriptCodeCache.swift — a host's code cache for page scripts and ES modules (AOT files, docs/JUST_BYTECODE.md).
//
// "Run a classic script" (DOM/Script.swift `justScriptRunClassic`) asks `JustRuntime.scriptCodeCache` for a bytecode
// file made by `JustBytecode.compile` from exactly this source. With one, the script runs through
// `eval(bytecode:)` (no parse, no compile; same results as from source); a file this build refuses (another engine
// build, a damaged file) is reported back and the script runs from source. Without one, the script runs from source
// and the host is told, so it can compile the text off this thread for the next load. Nothing changes when no cache
// is set (the default). `eval` / `Function` texts never come here.
//
// ES modules (`<script type="module">`, static imports, `import()`): ParseModule (Runtime/Module.swift `compile`) asks
// for a file made with `CompileOptions.module` from exactly this text and builds the same module record from it;
// loading, linking and evaluation are unchanged. The same text as a script and as a module is two different files.
//
// The host owns keying and storage. It must hand back only files its own build produced for this exact source text
// (compare the full text or a cryptographic hash, never a short one): the loader checks the container, not that the
// file matches the source.

import Foundation

nonisolated public protocol JustScriptCodeCache: AnyObject {
    /// A file from `JustBytecode.compile` for exactly `source`, or nil. Runtime thread; keep it cheap.
    func bytecode(forScript source: String, filename: String) -> Data?
    /// `source` ran from source text. `passes` are the runtime's (`JustBytecode.CompileOptions.passes`).
    /// Runtime thread: compile elsewhere.
    func scriptRanFromSource(_ source: String, filename: String, passes: JustPassSwitches)
    /// The file `bytecode(forScript:)` returned was refused before anything ran; the script ran from source.
    func bytecodeRefused(_ error: JustBytecodeError, forScript source: String, filename: String)

    /// The same three for an ES module at `url` (files from `CompileOptions.module`). The defaults cache no modules.
    func bytecode(forModule source: String, url: String) -> Data?
    func moduleCompiledFromSource(_ source: String, url: String, passes: JustPassSwitches)
    func bytecodeRefused(_ error: JustBytecodeError, forModule source: String, url: String)
}

nonisolated public extension JustScriptCodeCache {
    func bytecode(forModule source: String, url: String) -> Data? { nil }
    func moduleCompiledFromSource(_ source: String, url: String, passes: JustPassSwitches) {}
    func bytecodeRefused(_ error: JustBytecodeError, forModule source: String, url: String) {}
}

/// ParseModule through the code cache: the file's record, else a compile from source. Throws as `compileModule`.
nonisolated func justModuleCompileCached(_ h: JustHeapPtr, _ cache: (JustScriptCodeCache, JustPassSwitches)?, url: String,
                                         source: String) throws -> JustModuleCode {
    if let (c, _) = cache, let file = c.bytecode(forModule: source, url: url) {
        do throws(JustBytecodeError) {
            return try justBCWithBytes(file) { (p: UnsafeRawBufferPointer) throws(JustBytecodeError) -> JustModuleCode in
                try JustBytecodeLoader.loadModule(p, heap: h, url: url)
            }
        } catch {
            c.bytecodeRefused(error, forModule: source, url: url)
        }
    }
    let code = try JustDriver.compileModule(source, heap: h, options: JustDriverOptions(goal: .module, filename: url))
    if let (c, passes) = cache { c.moduleCompiledFromSource(source, url: url, passes: passes) }
    return code
}

/// Runs a classic script through the runtime's code cache (`justScriptRunClassic`). Owned result, as `eval`.
nonisolated func justScriptEvalCached(_ ctx: JustContext, _ cache: JustScriptCodeCache, _ source: String,
                                      filename: String, mutedErrors: Bool) -> JustValue {
    if let file = cache.bytecode(forScript: source, filename: filename) {
        do {
            return try justBCWithBytes(file) { (p: UnsafeRawBufferPointer) throws(JustBytecodeError) -> JustValue in
                try ctx.eval(bytecode: p, filename: filename, mutedErrors: mutedErrors)
            }
        } catch {
            cache.bytecodeRefused(error, forScript: source, filename: filename)
        }
    }
    let v = ctx.eval(source: source, filename: filename, mutedErrors: mutedErrors)
    cache.scriptRanFromSource(source, filename: filename, passes: ctx.owner.options.passes)
    return v
}
