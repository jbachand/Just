// MathNatives.swift — BLT-22: the Math natives on ABI v2 (args borrowed in place, result owned).
// Hot shape: an int or double argument is read straight off argv with no call; anything else goes through
// ToNumber (valueOf side effects, Symbol/BigInt TypeErrors come from justToNumber) and an exception returns
// `.exception`. Results are canonical numbers (`justNumber`: Int32 when integral and not -0).

import Foundation

/// The numeric value of argument `i` (ToNumber), false = an exception is pending. Reads `argv` afresh each call, so a
/// valueOf that runs JS between two arguments is harmless.
@inline(__always) nonisolated func justMathArg(_ hp: UnsafeMutableRawPointer, _ argv: UnsafeMutableRawPointer, _ argc: Int32,
                                               _ i: Int, _ out: inout Double) -> Bool {
    let v = justArg(argv, argc, i)
    if v.isInt { out = Double(v.int32); return true }
    if v.isDouble { out = v.dbl; return true }
    return justMathArgSlow(hp, v, &out)
}
@inline(never) nonisolated func justMathArgSlow(_ hp: UnsafeMutableRawPointer, _ v: JustValue, _ out: inout Double) -> Bool {
    guard let d = justToNumber(justHeap(hp), v) else { return false }
    out = d
    return true
}

@inline(__always) nonisolated private func justMathUnary(_ hp: UnsafeMutableRawPointer, _ argv: UnsafeMutableRawPointer,
                                                         _ argc: Int32, _ f: (Double) -> Double) -> UInt64 {
    let v = justArg(argv, argc, 0)
    if v.isInt { return justNumber(f(Double(v.int32))).bits }
    if v.isDouble { return justNumber(f(v.dbl)).bits }
    var x = 0.0
    guard justMathArgSlow(hp, v, &x) else { return JustValue.exception.bits }
    return justNumber(f(x)).bits
}
/// As justMathUnary with an Int32 case that skips the double round trip (the argument is read once).
@inline(__always) nonisolated private func justMathUnaryI(_ hp: UnsafeMutableRawPointer, _ argv: UnsafeMutableRawPointer,
                                                          _ argc: Int32, _ i: (JustValue) -> UInt64,
                                                          _ f: (Double) -> Double) -> UInt64 {
    let v = justArg(argv, argc, 0)
    if v.isInt { return i(v) }
    if v.isDouble { return justNumber(f(v.dbl)).bits }
    var x = 0.0
    guard justMathArgSlow(hp, v, &x) else { return JustValue.exception.bits }
    return justNumber(f(x)).bits
}

nonisolated let justMathAbs: JustNativeFn = { hp, _, argv, argc, _ in
    justMathUnaryI(hp, argv, argc, { v in
        let x = v.int32
        return x == Int32.min ? JustValue.double(2147483648).bits : JustValue.int(x < 0 ? -x : x).bits
    }) { Swift.abs($0) }
}
nonisolated let justMathFloor: JustNativeFn = { hp, _, argv, argc, _ in justMathUnaryI(hp, argv, argc, { $0.bits }) { $0.rounded(.down) } }
nonisolated let justMathCeil: JustNativeFn = { hp, _, argv, argc, _ in justMathUnaryI(hp, argv, argc, { $0.bits }) { $0.rounded(.up) } }
nonisolated let justMathTrunc: JustNativeFn = { hp, _, argv, argc, _ in justMathUnaryI(hp, argv, argc, { $0.bits }) { $0.rounded(.towardZero) } }
nonisolated let justMathRound: JustNativeFn = { hp, _, argv, argc, _ in justMathUnaryI(hp, argv, argc, { $0.bits }) { JustMathCore.round($0) } }
nonisolated let justMathSqrt: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { $0.squareRoot() } }
nonisolated let justMathSign: JustNativeFn = { hp, _, argv, argc, _ in
    justMathUnaryI(hp, argv, argc, { v in JustValue.int(v.int32 > 0 ? 1 : (v.int32 < 0 ? -1 : 0)).bits }) { $0 > 0 ? 1 : ($0 < 0 ? -1 : $0) }
}
nonisolated let justMathFround: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Double(Float($0)) } }
nonisolated let justMathF16round: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { JustMathCore.f16round($0) } }

