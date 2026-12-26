// CanvasHitTest.swift — CanvasRenderingContext2D.isPointInPath / isPointInStroke (HTML §4.12.5.1.14 "Drawing paths to
// the canvas"). IDL: Tools/just-idl/Overlay/dom-canvas-hit-test.idl.
//
// The host draws; the hit tests need the geometry here. `JustCanvasState.geometry` follows the context's current path
// as the path commands are sent (each point mapped by the current transform when it is added, as the spec builds the
// path), and a Path2D's steps are built the same way at test time (mapped by the transform current then). Curves and
// arcs are flattened to line segments (at most 0.05 px from the curve in device space), so a point on the path itself
// counts as inside, as the spec asks. The fill test is the nonzero or even-odd winding of the implicitly closed
// subpaths; the stroke test maps the point back to the user space of the current transform and measures its distance
// to each segment against half the line width (caps from lineCap, joins round). Dashes are not applied to the stroke
// test. `JUST_CANVAS_HIT_TEST_LEGACY=1` deletes both members (DOM/Console.swift install).

import Foundation

nonisolated let justCanvasHitTestLegacy = ProcessInfo.processInfo.environment["JUST_CANVAS_HIT_TEST_LEGACY"] == "1"

nonisolated struct JustCanvasPoint: Equatable {
    var x: Double, y: Double
}

nonisolated extension JustCanvasTransform {
    func apply(_ x: Double, _ y: Double) -> JustCanvasPoint {
        JustCanvasPoint(x: a * x + c * y + e, y: b * x + d * y + f)
    }
    var inverted: JustCanvasTransform? {
        let det = a * d - b * c
        guard det != 0, det.isFinite else { return nil }
        return JustCanvasTransform(a: d / det, b: -b / det, c: -c / det, d: a / det,
                                   e: (c * f - d * e) / det, f: (b * e - a * f) / det)
    }
}

