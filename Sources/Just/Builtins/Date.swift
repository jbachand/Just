// Date.swift — BLT-26: the Date builtin (ES §21.4) over BLT-25's DateMath (pure math, parse, text).
// This file: the family rows (JSC key order, golden intrinsics snapshot), the per-thread local-time state,
// the brand check, the constructor and the statics (now / parse / UTC), @@toPrimitive and toJSON.
// Getters/setters: DateAccess.swift. Text (toString & co, toISOString, toLocale* over the BLT-32 Intl host):
// DateText.swift. Instances are class `.date` records whose word `a` is the time value (Payloads.swift).
// Texts are JSC's (Scripts/just_jsc_probes.js `rt.date*`); every brand failure is JSC's generic "Type error".

import Foundation

// MARK: - Per-thread state (D1: one runtime per JS thread)

/// Local-time memo (JustLocalZone over the system zone). One per thread:
/// the system zone is process-wide, and every runtime on a thread shares the memo.
/// Contract gap: `JustOptions.timeZone` is not wired to the heap; a per-heap zone needs a heap slot (CORE-11).
nonisolated struct JustDateState {
    var zone: JustLocalZone<JustSystemZone>
}

nonisolated(unsafe) private let justDateStateKey: pthread_key_t = {
    var k = pthread_key_t()
    pthread_key_create(&k) { raw in
        #if os(Android)
        guard let raw else { return }
        #endif
        let p = raw.assumingMemoryBound(to: JustDateState.self)
        p.deinitialize(count: 1)
        p.deallocate()
    }
    return k
}()

@inline(never) nonisolated private func justDateStateMake() -> UnsafeMutablePointer<JustDateState> {
    let p = UnsafeMutablePointer<JustDateState>.allocate(capacity: 1)
    p.initialize(to: JustDateState(zone: JustLocalZone(host: JustSystemZone())))
    pthread_setspecific(justDateStateKey, p)
    return p
}

/// This thread's Date state (created on first use).
@inline(__always) nonisolated func justDateState() -> UnsafeMutablePointer<JustDateState> {
    if let r = pthread_getspecific(justDateStateKey) { return r.assumingMemoryBound(to: JustDateState.self) }
    return justDateStateMake()
}

/// LocalTime(t) / UTC(t) through the thread's memo.
@inline(__always) nonisolated func justDateLocal(_ t: Double) -> Double { justDateState().pointee.zone.localTime(t) }
@inline(__always) nonisolated func justDateUTC(_ t: Double) -> Double { justDateState().pointee.zone.utc(t) }

/// Current time in ms since the epoch, floored to an integer (JSC's Date.now).
nonisolated func justDateNowMs() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_REALTIME, &ts)
    return (Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec / 1_000_000)).rounded(.down)
}

// MARK: - Brand check

/// thisTimeValue(this): the Date record (borrowed), or nil with JSC's "Type error" set.
@inline(__always) nonisolated func justDateThis(_ h: JustHeapPtr, _ this: UInt64) -> UnsafeMutablePointer<JustObject>? {
    if let o = justThisOfClass(this, .date) { return o }
    _ = justThrow(h, .typeError, .genericTypeError)
    return nil
}

// MARK: - Constructor and statics

/// MakeFullYear (§21.4.1.29 / Annex B setYear): 0...99 after truncation -> 1900 + that.
@inline(__always) nonisolated func justDateFullYear(_ y: Double) -> Double {
    if y.isNaN { return y }
    let t = y.rounded(.towardZero)
    return t >= 0 && t <= 99 ? 1900 + t : y
}

/// Parse a string value (borrowed) as a date, through the thread's zone.
nonisolated func justDateParseString(_ s: JustValue) -> Double {
    let u = justStringCellUnits(s.strPtr)
    let z = justDateState()
    if let l = u.latin1 { return JustDateMath.parse(UnsafeBufferPointer(start: l, count: u.count), zone: &z.pointee.zone) }
    return JustDateMath.parse(UnsafeBufferPointer(start: u.utf16, count: u.count), zone: &z.pointee.zone)
}