// libm-backed (the same Darwin libm JSC calls).
nonisolated let justMathSin: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.sin($0) } }
nonisolated let justMathCos: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.cos($0) } }
nonisolated let justMathTan: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.tan($0) } }
nonisolated let justMathAsin: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.asin($0) } }
nonisolated let justMathAcos: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.acos($0) } }
nonisolated let justMathAtan: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.atan($0) } }
nonisolated let justMathSinh: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.sinh($0) } }
nonisolated let justMathCosh: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.cosh($0) } }
nonisolated let justMathTanh: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.tanh($0) } }
nonisolated let justMathAsinh: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.asinh($0) } }
nonisolated let justMathAcosh: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.acosh($0) } }
nonisolated let justMathAtanh: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.atanh($0) } }
nonisolated let justMathExp: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.exp($0) } }
nonisolated let justMathExpm1: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.expm1($0) } }
nonisolated let justMathLog: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.log($0) } }
nonisolated let justMathLog1p: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.log1p($0) } }
nonisolated let justMathLog2: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.log2($0) } }
nonisolated let justMathLog10: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.log10($0) } }
nonisolated let justMathCbrt: JustNativeFn = { hp, _, argv, argc, _ in justMathUnary(hp, argv, argc) { Foundation.cbrt($0) } }

// MARK: two arguments

@inline(__always) nonisolated private func justMathBinary(_ hp: UnsafeMutableRawPointer, _ argv: UnsafeMutableRawPointer,
                                                          _ argc: Int32, _ f: (Double, Double) -> Double) -> UInt64 {
    var x = 0.0, y = 0.0
    guard justMathArg(hp, argv, argc, 0, &x), justMathArg(hp, argv, argc, 1, &y) else { return JustValue.exception.bits }
    return justNumber(f(x, y)).bits
}
nonisolated let justMathAtan2: JustNativeFn = { hp, _, argv, argc, _ in justMathBinary(hp, argv, argc) { Foundation.atan2($0, $1) } }
nonisolated let justMathPow: JustNativeFn = { hp, _, argv, argc, _ in justMathBinary(hp, argv, argc) { JustMathCore.pow($0, $1) } }

nonisolated let justMathImul: JustNativeFn = { hp, _, argv, argc, _ in
    let a = justArg(argv, argc, 0), b = justArg(argv, argc, 1)
    if a.isInt && b.isInt { return JustValue.int(a.int32 &* b.int32).bits }
    let h = justHeap(hp)
    guard let x = justToInt32(h, a), let y = justToInt32(h, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
    return JustValue.int(x &* y).bits
}
nonisolated let justMathClz32: JustNativeFn = { hp, _, argv, argc, _ in
    let a = justArg(argv, argc, 0)
    if a.isInt { return JustValue.int(JustMathCore.clz32(UInt32(bitPattern: a.int32))).bits }
    guard let x = justToInt32(justHeap(hp), a) else { return JustValue.exception.bits }
    return JustValue.int(JustMathCore.clz32(UInt32(bitPattern: x))).bits
}

// MARK: variadic

nonisolated let justMathMax: JustNativeFn = { hp, _, argv, argc, _ in
    if argc == 2 {
        let a = justArg(argv, argc, 0), b = justArg(argv, argc, 1)
        if a.isInt && b.isInt { return a.int32 >= b.int32 ? a.bits : b.bits }
    }
    var r = -Double.infinity, nan = false, d = 0.0
    for i in 0..<justArgc(argc) {
        guard justMathArg(hp, argv, argc, i, &d) else { return JustValue.exception.bits }
        if d.isNaN { nan = true } else if d > r || (d == 0 && r == 0 && r.sign == .minus) { r = d }
    }
    return nan ? JustValue.double(.nan).bits : justNumber(r).bits
}
nonisolated let justMathMin: JustNativeFn = { hp, _, argv, argc, _ in
    if argc == 2 {
        let a = justArg(argv, argc, 0), b = justArg(argv, argc, 1)
        if a.isInt && b.isInt { return a.int32 <= b.int32 ? a.bits : b.bits }
    }
    var r = Double.infinity, nan = false, d = 0.0
    for i in 0..<justArgc(argc) {
        guard justMathArg(hp, argv, argc, i, &d) else { return JustValue.exception.bits }
        if d.isNaN { nan = true } else if d < r || (d == 0 && r == 0 && d.sign == .minus) { r = d }
    }
    return nan ? JustValue.double(.nan).bits : justNumber(r).bits
}
nonisolated let justMathHypot: JustNativeFn = { hp, _, argv, argc, _ in
    let n = justArgc(argc)
    if n == 0 { return JustValue.int(0).bits }
    return withUnsafeTemporaryAllocation(of: Double.self, capacity: n) { buf -> UInt64 in
        for i in 0..<n {
            var d = 0.0
            guard justMathArg(hp, argv, argc, i, &d) else { return JustValue.exception.bits }
            buf[i] = d
        }
        return justNumber(JustMathCore.hypot(UnsafeBufferPointer(buf))).bits
    }
}

// MARK: random

nonisolated let justMathRandom: JustNativeFn = { hp, _, _, _, callee in
    let realm = justRealmOf(justHeap(hp), callee)
    return justNumber(withUnsafeMutablePointer(to: &realm.pointee.random) { JustMathCore.random($0) }).bits
}
