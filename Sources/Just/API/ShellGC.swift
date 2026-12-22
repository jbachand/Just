// ShellGC.swift — TEST-13: the just-cli test natives `__gc()` and `__gcStats()` (jeffjs-cli's, same names and
// JSON keys) so Tests/gcstress/*.js and the bench scripts that read the collector run on Just. Shell globals only
// (JustEngine.installShell); never on an embedder's realm. Output is deterministic: counts only, no addresses or
// timings in what the gcstress scripts print.

import Foundation

/// `__gc()`: run the cycle collector now (a native call is a VM safe point, like the poll that runs a
/// growth-triggered collection). Returns undefined.
nonisolated let justShellGCFn: JustNativeFn = { hp, _, _, _, _ in
    let h = justHeap(hp)
    _ = justRunCycleCollector(h)
    return JustValue.undefined.bits
}

/// `__gcStats()`: JSON text `{"runs","cyclesFreed","liveObjects","heapBytes","threshold"}` (jeffjs-cli's keys).
nonisolated let justShellGCStatsFn: JustNativeFn = { hp, _, _, _, _ in
    let h = justHeap(hp)
    let p = h.pointee
    let s = "{\"runs\":\(p.cycleRuns),\"cyclesFreed\":\(p.cycleFreed),\"liveObjects\":\(p.liveObjects),\"heapBytes\":\(p.bytes),\"threshold\":\(p.cycleThreshold)}"
    return justNewString(h, s).bits
}

/// Puts `__gc` / `__gcStats` on the shell global (writable, configurable; not enumerable).
nonisolated func justInstallShellGC(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>) {
    _ = justDefineValue(h, g, justAtom(h, "__gc"), justNewBuiltinFunction(h, justShellGCFn, name: justAtom(h, "__gc"), length: 0), flags: JP.wc)
    _ = justDefineValue(h, g, justAtom(h, "__gcStats"), justNewBuiltinFunction(h, justShellGCStatsFn, name: justAtom(h, "__gcStats"), length: 0), flags: JP.wc)
}
