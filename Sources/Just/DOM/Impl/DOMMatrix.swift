// Geometry Interfaces Level 1. One column-major value backs the mutable and read-only wrappers.
import Foundation
#if canImport(simd)
import simd
#endif

nonisolated struct JustMatrixValue {
    var m = matrix_identity_double4x4
    var is2D = true

    static let aliases = [0, 1, 4, 5, 12, 13]
    static let names = ["m11", "m12", "m13", "m14", "m21", "m22", "m23", "m24",
                        "m31", "m32", "m33", "m34", "m41", "m42", "m43", "m44"]
    subscript(_ index: Int) -> Double {
        get { m[index / 4][index % 4] }
        set { m[index / 4][index % 4] = newValue }
    }
    init() {}
    init(_ m: simd_double4x4, flat: Bool) { self.m = m; self.is2D = flat }
    init?(components: [Double]) {
        switch components.count {
        case 6: for (i, v) in zip(Self.aliases, components) { self[i] = v }
        case 16:
            for (i, v) in components.enumerated() { self[i] = v }
            is2D = false
        default: return nil
        }
    }
    var flatComponents: Bool {
        for i in [2, 3, 6, 7, 8, 9, 11, 14] where self[i] != 0 { return false }
        return self[10] == 1 && self[15] == 1
    }
    func product(_ rhs: Self) -> Self { Self(m * rhs.m, flat: is2D && rhs.is2D) }
    func translated(_ x: Double, _ y: Double, _ z: Double) -> Self {
        var rhs = Self()
        rhs.m[3] = SIMD4(x, y, z, 1)
        rhs.is2D = z == 0
        return product(rhs)
    }
    func scaled(_ x: Double, _ y: Double, _ z: Double, _ ox: Double, _ oy: Double, _ oz: Double) -> Self {
        let s = Self(simd_double4x4(diagonal: SIMD4(x, y, z, 1)), flat: z == 1)
        return translated(ox, oy, oz).product(s).translated(-ox, -oy, -oz)
    }
    func axisRotation(_ x: Double, _ y: Double, _ z: Double, _ angle: Double) -> Self {
        let axis = SIMD3(x, y, z)
        guard simd_length(axis) != 0 else { return self }
        let q = simd_quatd(angle: angle * .pi / 180, axis: simd_normalize(axis))
        return product(Self(simd_double4x4(q), flat: x == 0 && y == 0))
    }
    func rotated(_ x: Double, _ y: Double?, _ z: Double?) -> Self {
        if y == nil && z == nil { return axisRotation(0, 0, 1, x) }
        var result = self
        if let z, z != 0 { result = result.axisRotation(0, 0, 1, z) }
        if let y, y != 0 { result = result.axisRotation(0, 1, 0, y) }
        if x != 0 { result = result.axisRotation(1, 0, 0, x) }
        return result
    }
    func skewed(_ x: Double, _ y: Double) -> Self {
        var rhs = Self()
        rhs[4] = tan(x * .pi / 180)
        rhs[1] = tan(y * .pi / 180)
        return product(rhs)
    }
    func inverted() -> Self {
        if m.determinant != 0 { return Self(m.inverse, flat: is2D) }
        var singular = Self()
        for i in 0..<16 { singular[i] = .nan }
        singular.is2D = false
        return singular
    }
}

nonisolated final class JustGeometryMatrix: JustWrapperImpl {
    var value: JustMatrixValue
    init(_ value: JustMatrixValue) { self.value = value }
    func set(_ index: Int, _ number: Double) {
        value[index] = number
        if value.is2D && !JustMatrixValue.aliases.contains(index) {
            value.is2D = number == ((index == 10 || index == 15) ? 1 : 0)
        }
    }
}
nonisolated final class JustGeometryPoint: JustWrapperImpl {
    var v: SIMD4<Double>
    init(_ v: SIMD4<Double>) { self.v = v }
}
nonisolated func justMatrix(_ o: JustHTMLElementObject) -> JustGeometryMatrix { justImplOf(o, JustGeometryMatrix.self) }
nonisolated func justPoint(_ o: JustHTMLElementObject) -> JustGeometryPoint { justImplOf(o, JustGeometryPoint.self) }
nonisolated func justMatrixResult(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustMatrixValue, mutate: Bool) -> JustValue {
    if mutate { justMatrix(o).value = value; return justDupped(.obj(o)) }
    return justImplNewWrapper(h, "DOMMatrix", JustGeometryMatrix(value))
}

