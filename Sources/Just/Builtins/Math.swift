// Math.swift — BLT-22: the Math namespace object as a BLT-00 family. Order and attributes are jsc's
// (Golden/intrinsics.jsc.txt): the eight constants {---}, then the methods in JSC's registration order (not
// alphabetical: acosh/asinh/atanh follow atan, imul/f16round/sumPrecise come last), then @@toStringTag {C}.
// Natives: MathNatives.swift (+ MathSumNative.swift), kernels: MathCore.swift / MathSum.swift.

import Foundation

nonisolated private func justMathMethod(_ n: StaticString, _ len: UInt8, _ f: JustNativeFn) -> JustMember {
    .method(.name(n), len: len, f)
}

nonisolated let justMathFamily = JustFamily(
    protoSlot: nil, ctorSlot: .mathObject, protoProto: nil, ctorProto: .objectProto, instanceClass: nil,
    ctor: nil, globalName: .name("Math"),
    statics: [
        .constant(.name("E"), .double(2.718281828459045)),
        .constant(.name("LN2"), .double(0.6931471805599453)),
        .constant(.name("LN10"), .double(2.302585092994046)),
        .constant(.name("LOG2E"), .double(1.4426950408889634)),
        .constant(.name("LOG10E"), .double(0.4342944819032518)),
        .constant(.name("PI"), .double(3.141592653589793)),
        .constant(.name("SQRT1_2"), .double(0.7071067811865476)),
        .constant(.name("SQRT2"), .double(1.4142135623730951)),
        justMathMethod("abs", 1, justMathAbs),
        justMathMethod("acos", 1, justMathAcos),
        justMathMethod("asin", 1, justMathAsin),
        justMathMethod("atan", 1, justMathAtan),
        justMathMethod("acosh", 1, justMathAcosh),
        justMathMethod("asinh", 1, justMathAsinh),
        justMathMethod("atanh", 1, justMathAtanh),
        justMathMethod("atan2", 2, justMathAtan2),
        justMathMethod("cbrt", 1, justMathCbrt),
        justMathMethod("ceil", 1, justMathCeil),
        justMathMethod("clz32", 1, justMathClz32),
        justMathMethod("cos", 1, justMathCos),
        justMathMethod("cosh", 1, justMathCosh),
        justMathMethod("exp", 1, justMathExp),
        justMathMethod("expm1", 1, justMathExpm1),
        justMathMethod("floor", 1, justMathFloor),
        justMathMethod("fround", 1, justMathFround),
        justMathMethod("hypot", 2, justMathHypot),
        justMathMethod("log", 1, justMathLog),
        justMathMethod("log10", 1, justMathLog10),
        justMathMethod("log1p", 1, justMathLog1p),
        justMathMethod("log2", 1, justMathLog2),
        justMathMethod("max", 2, justMathMax),
        justMathMethod("min", 2, justMathMin),
        justMathMethod("pow", 2, justMathPow),
        justMathMethod("random", 0, justMathRandom),
        justMathMethod("round", 1, justMathRound),
        justMathMethod("sign", 1, justMathSign),
        justMathMethod("sin", 1, justMathSin),
        justMathMethod("sinh", 1, justMathSinh),
        justMathMethod("sqrt", 1, justMathSqrt),
        justMathMethod("tan", 1, justMathTan),
        justMathMethod("tanh", 1, justMathTanh),
        justMathMethod("trunc", 1, justMathTrunc),
        justMathMethod("imul", 2, justMathImul),
        justMathMethod("f16round", 1, justMathF16round),
        justMathMethod("sumPrecise", 1, justMathSumPrecise),
        // @@toStringTag {C}: spelled as a constant on the symbol atom (the `.tag` row waits for justWellKnownAtom).
        .constant(.atom(JA.symToStringTag), .string("Math"), attrs: [.c]),
    ],
    protoMembers: [], species: false)
