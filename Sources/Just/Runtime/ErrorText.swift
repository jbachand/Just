// ErrorText.swift — owner: CORE-08. JavaScriptCore's message texts, one row per JustMsg (D37).
// Every text below was captured from the real jsc by Scripts/just_jsc_texts.sh (probe ids in the comments, table in
// Tests/JustTests/JscCapturedTexts.swift); JustErrorTextTests diffs this file against that capture. Never edit a text
// from memory: add the probe to Scripts/just_jsc_probes.js, run `Scripts/just_jsc_texts.sh swift`, copy the capture.

import Foundation

/// The static text of a message id. Rows are `case id: "text"  // probe`.
nonisolated func justMsgText(_ m: JustMsg) -> StaticString {
    switch m {
    // The three "<value> is not ..." ids are the BASE of JSC's dynamic texts (the value is `undefined` here);
    // callers that have the value use justJscNotAFunctionBase & co.
    case .notAFunction: return "undefined is not a function"                                   // rt.callUndefined
    case .notAnObject: return "undefined is not an object"                                     // tmpl.notObjectUndef
    case .notAConstructor: return "undefined is not a constructor"                             // tmpl.notConstructor
    case .cannotConvertToObject: return "Type error"                                           // rt.setNotIterable
    case .readOnlyProperty: return "Attempted to assign to readonly property."                 // rt.readonly
    case .notExtensible: return "Attempting to define property on object that is not extensible." // rt.notExtensible
    case .nonConfigurable: return "Attempting to change configurable attribute of unconfigurable property." // rt.redefineConfigurable
    case .stackOverflow: return "Maximum call stack size exceeded."                            // rt.stackOverflow
    case .outOfMemory: return "Out of memory"                                                  // rt.outOfMemory
    case .invalidArrayLength: return "Invalid array length"                                    // rt.invalidArrayLength
    case .deleteFailed: return "Unable to delete property."                                    // rt.deleteNonConfig
    case .arrayLengthRange: return "Array length must be a positive integer of safe magnitude." // rt.arrayCtorLength
    case .symbolToString: return "Cannot convert a symbol to a string"                         // rt.symbolToString
    case .symbolToNumber: return "Cannot convert a symbol to a number"                         // rt.symbolToNumber
    case .bigintUnsignedShift: return "BigInt does not support >>> operator"                   // rt.bigintUnsignedShift
    case .bigintUnaryPlus: return "Conversion from 'BigInt' to 'number' is not allowed."       // rt.bigintUnaryPlus
    case .bigintNotInteger: return "Not an integer"                                            // rt.bigintNotInteger
    case .bigintDivByZero: return "0 is an invalid divisor value."                             // rt.bigintDivZero
    case .bigintNegativeExponent: return "Negative exponent is not allowed"                    // rt.bigintNegExp
    case .jsonCyclic: return "JSON.stringify cannot serialize cyclic structures."              // rt.jsonCyclic
    case .toFixedRange: return "toFixed() argument must be between 0 and 100"                  // rt.toFixed
    case .toPrecisionRange: return "toPrecision() argument must be between 1 and 100"          // rt.toPrecision
    case .toExponentialRange: return "toExponential() argument must be between 0 and 100"      // rt.toExponential
    case .toStringRadixRange: return "toString() radix argument must be between 2 and 36"      // rt.toStringRadix
    case .repeatRange: return "String.prototype.repeat argument must be greater than or equal to 0 and not be Infinity" // rt.repeatNeg
    case .uriError: return "URI error"                                                         // rt.decodeURI
    case .definePropertyNonObject: return "Properties can only be defined on Objects."         // rt.definePropNonObject
    case .instanceofNotObject: return "Right hand side of instanceof is not an object"         // rt.instanceofRHS
    case .getterNotFunction: return "Getter must be a function."                               // rt.getterNotFunction
    case .setterNotFunction: return "Setter must be a function."                               // rt.setterNotFunction
    case .descriptorNotObject: return "Property description must be an object."                // rt.descriptorNotObject
    case .descriptorMixed: return "Invalid property.  'value' present on property with getter or setter." // rt.descriptorMixed
    case .protoNotObjectOrNull: return "Object prototype may only be an Object or null."      // rt.protoNotObject
    case .protoCycle: return "Cannot set prototype of immutable prototype object"              // rt.setProtoCyclic
    case .proxyHandlerNotObject: return "A Proxy's 'handler' should be an Object"              // rt.proxyHandler
    case .proxyTargetNotObject: return "A Proxy's 'target' should be an Object"                // rt.proxyTarget
    case .reduceEmpty: return "reduce of empty array with no initial value"                    // rt.reduceEmpty
    case .lengthNegative: return "length cannot be negative"                                   // rt.arrayBufferNeg
    case .invalidDate: return "Invalid Date"                                                   // rt.invalidDate
    case .normalizeForm: return "argument does not match any normalization form"               // rt.normalizeForm
    case .superclassNotConstructor: return "The superclass is not a constructor."              // rt.superclassNotCtor
    case .thisBeforeSuper: return "'super()' must be called in derived constructor before accessing |this| or returning non-object." // rt.thisBeforeSuper
    case .superTwice: return "'super()' can't be called more than once in a constructor."      // rt.superTwice
    case .weakKeyInvalid: return "WeakMap keys must be objects or non-registered symbols"      // rt.weakmapKey
    case .fromCodePointRange: return "Arguments contain a value that is out of range of code points" // rt.fromCodePoint
    case .regexpInvalidFlags: return "Invalid flags supplied to RegExp constructor."           // rt.regexpLiteralFlags
    case .genericTypeError: return "Type error"                                                // rt.errorToStringThis
    case .nonConfigurableEnumerable: return "Attempting to change enumerable attribute of unconfigurable property." // rt.redefineEnumerable
    case .nonConfigurableWritable: return "Attempting to change writable attribute of unconfigurable property." // rt.redefineWritable
    case .readonlyValue: return "Attempting to change value of a readonly property."           // rt.redefineValue
    case .nonConfigurableGetter: return "Attempting to change the getter of an unconfigurable property." // rt.redefineGetter
    case .nonConfigurableSetter: return "Attempting to change the setter of an unconfigurable property." // rt.redefineSetter
    case .nonConfigurableAccessor: return "Attempting to change access mechanism for an unconfigurable property." // rt.redefineNonConfig
    case .arrayLengthNotWritable: return "Array length is not writable"                        // rt.arrayLengthReadonly
    case .arrayLengthExceeded: return "Length exceeded the maximum array length"               // rt.arrayLengthExceeded
    case .arrayDefineNonWritableLength: return "Attempting to define numeric property on array with non-writable length property." // rt.arrayDefineRoLength
    case .generatorExecuting: return "Generator is executing"                                   // rt.generatorExecuting
    case .notAGenerator: return "|this| should be a generator"                                  // rt.generatorThis
    case .iteratorResultNotObject: return "Iterator result interface is not an object."         // rt.iterResultNotObject
    case .yieldStarNoThrow: return "The iterator, to which yield* delegated iteration, does not have a 'throw' method." // rt.yieldStarNoThrow
    case .promiseSelfResolve: return "Cannot resolve a promise with itself"                     // rt.promiseSelfResolve
    // ---- BLT-02 ----
    case .protoValueNotObjectOrNull: return "Prototype value can only be an object or null"   // rt.protoValueNotObject
    case .protoCyclic: return "cyclic __proto__ value"                                         // rt.protoCyclic
    case .setProtoOfNullish: return "Cannot set prototype of undefined or null"                // rt.setProtoNullish
    case .objectValuesNullish: return "Object.values requires that input parameter not be null or undefined" // rt.objectValuesNullish
    case .objectEntriesNullish: return "Object.entries requires that input parameter not be null or undefined" // rt.objectEntriesNullish
    case .objectAssignNullish: return "Object.assign requires that input parameter not be null or undefined" // rt.objectAssignNullish
    case .fromEntriesNotObject: return "Object.fromEntries requires the first iterable parameter yields objects" // rt.fromEntriesNotObject
    case .groupByNullish: return "Object.groupBy requires that the first argument not be null or undefined" // rt.groupByNullish
    case .groupByNotFunction: return "Object.groupBy requires that the second argument must be a function" // rt.groupByNotFunction
    case .groupByNotIterable: return "Object.groupBy requires that the property of the first argument, items[Symbol.iterator] be a function" // rt.groupByNotIterable
    case .protoSetterNullish: return "Object.prototype.__proto__ called on null or undefined"  // rt.protoSetterNullish
    case .invalidGetterUsage: return "invalid getter usage"                                     // rt.invalidGetter
    case .invalidSetterUsage: return "invalid setter usage"                                     // rt.invalidSetter
    case .sealPreventExtensionsFailed: return "Unable to prevent extension in Object.seal"     // rt.sealPreventFailed
    case .freezePreventExtensionsFailed: return "Unable to prevent extension in Object.freeze" // rt.freezePreventFailed
    case .preventExtensionsFailed: return "Unable to prevent extension in Object.preventExtensions" // rt.preventExtFailed
    case .captureStackTraceNotObject: return "captureStackTrace expects the first argument to be an object" // rt.captureStackTraceNotObject
    case .sumPreciseNullish: return "Math.sumPrecise requires first argument not be null or undefined" // rt.sumPreciseNullish
    case .sumPreciseNonNumber: return "Math.sumPrecise was passed a non-number"                // rt.sumPreciseNonNumber
    case .jsonBigInt: return "JSON.stringify cannot serialize BigInt."                          // rt.jsonBigInt
    // ---- BLT-10 ----
    case .arrayFromMapFnNotCallable: return "Array.from requires that the second argument, when provided, be a function" // rt.arr.fromMapFn
    case .arrayFromNullish: return "Array.from requires an array-like object - not null or undefined" // rt.arr.fromNullish
    case .arrayFromIteratorNotCallable: return "Array.from requires that the property of the first argument, items[Symbol.iterator], when exists, be a function" // rt.arr.fromIterNotFn
    case .arrayPushTooLong: return "push cannot produce an array of length larger than (2 ** 53) - 1" // rt.arr.pushTooLong
    case .arrayUnshiftTooLong: return "unshift cannot produce an array of length larger than (2 ** 53) - 1" // rt.arr.unshiftTooLong
    case .arraySpliceTooLong: return "Splice cannot produce an array of length larger than (2 ** 53) - 1" // rt.arr.spliceTooLong
    case .arraySortComparator: return "Array.prototype.sort requires the comparator argument to be a function or undefined" // rt.arr.sortComparator
    case .arrayToSortedComparator: return "Array.prototype.toSorted requires the comparator argument to be a function or undefined" // rt.arr.toSortedComparator
    case .arrayIndexOutOfRange: return "Array index out of range" // rt.arr.withIndex
    case .arrayLengthExceeds53: return "Array length exceeds 2**53 - 1" // rt.arr.toSplicedTooLong
    case .speciesNotConstructor: return "Species construction did not get a valid constructor" // rt.arr.speciesNotCtor
    case .arrayFillNullish: return "Array.prototype.fill requires that |this| not be null or undefined" // rt.arr.fillNullish
    case .arrayCopyWithinNullish: return "Array.prototype.copyWithin requires that |this| not be null or undefined" // rt.arr.copyWithinNullish
    case .arrayToReversedNullish: return "Array.prototype.toReversed requires that |this| not be null or undefined" // rt.arr.toReversedNullish
    case .arrayToSortedNullish: return "Array.prototype.toSorted requires that |this| not be null or undefined" // rt.arr.toSortedNullish
    case .arrayToSplicedNullish: return "Array.prototype.toSpliced requires that |this| not be null or undefined" // rt.arr.toSplicedNullish
    case .arrayWithNullish: return "Array.prototype.with requires that |this| not be null or undefined" // rt.arr.withNullish
    case .arrayAtNullish: return "Array.prototype.at requires that |this| not be null or undefined" // rt.arr.atNullish
    case .promiseCtorNoNew: return "Cannot call a constructor Promise without |new|"            // rt.promiseCtorNoNew
    case .promiseExecutorNotFunction: return "Promise constructor takes a function argument"    // rt.promiseExecutor
    case .promiseThisNotPromise: return "|this| is not a Promise"                               // rt.promiseThen
    case .promiseThisNotObject: return "|this| is not an object"                                // rt.promiseResolveNotObj
    case .promiseThenNotFunction: return "|this|.then is not a function"                        // rt.promiseCatchNoThen
    case .promiseArgNotConstructor: return "argument is not a constructor"                      // rt.promiseResolveNotCtor
    case .promiseNoResolveFunction: return "executor did not take a resolve function"           // rt.promiseCapNoResolve
    case .promiseNoRejectFunction: return "executor did not take a reject function"             // rt.promiseCapNoReject
    case .promiseResolveAlreadySet: return "resolve function is already set"                    // rt.promiseCapResolveSet
    case .promiseRejectAlreadySet: return "reject function is already set"                      // rt.promiseCapRejectSet
    case .promiseSpeciesNotConstructor: return "|this|.constructor[Symbol.species] is not a constructor" // rt.promiseSpeciesNotCtor
    case .promiseConstructorNotObject: return "|this|.constructor is not an Object or undefined" // rt.promiseCtorNotObject
    case .bigintThisValue: return "'this' value must be a BigInt or BigIntObject"              // rt.bigintThis
    case .toBigIntInvalidType: return "Invalid argument type in ToBigInt operation"            // rt.toBigIntType
    case .bigintParseFailed: return "Failed to parse String to BigInt"                         // rt.bigintParse
    case .bigintBitsNegative: return "number of bits cannot be negative"                       // rt.bigintBitsNeg
    case .bigintBitsTooLarge: return "number of bits larger than (2 ** 53) - 1"                // rt.bigintBitsHuge
    case .localeValueType: return "locale value must be a string or object"                    // rt.localeValueType
    // ---- BLT-26 ----
    case .dateHintInvalid: return "Expected primitive hint to match one of 'default', 'number', 'string'." // rt.dateToPrimitive
    case .dateHintNotString: return "Primitive hint is not a string."                          // rt.dateHintNotString
    case .dateToPrimitiveThis: return "Date.prototype[Symbol.toPrimitive] expected |this| to be an object." // rt.dateToPrimThis
    case .dateToPrimitiveNoHint: return "Date.prototype[Symbol.toPrimitive] expected a first argument." // rt.dateToPrimNoHint
    case .toISOStringNotFunction: return "toISOString is not a function"                       // rt.dateToJSONNoISO
    case .noDefaultValue: return "No default value"                                            // rt.noDefaultValue
    // ---- BLT-30 ----
    case .regexpExecThis: return "Builtin RegExp exec can only be called on a RegExp object"   // rt.regexpExecThis
    case .regexpTestThis: return "RegExp.prototype.test requires that |this| be an Object"     // rt.re.testThis
    case .regexpExecResult: return "The result of RegExp exec must be null or an object"       // rt.re.execResult
    case .regexpFlagsThis: return "The RegExp.prototype.flags getter can only be called on an object" // rt.re.flagsThis
    case .regexpCompileFlags: return "Cannot supply flags when constructing one RegExp from another." // rt.re.compileFlags
    case .regexpLegacyDisabled: return "|this| RegExp object's legacy features are not enabled" // rt.re.legacyDisabled
    case .regexpEscapeNotString: return "RegExp.escape requires a string"                      // rt.re.escapeNotString
    case .regexpStaticNThis: return "RegExp.$N getters require RegExp constructor as |this|"   // rt.re.staticNThis
    case .regexpInputGetThis: return "RegExp.input getter requires RegExp constructor as |this|" // rt.re.inputGetThis
    case .regexpInputSetThis: return "RegExp.input setters require RegExp constructor as |this|" // rt.re.inputSetThis
    case .regexpMultilineSetThis: return "RegExp.multiline setters require RegExp constructor as |this|" // rt.re.multilineSetThis
    // ---- BLT-03 ----
    case .restrictedFunctionProperty: return "'arguments', 'callee', and 'caller' cannot be accessed in this context." // rt.fn.restricted
    case .bindNotCallable: return "|this| is not a function inside Function.prototype.bind"   // rt.fn.bindNotCallable
    case .applyNotArrayLike: return "second argument to Function.prototype.apply must be an Array-like object" // rt.fn.applyNotArrayLike
    case .instanceofInvalidPrototype: return "instanceof called on an object with an invalid prototype property." // rt.fn.hasInstanceProto
    case .functionParamsMismatch: return "Parameters should match arguments offered as parameters in Function constructor." // syn.fn.paramsMismatch
    case .functionSourceInjection: return "Parser error"                                       // syn.fn.bodyInjection
    case .notAnAsyncGenerator: return "|this| should be an async generator"                   // rt.asyncGeneratorThis
    // ---- BLT-29 ----
    case .promiseResolveNotFunction: return "Promise resolve is not a function"                // rt.promiseAllResolveNotFn
    case .promiseCombinatorThenNotFunction: return "then is not a function"                    // rt.promiseAllThenNotFn
    // ---- BLT-20 / BLT-31 ----
    case .stringMatchAllThis: return "String.prototype.matchAll requires |this| not to be null nor undefined" // rt.str.matchAllThis
    case .stringReplaceAllThis: return "String.prototype.replaceAll requires |this| not to be null nor undefined" // rt.str.replaceAllThis
    case .stringMatchAllNonGlobal: return "String.prototype.matchAll argument must not be a non-global regular expression" // rt.str.matchAllNonGlobal
    case .stringReplaceAllNonGlobal: return "String.prototype.replaceAll argument must not be a non-global regular expression" // rt.str.replaceAllNonGlobal
    case .stringReplacerNotCallable: return "@@replace method is not callable"                // rt.str.replacerNotCallable
    case .stringIterNextThis: return "%StringIteratorPrototype%.next requires that |this| be a String Iterator instance" // rt.str.iterNextThis
    case .regexpSymExecResult: return "The result of a RegExp exec must be null or an object"  // rt.re.symExecResult
    case .regexpStringIterNotObject: return "%RegExpStringIteratorPrototype%.next requires |this| to be an Object" // rt.re.strIterNotObject
    case .regexpStringIterThis: return "%RegExpStringIteratorPrototype%.next requires |this| to be an RegExp String Iterator instance" // rt.re.strIterThis
    // ---- BLT-11 ----
    case .arrayConcatNullish: return "Array.prototype.concat requires that |this| not be null or undefined" // rt.arr.concatNullish
    case .arrayIncludesNullish: return "Array.prototype.includes requires that |this| not be null or undefined" // rt.arr.includesNullish
    case .arrayFindNullish: return "Array.prototype.find requires that |this| not be null or undefined" // rt.arr.findNullish
    case .arrayFindIndexNullish: return "Array.prototype.findIndex requires that |this| not be null or undefined" // rt.arr.findIndexNullish
    case .arrayFindLastNullish: return "Array.prototype.findLast requires that |this| not be null or undefined" // rt.arr.findLastNullish
    case .arrayFindLastIndexNullish: return "Array.prototype.findLastIndex requires that |this| not be null or undefined" // rt.arr.findLastIndexNullish
    case .arrayFilterNullish: return "Array.prototype.filter requires that |this| not be null or undefined" // rt.arr.filterNullish
    case .arrayMapNullish: return "Array.prototype.map requires that |this| not be null or undefined" // rt.arr.mapNullish
    case .arrayForEachNullish: return "Array.prototype.forEach requires that |this| not be null or undefined" // rt.arr.forEachNullish
    case .arraySomeNullish: return "Array.prototype.some requires that |this| not be null or undefined" // rt.arr.someNullish
    case .arrayEveryNullish: return "Array.prototype.every requires that |this| not be null or undefined" // rt.arr.everyNullish
    case .arrayReduceNullish: return "Array.prototype.reduce requires that |this| not be null or undefined" // rt.arr.reduceNullish
    case .arrayReduceRightNullish: return "Array.prototype.reduceRight requires that |this| not be null or undefined" // rt.arr.reduceRightNullish
    case .arrayFlatNullish: return "Array.prototype.flat requires that |this| not be null or undefined" // rt.arr.flatNullish
    case .arrayFlatMapNullish: return "Array.prototype.flatMap requires that |this| not be null or undefined" // rt.arr.flatMapNullish
    case .arrayFindCallback: return "Array.prototype.find callback must be a function" // rt.arr.findCallback
    case .arrayFindIndexCallback: return "Array.prototype.findIndex callback must be a function" // rt.arr.findIndexCallback
    case .arrayFindLastCallback: return "Array.prototype.findLast callback must be a function" // rt.arr.findLastCallback
    case .arrayFindLastIndexCallback: return "Array.prototype.findLastIndex callback must be a function" // rt.arr.findLastIndexCallback
    case .arrayFilterCallback: return "Array.prototype.filter callback must be a function" // rt.arr.filterCallback
    case .arrayMapCallback: return "Array.prototype.map callback must be a function" // rt.arr.mapCallback
    case .arrayForEachCallback: return "Array.prototype.forEach callback must be a function" // rt.arr.forEachCallback
    case .arraySomeCallback: return "Array.prototype.some callback must be a function" // rt.arr.someCallback
    case .arrayEveryCallback: return "Array.prototype.every callback must be a function" // rt.arr.everyCallback
    case .arrayReduceCallback: return "Array.prototype.reduce callback must be a function" // rt.arr.reduceCallback
    case .arrayReduceRightCallback: return "Array.prototype.reduceRight callback must be a function" // rt.arr.reduceRightCallback
    case .arrayFlatMapCallback: return "Array.prototype.flatMap callback must be a function" // rt.arr.flatMapCallback
    case .reduceRightEmpty: return "reduceRight of empty array with no initial value"         // rt.arr.reduceRightEmpty
    case .arrayIteratorNextThis: return "%ArrayIteratorPrototype%.next requires that |this| be an Array Iterator instance" // rt.arr.iterNextThis
    case .toLocaleStringNotCallable: return "toLocaleString is not callable"                  // rt.arr.toLocaleStringNotCallable
    case .weakSetValueInvalid: return "WeakSet values must be objects or non-registered symbols" // rt.weak.setValue
    case .weakRefTargetInvalid: return "First argument to WeakRef should be an object or a non-registered symbol" // rt.weak.refTarget
    case .finRegCallbackNotFunction: return "First argument to FinalizationRegistry should be a function" // rt.weak.frCallback
    case .finRegTargetInvalid: return "register requires an object or a non-registered symbol as the target" // rt.weak.frTarget
    case .finRegHeldIsTarget: return "register expects the target object and the holdings parameter are not the same. Otherwise, the target can never be collected" // rt.weak.frSame
    case .finRegTokenInvalid: return "register requires an object or a non-registered symbol as the unregistration token" // rt.weak.frToken
    case .finRegUnregisterTokenInvalid: return "unregister requires an object or a non-registered symbol as the unregistration token" // rt.weak.frUnregister
    case .weakRefThisNotObject: return "Called WeakRef function on non-object" // rt.weak.refThisPrim
    case .weakRefThisWrongClass: return "Called WeakRef function on a non-WeakRef object" // rt.weak.refThis
    case .finRegThisNotObject: return "Called FinalizationRegistry function on non-object" // rt.weak.frThisPrim
    case .finRegThisWrongClass: return "Called FinalizationRegistry function on a non-FinalizationRegistry object" // rt.weak.frThis
    case .weakMapThisNotObject: return "Called WeakMap function on non-object" // rt.weak.mapThisPrim
    case .weakMapThisWrongClass: return "Called WeakMap function on a non-WeakMap object" // rt.weak.mapThis
    case .weakSetThisNotObject: return "Called WeakSet function on non-object" // rt.weak.setThisPrim
    case .weakSetThisWrongClass: return "Called WeakSet function on a non-WeakSet object" // rt.weak.setThis
    case .weakMapEntryNotObject: return "WeakMap requires that an entry be an Object." // rt.weak.mapEntry
    case .weakMapSetNotCallable: return "'set' property of a WeakMap should be callable." // rt.weak.mapAdder
    case .weakSetAddNotCallable: return "'add' property of a WeakSet should be callable." // rt.weak.setAdder
    case .weakMapComputedNotCallable: return "WeakMap.prototype.getOrInsertComputed requires the callback argument to be callable." // rt.weak.computed
    case .moduleNamespaceReplace: return "Cannot replace module namespace object's binding's value" // mod.nsReplaceBinding
    case .importOptionsNotObject: return "dynamic import's options should be an object"       // rt.importOptions
    case .importWithNotObject: return "dynamic import's options.with should be an object"     // rt.importWith
    case .importWithNonString: return "dynamic import's options.with includes non string property" // rt.importWithNonString
    // ---- BLT-06 ----
    case .iteratorAbstract: return "Iterator cannot be constructed directly" // rt.it.abstract
    case .iteratorFlattenableNotObjectOrString: return "GetIteratorFlattenable expects its first argument to be an object or a string" // rt.it.fromNotObject
    case .iteratorFlattenableNotObject: return "GetIteratorFlattenable expects its first argument to be an object" // rt.it.flatMapNotObject
    case .iteratorNotObject: return "Iterator is not an object" // rt.it.notObject
    case .wrapForValidThis: return "%WrapForValidIteratorPrototype%.next requires that |this| be a WrapForValidIteratorPrototype object" // rt.it.wrapThis
    case .iteratorHelperThis: return "|this| should be an iterator helper" // rt.it.helperThis
    case .iteratorConcatNotObject: return "Iterator.concat expects all arguments to be objects" // rt.it.concatNotObject
    case .iteratorConcatNotIterable: return "Iterator.concat expects all arguments to be iterable" // rt.it.concatNotIterable
    case .iteratorReduceEmpty: return "Iterator.prototype.reduce requires an initial value or an iterator that is not done." // rt.it.reduceEmpty
    case .setterIgnoresThisNotObject: return "SetterThatIgnoresPrototypeProperties expected |this| to be an object." // rt.it.setterThis
    case .setterIgnoresHomeObject: return "SetterThatIgnoresPrototypeProperties was called on a home object." // rt.it.setterHome
    case .iteratorReduceNotCallable: return "Iterator.prototype.reduce reducer argument must be a function." // rt.it.reduceCallback
    case .iteratorForEachNotCallable: return "Iterator.prototype.forEach requires the callback argument to be callable." // rt.it.forEachCallback
    case .iterThisMap: return "Iterator.prototype.map requires that |this| be an Object." // rt.it.this.map
    case .iterThisFilter: return "Iterator.prototype.filter requires that |this| be an Object." // rt.it.this.filter
    case .iterThisTake: return "Iterator.prototype.take requires that |this| be an Object." // rt.it.this.take
    case .iterThisDrop: return "Iterator.prototype.drop requires that |this| be an Object." // rt.it.this.drop
    case .iterThisFlatMap: return "Iterator.prototype.flatMap requires that |this| be an Object." // rt.it.this.flatMap
    case .iterThisReduce: return "Iterator.prototype.reduce requires that |this| be an Object." // rt.it.this.reduce
    case .iterThisToArray: return "Iterator.prototype.toArray requires that |this| be an Object." // rt.it.this.toArray
    case .iterThisForEach: return "Iterator.prototype.forEach requires that |this| be an Object." // rt.it.this.forEach
    case .iterThisSome: return "Iterator.prototype.some requires that |this| be an Object." // rt.it.this.some
    case .iterThisEvery: return "Iterator.prototype.every requires that |this| be an Object." // rt.it.this.every
    case .iterThisFind: return "Iterator.prototype.find requires that |this| be an Object." // rt.it.this.find
    case .iterCallbackMap: return "Iterator.prototype.map callback must be a function." // rt.it.callback.map
    case .iterCallbackFilter: return "Iterator.prototype.filter callback must be a function." // rt.it.callback.filter
    case .iterCallbackFlatMap: return "Iterator.prototype.flatMap callback must be a function." // rt.it.callback.flatMap
    case .iterCallbackSome: return "Iterator.prototype.some callback must be a function." // rt.it.callback.some
    case .iterCallbackEvery: return "Iterator.prototype.every callback must be a function." // rt.it.callback.every
    case .iterCallbackFind: return "Iterator.prototype.find callback must be a function." // rt.it.callback.find
    case .iterTakeNaN: return "Iterator.prototype.take argument must not be NaN." // rt.it.take.nan
    case .iterTakeNegative: return "Iterator.prototype.take argument must be non-negative." // rt.it.take.negative
    case .iterDropNaN: return "Iterator.prototype.drop argument must not be NaN." // rt.it.drop.nan
    case .iterDropNegative: return "Iterator.prototype.drop argument must be non-negative." // rt.it.drop.negative
    }
}