/// A path as flattened subpaths in device space (the spec's "list of subpaths", each a list of points + closed flag).
nonisolated struct JustCanvasGeometry {
    struct Subpath { var points: [JustCanvasPoint]; var closed: Bool }
    var subpaths: [Subpath] = []

    private var hasCurrent: Bool { !(subpaths.last?.points.isEmpty ?? true) }
    private var current: JustCanvasPoint? { subpaths.last?.points.last }

    mutating func clear() { subpaths.removeAll() }

    private mutating func moveTo(_ p: JustCanvasPoint) {
        if let last = subpaths.last, last.points.count == 1, !last.closed { subpaths[subpaths.count - 1].points = [p] }
        else { subpaths.append(Subpath(points: [p], closed: false)) }
    }
    /// "Ensure there is a subpath for (x, y)".
    private mutating func ensure(_ p: JustCanvasPoint) { if !hasCurrent { moveTo(p) } }
    private mutating func lineTo(_ p: JustCanvasPoint) {
        if !hasCurrent { moveTo(p); return }
        subpaths[subpaths.count - 1].points.append(p)
    }
    private mutating func close() {
        guard let last = subpaths.last, let first = last.points.first else { return }
        subpaths[subpaths.count - 1].closed = true
        subpaths.append(Subpath(points: [first], closed: false))
    }

    /// Segments for a curve of device-space length about `length`.
    private static func steps(_ length: Double) -> Int { max(1, min(512, Int((length / 2).rounded(.up)))) }

    private mutating func quad(_ c: JustCanvasPoint, _ p: JustCanvasPoint) {
        ensure(c)
        guard let p0 = current else { return }
        let n = Self.steps(dist(p0, c) + dist(c, p))
        for i in 1...n {
            let t = Double(i) / Double(n), u = 1 - t
            lineTo(JustCanvasPoint(x: u * u * p0.x + 2 * u * t * c.x + t * t * p.x,
                                   y: u * u * p0.y + 2 * u * t * c.y + t * t * p.y))
        }
    }
    private mutating func cubic(_ c1: JustCanvasPoint, _ c2: JustCanvasPoint, _ p: JustCanvasPoint) {
        ensure(c1)
        guard let p0 = current else { return }
        let n = Self.steps(dist(p0, c1) + dist(c1, c2) + dist(c2, p))
        for i in 1...n {
            let t = Double(i) / Double(n), u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, cc = 3 * u * t * t, d = t * t * t
            lineTo(JustCanvasPoint(x: a * p0.x + b * c1.x + cc * c2.x + d * p.x,
                                   y: a * p0.y + b * c1.y + cc * c2.y + d * p.y))
        }
    }
    /// An elliptical arc in user space (centre, radii, rotation, start angle, signed sweep), mapped by `m`.
    /// `connect`: a line from the current point to the arc's start (arc / ellipse); else the start begins a subpath
    /// only when there is none.
    private mutating func ellipseArc(_ m: JustCanvasTransform, _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double,
                                     _ rotation: Double, _ start: Double, _ sweep: Double) {
        let cr = cos(rotation), sr = sin(rotation)
        func point(_ t: Double) -> JustCanvasPoint {
            let ex = rx * cos(t), ey = ry * sin(t)
            return m.apply(cx + ex * cr - ey * sr, cy + ex * sr + ey * cr)
        }
        lineTo(point(start))
        let scale = max(abs(m.a) + abs(m.c), abs(m.b) + abs(m.d))
        let r = max(rx, ry) * scale
        // Chord error r(1 - cos(θ/2)) <= 0.05 px.
        let maxStep = r > 0.05 ? 2 * acos(max(-1, 1 - 0.05 / r)) : Double.pi / 2
        let n = max(1, min(4096, Int((abs(sweep) / max(maxStep, 1e-6)).rounded(.up))))
        for i in 1...n { lineTo(point(start + sweep * Double(i) / Double(n))) }
    }

    private func dist(_ a: JustCanvasPoint, _ b: JustCanvasPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

    /// The spec's sweep for arc() / ellipse(): the whole circumference when the angles span 2π in the drawing
    /// direction, else from start to end going clockwise (positive) or anticlockwise.
    static func sweep(_ start: Double, _ end: Double, _ ccw: Bool) -> Double {
        let tau = 2 * Double.pi
        if !ccw && end - start >= tau { return tau }
        if ccw && start - end >= tau { return -tau }
        var s = (end - start).truncatingRemainder(dividingBy: tau)
        if ccw { if s > 0 { s -= tau } } else if s < 0 { s += tau }
        return s
    }

    /// One path-building command (the coordinates of `JustCanvasCommand.path`) under transform `m`.
    mutating func apply(_ command: JustCanvasPathCommand, _ v: [Double], _ m: JustCanvasTransform) {
        func p(_ i: Int) -> JustCanvasPoint { m.apply(v[i], v[i + 1]) }
        switch command {
        case .begin: clear()
        case .close: close()
        case .moveTo: if v.count >= 2 { moveTo(p(0)) }
        case .lineTo: if v.count >= 2 { lineTo(p(0)) }
        case .quadraticCurveTo: if v.count >= 4 { quad(p(0), p(2)) }
        case .bezierCurveTo: if v.count >= 6 { cubic(p(0), p(2), p(4)) }
        case .rect:
            guard v.count >= 4 else { return }
            let x = v[0], y = v[1], w = v[2], h = v[3]
            subpaths.append(Subpath(points: [m.apply(x, y), m.apply(x + w, y), m.apply(x + w, y + h), m.apply(x, y + h)],
                                    closed: true))
            subpaths.append(Subpath(points: [m.apply(x, y)], closed: false))
        case .roundRect: if v.count >= 12 { roundRect(v, m) }
        case .arc:
            guard v.count >= 6 else { return }
            ellipseArc(m, v[0], v[1], v[2], v[2], 0, v[3], Self.sweep(v[3], v[4], v[5] != 0))
        case .ellipse:
            guard v.count >= 8 else { return }
            ellipseArc(m, v[0], v[1], v[2], v[3], v[4], v[5], Self.sweep(v[5], v[6], v[7] != 0))
        case .arcTo: if v.count >= 5 { arcTo(v, m) }
        case .fill, .fillEvenOdd, .stroke, .clip, .clipEvenOdd: break
        }
    }

    /// arcTo (HTML "The arcTo(x1, y1, x2, y2, radius) method"): from the current point P0 (in user space) towards
    /// P1 then P2, joined by an arc of the radius tangent to both lines.
    private mutating func arcTo(_ v: [Double], _ m: JustCanvasTransform) {
        let x1 = v[0], y1 = v[1], x2 = v[2], y2 = v[3], r = v[4]
        ensure(m.apply(x1, y1))
        guard let cur = current, let inv = m.inverted else { lineTo(m.apply(x1, y1)); return }
        let p0 = inv.apply(cur.x, cur.y)
        let ax = p0.x - x1, ay = p0.y - y1, bx = x2 - x1, by = y2 - y1
        let la = hypot(ax, ay), lb = hypot(bx, by)
        let cross = ax * by - ay * bx
        if la == 0 || lb == 0 || r == 0 || abs(cross) < 1e-12 * la * lb {
            lineTo(m.apply(x1, y1)); return
        }
        let cosT = (ax * bx + ay * by) / (la * lb)
        let theta = acos(max(-1, min(1, cosT)))          // angle at P1 between the two lines
        let d = r / tan(theta / 2)                         // distance from P1 to each tangent point
        let t0x = x1 + ax / la * d, t0y = y1 + ay / la * d
        let t1x = x1 + bx / lb * d, t1y = y1 + by / lb * d
        // The centre is on the bisector, at r / sin(θ/2) from P1.
        let bxn = ax / la + bx / lb, byn = ay / la + by / lb
        let bl = hypot(bxn, byn)
        let h = r / sin(theta / 2)
        let cx = x1 + bxn / bl * h, cy = y1 + byn / bl * h
        let a0 = atan2(t0y - cy, t0x - cx), a1 = atan2(t1y - cy, t1x - cx)
        var sweep = a1 - a0
        while sweep > Double.pi { sweep -= 2 * Double.pi }
        while sweep < -Double.pi { sweep += 2 * Double.pi }
        ellipseArc(m, cx, cy, r, r, 0, a0, sweep)
    }

    /// roundRect (HTML "The roundRect(x, y, w, h, radii) method"): the corner radii [tl, tr, br, bl] as (x, y)
    /// pairs, mirrored for a negative width / height and scaled down together when two corners overlap a side.
    private mutating func roundRect(_ v: [Double], _ m: JustCanvasTransform) {
        var x = v[0], y = v[1], w = v[2], h = v[3]
        var tl = (v[4], v[5]), tr = (v[6], v[7]), br = (v[8], v[9]), bl = (v[10], v[11])
        if w < 0 { x += w; w = -w; swap(&tl, &tr); swap(&bl, &br) }
        if h < 0 { y += h; h = -h; swap(&tl, &bl); swap(&tr, &br) }
        let top = tl.0 + tr.0, right = tr.1 + br.1, bottom = br.0 + bl.0, left = tl.1 + bl.1
        var scale = 1.0
        if top > 0 { scale = min(scale, w / top) }
        if right > 0 { scale = min(scale, h / right) }
        if bottom > 0 { scale = min(scale, w / bottom) }
        if left > 0 { scale = min(scale, h / left) }
        if scale < 1 {
            tl = (tl.0 * scale, tl.1 * scale); tr = (tr.0 * scale, tr.1 * scale)
            br = (br.0 * scale, br.1 * scale); bl = (bl.0 * scale, bl.1 * scale)
        }
        let half = Double.pi / 2
        subpaths.append(Subpath(points: [m.apply(x + tl.0, y)], closed: false))
        lineTo(m.apply(x + w - tr.0, y))
        if tr.0 > 0 && tr.1 > 0 { ellipseArc(m, x + w - tr.0, y + tr.1, tr.0, tr.1, 0, -half, half) }
        lineTo(m.apply(x + w, y + h - br.1))
        if br.0 > 0 && br.1 > 0 { ellipseArc(m, x + w - br.0, y + h - br.1, br.0, br.1, 0, 0, half) }
        lineTo(m.apply(x + bl.0, y + h))
        if bl.0 > 0 && bl.1 > 0 { ellipseArc(m, x + bl.0, y + h - bl.1, bl.0, bl.1, 0, half, half) }
        lineTo(m.apply(x, y + tl.1))
        if tl.0 > 0 && tl.1 > 0 { ellipseArc(m, x + tl.0, y + tl.1, tl.0, tl.1, 0, Double.pi, half) }
        subpaths[subpaths.count - 1].closed = true
        subpaths.append(Subpath(points: [m.apply(x, y)], closed: false))
    }

    /// A Path2D's steps under the current transform `m` (addPath steps nest their matrix inside it).
    static func building(_ segments: [JustCanvasPathSegment], _ m: JustCanvasTransform) -> JustCanvasGeometry {
        var g = JustCanvasGeometry()
        var stack: [JustCanvasTransform] = [m]
        for s in segments {
            let top = stack[stack.count - 1]
            switch s {
            case .command(let c, let v): g.apply(c, v, top)
            case .svg(let data): for (c, v) in justCanvasSVGPathCommands(data) { g.apply(c, v, top) }
            case .pushTransform(let t): stack.append(top.appending(t))
            case .popTransform: if stack.count > 1 { stack.removeLast() }
            }
        }
        return g
    }

    // MARK: Tests

    /// Whether `p` (device space) is inside the implicitly closed subpaths under the fill rule; on an edge = inside.
    func contains(_ p: JustCanvasPoint, evenOdd: Bool) -> Bool {
        var winding = 0
        for sp in subpaths where sp.points.count >= 2 {
            let pts = sp.points
            for i in 0..<pts.count {
                let a = pts[i], b = pts[(i + 1) % pts.count]
                if Self.segmentDistance(p, a, b) <= 1e-9 { return true }
                if a.y <= p.y {
                    if b.y > p.y, Self.side(a, b, p) > 0 { winding += 1 }
                } else if b.y <= p.y, Self.side(a, b, p) < 0 {
                    winding -= 1
                }
            }
        }
        return evenOdd ? winding & 1 != 0 : winding != 0
    }

    /// Whether `p` (device space) is on the stroke of these subpaths drawn with `style` under transform `m`.
    func strokeContains(_ p: JustCanvasPoint, lineWidth: Double, lineCap: String, _ m: JustCanvasTransform) -> Bool {
        guard let inv = m.inverted else { return false }
        let q = inv.apply(p.x, p.y)
        let half = lineWidth / 2
        for sp in subpaths {
            let pts = sp.points.map { inv.apply($0.x, $0.y) }
            guard let first = pts.first else { continue }
            if pts.count == 1 || pts.allSatisfy({ $0 == first }) {
                // A zero-length subpath paints only with round or square caps (spec: "zero-length line segments").
                if !sp.closed, pts.count >= 2 {
                    if lineCap == "round", hypot(q.x - first.x, q.y - first.y) <= half { return true }
                    if lineCap == "square", abs(q.x - first.x) <= half, abs(q.y - first.y) <= half { return true }
                }
                continue
            }
            let n = sp.closed ? pts.count : pts.count - 1
            for i in 0..<n {
                let a = pts[i], b = pts[(i + 1) % pts.count]
                if a == b { continue }
                let isFirst = !sp.closed && i == 0, isLast = !sp.closed && i == n - 1
                if Self.onStrokeSegment(q, a, b, half, startCap: isFirst ? lineCap : "join", endCap: isLast ? lineCap : "join") {
                    return true
                }
            }
        }
        return false
    }

    private static func side(_ a: JustCanvasPoint, _ b: JustCanvasPoint, _ p: JustCanvasPoint) -> Double {
        (b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)
    }
    static func segmentDistance(_ p: JustCanvasPoint, _ a: JustCanvasPoint, _ b: JustCanvasPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        var t = len2 > 0 ? ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2 : 0
        t = max(0, min(1, t))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
    /// One segment's stroke: a band of half-width `half`; a "join" end is round (the union with the neighbour), a
    /// butt end stops at the end point, a square end extends by `half`, a round end is a half disc.
    private static func onStrokeSegment(_ p: JustCanvasPoint, _ a: JustCanvasPoint, _ b: JustCanvasPoint, _ half: Double,
                                        startCap: String, endCap: String) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        let ux = dx / len, uy = dy / len
        let along = (p.x - a.x) * ux + (p.y - a.y) * uy
        let across = abs(-(p.x - a.x) * uy + (p.y - a.y) * ux)
        guard across <= half else { return false }
        let lo = startCap == "square" ? -half : 0, hi = endCap == "square" ? len + half : len
        if along >= lo && along <= hi { return true }
        if along < lo, startCap == "join" || startCap == "round" { return hypot(p.x - a.x, p.y - a.y) <= half }
        if along > hi, endCap == "join" || endCap == "round" { return hypot(p.x - b.x, p.y - b.y) <= half }
        return false
    }
}

// MARK: - SVG path data (for a Path2D made from a string)

/// SVG 2 path data (§9.3) as canvas path commands in the path's own coordinates; parsing stops at the first error
/// and keeps what came before (the "path data error handling" rule). Arcs become `ellipse` steps.
nonisolated func justCanvasSVGPathCommands(_ data: String) -> [(JustCanvasPathCommand, [Double])] {
    var out: [(JustCanvasPathCommand, [Double])] = []
    let s = Array(data.utf8)
    var i = 0
    func skipWS() { while i < s.count, s[i] == 0x20 || s[i] == 0x09 || s[i] == 0x0A || s[i] == 0x0D || s[i] == 0x0C { i += 1 } }
    func skipSep() { skipWS(); if i < s.count, s[i] == 0x2C { i += 1; skipWS() } }
    func number() -> Double? {
        skipWS()
        let start = i
        if i < s.count, s[i] == 0x2B || s[i] == 0x2D { i += 1 }
        var digits = false
        while i < s.count, s[i] >= 0x30 && s[i] <= 0x39 { i += 1; digits = true }
        if i < s.count, s[i] == 0x2E { i += 1; while i < s.count, s[i] >= 0x30 && s[i] <= 0x39 { i += 1; digits = true } }
        guard digits else { i = start; return nil }
        if i < s.count, s[i] == 0x65 || s[i] == 0x45 {
            var j = i + 1
            if j < s.count, s[j] == 0x2B || s[j] == 0x2D { j += 1 }
            if j < s.count, s[j] >= 0x30 && s[j] <= 0x39 { i = j; while i < s.count, s[i] >= 0x30 && s[i] <= 0x39 { i += 1 } }
        }
        let v = Double(String(decoding: s[start..<i], as: UTF8.self))
        skipSep()
        return v
    }
    func flag() -> Double? {
        skipWS()
        guard i < s.count, s[i] == 0x30 || s[i] == 0x31 else { return nil }
        let v = Double(s[i] - 0x30); i += 1; skipSep(); return v
    }
    var cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0
    var lastCtrl: (Double, Double)? = nil, lastQuad: (Double, Double)? = nil
    var cmd: UInt8 = 0
    skipWS()
    while i < s.count {
        let c = s[i]
        if (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) { cmd = c; i += 1; skipWS() }
        else if cmd == 0 || cmd == 0x5A || cmd == 0x7A { break }            // a number with no command
        let rel = cmd >= 0x61
        let ox = rel ? cx : 0, oy = rel ? cy : 0
        var ctrl: (Double, Double)? = nil, quadC: (Double, Double)? = nil
        switch cmd | 0x20 {
        case 0x6D:   // m
            guard let x = number(), let y = number() else { return out }
            cx = ox + x; cy = oy + y; sx = cx; sy = cy
            out.append((.moveTo, [cx, cy]))
            cmd = rel ? 0x6C : 0x4C                                          // further pairs are lineto
        case 0x6C:   // l
            guard let x = number(), let y = number() else { return out }
            cx = ox + x; cy = oy + y; out.append((.lineTo, [cx, cy]))
        case 0x68:   // h
            guard let x = number() else { return out }
            cx = ox + x; out.append((.lineTo, [cx, cy]))
        case 0x76:   // v
            guard let y = number() else { return out }
            cy = (rel ? cy : 0) + y; out.append((.lineTo, [cx, cy]))
        case 0x63:   // c
            guard let a = number(), let b = number(), let c2 = number(), let d = number(), let x = number(), let y = number()
            else { return out }
            out.append((.bezierCurveTo, [ox + a, oy + b, ox + c2, oy + d, ox + x, oy + y]))
            ctrl = (ox + c2, oy + d); cx = ox + x; cy = oy + y
        case 0x73:   // s
            guard let c2 = number(), let d = number(), let x = number(), let y = number() else { return out }
            let r = lastCtrl.map { (2 * cx - $0.0, 2 * cy - $0.1) } ?? (cx, cy)
            out.append((.bezierCurveTo, [r.0, r.1, ox + c2, oy + d, ox + x, oy + y]))
            ctrl = (ox + c2, oy + d); cx = ox + x; cy = oy + y
        case 0x71:   // q
            guard let a = number(), let b = number(), let x = number(), let y = number() else { return out }
            out.append((.quadraticCurveTo, [ox + a, oy + b, ox + x, oy + y]))
            quadC = (ox + a, oy + b); cx = ox + x; cy = oy + y
        case 0x74:   // t
            guard let x = number(), let y = number() else { return out }
            let r = lastQuad.map { (2 * cx - $0.0, 2 * cy - $0.1) } ?? (cx, cy)
            out.append((.quadraticCurveTo, [r.0, r.1, ox + x, oy + y]))
            quadC = r; cx = ox + x; cy = oy + y
        case 0x61:   // a
            guard let rx0 = number(), let ry0 = number(), let rot = number(), let large = flag(), let sweep = flag(),
                  let x = number(), let y = number() else { return out }
            let ex = ox + x, ey = oy + y
            justSVGArc(cx, cy, abs(rx0), abs(ry0), rot, large != 0, sweep != 0, ex, ey, &out)
            cx = ex; cy = ey
        case 0x7A:   // z
            out.append((.close, [])); cx = sx; cy = sy
            skipWS()
        default:
            return out
        }
        lastCtrl = ctrl; lastQuad = quadC
        skipWS()
    }
    return out
}

/// SVG arc endpoint parameterization -> centre parameterization (SVG 2 Appendix B.2.4), as an `ellipse` step.
nonisolated private func justSVGArc(_ x1: Double, _ y1: Double, _ rx0: Double, _ ry0: Double, _ angleDeg: Double,
                                    _ large: Bool, _ sweep: Bool, _ x2: Double, _ y2: Double,
                                    _ out: inout [(JustCanvasPathCommand, [Double])]) {
    if x1 == x2 && y1 == y2 { return }
    var rx = rx0, ry = ry0
    if rx == 0 || ry == 0 { out.append((.lineTo, [x2, y2])); return }
    let phi = angleDeg * Double.pi / 180, cp = cos(phi), sp = sin(phi)
    let dx = (x1 - x2) / 2, dy = (y1 - y2) / 2
    let x1p = cp * dx + sp * dy, y1p = -sp * dx + cp * dy
    let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
    if lambda > 1 { rx *= lambda.squareRoot(); ry *= lambda.squareRoot() }
    let num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
    let den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
    var coef = den > 0 ? max(0, num / den).squareRoot() : 0
    if large == sweep { coef = -coef }
    let cxp = coef * rx * y1p / ry, cyp = -coef * ry * x1p / rx
    let cx = cp * cxp - sp * cyp + (x1 + x2) / 2, cy = sp * cxp + cp * cyp + (y1 + y2) / 2
    func ang(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double { atan2(ux * vy - uy * vx, ux * vx + uy * vy) }
    let theta1 = ang(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
    var dtheta = ang((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
    if !sweep && dtheta > 0 { dtheta -= 2 * Double.pi } else if sweep && dtheta < 0 { dtheta += 2 * Double.pi }
    out.append((.ellipse, [cx, cy, rx, ry, phi, theta1, theta1 + dtheta, sweep ? 0 : 1]))
}

// MARK: - Bindings

private nonisolated func justCanvasHitDebug(_ what: String, _ x: Double, _ y: Double, _ r: Bool) {
    if justCanvasHitTestDebug { print("[JustCanvasHit] \(what)(\(x), \(y)) -> \(r)") }
}
nonisolated let justCanvasHitTestDebug = ProcessInfo.processInfo.environment["JUST_CANVAS_HIT_TEST_DEBUG"] == "1"

nonisolated func justImpl_CanvasRenderingContext2D_isPointInPath_0(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double,
                                                                   _ rule: Int) -> Bool {
    guard x.isFinite, y.isFinite else { return false }
    let r = justCanvasState(o).geometry.contains(JustCanvasPoint(x: x, y: y), evenOdd: rule == 1)
    justCanvasHitDebug("isPointInPath", x, y, r)
    return r
}
nonisolated func justImpl_CanvasRenderingContext2D_isPointInPath_1(_ h: JustHeapPtr, _ o: JustObjPtr, _ path: JustObjPtr,
                                                                   _ x: Double, _ y: Double, _ rule: Int) -> Bool {
    guard x.isFinite, y.isFinite else { return false }
    let state = justCanvasState(o)
    let g = JustCanvasGeometry.building(justImplOf(path, JustPath2DImpl.self).segments, state.drawing.transform)
    let r = g.contains(JustCanvasPoint(x: x, y: y), evenOdd: rule == 1)
    justCanvasHitDebug("isPointInPath(path)", x, y, r)
    return r
}
nonisolated func justImpl_CanvasRenderingContext2D_isPointInStroke_0(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double) -> Bool {
    guard x.isFinite, y.isFinite else { return false }
    let state = justCanvasState(o)
    let r = state.geometry.strokeContains(JustCanvasPoint(x: x, y: y), lineWidth: state.drawing.lineWidth,
                                          lineCap: state.drawing.lineCap, state.drawing.transform)
    justCanvasHitDebug("isPointInStroke", x, y, r)
    return r
}
nonisolated func justImpl_CanvasRenderingContext2D_isPointInStroke_1(_ h: JustHeapPtr, _ o: JustObjPtr, _ path: JustObjPtr,
                                                                     _ x: Double, _ y: Double) -> Bool {
    guard x.isFinite, y.isFinite else { return false }
    let state = justCanvasState(o)
    let m = state.drawing.transform
    let g = JustCanvasGeometry.building(justImplOf(path, JustPath2DImpl.self).segments, m)
    let r = g.strokeContains(JustCanvasPoint(x: x, y: y), lineWidth: state.drawing.lineWidth, lineCap: state.drawing.lineCap, m)
    justCanvasHitDebug("isPointInStroke(path)", x, y, r)
    return r
}
