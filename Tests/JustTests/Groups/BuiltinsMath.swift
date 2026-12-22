// BuiltinsMath.swift: TEST-04. Port of JeffJSTestRunner.swift groups (Math 4277 = group, JeffJS line).
// Expected values are JeffJS's, unchanged; cases Just fails today are listed in BuiltinsKnownFailures.swift.

import Foundation
@testable import Just

final class JustBuiltinsMathGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("Math", { $0.runBuiltinsGroup("Math") { $0.testMath() } })
        ]
    }
}

extension JustTestRunner {
    mutating func testMath() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // Math constants
        evalCheckDouble(ctx, "Math.PI", expect: .pi, tolerance: 1e-10)
        evalCheckDouble(ctx, "Math.E", expect: M_E, tolerance: 1e-10)
        evalCheckDouble(ctx, "Math.LN2", expect: M_LN2, tolerance: 1e-10)
        evalCheckDouble(ctx, "Math.LN10", expect: log(10), tolerance: 1e-10)
        evalCheckDouble(ctx, "Math.SQRT2", expect: sqrt(2), tolerance: 1e-10)

        // Math.abs
        evalCheck(ctx, "Math.abs(-5)", expectInt: 5)
        evalCheck(ctx, "Math.abs(5)", expectInt: 5)
        evalCheck(ctx, "Math.abs(0)", expectInt: 0)

        // Math.floor / ceil / round / trunc
        evalCheck(ctx, "Math.floor(3.7)", expectInt: 3)
        evalCheck(ctx, "Math.floor(-3.2)", expectInt: -4)
        evalCheck(ctx, "Math.ceil(3.2)", expectInt: 4)
        evalCheck(ctx, "Math.ceil(-3.7)", expectInt: -3)
        evalCheck(ctx, "Math.round(3.5)", expectInt: 4)
        evalCheck(ctx, "Math.round(3.4)", expectInt: 3)
        evalCheck(ctx, "Math.trunc(3.7)", expectInt: 3)
        evalCheck(ctx, "Math.trunc(-3.7)", expectInt: -3)

        // Math.max / min
        evalCheck(ctx, "Math.max(1, 2, 3)", expectInt: 3)
        evalCheck(ctx, "Math.min(1, 2, 3)", expectInt: 1)
        evalCheckDouble(ctx, "Math.max()", expect: -.infinity) // -Infinity per spec

        // Math.pow / sqrt / cbrt
        evalCheck(ctx, "Math.pow(2, 10)", expectInt: 1024)
        evalCheckDouble(ctx, "Math.sqrt(9)", expect: 3.0, tolerance: 1e-10)
        evalCheckDouble(ctx, "Math.cbrt(27)", expect: 3.0, tolerance: 1e-10)

        // Math.log / log2 / log10
        evalCheckDouble(ctx, "Math.log(Math.E)", expect: 1.0, tolerance: 1e-10)
        evalCheckDouble(ctx, "Math.log2(8)", expect: 3.0, tolerance: 1e-10)
        evalCheckDouble(ctx, "Math.log10(1000)", expect: 3.0, tolerance: 1e-10)

        // Math.sin / cos / tan
        evalCheckDouble(ctx, "Math.sin(0)", expect: 0.0, tolerance: 1e-10)
        evalCheckDouble(ctx, "Math.cos(0)", expect: 1.0, tolerance: 1e-10)
        evalCheckDouble(ctx, "Math.tan(0)", expect: 0.0, tolerance: 1e-10)

        // Math.sign
        evalCheck(ctx, "Math.sign(42)", expectInt: 1)
        evalCheck(ctx, "Math.sign(-42)", expectInt: -1)
        evalCheck(ctx, "Math.sign(0)", expectInt: 0)

        // Math.clz32
        evalCheck(ctx, "Math.clz32(1)", expectInt: 31)
        evalCheck(ctx, "Math.clz32(0)", expectInt: 32)

        // Math.random
        evalCheckBool(ctx, "var r = Math.random(); r >= 0 && r < 1", expect: true)

        // Math.hypot
        evalCheckDouble(ctx, "Math.hypot(3, 4)", expect: 5.0, tolerance: 1e-10)

        // Math.fround
        evalCheckBool(ctx, "Math.fround(1.337) !== 1.337", expect: true) // 32-bit precision
    }
}
