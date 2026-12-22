// Errors.swift — JUST_PORT.md §2.11 (Core v2 contract; owner after CORE-00: CORE-08).
// The h.exception channel (D36): throw = build a real Error object, store it in h.exception,
// return JustValue.exception. Texts are JavaScriptCore's (ErrorText.swift, D37).

import Foundation

nonisolated enum JustErrorType: UInt8 { case error = 0, evalError, rangeError, referenceError, syntaxError, typeError, uriError, aggregateError, suppressedError /* T262-DISP */ }

/// Message ids; texts are JSC's, in ErrorText.swift (each captured from the real jsc by Scripts/just_jsc_texts.sh).
/// APPEND-ONLY: never reorder or renumber; add the id, the text row and the probe that captures it together.
nonisolated enum JustMsg: UInt16, CaseIterable {
    case notAFunction = 0, notAnObject, notAConstructor, cannotConvertToObject, readOnlyProperty,
         notExtensible, nonConfigurable, stackOverflow, outOfMemory, invalidArrayLength
    // ---- CORE-08 ----
    case deleteFailed, arrayLengthRange, symbolToString, symbolToNumber, bigintUnsignedShift, bigintUnaryPlus,
         bigintNotInteger, bigintDivByZero, bigintNegativeExponent, jsonCyclic, toFixedRange, toPrecisionRange,
         toExponentialRange, toStringRadixRange, repeatRange, uriError, definePropertyNonObject, instanceofNotObject,
         getterNotFunction, setterNotFunction, descriptorNotObject, descriptorMixed, protoNotObjectOrNull, protoCycle,
         proxyHandlerNotObject, proxyTargetNotObject, reduceEmpty, lengthNegative, invalidDate, normalizeForm,
         superclassNotConstructor, thisBeforeSuper, superTwice, weakKeyInvalid, fromCodePointRange, regexpInvalidFlags,
         genericTypeError, nonConfigurableEnumerable, nonConfigurableWritable, readonlyValue, nonConfigurableGetter,
         nonConfigurableSetter, nonConfigurableAccessor, arrayLengthNotWritable
    // ---- CORE-16 ----
    case arrayLengthExceeded, arrayDefineNonWritableLength
    // ---- CORE-20 ----
    case generatorExecuting, notAGenerator, iteratorResultNotObject, yieldStarNoThrow, promiseSelfResolve
    // ---- BLT-02 ----
    case protoValueNotObjectOrNull, protoCyclic, setProtoOfNullish, objectValuesNullish, objectEntriesNullish,
         objectAssignNullish, fromEntriesNotObject, groupByNullish, groupByNotFunction, groupByNotIterable,
         protoSetterNullish, invalidGetterUsage, invalidSetterUsage, sealPreventExtensionsFailed,
         freezePreventExtensionsFailed, preventExtensionsFailed
    // ---- BLT-04 ----
    case captureStackTraceNotObject
    // ---- BLT-22 ----
    case sumPreciseNullish, sumPreciseNonNumber
    // ---- BLT-24 ----
    case jsonBigInt
    // ---- BLT-10 ----
    case arrayFromMapFnNotCallable, arrayFromNullish, arrayFromIteratorNotCallable, arrayPushTooLong, arrayUnshiftTooLong, arraySpliceTooLong,
         arraySortComparator, arrayToSortedComparator, arrayIndexOutOfRange, arrayLengthExceeds53, speciesNotConstructor, arrayFillNullish,
         arrayCopyWithinNullish, arrayToReversedNullish, arrayToSortedNullish, arrayToSplicedNullish, arrayWithNullish, arrayAtNullish
    // ---- BLT-28 ----
    case promiseCtorNoNew, promiseExecutorNotFunction, promiseThisNotPromise, promiseThisNotObject, promiseThenNotFunction,
         promiseArgNotConstructor, promiseNoResolveFunction, promiseNoRejectFunction, promiseResolveAlreadySet,
         promiseRejectAlreadySet, promiseSpeciesNotConstructor, promiseConstructorNotObject
    // ---- BLT-21 ----
    case bigintThisValue, toBigIntInvalidType, bigintParseFailed, bigintBitsNegative, bigintBitsTooLarge, localeValueType
    // ---- BLT-26 ----
    case dateHintInvalid, dateHintNotString, dateToPrimitiveThis, dateToPrimitiveNoHint, toISOStringNotFunction,
         noDefaultValue
    // ---- BLT-30 ----
    case regexpExecThis, regexpTestThis, regexpExecResult, regexpFlagsThis, regexpCompileFlags, regexpLegacyDisabled,
         regexpEscapeNotString, regexpStaticNThis, regexpInputGetThis, regexpInputSetThis, regexpMultilineSetThis
    // ---- BLT-03 ----
    case restrictedFunctionProperty, bindNotCallable, applyNotArrayLike, instanceofInvalidPrototype,
         functionParamsMismatch, functionSourceInjection
    // ---- BLT-07 / PARSE-20 ----
    case notAnAsyncGenerator
    // ---- BLT-29 ----
    case promiseResolveNotFunction, promiseCombinatorThenNotFunction
    // ---- BLT-20 / BLT-31 ----
    case stringMatchAllThis, stringReplaceAllThis, stringMatchAllNonGlobal, stringReplaceAllNonGlobal,
         stringReplacerNotCallable, stringIterNextThis, regexpSymExecResult, regexpStringIterNotObject, regexpStringIterThis
    // ---- BLT-11 ----
    case arrayConcatNullish, arrayIncludesNullish, arrayFindNullish, arrayFindIndexNullish, arrayFindLastNullish,
         arrayFindLastIndexNullish, arrayFilterNullish, arrayMapNullish, arrayForEachNullish, arraySomeNullish,
         arrayEveryNullish, arrayReduceNullish, arrayReduceRightNullish, arrayFlatNullish, arrayFlatMapNullish,
         arrayFindCallback, arrayFindIndexCallback, arrayFindLastCallback, arrayFindLastIndexCallback,
         arrayFilterCallback, arrayMapCallback, arrayForEachCallback, arraySomeCallback, arrayEveryCallback,
         arrayReduceCallback, arrayReduceRightCallback, arrayFlatMapCallback, reduceRightEmpty,
         arrayIteratorNextThis, toLocaleStringNotCallable
    // ---- BLT-09 ----
    case weakSetValueInvalid, weakRefTargetInvalid, finRegCallbackNotFunction, finRegTargetInvalid, finRegHeldIsTarget,
         finRegTokenInvalid, finRegUnregisterTokenInvalid, weakRefThisNotObject, weakRefThisWrongClass, finRegThisNotObject,
         finRegThisWrongClass, weakMapThisNotObject, weakMapThisWrongClass, weakSetThisNotObject, weakSetThisWrongClass,
         weakMapEntryNotObject, weakMapSetNotCallable, weakSetAddNotCallable, weakMapComputedNotCallable
    // ---- CORE-22 ----
    case moduleNamespaceReplace, importOptionsNotObject, importWithNotObject, importWithNonString
    // ---- BLT-06 ----
    case iteratorAbstract, iteratorFlattenableNotObjectOrString, iteratorFlattenableNotObject, iteratorNotObject, wrapForValidThis,
         iteratorHelperThis, iteratorConcatNotObject, iteratorConcatNotIterable, iteratorReduceEmpty, setterIgnoresThisNotObject,
         setterIgnoresHomeObject, iteratorReduceNotCallable, iteratorForEachNotCallable, iterThisMap, iterThisFilter,
         iterThisTake, iterThisDrop, iterThisFlatMap, iterThisReduce, iterThisToArray,
         iterThisForEach, iterThisSome, iterThisEvery, iterThisFind, iterCallbackMap,
         iterCallbackFilter, iterCallbackFlatMap, iterCallbackSome, iterCallbackEvery, iterCallbackFind,
         iterTakeNaN, iterTakeNegative, iterDropNaN, iterDropNegative
    /* … appended by packages … */
}

