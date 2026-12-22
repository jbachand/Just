// The slice of Apple's `simd` module that DOMMatrix uses (double 4x4 column-major matrices, quaternion rotation),
// for Android / Linux, where `simd` does not exist. Same layout and math as simd; Apple platforms compile none of it.
#if !canImport(simd)
import Foundation

nonisolated struct simd_double4x4: Equatable {
    var columns: (SIMD4<Double>, SIMD4<Double>, SIMD4<Double>, SIMD4<Double>)

    init(_ c0: SIMD4<Double>, _ c1: SIMD4<Double>, _ c2: SIMD4<Double>, _ c3: SIMD4<Double>) { columns = (c0, c1, c2, c3) }
    init(diagonal d: SIMD4<Double>) {
        self.init(SIMD4(d[0], 0, 0, 0), SIMD4(0, d[1], 0, 0), SIMD4(0, 0, d[2], 0), SIMD4(0, 0, 0, d[3]))
    }
    /// simd's rotation matrix of a unit quaternion.
    init(_ q: simd_quatd) {
        let x = q.vector[0], y = q.vector[1], z = q.vector[2], w = q.vector[3]
        self.init(SIMD4(1 - 2 * (y * y + z * z), 2 * (x * y + z * w), 2 * (x * z - y * w), 0),
                  SIMD4(2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w), 0),
                  SIMD4(2 * (x * z + y * w), 2 * (y * z - x * w), 1 - 2 * (x * x + y * y), 0),
                  SIMD4(0, 0, 0, 1))
    }

    subscript(_ c: Int) -> SIMD4<Double> {
        get {
            switch c { case 0: return columns.0; case 1: return columns.1; case 2: return columns.2; default: return columns.3 }
        }
        set {
            switch c { case 0: columns.0 = newValue; case 1: columns.1 = newValue; case 2: columns.2 = newValue; default: columns.3 = newValue }
        }
    }

    static func == (a: Self, b: Self) -> Bool { a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == b[3] }

    static func * (a: Self, v: SIMD4<Double>) -> SIMD4<Double> { a[0] * v[0] + a[1] * v[1] + a[2] * v[2] + a[3] * v[3] }
    static func * (a: Self, b: Self) -> Self { Self(a * b[0], a * b[1], a * b[2], a * b[3]) }

    /// Element (row r, column c).
    private func e(_ r: Int, _ c: Int) -> Double { self[c][r] }

    var determinant: Double {
        var d = 0.0
        for c in 0..<4 { d += (c % 2 == 0 ? 1 : -1) * e(0, c) * minor(0, c) }
        return d
    }
    private func minor(_ row: Int, _ col: Int) -> Double {
        var m: [Double] = []
        for c in 0..<4 where c != col { for r in 0..<4 where r != row { m.append(e(r, c)) } }
        // 3x3 column-major m: m[c*3 + r]
        func a(_ r: Int, _ c: Int) -> Double { m[c * 3 + r] }
        return a(0, 0) * (a(1, 1) * a(2, 2) - a(1, 2) * a(2, 1))
             - a(0, 1) * (a(1, 0) * a(2, 2) - a(1, 2) * a(2, 0))
             + a(0, 2) * (a(1, 0) * a(2, 1) - a(1, 1) * a(2, 0))
    }
    /// Adjugate over the determinant.
    var inverse: Self {
        let det = determinant
        var out = Self(diagonal: SIMD4(0, 0, 0, 0))
        for r in 0..<4 { for c in 0..<4 {
            // inverse(r, c) = cofactor(c, r) / det
            out[c][r] = (((r + c) % 2 == 0) ? 1 : -1) * minor(c, r) / det
        } }
        return out
    }
}

nonisolated let matrix_identity_double4x4 = simd_double4x4(diagonal: SIMD4(1, 1, 1, 1))

nonisolated struct simd_quatd {
    var vector: SIMD4<Double>   // (ix, iy, iz, r)
    init(angle: Double, axis: SIMD3<Double>) {
        let s = sin(angle / 2)
        vector = SIMD4(axis[0] * s, axis[1] * s, axis[2] * s, cos(angle / 2))
    }
}

nonisolated func simd_length(_ v: SIMD3<Double>) -> Double { (v * v).sum().squareRoot() }
nonisolated func simd_normalize(_ v: SIMD3<Double>) -> SIMD3<Double> { v / simd_length(v) }
#endif
