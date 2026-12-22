// Geometry Interfaces member entry points. The shared matrix operations are in DOMMatrix.swift.
import Foundation

nonisolated func justImpl_DOMPointReadOnly_get_x(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justPoint(o).v[0]
}

nonisolated func justImpl_DOMPointReadOnly_get_y(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justPoint(o).v[1]
}

nonisolated func justImpl_DOMPointReadOnly_get_z(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justPoint(o).v[2]
}

nonisolated func justImpl_DOMPointReadOnly_get_w(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justPoint(o).v[3]
}

nonisolated func justImpl_DOMPoint_get_x(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justPoint(o).v[0]
}

nonisolated func justImpl_DOMPoint_set_x(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justPoint(o).v[0] = value
}

nonisolated func justImpl_DOMPoint_get_y(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justPoint(o).v[1]
}

nonisolated func justImpl_DOMPoint_set_y(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justPoint(o).v[1] = value
}

nonisolated func justImpl_DOMPoint_get_z(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justPoint(o).v[2]
}

nonisolated func justImpl_DOMPoint_set_z(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justPoint(o).v[2] = value
}

nonisolated func justImpl_DOMPoint_get_w(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justPoint(o).v[3]
}

nonisolated func justImpl_DOMPoint_set_w(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justPoint(o).v[3] = value
}