/// The constructor name of an error type ("TypeError").
nonisolated func justErrorTypeName(_ t: JustErrorType) -> String {
    switch t {
    case .error: return "Error"
    case .evalError: return "EvalError"
    case .rangeError: return "RangeError"
    case .referenceError: return "ReferenceError"
    case .syntaxError: return "SyntaxError"
    case .typeError: return "TypeError"
    case .uriError: return "URIError"
    case .aggregateError: return "AggregateError"
    case .suppressedError: return "SuppressedError"
    }
}

nonisolated func justErrorProtoSlot(_ t: JustErrorType) -> JustIntrinsic {
    switch t {
    case .error: return .errorProto
    case .evalError: return .evalErrorProto
    case .rangeError: return .rangeErrorProto
    case .referenceError: return .referenceErrorProto
    case .syntaxError: return .syntaxErrorProto
    case .typeError: return .typeErrorProto
    case .uriError: return .uriErrorProto
    case .aggregateError: return .aggregateErrorProto
    case .suppressedError: return .suppressedErrorProto
    }
}

/// A new Error object of `type` with own `message` (W|C), owned. Its stack (CORE-09, Stack.swift) is captured when it
/// is thrown in the VM, or by `justErrorCaptureStack` (constructors); `a` = 0 until then.
nonisolated func justNewError(_ h: JustHeapPtr, _ type: JustErrorType, message: JustValue /*consumed*/) -> JustValue {
    let o = justNewObject(h, proto: justIntrinsicObject(h, justErrorProtoSlot(type)), class: .error)
    o.pointee.u32 = UInt32(type.rawValue)
    if !message.isUndefined { justSetOwn(h, o, JA.message, message, flags: UInt8(JP.wc)) }
    return .obj(o)
}