nonisolated func justMatrixFromDict(_ h: JustHeapPtr, _ d: JustIDLDict_DOMMatrixInit) -> JustMatrixValue? {
    var m = JustMatrixValue()
    let values = [d.m11, d.m12, d.m13, d.m14, d.m21, d.m22, d.m23, d.m24, d.m31, d.m32, d.m33, d.m34, d.m41, d.m42, d.m43, d.m44]
    for (i, v) in values.enumerated() { if let v { m[i] = v } }
    for (i, alias) in zip(JustMatrixValue.aliases, [d.a, d.b, d.c, d.d, d.e, d.f]) {
        if let alias {
            if let original = values[i], alias != original && !(alias.isNaN && original.isNaN) {
                _ = justThrow(h, .typeError, "Conflicting matrix component values")
                return nil
            }
            m[i] = alias
        }
    }
    if d.is2D == true && !m.flatComponents {
        _ = justThrow(h, .typeError, "is2D is true but a 3D component is set")
        return nil
    }
    m.is2D = d.is2D ?? m.flatComponents
    return m
}

private nonisolated func justParseMatrix(_ h: JustHeapPtr, _ text: String) -> JustMatrixValue? {
    let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty || s.lowercased() == "none" { return JustMatrixValue() }
    if let parse = justHostWindow(h.pointee.realm).parseCSSTransform {
        if let (values, flat) = parse(s), var result = JustMatrixValue(components: values) {
            result.is2D = flat
            return result
        }
    } else if let open = s.firstIndex(of: "("), s.last == ")" {
        let name = s[..<open].lowercased()
        let parts = s[s.index(after: open)..<s.index(before: s.endIndex)].split(separator: ",", omittingEmptySubsequences: false)
        if (name == "matrix" && parts.count == 6) || (name == "matrix3d" && parts.count == 16) {
            let values = parts.compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter(\.isFinite)
            if values.count == parts.count { return JustMatrixValue(components: values) }
        }
    }
    _ = justThrowDOMException(h, "SyntaxError", "Failed to parse transform: " + text)
    return nil
}