/// ToNumber of up to 7 arguments into `out` (absent = default). false = exception.
nonisolated private func justDateNumbers(_ h: JustHeapPtr, _ argv: UnsafeMutableRawPointer, _ argc: Int32,
                                         _ out: UnsafeMutablePointer<Double>) -> Bool {
    let n = min(justArgc(argc), 7)
    for i in 0..<n {
        let v = justArg(argv, argc, i)
        if v.isNumber { out[i] = v.number; continue }
        guard let d = justToNumber(h, v) else { return false }
        out[i] = d
    }
    return true
}

/// MakeDate from the (year, month[, date, h, min, s, ms]) list, before UTC / TimeClip.
@inline(__always) nonisolated private func justDateFromFields(_ f: UnsafeMutablePointer<Double>) -> Double {
    JustDateMath.makeDate(JustDateMath.makeDay(justDateFullYear(f[0]), f[1], f[2]), JustDateMath.makeTime(f[3], f[4], f[5], f[6]))
}

nonisolated let justDateConstruct: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justDateString(h, justDateNowMs(), magic: 0).bits }     // Date(): ToDateString(now)
    let n = justArgc(argc)
    var tv: Double
    if n == 0 {
        tv = justDateNowMs()
    } else if n == 1 {
        let v = justArg(argv, argc, 0)
        if v.isNumber { tv = v.number }
        else if v.isObj && v.objPtr.pointee.classID == JustClass.date.rawValue { tv = justDateTime(v.objPtr) }
        else {
            let p = justToPrimitive(h, v, .default)
            if p.isException { return p.bits }
            if p.isString { tv = justDateParseString(p) }
            else { guard let d = justToNumber(h, p) else { justFree(h, p); return JustValue.exception.bits }; tv = d }
            justFree(h, p)
        }
        tv = JustDateMath.timeClip(tv)
    } else {
        var f: (Double, Double, Double, Double, Double, Double, Double) = (0, 0, 1, 0, 0, 0, 0)
        let ok = withUnsafeMutableBytes(of: &f) { justDateNumbers(h, argv, argc, $0.baseAddress!.assumingMemoryBound(to: Double.self)) }
        if !ok { return JustValue.exception.bits }
        let local = withUnsafeMutableBytes(of: &f) { justDateFromFields($0.baseAddress!.assumingMemoryBound(to: Double.self)) }
        tv = JustDateMath.timeClip(justDateUTC(local))
    }
    // OrdinaryCreateFromConstructor(newTarget, %Date.prototype%) after the arguments (spec order).
    let nt = JustValue(bits: this)
    var proto = justIntrinsicObject(h, .dateProto)
    var pv = JustValue.undefined
    if nt.isObj && nt.objPtr != justCallee(callee) {
        pv = justGet(h, nt.objPtr, JA.prototype)
        if pv.isException { return pv.bits }
        if pv.isObj { proto = pv.objPtr }
        else { proto = justIntrinsicObject(h, .dateProto) }   // CORE-14: new.target's realm intrinsic when cross-realm
    }
    let r = justNewDate(h, proto: proto, time: tv)
    justFree(h, pv)
    return r.bits
}

nonisolated let justDateNow: JustNativeFn = { _, _, _, _, _ in justNumber(justDateNowMs()).bits }

nonisolated let justDateParse: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let s = justToString(h, justArg(argv, argc, 0))
    if s.isException { return s.bits }
    let t = justDateParseString(s)
    justFree(h, s)
    return justNumber(t).bits
}

