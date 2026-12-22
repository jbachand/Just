// JustOps.swift
// Just (docs/JUST_ENGINE.md §3, docs/JUST.md): the instruction set.
//
// One instruction = an op word (Int32) + operand words. Jump operands are
// offsets from the op word (ip += offset; <= 0 is a back-edge). Property sites carry their inline-cache index.
// A "B" op works on a borrowed value: the borrow pass (Lower/JustPasses.swift) proved
// that the local it came from keeps the value alive until its consumer, so
// neither the dup at the push nor the free at the consumer happens.
//
// Moved from the prototype (Sources/JeffJS/Just/JustOps.swift, W1-01): the prototype's
// own ops, in its order. The JeffJS tier's ops (element access, try/catch, classes,
// generators, ...) are not part of Just; Just adds its own as each package lands
// (append only, never renumber).

nonisolated enum JOp: UInt8 {
    case pushInt = 0          // k
    case pushUndef, pushNull, pushTrue, pushFalse
    case pushDouble           // lo hi
    case getLoc, getLocB      // i
    case putLoc, setLoc       // i
    case getArg, getArgB      // i
    case putArg, setArg       // i
    case getLocCheck          // i      (TDZ)
    case setLocUninit         // i
    case getVarRef, getVarRefCheck, putVarRef, putVarRefCheck   // i
    case closeLoc             // i
    case incLoc, decLoc       // i
    case arithLocLoc          // ar a b
    case arithLocImm          // ar a k
    case arithConst           // ar lo hi   (TOS = TOS ar constant)
    case cmpLocLoc, cmpLocImm // cmp a b|k  (push bool)
    case addLoc               // i k
    // Register-fused statement shapes (the fusion pass):
    case arithLL2L            // ar a b d t   locals[d] = locals[a] ar locals[b]  (t: then ToInt32)
    case arithLI2L            // ar a k d t   locals[d] = locals[a] ar k
    case incCmpBr             // i k sub target   locals[i] += 1; branch on locals[i] <sub> k
    case cmpLocImmBr          // i k sub target
    case cmpArgImmBr          // i k sub target
    case arithArgImm          // ar a k        push args[a] ar k
    case arithFF              // ar a atomA icA b atomB icB   push locals[a].A ar locals[b].B
    case arithLF2L            // ar a o atom ic d t           locals[d] = locals[a] ar locals[o].atom
    // Register form: operands are refs, kind in bits 28-29: 0 local, 1 argument, 2 int constant (28-bit).
    case rbin                 // ar dst a b t   locals[dst] = a ar b  (t: then ToInt32)
    case rcmpBr               // sub a b target
    case rbini                // ar dst a b t   specialized: both ints, ar 0..5
    case rbinLL, rbinLK, rbinAK   // ar dst a b t   operand kinds fixed at lowering: local∘local, local∘const, arg∘const (raw); dst -1 = push
    case rbinLLi, rbinLKi, rbinAKi  // ... quickened: both ints
    case newObjT              // ic n      object literal born with its final shape (ic.shape), n inline slots = undefined
    case initField            // k         pop v; slot k of the object below = v (template literal fill)
    case arithLC2L            // a d n ar1 lo1 hi1 ar2 lo2 hi2  locals[d] = (locals[a] ar1 k1) [ar2 k2]
    case add, sub, mul, div, mod, band, bor, bxor, shl, sar, shr
    case lt, lte, gt, gte, eq, neq, seq, sneq
    case neg, plus, inc, dec, postInc, postDec, not, lnot, toInt32
    case cmpBr                // sub target   (sub: bits 0-2 lt lte gt gte eq neq seq sneq, bit 3 branch when true)
    case goto_                // target
    case ifTrue, ifFalse      // target
    case drop, dup, perm3, swap, nip, insert2, insert3
    case object
    case defineField          // atom ic
    case getField, getFieldB  // atom ic
    case getField2            // atom ic
    case putField, putFieldB  // atom ic
    case getLocField          // loc atom ic  (receiver borrowed from the local)
    case getArgField          // atom ic      (receiver: argument 0)
    case getVar               // atom ic
    case putVar               // atom ic
    case defineFunc           // atom
    case defineVar            // atom
    case fclosure             // child index
    case call                 // argc flags dest
    case callMethod           // argc flags dest
    case callCtor             // argc flags dest
    case ret, retUndef
    case pushThis, pushThisB
    // Specialized ops (quickening, CPython 3.11 / JSC): a generic op rewrites its own op word into one
    // of these once it has seen the common case; same operands; a failed guard rewrites it back
    // (with the no-specialize bit 0x100 set in the op word) and re-dispatches.
    case getFieldIn, getFieldBIn, getLocFieldIn, getField2In, getField2Proto, putFieldIn, putFieldBIn
    case arithLL2Li, incCmpBri, cmpLocImmBri, cmpArgImmBri
    case setName              // atom
    // W1-28 exprtree: rbinLLi / rbinLKi split per operator (one handler, no operator switch).
    // Operands as rbinLL / rbinLK; with t = 1 (`| 0` folded) add/sub wrap instead of de-specializing on overflow.
    case raddLLi, rsubLLi, randLLi, rorLLi, rxorLLi, rshlLLi, rsarLLi
    case raddLKi, rsubLKi, randLKi, rorLKi, rxorLKi, rshlLKi, rsarLKi
    // W1-28 methodcall: callMethod quickened at a site whose callee was a JS function (guard: kind 1; else back to callMethod).
    case callMethodJ          // argc flags dest
    case nop
    // CORE-23 (appended after nop: never renumber).
    case rmulLLi, rmulLKi     // rbinLL / rbinLK operands, ar 2 quickened: both ints, the product an int (no overflow, no -0 unless `|0`)
    case arithLC2Ld           // arithLC2L operands, quickened: the local is a double and every step is + - *
    case incLtBri             // incCmpBr operands, quickened for sub 8 (`++i < K` branches): an int local
    case thisFieldArith       // ar atom icR icW b   this.atom = this.atom ar b   (b a register-form ref: local / arg / int)
    case retThisField         // atom ic             return this.atom
    case pollInterrupt        // CORE-11: stub op the loop back-edges jump to when h.interrupt is set (service the request, resume at h.pollResume)
    // CORE-15 (appended: never renumber). Exceptions: the handler table (JustEH, VM/Exceptions.swift) is consulted only
    // when something throws; there is no op at a try's entry or exit.
    case throw_               // pop v; throw v
    case tryBegin             // region depth   IR only (LInsn; targetPC = the handler): never in emitted code
    case tryEnd               // region         IR only
    // CORE-20 (appended: never renumber). Generators and async functions: frame park/resume (VM/Suspend.swift).
    // A suspension moves the frame's live slots [args][locals][operands] into the generator / async state record
    // and leaves the activation as `ret` does; resumption moves them back above the running stack.
    case initialYield         // —              generator prologue done: make the generator object, park, return it
    case yield_               // —              pop v; park; next() returns {value: v, done: false}
    case resumeGen            // target         resume point (the received value is on TOS): next → goto target;
                              //                throw → throw it; return → fall through to the return path
    case yieldStarInit        // —              pop v; push GetIterator(v) and its `next`
    case yieldStar            // target         [iter next received] one delegation step: done → [value], goto target
                              //                (return mode: fall through); else park, yield the inner result as is
    case asyncStart           // loc            async prologue: locs[loc] = the result promise
    case await_               // loc            pop v; Await(v): park on PromiseResolve(v); an in-place caller gets locs[loc]
    case asyncResolve         // —              [v promise] -> [promise], promise resolved with v
    case asyncReject          // —              [e promise] -> [promise], promise rejected with e
    // CORE-19 (appended: never renumber). Iteration (VM/Iteration.swift). `s` names two hidden locals s, s+1 that
    // hold the loop's state (for-of: the iterator record or a fast array/string + index; for-in: the key iterator
    // + the object). The *Next ops always push one value (the key/value, or undefined when done) and jump to
    // `target` when done, so every path out of them has the same depth.
    case forInStart           // s          pop v; start enumerating v's keys
    case forInNext            // s target   push the next key; done: push undefined, goto target
    case forOfStart           // s          pop v; GetIterator(v)
    case forOfNext            // s target   push the next value; done: push undefined, goto target
    case forOfClose           // s          IteratorClose (normal completion: break / return / continue out)
    // PERF-1 (appended: never renumber). An interrupt request rewrites every loop back-edge op word to
    // a pollBackEdge word (VM/Poll.swift); the arm restores the full original word, polls, and runs it.
    case pollBackEdge
    // PARSE-18 (appended: never renumber). Destructuring, spread, rest, the parameter prologue: one op, one arm, one
    // out-of-line helper (VM/Patterns.swift `justPatternOp`); `sub` selects the operation (JustPatSub).
    case pattern              // sub a b
    // PARSE-16 (appended: never renumber). Operators, assignment, literals and templates the AST emitter needs
    // (VM/Ops16.swift `justOp16`). Each is a cold out-of-line arm; the hot kernel arms are untouched.
    case pushStr              // atom          push the string value of atom (owned)
    case regexpNew            // srcAtom bits  compile srcAtom under the flag bits and build a fresh RegExp object
    case bigintNew            // atom          parse the digit atom (decimal/hex/etc.) to a BigInt value
    case toStr                // —             pop v; push ToString(v)
    case concatStr            // —             pop b, a (both strings); push a⊕b (template-literal join)
    case powOp                // —             pop b, a; push a ** b
    case inOp                 // —             pop obj, key; push (key in obj)
    case instOf               // ic            pop target, val; push (val instanceof target); caches ic, ic + 1
    case typeofOp             // —             pop v; push typeof v (interned string)
    case typeofVar            // atom ic       non-throwing global read; push typeof of it
    case getByVal             // —             pop key, obj; push obj[ToPropertyKey(key)]
    case getByVal2            // —             [obj key] -> [obj val]: keep the receiver (method call on a computed key)
    case putByVal             // keep          [obj key val] -> [val?]: obj[key] = val
    case defineByVal          // —             [obj key val] -> [obj]: CreateDataProperty (computed object-literal key)
    case delField             // atom          pop obj; push delete obj.atom (bool)
    case delByVal             // —             pop key, obj; push delete obj[key]
    case delVar               // atom          delete the global binding atom; push bool
    case arrayLit             // n             pop n values (`.uninitialized` = elision hole); push a new Array
    case newTargetOp          // —             push the current activation's new.target (undefined outside construct)
    case setProtoLit          // —             [obj proto] -> [obj]: `{ __proto__: proto }` [[SetPrototypeOf]]
    case binSlow              // ar            [a b] -> [a <op> b] for the non-numeric cases of a generic binary op
    case pushHole             // —             push `.uninitialized` (an array-literal elision hole)
    // PARSE-19 (appended: never renumber). Classes, fields, private names, super: one op, one arm, one out-of-line
    // helper (VM/Classes.swift `justClassOp`); `sub` selects the operation (JustClassSub).
    case classOp              // sub a b
    // PARSE-20 (appended: never renumber). Async generators, for-await, yield* in async generators, AsyncIteratorClose:
    // one op, one arm, one out-of-line helper (VM/SuspendAsync.swift `justAsyncOp`); `sub` selects (JustAsyncSub).
    case asyncOp              // sub a b
    // CORE-21 (appended: never renumber). Direct / indirect eval and `with`: object environment records, dynamic name
    // lookups, the direct-eval call. One op, one arm, one out-of-line helper (VM/Eval.swift `justEvalOp`); `sub`
    // selects the operation (JustEvalSub).
    case evalOp               // sub a b
    // PERF-THROW (appended: never renumber). Dense integer `switch`: the discriminant local `loc`, the lowest case
    // value `min`, the table size `n`; n + 1 `goto_` follow (one per value, then the default). An int (or an
    // integral double) v with 0 <= v - min < n takes goto k = v - min, anything else the last one; the arm reads
    // that goto's offset directly (one dispatch).
    case switchJmp            // loc min n
    case templateObject       // site       push the realm's frozen template object for this code site
    // Quickened callMethod when this site forwarded a built-in call/apply to a bytecode target.
    case forwardCallMethod, forwardApplyMethod, forwardBoundCall, forwardBoundMethod   // argc flags dest
    // PERF-FIELD-QUICK (appended: never renumber). Quickened field reads, same operands as the generic op; a failed
    // guard rewrites the generic op back (no-specialize bit set).
    case getArgFieldIn        // atom ic      getArgField at a monomorphic own in-object slot (guard: argument 0's shape)
    case getFieldALen, getFieldBALen   // atom ic      getField / getFieldB of `length` on an Array (guard: class array, length <= Int32.max)
    case getLocFieldALen      // loc atom ic  getLocField likewise
    case getArgFieldALen      // atom ic      getArgField likewise
    case callMethodPush       // argc flags dest   callMethod quickened by Array.prototype.push itself (argc 1): the append in the loop
    case callJ                // argc flags dest   call quickened at a site whose callee was a JS function of this realm (as callMethodJ)
    // PERF-NATIVE-CALL (appended: never renumber). The method read of a native method call, quickened.
    case getField2Out         // atom ic      getField2 at a monomorphic own slot past the four in-object ones (`Math.abs`, `Object.keys`)
    case getField2Str         // atom ic      getField2 on a string primitive whose method is an own data slot of %String.prototype%
    case callMethodN          // argc flags dest   callMethod quickened at a site whose callee was a native function of this realm
}