/// The error type JSC throws a message with (what the capture records). `justThrow(h, justMsgType(m), m)` is the
/// canonical form for natives with no reason to differ.
nonisolated func justMsgType(_ m: JustMsg) -> JustErrorType {
    switch m {
    case .notAFunction, .notAnObject, .notAConstructor, .cannotConvertToObject, .readOnlyProperty, .notExtensible,
         .nonConfigurable, .deleteFailed, .symbolToString, .symbolToNumber, .bigintUnsignedShift, .bigintUnaryPlus,
         .jsonCyclic, .definePropertyNonObject, .instanceofNotObject, .getterNotFunction, .setterNotFunction,
         .descriptorNotObject, .descriptorMixed, .protoNotObjectOrNull, .protoCycle, .proxyHandlerNotObject,
         .proxyTargetNotObject, .reduceEmpty, .superclassNotConstructor, .weakKeyInvalid, .genericTypeError,
         .nonConfigurableEnumerable, .nonConfigurableWritable, .readonlyValue, .nonConfigurableGetter,
         .nonConfigurableSetter, .nonConfigurableAccessor, .arrayLengthNotWritable, .arrayDefineNonWritableLength,
         .generatorExecuting, .notAGenerator, .iteratorResultNotObject, .yieldStarNoThrow, .promiseSelfResolve,
         .protoValueNotObjectOrNull, .protoCyclic, .setProtoOfNullish, .objectValuesNullish, .objectEntriesNullish,
         .objectAssignNullish, .fromEntriesNotObject, .groupByNullish, .groupByNotFunction, .groupByNotIterable,
         .protoSetterNullish, .invalidGetterUsage, .invalidSetterUsage, .sealPreventExtensionsFailed,
         .freezePreventExtensionsFailed, .preventExtensionsFailed,
         .captureStackTraceNotObject,
         .sumPreciseNullish, .sumPreciseNonNumber,
         .jsonBigInt,
         .arrayFromMapFnNotCallable, .arrayFromNullish, .arrayFromIteratorNotCallable, .arrayPushTooLong, .arrayUnshiftTooLong, .arraySpliceTooLong, .arraySortComparator, .arrayToSortedComparator, .arrayLengthExceeds53, .speciesNotConstructor, .arrayFillNullish, .arrayCopyWithinNullish, .arrayToReversedNullish, .arrayToSortedNullish, .arrayToSplicedNullish, .arrayWithNullish, .arrayAtNullish,
         .promiseCtorNoNew, .promiseExecutorNotFunction, .promiseThisNotPromise, .promiseThisNotObject,
         .promiseThenNotFunction, .promiseArgNotConstructor, .promiseNoResolveFunction, .promiseNoRejectFunction,
         .promiseResolveAlreadySet, .promiseRejectAlreadySet, .promiseSpeciesNotConstructor, .promiseConstructorNotObject,
         .jsonBigInt, .bigintThisValue, .toBigIntInvalidType, .localeValueType,
         .dateHintInvalid, .dateHintNotString, .dateToPrimitiveThis, .dateToPrimitiveNoHint, .toISOStringNotFunction,
         .noDefaultValue,
         .regexpExecThis, .regexpTestThis, .regexpExecResult, .regexpFlagsThis, .regexpCompileFlags, .regexpLegacyDisabled,
         .regexpEscapeNotString, .regexpStaticNThis, .regexpInputGetThis, .regexpInputSetThis, .regexpMultilineSetThis,
         .restrictedFunctionProperty, .bindNotCallable, .applyNotArrayLike, .instanceofInvalidPrototype,
         .generatorExecuting, .notAGenerator, .iteratorResultNotObject, .yieldStarNoThrow, .promiseSelfResolve, .notAnAsyncGenerator,
         .promiseResolveNotFunction, .promiseCombinatorThenNotFunction,
         .stringMatchAllThis, .stringReplaceAllThis, .stringMatchAllNonGlobal, .stringReplaceAllNonGlobal,
         .stringReplacerNotCallable, .stringIterNextThis, .regexpSymExecResult, .regexpStringIterNotObject, .regexpStringIterThis,
         .arrayConcatNullish, .arrayIncludesNullish, .arrayFindNullish, .arrayFindIndexNullish, .arrayFindLastNullish, .arrayFindLastIndexNullish, .arrayFilterNullish, .arrayMapNullish, .arrayForEachNullish, .arraySomeNullish, .arrayEveryNullish, .arrayReduceNullish, .arrayReduceRightNullish, .arrayFlatNullish, .arrayFlatMapNullish, .arrayFindCallback, .arrayFindIndexCallback, .arrayFindLastCallback, .arrayFindLastIndexCallback, .arrayFilterCallback, .arrayMapCallback, .arrayForEachCallback, .arraySomeCallback, .arrayEveryCallback, .arrayReduceCallback, .arrayReduceRightCallback, .arrayFlatMapCallback, .reduceRightEmpty, .arrayIteratorNextThis, .toLocaleStringNotCallable,
         .weakSetValueInvalid, .weakRefTargetInvalid, .finRegCallbackNotFunction, .finRegTargetInvalid, .finRegHeldIsTarget, .finRegTokenInvalid, .finRegUnregisterTokenInvalid, .weakRefThisNotObject, .weakRefThisWrongClass, .finRegThisNotObject, .finRegThisWrongClass, .weakMapThisNotObject, .weakMapThisWrongClass, .weakSetThisNotObject, .weakSetThisWrongClass, .weakMapEntryNotObject, .weakMapSetNotCallable, .weakSetAddNotCallable, .weakMapComputedNotCallable,
         .moduleNamespaceReplace, .importOptionsNotObject, .importWithNotObject, .importWithNonString,
         .iteratorAbstract, .iteratorFlattenableNotObjectOrString, .iteratorFlattenableNotObject, .iteratorNotObject, .wrapForValidThis, .iteratorHelperThis, .iteratorConcatNotObject, .iteratorConcatNotIterable, .iteratorReduceEmpty, .setterIgnoresThisNotObject, .setterIgnoresHomeObject, .iteratorReduceNotCallable, .iteratorForEachNotCallable, .iterThisMap, .iterThisFilter, .iterThisTake, .iterThisDrop, .iterThisFlatMap, .iterThisReduce, .iterThisToArray, .iterThisForEach, .iterThisSome, .iterThisEvery, .iterThisFind, .iterCallbackMap, .iterCallbackFilter, .iterCallbackFlatMap, .iterCallbackSome, .iterCallbackEvery, .iterCallbackFind:
        return .typeError
    case .stackOverflow, .outOfMemory, .invalidArrayLength, .arrayLengthRange, .bigintNotInteger, .bigintDivByZero,
         .bigintNegativeExponent, .toFixedRange, .toPrecisionRange, .toExponentialRange, .toStringRadixRange,
         .repeatRange, .lengthNegative, .invalidDate, .normalizeForm, .fromCodePointRange, .arrayLengthExceeded,
         .arrayIndexOutOfRange,
         .bigintBitsNegative, .bigintBitsTooLarge,
         .iterTakeNaN, .iterTakeNegative, .iterDropNaN, .iterDropNegative:
        return .rangeError
    case .uriError: return .uriError
    case .thisBeforeSuper, .superTwice: return .referenceError
    case .regexpInvalidFlags, .bigintParseFailed: return .syntaxError
    case .regexpInvalidFlags, .functionParamsMismatch, .functionSourceInjection: return .syntaxError
    }
}

