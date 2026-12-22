import XCTest
@testable import Just

final class GeometryInterfacesTests: XCTestCase {
    private func check(_ source: String, setup: (JustHostWindow) -> Void = { _ in }, line: UInt = #line) {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let ctx = runtime.newContext()
        setup(ctx.window)
        let v = ctx.eval(source: source, filename: "geometry-interfaces.js")
        defer { ctx.release(v) }
        if v.isException {
            let e = ctx.takeException()
            defer { ctx.release(e) }
            XCTFail(ctx.errorText(e) ?? "Geometry script threw", line: line)
        } else {
            XCTAssertTrue(ctx.toBool(v), line: line)
        }
    }

    func testFeatureQueriesAndEscaping() {
        var seen: [String] = []
        check(#"""
            CSS.supports('(display: grid)') && CSS.supports('display', 'grid') &&
                !CSS.supports('display', 'unknown') && CSS.escape('1:a') === '\\31 \\:a' &&
                CSS.escape('-3b') === '-\\33 b' && CSS.escape('-') === '\\-' &&
                CSS.escape('\0\n𝒜\uD800') === '�\\a 𝒜\uD800'
            """#) { w in
            w.cssSupports = { a, b in
                seen.append(b.map { a + "=" + $0 } ?? a)
                return a == "(display: grid)" || (a == "display" && b == "grid")
            }
        }
        XCTAssertEqual(seen, ["(display: grid)", "display=grid", "display=unknown"])
    }

    func testMatricesUsedByTransitions() {
        check("""
            const a = new DOMMatrixReadOnly('matrix(1, 0, 0, 1, 25, 3)');
            const b = a.translate(5, 7).scale(2);
            const pt = b.transformPoint({ x: 2, y: 4 });
            b instanceof DOMMatrix && b instanceof DOMMatrixReadOnly && a.e === 25 && a.m42 === 3 &&
              b.e === 30 && b.f === 10 && b.is2D && pt instanceof DOMPoint && pt.x === 34 && pt.y === 18 &&
              b.toString() === 'matrix(2, 0, 0, 2, 30, 10)' && b.inverse().transformPoint(pt).x === 2 &&
              DOMMatrix.fromMatrix(b).toFloat32Array()[12] === 30 && b.toJSON().m41 === 30
            """)
    }

    func testMatrixDimensionsSettersAndErrors() {
        check("""
            const id = new DOMMatrix(), m = DOMMatrix.fromFloat64Array(id.toFloat64Array());
            const manual = new DOMMatrix([1,2,3,4,5,6]);
            const point = DOMPoint.fromPoint({x:1, w:1});
            let errors = [];
            for (const op of [() => new DOMMatrix([1,2]), () => DOMMatrix.fromMatrix({a:1, m11:5}),
                  () => new DOMMatrix('potato'), () => DOMMatrix.fromMatrix({is2D:true, m43:1})]) {
                try { op() } catch(e) { errors.push(e.name) }
            }
            id.m43 = 2;
            id.m43 = 0;
            manual.e = 7;
            m.scaleSelf(0).invertSelf();
            point.x === 1 && point.matrixTransform(manual).x === 8 && manual.m41 === 7 &&
              !m.is2D && Number.isNaN(m.a) && id.isIdentity && !id.is2D &&
              errors.join() === 'TypeError,TypeError,SyntaxError,TypeError'
            """)
    }
}
