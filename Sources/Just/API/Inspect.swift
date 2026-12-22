// Inspect.swift — the inspection API (D109, G7): own properties, descriptors and classes without
// exposing records, shapes or slot layout. Nothing here runs JS except where noted.

import Foundation

/// A public view of a value's type, for hosts that must not see the NaN-box.
nonisolated public enum JustValueKind: Sendable { case undefined, null, bool, number, string, bigint, symbol, object, exception }

nonisolated extension JustValue {
    public var kind: JustValueKind {
        if isObj { return .object }
        if isString { return .string }
        if isNumber { return .number }
        if isBool { return .bool }
        if isUndefined { return .undefined }
        if isNull { return .null }
        if isException { return .exception }
        if isBigInt { return .bigint }
        return isSymbol ? .symbol : .undefined
    }
    public var isObject: Bool { isObj }
    public var asInt32: Int32? { isInt ? int32 : nil }
    public var asDouble: Double? { isNumber ? number : nil }
    public var asBool: Bool? { isBool ? boolValue : nil }
}

nonisolated extension JustContext {
    /// Own string-keyed properties in creation order (symbols and private names excluded), with their
    /// attribute bits (`JustPropertyAttributes`). No getters run. Array elements are not listed.
    public func ownProperties(_ o: JustValue) -> [(name: String, flags: UInt8)] {
        guard o.isObj else { return [] }
        let s = o.objPtr.pointee.shape
        var r: [(name: String, flags: UInt8)] = []
        r.reserveCapacity(Int(s.pointee.count))
        for i in 0..<Int(s.pointee.count) {
            let a = s.pointee.atoms![i]
            guard a != 0, justAtomKind(h, a) == .string else { continue }
            r.append((justAtomToSwiftString(h, a), s.pointee.propFlags![i] & 7))
        }
        return r
    }

    /// The own property `name` without running getters. `value`/`getter`/`setter` are owned (release them).
    public func getOwnDescriptor(_ o: JustValue, _ name: String) -> (value: JustValue?, getter: JustValue?, setter: JustValue?, flags: UInt8)? {
        guard o.isObj else { return nil }
        var d = JustPropDesc()
        guard justGetOwn(h, o.objPtr, justAtom(h, name), &d) == 1 else { return nil }
        let flags = UInt8(truncatingIfNeeded: d.flags & JP.cwe)
        if d.flags & JP.hasValue != 0 { return (d.value, nil, nil, flags) }
        return (nil, d.getter.isUndefined ? nil : d.getter, d.setter.isUndefined ? nil : d.setter, flags)
    }

    /// An own data property's value, owned, without running getters; nil for absent or accessor properties.
    public func readOwnData(_ o: JustValue, _ name: String) -> JustValue? {
        guard o.isObj else { return nil }
        let s = o.objPtr.pointee.shape
        let i = justShapeFind(s, justAtom(h, name))
        guard i >= 0, UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindData else { return nil }
        return justDupped(justSlot(o.objPtr, Int(i)).pointee)
    }

    public func classOf(_ v: JustValue) -> JustClass? {
        v.isObj ? JustClass(rawValue: v.objPtr.pointee.classID) : nil
    }
    public func isTypedArray(_ v: JustValue) -> Bool {
        guard let c = classOf(v) else { return false }
        return c.rawValue >= JustClass.uint8ClampedArray.rawValue && c.rawValue <= JustClass.bigUint64Array.rawValue
    }
    public func isError(_ v: JustValue) -> Bool { classOf(v) == .error }
}