// MARK: - JSC's dynamic texts (names / values embedded)

/// Can't find variable: foo   (tmpl.cantFind)
nonisolated func justJscCantFindVariableText(_ name: String) -> String { "Can't find variable: \(name)" }
/// Cannot access 'x' before initialization.   (tmpl.tdzName, tmpl.tdzClass)
nonisolated func justJscTDZText(_ name: String) -> String { "Cannot access '\(name)' before initialization." }
// CORE-22 module texts (templates; checked in ModuleTests against the mod.* / tmpl.import* captures).
/// Importing binding name 'x' is not found.   (mod.importNotFound; `indirect`: mod.indirectNotFound)
nonisolated func justJscModuleResolveText(_ name: String, indirect: Bool, _ kind: Int) -> String {
    let head = indirect ? "Indirectly exported binding name '\(name)'" : "Importing binding name '\(name)'"
    switch kind {
    case 1: return head + " cannot be resolved due to ambiguous multiple bindings."   // mod.importAmbiguous / indirectAmbiguous
    case 2: return head + " cannot be resolved by star export entries."              // mod.importStarDefault / indirectStarDefault
    default: return head + " is not found."
    }
}
/// dynamic import's options.with includes unsupported attribute "foo"   (tmpl.importWithUnsupported)
nonisolated func justJscImportUnsupportedAttributeText(_ key: String) -> String {
    "dynamic import's options.with includes unsupported attribute \"\(key)\""
}
/// Import attribute type "css" is not valid   (tmpl.importTypeInvalid)
nonisolated func justJscImportTypeInvalidText(_ type: String) -> String { "Import attribute type \"\(type)\" is not valid" }
/// Cannot call a class constructor A without |new|   (tmpl.classCtorCall)
nonisolated func justJscClassCallText(_ name: String) -> String { "Cannot call a class constructor \(name) without |new|" }
/// Cannot destructure property 'a' from null or undefined value   (tmpl.destructProp)
nonisolated func justJscDestructureText(_ prop: String) -> String { "Cannot destructure property '\(prop)' from null or undefined value" }
/// JSON Parse error: <detail>   (tmpl.jsonParseEnd "Unexpected EOF", tmpl.jsonParseTok `Unexpected identifier "x"`, rt.jsonParse "Expected '}'")
nonisolated func justJscJSONParseText(_ detail: String) -> String { "JSON Parse error: \(detail)" }