nonisolated let justDateUTCFn: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    var f: (Double, Double, Double, Double, Double, Double, Double) = (.nan, 0, 1, 0, 0, 0, 0)
    let ok = withUnsafeMutableBytes(of: &f) { justDateNumbers(h, argv, argc, $0.baseAddress!.assumingMemoryBound(to: Double.self)) }
    if !ok { return JustValue.exception.bits }
    let t = withUnsafeMutableBytes(of: &f) { justDateFromFields($0.baseAddress!.assumingMemoryBound(to: Double.self)) }
    return justNumber(JustDateMath.timeClip(t)).bits
}

// MARK: - @@toPrimitive, toJSON

/// OrdinaryToPrimitive (§7.1.1.1) for Date.prototype[@@toPrimitive] (Convert.swift's copy is private).
nonisolated private func justDateOrdinaryToPrimitive(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, stringFirst: Bool) -> JustValue {
    for i in 0..<2 {
        let a = (i == 0) == stringFirst ? JA.toStringAtom : JA.valueOf
        let m = justGet(h, o, a)
        if m.isException { return m }
        if justIsCallable(h, m) {
            let r = justCall(h, m, .obj(o), nil, 0)
            justFree(h, m)
            if r.isException || !r.isObj { return r }
            justFree(h, r)
        } else {
            justFree(h, m)
        }
    }
    return justThrow(h, .typeError, .noDefaultValue)
}

@inline(__always) nonisolated private func justUnitsEqual(_ u: JustCodeUnits, _ s: StaticString) -> Bool {
    if u.count != s.utf8CodeUnitCount { return false }
    let p = s.utf8Start
    for i in 0..<u.count where u[i] != UInt16(p[i]) { return false }
    return true
}

nonisolated let justDateToPrimitive: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let o = JustValue(bits: this)
    guard o.isObj else { return justThrow(h, .typeError, .dateToPrimitiveThis).bits }
    if justArgc(argc) == 0 { return justThrow(h, .typeError, .dateToPrimitiveNoHint).bits }
    let hint = justArg(argv, argc, 0)
    guard hint.isString else { return justThrow(h, .typeError, .dateHintNotString).bits }
    let u = justStringCellUnits(hint.strPtr)
    let stringFirst: Bool
    if justUnitsEqual(u, "string") || justUnitsEqual(u, "default") { stringFirst = true }
    else if justUnitsEqual(u, "number") { stringFirst = false }
    else { return justThrow(h, .typeError, .dateHintInvalid).bits }
    return justDateOrdinaryToPrimitive(h, o.objPtr, stringFirst: stringFirst).bits
}

nonisolated let justDateToJSON: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let tv = JustValue(bits: this)
    if tv.isUndefinedOrNull { return justThrowNotAnObject(h, tv).bits }
    let o = justToObject(h, tv)
    if o.isException { return o.bits }
    defer { justFree(h, o) }
    let p = justToPrimitive(h, o, .number)
    if p.isException { return p.bits }
    let nonFinite = p.isNumber && !p.number.isFinite
    justFree(h, p)
    if nonFinite { return JustValue.null.bits }
    let f = justGet(h, o.objPtr, JA.toISOString)
    if f.isException { return f.bits }
    defer { justFree(h, f) }
    guard justIsCallable(h, f) else { return justThrow(h, .typeError, .toISOStringNotFunction).bits }
    return justCall(h, f, o, nil, 0).bits
}

// MARK: - Family (JSC order: golden intrinsics snapshot)

nonisolated let justDateFamily = JustFamily(
    protoSlot: .dateProto, ctorSlot: .dateCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .date,
    ctor: (name: "Date", len: 7, fn: justDateConstruct, flags: [.ctorOrFunc]), globalName: .name("Date"),
    statics: [
        .method(.name("parse"), len: 1, justDateParse),
        .method(.name("UTC"), len: 7, justDateUTCFn),
        .method(.name("now"), len: 0, justDateNow),
        .constant(.name("length"), .int(7), attrs: [.c]),
        .constant(.name("name"), .string("Date"), attrs: [.c]),
        .link(.name("prototype"), .dateProto, attrs: []),
    ],
    protoMembers: justDateProtoMembers, species: false)