private nonisolated func justMatrixFromSequence(_ h: JustHeapPtr, _ v: JustValue) -> JustMatrixValue? {
    var list = JustValueList(ptr: nil, count: 0, cap: 0)
    defer { justListFree(h, &list) }
    guard justIterableToList(h, v, &list) else { return nil }
    guard list.count == 6 || list.count == 16 else {
        _ = justThrow(h, .typeError, "DOMMatrix: the array must have 6 or 16 elements")
        return nil
    }
    var values = [Double]()
    for i in 0..<list.count {
        guard let n = justToNumber(h, list.ptr![i]) else { return nil }
        values.append(n)
    }
    return JustMatrixValue(components: values)
}
private nonisolated func justMatrixConstructor(_ h: JustHeapPtr, _ name: StaticString, _ nt: JustValue, _ arg: JustValue) -> JustValue {
    let value: JustMatrixValue?
    if arg.isUndefined { value = JustMatrixValue() }
    else if arg.isObj { value = justMatrixFromSequence(h, arg) }
    else {
        let str = justToString(h, arg)
        if str.isException { return str }
        defer { justFree(h, str) }
        value = justParseMatrix(h, justWindowString(h, str))
    }
    guard let value else { return .exception }
    return justImplNewWrapper(h, name, JustGeometryMatrix(value), newTarget: nt)
}
nonisolated func justImpl_DOMMatrix_setMatrixValue(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ input: JustValue) -> JustValue {
    guard let result = justParseMatrix(h, justWindowString(h, input)) else { return .exception }
    return justMatrixResult(h, o, result, mutate: true)
}
nonisolated func justImpl_DOMMatrixReadOnly_get_is2D(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool { justMatrix(o).value.is2D }
nonisolated func justImpl_DOMMatrixReadOnly_get_isIdentity(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool { justMatrix(o).value.m == matrix_identity_double4x4 }
nonisolated func justImpl_DOMMatrixReadOnly_toString(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    let value = justMatrix(o).value
    guard (0..<16).allSatisfy({ value[$0].isFinite }) else { return justThrowDOMException(h, "InvalidStateError", "Matrix contains non-finite values") }
    let indices = value.is2D ? JustMatrixValue.aliases : Array(0..<16)
    let content = indices.map { justNumberToString(value[$0]) }.joined(separator: ", ")
    return justNewString(h, (value.is2D ? "matrix(" : "matrix3d(") + content + ")")
}
private nonisolated func justMatrixToArray(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ kind: Int) -> JustValue {
    let v = justNewTypedArray(h, kind: kind, length: 16)
    guard !v.isException else { return v }
    let value = justMatrix(o).value
    for i in 0..<16 { _ = justTASet(h, v.objPtr, i, .double(value[i])) }
    return v
}
private nonisolated func justPointVector(_ d: JustIDLDict_DOMPointInit) -> SIMD4<Double> { SIMD4(d.x, d.y, d.z, d.w) }
nonisolated func justImpl_DOMMatrixReadOnly_transformPoint(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ d: JustIDLDict_DOMPointInit) -> JustValue {
    justImplNewWrapper(h, "DOMPoint", JustGeometryPoint(justMatrix(o).value.m * justPointVector(d)))
}
nonisolated func justImpl_DOMPointReadOnly_matrixTransform(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ d: JustIDLDict_DOMMatrixInit) -> JustValue {
    guard let m = justMatrixFromDict(h, d) else { return .exception }
    return justImplNewWrapper(h, "DOMPoint", JustGeometryPoint(m.m * justPoint(o).v))
}
nonisolated func justImpl_DOMPointReadOnly_toJSON(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    let obj = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
    for (i, key) in ["x", "y", "z", "w"].enumerated() {
        _ = justDefineValue(h, obj.objPtr, justAtom(h, key), .double(justPoint(o).v[i]), flags: JP.cwe)
    }
    return obj
}
nonisolated func justImpl_DOMMatrixReadOnly_toJSON(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    let m = justMatrix(o).value
    let obj = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
    for (key, i) in zip(["a", "b", "c", "d", "e", "f"] + JustMatrixValue.names, JustMatrixValue.aliases + Array(0..<16)) {
        _ = justDefineValue(h, obj.objPtr, justAtom(h, key), .double(m[i]), flags: JP.cwe)
    }
    _ = justDefineValue(h, obj.objPtr, justStaticAtom(h, "is2D"), .bool(m.is2D), flags: JP.cwe)
    _ = justDefineValue(h, obj.objPtr, justStaticAtom(h, "isIdentity"), .bool(m.m == matrix_identity_double4x4), flags: JP.cwe)
    return obj
}

nonisolated func justImpl_DOMMatrix_constructor(_ h: JustHeapPtr, _ nt: JustValue, _ arg: JustValue) -> JustValue {
    justMatrixConstructor(h, "DOMMatrix", nt, arg)
}
nonisolated func justImpl_DOMMatrix_static_fromMatrix(_ h: JustHeapPtr, _ d: JustIDLDict_DOMMatrixInit) -> JustValue {
    guard let m = justMatrixFromDict(h, d) else { return .exception }
    return justImplNewWrapper(h, "DOMMatrix", JustGeometryMatrix(m))
}
nonisolated func justImpl_DOMPoint_constructor(_ h: JustHeapPtr, _ nt: JustValue, _ x: Double, _ y: Double, _ z: Double, _ w: Double) -> JustValue {
    justImplNewWrapper(h, "DOMPoint", JustGeometryPoint(SIMD4(x, y, z, w)), newTarget: nt)
}
nonisolated func justImpl_DOMPoint_static_fromPoint(_ h: JustHeapPtr, _ d: JustIDLDict_DOMPointInit) -> JustValue {
    justImplNewWrapper(h, "DOMPoint", JustGeometryPoint(justPointVector(d)))
}
nonisolated func justImpl_DOMMatrix_static_fromFloat32Array(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    let n = justTALen(v.objPtr)
    guard n == 6 || n == 16 else { return justThrow(h, .typeError, "DOMMatrix: the array must have 6 or 16 elements") }
    let values = (0..<n).map { justTAGet(h, v.objPtr, $0).number }
    return justImplNewWrapper(h, "DOMMatrix", JustGeometryMatrix(JustMatrixValue(components: values)!))
}
nonisolated func justImpl_DOMMatrix_static_fromFloat64Array(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    let n = justTALen(v.objPtr)
    guard n == 6 || n == 16 else { return justThrow(h, .typeError, "DOMMatrix: the array must have 6 or 16 elements") }
    let values = (0..<n).map { justTAGet(h, v.objPtr, $0).number }
    return justImplNewWrapper(h, "DOMMatrix", JustGeometryMatrix(JustMatrixValue(components: values)!))
}

nonisolated func justImpl_DOMMatrixReadOnly_constructor(_ h: JustHeapPtr, _ nt: JustValue, _ arg: JustValue) -> JustValue {
    justMatrixConstructor(h, "DOMMatrixReadOnly", nt, arg)
}
nonisolated func justImpl_DOMMatrixReadOnly_static_fromMatrix(_ h: JustHeapPtr, _ d: JustIDLDict_DOMMatrixInit) -> JustValue {
    guard let m = justMatrixFromDict(h, d) else { return .exception }
    return justImplNewWrapper(h, "DOMMatrixReadOnly", JustGeometryMatrix(m))
}
nonisolated func justImpl_DOMPointReadOnly_constructor(_ h: JustHeapPtr, _ nt: JustValue, _ x: Double, _ y: Double, _ z: Double, _ w: Double) -> JustValue {
    justImplNewWrapper(h, "DOMPointReadOnly", JustGeometryPoint(SIMD4(x, y, z, w)), newTarget: nt)
}
nonisolated func justImpl_DOMPointReadOnly_static_fromPoint(_ h: JustHeapPtr, _ d: JustIDLDict_DOMPointInit) -> JustValue {
    justImplNewWrapper(h, "DOMPointReadOnly", JustGeometryPoint(justPointVector(d)))
}
nonisolated func justImpl_DOMMatrixReadOnly_static_fromFloat32Array(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    let n = justTALen(v.objPtr)
    guard n == 6 || n == 16 else { return justThrow(h, .typeError, "DOMMatrix: the array must have 6 or 16 elements") }
    let values = (0..<n).map { justTAGet(h, v.objPtr, $0).number }
    return justImplNewWrapper(h, "DOMMatrixReadOnly", JustGeometryMatrix(JustMatrixValue(components: values)!))
}
nonisolated func justImpl_DOMMatrixReadOnly_static_fromFloat64Array(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    let n = justTALen(v.objPtr)
    guard n == 6 || n == 16 else { return justThrow(h, .typeError, "DOMMatrix: the array must have 6 or 16 elements") }
    let values = (0..<n).map { justTAGet(h, v.objPtr, $0).number }
    return justImplNewWrapper(h, "DOMMatrixReadOnly", JustGeometryMatrix(JustMatrixValue(components: values)!))
}
nonisolated func justImpl_DOMMatrixReadOnly_toFloat32Array(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justMatrixToArray(h, o, JustTAKind.float32)
}
nonisolated func justImpl_DOMMatrixReadOnly_toFloat64Array(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justMatrixToArray(h, o, JustTAKind.float64)
}