/// InstallErrorCause (ES §20.5.8.1): own `cause` (W|C, non-enumerable) on `err`. `cause` consumed.
nonisolated func justInstallErrorCause(_ h: JustHeapPtr, _ err: JustValue, cause: JustValue /*consumed*/) {
    guard err.isObj else { justFree(h, cause); return }
    justSetOwn(h, err.objPtr, justAtom(h, "cause"), cause, flags: UInt8(JP.wc))
}

/// A new AggregateError: own `message` (when not undefined) and own `errors` (W|C, non-enumerable; `errors` is the
/// already-built array, consumed). JSC: `new AggregateError([]).message` is "" with no own `message` property.
nonisolated func justNewAggregateError(_ h: JustHeapPtr, errors: JustValue /*consumed*/, message: JustValue /*consumed*/) -> JustValue {
    let e = justNewError(h, .aggregateError, message: message)
    justSetOwn(h, e.objPtr, justAtom(h, "errors"), errors, flags: UInt8(JP.wc))
    return e
}

/// The [[ErrorData]] slot: true for objects of class .error (every Error / NativeError / AggregateError instance).
@inline(__always) nonisolated func justIsError(_ v: JustValue) -> Bool {
    v.isObj && v.objPtr.pointee.classID == JustClass.error.rawValue
}
/// The type an error object was created with (nil for a non-error).
nonisolated func justErrorType(_ v: JustValue) -> JustErrorType? {
    justIsError(v) ? JustErrorType(rawValue: UInt8(truncatingIfNeeded: v.objPtr.pointee.u32)) : nil
}