/// JSC `JSObject::calculatedClassName`: the constructor name the prototype chain names; when that is missing or
/// "Object", a string @@toStringTag found on the chain ("Math", "Array Iterator"); then the internal class name
/// ("Arguments", "ProxyObject", "global"); else "Object" (PARSE-24 probes `pos.cls.*`).
/// Reads plain data properties only (no getter runs while an error is being built).
nonisolated func justJscClassName(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> String {
    func dataSlot(_ obj: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> JustValue? {
        let s = obj.pointee.shape
        let i = justShapeFind(s, a)
        if i < 0 || UInt32(justShapePropFlags(s, i)) & JP.kindMask != JP.kindData { return nil }
        return justSlot(obj, Int(i)).pointee
    }
    let cls = o.pointee.classID
    if cls == JustClass.proxy.rawValue { return "ProxyObject" }
    var p = o.pointee.shape.pointee.proto
    var depth = 0
    while let proto = p, depth < 32 {
        if let c = dataSlot(proto, JA.constructor) {
            if c.isObj, let n = dataSlot(c.objPtr, JA.name), n.isString {
                let s = justStringCellToSwift(n.strPtr)
                if !s.isEmpty && s != "Object" { return s }
            }
            break
        }
        p = proto.pointee.shape.pointee.proto
        depth += 1
    }
    var q: UnsafeMutablePointer<JustObject>? = o
    depth = 0
    while let obj = q, depth < 32 {
        if obj.pointee.classID == JustClass.proxy.rawValue { break }
        if let t = dataSlot(obj, JA.symToStringTag) {
            if t.isString { let s = justStringCellToSwift(t.strPtr); if !s.isEmpty { return s } }
            break
        }
        q = obj.pointee.shape.pointee.proto
        depth += 1
    }
    switch cls {
    case JustClass.arguments.rawValue, JustClass.mappedArguments.rawValue: return "Arguments"
    case JustClass.global.rawValue: return "global"
    case JustClass.array.rawValue: return "Array"
    default: return "Object"
    }
}

/// Decimal digits of a BigInt cell (the description of a bigint in an error text).
nonisolated func justJscBigIntDecimal(_ v: JustValue) -> String {
    var limbs = justBigIntValue(v).limbs
    let neg = justBigIntValue(v).negative
    while let l = limbs.last, l == 0 { limbs.removeLast() }
    if limbs.isEmpty { return "0" }
    var chunks: [UInt32] = []
    while !limbs.isEmpty {
        var rem: UInt64 = 0
        for i in stride(from: limbs.count - 1, through: 0, by: -1) {
            let cur = (rem << 32) | UInt64(limbs[i])
            limbs[i] = UInt32(cur / 1_000_000_000)
            rem = cur % 1_000_000_000
        }
        chunks.append(UInt32(rem))
        while let l = limbs.last, l == 0 { limbs.removeLast() }
    }
    var s = neg ? "-" : ""
    s += String(chunks.last!)
    for c in chunks.dropLast().reversed() { let t = String(c); s += String(repeating: "0", count: 9 - t.count) + t }
    return s
}

/// JSC `errorDescriptionForValue`: strings quoted, callables "function", other objects by class name, symbols as
/// Symbol(desc), everything else as ToString. Never runs JS.
nonisolated func justJscValueDescription(_ h: JustHeapPtr, _ v: JustValue) -> String {
    if v.isUndefined { return "undefined" }
    if v.isNull { return "null" }
    if v.isString { return "\"" + justStringCellToSwift(v.strPtr) + "\"" }
    if v.isSymbol {
        let d = v.symPtr.pointee.description
        return "Symbol(" + (d.isString ? justStringCellToSwift(d.strPtr) : "") + ")"
    }
    if v.isObj { return justIsCallable(h, v) ? "function" : justJscClassName(h, v.objPtr) }
    if v.isBigInt { return justJscBigIntDecimal(v) }
    return justDisplay(v)
}

/// What follows "' is " in the "(In '…')" clause: a Symbol is "a Symbol", an object "an instance of <Class>".
nonisolated func justJscDisplayValue(_ h: JustHeapPtr, _ v: JustValue) -> String {
    if v.isSymbol { return "a Symbol" }
    if v.isObj { return "an instance of " + justJscValueDescription(h, v) }
    return justJscValueDescription(h, v)
}

/// "<v> is not a function" / "<v> is not an object" / "<v> is not a constructor": the base texts, before the source
/// appender completes them.
nonisolated func justJscNotAFunctionBase(_ h: JustHeapPtr, _ v: JustValue) -> String { justJscValueDescription(h, v) + " is not a function" }
nonisolated func justJscNotAnObjectBase(_ h: JustHeapPtr, _ v: JustValue) -> String { justJscValueDescription(h, v) + " is not an object" }
nonisolated func justJscNotAConstructorBase(_ h: JustHeapPtr, _ v: JustValue) -> String { justJscValueDescription(h, v) + " is not a constructor" }

nonisolated enum JustJscAppenderKind { case notAnObject, notAFunction, notAConstructor }

/// JSC `functionCallBase`: `foo.bar` out of `foo.bar(baz)`, scanning right to left over balanced parentheses (and
/// `/* */` comments). nil when the text does not end in `)` or the open parenthesis is its first character.
nonisolated func justJscFunctionCallBase(_ text: String) -> String? {
    let chars = Array(text.utf16)
    let n = chars.count
    guard n >= 2, chars[n - 1] == 0x29 else { return nil }
    var parenStack = 1
    var inComment = false
    var idx = n - 2
    while parenStack > 0 && idx > 0 {
        let c = chars[idx]
        if inComment {
            if c == 0x2A, chars[idx - 1] == 0x2F { inComment = false; idx -= 1 }
        } else if c == 0x28 {
            parenStack -= 1
        } else if c == 0x29 {
            parenStack += 1
        } else if c == 0x2F, chars[idx - 1] == 0x2A {
            inComment = true; idx -= 1
        }
        if parenStack > 0 { idx -= 1 }
    }
    guard parenStack == 0, idx > 0 else { return nil }
    return String(utf16CodeUnits: Array(chars[0 ..< idx]), count: idx)
}

/// JSC's source appender (ErrorInstance::m_sourceAppender), as a pure function. `baseMessage` is the text the throw
/// site gave ("undefined is not an object"), `display` the value text for the "(In …)" clause
/// (`justJscDisplayValue`), `span` the source text of the raising expression (the srcPC span; CORE-09 supplies it).
///   notAnObject / notAConstructor: "<base> (evaluating '<span>')"
///   notAFunction: "<callee> is not a function. (In '<span>', '<callee>' is <display>)" or "<base> (evaluating '<span>')"
nonisolated func justJscSourceAppended(kind: JustJscAppenderKind, baseMessage: String, display: String, span: String) -> String {
    switch kind {
    case .notAnObject, .notAConstructor:
        return baseMessage + " (evaluating '\(span)')"
    case .notAFunction:
        if let callee = justJscFunctionCallBase(span) {
            return "\(callee) is not a function. (In '\(span)', '\(callee)' is \(display))"
        }
        return baseMessage + " (evaluating '\(span)')"
    }
}

// MARK: - RegExp compile errors: QuickJS-style (RegExpCompiler.swift) -> JSC wording

/// Maps a `RegExpCompileResult.error` string of Sources/Just/RegExp/RegExpCompiler.swift (QuickJS-derived wording) to
/// the SyntaxError message JSC gives for the same pattern: "Invalid regular expression: <jsc text>".
///
/// `unicode` is true under the u or v flag (the compiler words several cases alike and JSC words them per mode).
/// Returns nil when JSC raises NO error for such a pattern (JSC clamps huge quantifier bounds instead of failing:
/// `new RegExp("a{99999999999}")` compiles in jsc, probes re.quantHuge / re.quantHuge2), so the caller must clamp
/// and carry on. Texts come from the re.* probes (Tests/JustTests/JscCapturedTexts.swift). The one text with no jsc
/// probe is "regular expression too large" (the compiler's output-size guard, which jsc never hit in any probe):
/// it is kept as JSC's own Yarr wording and marked unverified.
nonisolated func justRegExpJSCMessage(_ quickjs: String, unicode: Bool) -> String? {
    let p = "Invalid regular expression: "
    func hasPrefix(_ s: String) -> Bool { quickjs.hasPrefix(s) }
    switch quickjs {
    case "quantifier too large": return nil
    case "regular expression too large": return p + "regular expression too large"        // UNVERIFIED: no jsc probe reaches it
    case "unexpected character in pattern": return p + "unmatched parentheses"              // re.unmatchedParen
    case "nothing to repeat": return p + "nothing to repeat"                                // re.nothingToRepeat*
    case "numbers out of order in quantifier": return p + "numbers out of order in {} quantifier" // re.quantOutOfOrder
    case "incomplete quantifier": return p + "incomplete {} quantifier for Unicode pattern" // re.incompleteQuantU
    case "unmatched ']'", "unmatched '}'": return p + "unmatched ] or } bracket for Unicode pattern" // re.unmatchedBracketU
    case "pattern ends with backslash", "pattern ends with backslash in class": return p + "\\ at end of pattern" // re.endsBackslash
    case "invalid Unicode property escape", "unterminated Unicode property escape", "expected '{' after \\p/\\P",
         "unterminated \\p{}":
        return p + "invalid property expression"                                            // re.prop*
    case "expected '<' after \\k": return p + "invalid escaped character for Unicode pattern" // re.backrefKNoAngleU
    case "unterminated named backreference": return p + "invalid \\k<> named backreference"  // re.backrefNamedUnterminated
    case "pattern ends after \\c": return p + "invalid escaped character for Unicode pattern" // re.endsAfterCU
    case "invalid hex escape", "invalid hex escape in class": return p + "invalid escaped character for Unicode pattern" // re.hexU
    case "Unicode escape out of range", "invalid \\u{} escape": return p + "invalid Unicode code point \\u{} escape" // re.unicodeRangeU
    case "invalid Unicode escape", "invalid \\u in class": return p + "invalid Unicode \\u escape" // re.unicodeBadU
    case "invalid escape sequence", "invalid escape in character class": return p + "invalid escaped character for Unicode pattern" // re.escapeBadU
    case "unterminated group", "unterminated lookahead", "unterminated lookbehind": return p + "missing )" // re.groupMissingClose
    case "invalid group specifier": return p + "unrecognized character after (?"            // re.groupSpecifier
    case "unterminated group name", "empty group name", "invalid capture group name": return p + "invalid group specifier name" // re.groupName*
    case "character class range with shorthand class": return p + "invalid range in character class for Unicode pattern" // re.classShorthandRangeU
    case "range out of order in character class": return p + "range out of order in character class" // re.classRangeOrder
    case "unterminated character class": return p + "missing terminating ] for character class" // re.classUnterminated
    case "invalid class escape": return p + "invalid octal escape for Unicode pattern"      // re.classEscapeDigitU
    case "bad \\c", "invalid control escape": return p + "invalid \\c escape for Unicode pattern" // re.classBadCU, re.vControlC
    case "negated character class may contain strings": return p + "negated class set may contain strings" // re.vNegatedStrings
    case "invalid set operation on a range", "invalid set operation", "invalid set operation in class union",
         "invalid double punctuator in class":
        return p + "invalid operation in class set"                                         // re.vRangeIntersect, re.vMixedOps, re.vDoublePunct
    case "invalid character in class set operation", "invalid character in class: must be escaped":
        return p + "invalid class set character"                                            // re.vTripleAmp, re.vSyntaxChar
    case "expected '{' after \\q": return p + "invalid escaped character for Unicode pattern" // re.vQNoBrace
    case "unterminated \\q{}": return p + "invalid class set character"                     // re.vQUnterminated
    default: break
    }
    if hasPrefix("invalid Unicode property name:") || hasPrefix("invalid Unicode property:") { return p + "invalid property expression" } // re.propUnknown*
    if hasPrefix("invalid backreference ") { return p + "invalid backreference for Unicode pattern" }     // re.backrefBigU
    if hasPrefix("undefined named backreference:") { return p + "invalid \\k<> named backreference" }      // re.backrefNamedMissing
    if hasPrefix("duplicate group name:") { return p + "duplicate group specifier name" }                  // re.groupNameDuplicate
    _ = unicode
    return p + quickjs   // an unmapped compiler string: surfaces the QuickJS wording (the test lists every one it knows)
}

/// The SyntaxError message for invalid RegExp flags (`new RegExp("a", "zz")`, a literal's bad flags).
nonisolated let justRegExpInvalidFlagsText: StaticString = "Invalid flags supplied to RegExp constructor."   // re.flagsBad
