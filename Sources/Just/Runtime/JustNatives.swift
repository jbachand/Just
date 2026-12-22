// JustNatives.swift
// Just (docs/JUST.md §3d): native functions on the Just
// native-call ABI v2 (JustNativeFn, Runtime/Native.swift): `__mark` and the global value properties.
// Math moved to Builtins/Math.swift (BLT-22).

import Foundation

/// `__mark()`: a native no-op, the single-step profiler's marker (bench/just/step.sh breaks on justMarkerHit).
nonisolated let justMarkNative: JustNativeFn = { _, _, _, _, _ in
    justMarkerHit()
    return JustValue.undefined.bits
}

/// Installs `__mark` and the global value properties (undefined, NaN, Infinity) on the current realm's global.
/// Math itself is the BLT-22 family (installed by justRealmInit); the name stays for the existing callers/tests.
nonisolated func justInstallMath(_ h: JustHeapPtr) {
    let global = justGlobal(h)
    justSetOwn(h, global, JA.__mark, justNewNative(h, justMarkNative, name: JA.__mark, length: 0), flags: UInt8(JP.wc))
    // The global value properties (ES 19.1): undefined, NaN, Infinity — non-writable, non-enumerable, non-configurable.
    // Owned by BLT-21's justGlobalValuesFamily (installed by justRealmInit in JSC order); only a realm made without
    // the registered families still gets them here.
    if justShapeFind(global.pointee.shape, JA.NaN) < 0 {
        justSetOwn(h, global, JA.undefined, .undefined, flags: 0)
        justSetOwn(h, global, JA.NaN, .double(.nan), flags: 0)
        justSetOwn(h, global, JA.Infinity, .double(.infinity), flags: 0)
    }
}