/// Operand words after the op word, per op.
nonisolated func justOperandCount(_ op: JOp) -> Int {
    switch op {
    case .pushInt, .getLoc, .getLocB, .putLoc, .setLoc, .getArg, .getArgB, .putArg, .setArg, .getLocCheck,
         .setLocUninit, .getVarRef, .getVarRefCheck, .putVarRef, .putVarRefCheck, .closeLoc, .incLoc, .decLoc,
         .goto_, .ifTrue, .ifFalse, .defineFunc, .defineVar, .fclosure, .setName, .initField, .tryEnd,
         .resumeGen, .yieldStar, .asyncStart, .await_,
         .forInStart, .forOfStart, .forOfClose,
         .pushStr, .bigintNew, .powOp, .delField, .delVar, .arrayLit, .putByVal, .binSlow, .templateObject, .instOf:
        return 1
    case .regexpNew, .typeofVar:
        return 2
    case .pushDouble, .cmpBr, .defineField, .getField, .getFieldB, .getField2, .putField, .putFieldB,
         .getArgField, .getVar, .putVar, .addLoc, .newObjT,
         .getFieldIn, .getFieldBIn, .getField2In, .getField2Proto, .putFieldIn, .putFieldBIn, .retThisField, .tryBegin,
         .getArgFieldIn, .getFieldALen, .getFieldBALen, .getArgFieldALen, .getField2Out, .getField2Str,
         .forInNext, .forOfNext:
        return 2
    case .pattern, .classOp, .asyncOp, .evalOp, .switchJmp:
        return 3
    case .call, .callMethod, .callCtor, .callMethodJ, .callMethodPush, .callJ, .callMethodN, .forwardCallMethod, .forwardApplyMethod, .forwardBoundCall, .forwardBoundMethod:   // argc flags dest (dest: -1 push, -2 drop, else local | 0x10000 ToInt32)
        return 3
    case .getLocFieldIn, .getLocFieldALen, .arithLocLoc, .arithLocImm, .getLocField, .arithConst, .cmpLocLoc, .cmpLocImm, .arithArgImm:
        return 3
    case .incCmpBr, .cmpLocImmBr, .cmpArgImmBr, .incCmpBri, .cmpLocImmBri, .cmpArgImmBri, .rcmpBr, .incLtBri:
        return 4
    case .arithLL2L, .arithLI2L, .arithLL2Li, .rbin, .rbini, .rbinLL, .rbinLK, .rbinLLi, .rbinLKi, .rbinAK, .rbinAKi,
         .raddLLi, .rsubLLi, .randLLi, .rorLLi, .rxorLLi, .rshlLLi, .rsarLLi,
         .raddLKi, .rsubLKi, .randLKi, .rorLKi, .rxorLKi, .rshlLKi, .rsarLKi, .rmulLLi, .rmulLKi, .thisFieldArith:
        return 5
    case .arithFF, .arithLF2L:
        return 7
    case .arithLC2L, .arithLC2Ld:
        return 9
    default:
        return 0
    }
}

/// `just --dump`: the code, one instruction per line.
nonisolated func justDisassemble(_ c: UnsafeMutablePointer<JustCode>, name: String) -> String {
    var out = "just \(name): args=\(c.pointee.argCount) vars=\(c.pointee.varCount) words=\(c.pointee.opCount)\n"
    var pc = 0
    while pc < Int(c.pointee.opCount) {
        let op = JOp(rawValue: UInt8(truncatingIfNeeded: c.pointee.ops[pc]))!
        let n = justOperandCount(op)
        let args = (0..<n).map { String(c.pointee.ops[pc + 1 + $0]) }.joined(separator: " ")
        out += String(format: "  %4d  ", pc) + "\(op) \(args)\n"
        pc += 1 + n
    }
    return out
}