nonisolated func justImpl_DOMMatrixReadOnly_get_a(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[0]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_b(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[1]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_c(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[4]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_d(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[5]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_e(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[12]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_f(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[13]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m11(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[0]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m12(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[1]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m13(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[2]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m14(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[3]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m21(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[4]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m22(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[5]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m23(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[6]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m24(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[7]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m31(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[8]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m32(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[9]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m33(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[10]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m34(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[11]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m41(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[12]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m42(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[13]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m43(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[14]
}

nonisolated func justImpl_DOMMatrixReadOnly_get_m44(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[15]
}

nonisolated func justImpl_DOMMatrixReadOnly_translate(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ tx: Double, _ ty: Double, _ tz: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.translated(tx, ty, tz), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_scale(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ sx: Double, _ sy: Double?, _ sz: Double, _ ox: Double, _ oy: Double, _ oz: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.scaled(sx, sy ?? sx, sz, ox, oy, oz), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_scale3d(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ factor: Double, _ ox: Double, _ oy: Double, _ oz: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.scaled(factor, factor, factor, ox, oy, oz), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_rotate(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ rx: Double, _ ry: Double?, _ rz: Double?) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.rotated(rx, ry, rz), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_rotateAxisAngle(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ x: Double, _ y: Double, _ z: Double, _ angle: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.axisRotation(x, y, z, angle), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_rotateFromVector(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ x: Double, _ y: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.axisRotation(0, 0, 1, atan2(y, x) * 180 / .pi), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_skewX(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ angle: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.skewed(angle, 0), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_skewY(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ angle: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.skewed(0, angle), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_inverse(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.inverted(), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_flipX(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.scaled(-1, 1, 1, 0, 0, 0), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_flipY(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.scaled(1, -1, 1, 0, 0, 0), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_scaleNonUniform(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ sx: Double, _ sy: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.scaled(sx, sy, 1, 0, 0, 0), mutate: false)
}

nonisolated func justImpl_DOMMatrixReadOnly_multiply(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ other: JustIDLDict_DOMMatrixInit) -> JustValue {
    guard let rhs = justMatrixFromDict(h, other) else { return .exception }
    return justMatrixResult(h, o, justMatrix(o).value.product(rhs), mutate: false)
}

nonisolated func justImpl_DOMMatrix_get_a(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[0]
}

nonisolated func justImpl_DOMMatrix_set_a(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(0, value)
}

nonisolated func justImpl_DOMMatrix_get_b(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[1]
}

nonisolated func justImpl_DOMMatrix_set_b(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(1, value)
}

nonisolated func justImpl_DOMMatrix_get_c(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[4]
}

nonisolated func justImpl_DOMMatrix_set_c(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(4, value)
}

nonisolated func justImpl_DOMMatrix_get_d(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[5]
}

nonisolated func justImpl_DOMMatrix_set_d(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(5, value)
}

nonisolated func justImpl_DOMMatrix_get_e(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[12]
}

nonisolated func justImpl_DOMMatrix_set_e(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(12, value)
}

nonisolated func justImpl_DOMMatrix_get_f(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[13]
}

nonisolated func justImpl_DOMMatrix_set_f(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(13, value)
}

nonisolated func justImpl_DOMMatrix_get_m11(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[0]
}

nonisolated func justImpl_DOMMatrix_set_m11(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(0, value)
}

nonisolated func justImpl_DOMMatrix_get_m12(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[1]
}

nonisolated func justImpl_DOMMatrix_set_m12(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(1, value)
}

nonisolated func justImpl_DOMMatrix_get_m13(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[2]
}

nonisolated func justImpl_DOMMatrix_set_m13(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(2, value)
}

nonisolated func justImpl_DOMMatrix_get_m14(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[3]
}

nonisolated func justImpl_DOMMatrix_set_m14(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(3, value)
}

nonisolated func justImpl_DOMMatrix_get_m21(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[4]
}

nonisolated func justImpl_DOMMatrix_set_m21(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(4, value)
}

nonisolated func justImpl_DOMMatrix_get_m22(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[5]
}

nonisolated func justImpl_DOMMatrix_set_m22(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(5, value)
}

nonisolated func justImpl_DOMMatrix_get_m23(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[6]
}

nonisolated func justImpl_DOMMatrix_set_m23(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(6, value)
}

nonisolated func justImpl_DOMMatrix_get_m24(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[7]
}

nonisolated func justImpl_DOMMatrix_set_m24(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(7, value)
}

nonisolated func justImpl_DOMMatrix_get_m31(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[8]
}

nonisolated func justImpl_DOMMatrix_set_m31(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(8, value)
}

nonisolated func justImpl_DOMMatrix_get_m32(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[9]
}

nonisolated func justImpl_DOMMatrix_set_m32(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(9, value)
}

nonisolated func justImpl_DOMMatrix_get_m33(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[10]
}

nonisolated func justImpl_DOMMatrix_set_m33(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(10, value)
}

nonisolated func justImpl_DOMMatrix_get_m34(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[11]
}

nonisolated func justImpl_DOMMatrix_set_m34(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(11, value)
}

nonisolated func justImpl_DOMMatrix_get_m41(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[12]
}

nonisolated func justImpl_DOMMatrix_set_m41(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(12, value)
}

nonisolated func justImpl_DOMMatrix_get_m42(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[13]
}

nonisolated func justImpl_DOMMatrix_set_m42(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(13, value)
}

nonisolated func justImpl_DOMMatrix_get_m43(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[14]
}

nonisolated func justImpl_DOMMatrix_set_m43(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(14, value)
}

nonisolated func justImpl_DOMMatrix_get_m44(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justMatrix(o).value[15]
}

nonisolated func justImpl_DOMMatrix_set_m44(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) -> Void {
    justMatrix(o).set(15, value)
}

nonisolated func justImpl_DOMMatrix_translateSelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ tx: Double, _ ty: Double, _ tz: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.translated(tx, ty, tz), mutate: true)
}

nonisolated func justImpl_DOMMatrix_scaleSelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ sx: Double, _ sy: Double?, _ sz: Double, _ ox: Double, _ oy: Double, _ oz: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.scaled(sx, sy ?? sx, sz, ox, oy, oz), mutate: true)
}

nonisolated func justImpl_DOMMatrix_scale3dSelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ factor: Double, _ ox: Double, _ oy: Double, _ oz: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.scaled(factor, factor, factor, ox, oy, oz), mutate: true)
}

nonisolated func justImpl_DOMMatrix_rotateSelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ rx: Double, _ ry: Double?, _ rz: Double?) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.rotated(rx, ry, rz), mutate: true)
}

nonisolated func justImpl_DOMMatrix_rotateAxisAngleSelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ x: Double, _ y: Double, _ z: Double, _ angle: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.axisRotation(x, y, z, angle), mutate: true)
}

nonisolated func justImpl_DOMMatrix_rotateFromVectorSelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ x: Double, _ y: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.axisRotation(0, 0, 1, atan2(y, x) * 180 / .pi), mutate: true)
}

nonisolated func justImpl_DOMMatrix_skewXSelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ angle: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.skewed(angle, 0), mutate: true)
}

nonisolated func justImpl_DOMMatrix_skewYSelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ angle: Double) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.skewed(0, angle), mutate: true)
}

nonisolated func justImpl_DOMMatrix_invertSelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justMatrixResult(h, o, justMatrix(o).value.inverted(), mutate: true)
}

nonisolated func justImpl_DOMMatrix_multiplySelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ other: JustIDLDict_DOMMatrixInit) -> JustValue {
    guard let rhs = justMatrixFromDict(h, other) else { return .exception }
    return justMatrixResult(h, o, justMatrix(o).value.product(rhs), mutate: true)
}

nonisolated func justImpl_DOMMatrix_preMultiplySelf(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ other: JustIDLDict_DOMMatrixInit) -> JustValue {
    guard let rhs = justMatrixFromDict(h, other) else { return .exception }
    return justMatrixResult(h, o, rhs.product(justMatrix(o).value), mutate: true)
}