/// Builds an Error object of `type` (realm-correct prototype, captured frames, lazy stack), stores it in
/// h.exception, returns .exception.
@inline(never) nonisolated func justThrow(_ h: JustHeapPtr, _ type: JustErrorType, _ msg: JustMsg) -> JustValue {
    justThrowValue(h, justNewError(h, type, message: justNewStringASCII(h, justMsgText(msg))))
}
/// cold, dynamic text
@inline(never) nonisolated func justThrow(_ h: JustHeapPtr, _ type: JustErrorType, _ text: String) -> JustValue {
    justThrowValue(h, justNewError(h, type, message: justNewString(h, text)))
}
/// JSC-shaped "x is not a function": the base text "<value> is not a function" (JSC's errorDescriptionForValue).
/// The ". (In 'x()', 'x' is undefined)" tail needs the current frame's srcPC (CORE-09 completes the message with
/// `justJscSourceAppended`, ErrorText.swift).
@inline(never) nonisolated func justThrowNotCallable(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    justThrow(h, .typeError, justJscNotAFunctionBase(h, v))
}
/// "<value> is not an object" (reading/writing a property of null/undefined; JSC's base text).
/// PARSE-24: with JSC's source appender (createNotAnObjectError): the JS frame that reached the throw quotes its
/// expression ("null is not an object (evaluating 'Object.keys(null)')").
@inline(never) nonisolated func justThrowNotAnObject(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    justThrowAppended(h, .typeError, justJscNotAnObjectBase(h, v), JustAppender.evaluating, v)
}
/// "<value> is not a constructor".
@inline(never) nonisolated func justThrowNotConstructor(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    justThrow(h, .typeError, justJscNotAConstructorBase(h, v))   // builtins: no source suffix (jsc: Promise.try.call({}))
}
/// ReferenceError "Can't find variable: name".
@inline(never) nonisolated func justThrowCantFindVariable(_ h: JustHeapPtr, _ name: String) -> JustValue {
    justThrow(h, .referenceError, justJscCantFindVariableText(name))
}
/// ReferenceError "Cannot access 'name' before initialization." (temporal dead zone).
@inline(never) nonisolated func justThrowTDZ(_ h: JustHeapPtr, _ name: String) -> JustValue {
    justThrow(h, .referenceError, justJscTDZText(name))
}
@inline(never) nonisolated func justThrowValue(_ h: JustHeapPtr, _ v: JustValue /*consumed*/) -> JustValue {
    justFree(h, h.pointee.exception)
    h.pointee.exception = v
    h.pointee.appendKind = 0                       // PARSE-24: a new exception drops a pending source appender
    return .exception
}
/// PARSE-24: throw an Error of `type` with base `text` and JSC's source appender `kind` (JustAppender): the first
/// frame that unwinds it at an instruction with an expression span completes the message (VM/SourceAppender.swift).
/// `value` = the offending value (its type picks "a Symbol" / "an instance of" in the notAFunction text).
@inline(never) nonisolated func justThrowAppended(_ h: JustHeapPtr, _ type: JustErrorType, _ text: String,
                                                  _ kind: UInt8, _ value: JustValue = .undefined) -> JustValue {
    let e = justNewError(h, type, message: justNewString(h, text))
    _ = justThrowValue(h, e)
    h.pointee.appendKind = kind
    h.pointee.appendType = value.isSymbol ? 2 : value.isObj ? 1 : 0
    h.pointee.appendError = e.bits
    return .exception
}
/// owned; clears
nonisolated func justTakeException(_ h: JustHeapPtr) -> JustValue {
    let e = h.pointee.exception
    h.pointee.exception = .undefined
    h.pointee.exceptionUncatchable = false
    h.pointee.appendKind = 0
    return e
}
/// CORE-15: what a native that wants to *catch* calls (Promise jobs, iterator close, host "try" helpers): the
/// pending exception, owned, cleared — or nil, leaving everything pending, when it is an uncatchable termination
/// (interrupt / OOM / engine abort, h.exceptionUncatchable). The native must then return `.exception` so the
/// termination keeps unwinding. `justTakeException` stays the host's unconditional take (it ends a termination).
nonisolated func justTakeCatchableException(_ h: JustHeapPtr) -> JustValue? {
    if h.pointee.exceptionUncatchable { return nil }
    let e = h.pointee.exception
    h.pointee.exception = .undefined
    h.pointee.appendKind = 0
    return e
}
@inline(__always) nonisolated func justHasException(_ h: JustHeapPtr) -> Bool {
    !h.pointee.exception.isUndefined || h.pointee.exceptionUncatchable
}
/// v.isException
@inline(__always) nonisolated func justIsExc(_ v: JustValue) -> Bool { v.isException }

/// Engine abort: a construct outside the compiled subset reached at run time (not a JS exception).
@inline(never) nonisolated func justAbortUnsupported(_ h: JustHeapPtr, op: Int32) -> JustValue {
    h.pointee.unsupportedOp = op
    h.pointee.exceptionUncatchable = true
    return .exception
}
