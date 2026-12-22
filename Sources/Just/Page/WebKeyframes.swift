import Foundation

nonisolated struct JustWebKeyframe {
    var offset: Double?
    var computed = 0.0
    var easing = "linear"
    var properties: [String: String] = [:]
}

private nonisolated func justAnimationString(_ h: JustHeapPtr, _ v: JustValue) -> String? {
    let s = justToString(h, v)
    guard !s.isException else { return nil }
    defer { justFree(h, s) }
    return justWindowString(h, s)
}

private nonisolated func justFrameKeys(_ h: JustHeapPtr, _ obj: JustObjPtr) -> [String]? {
    var keys = JustValueList(ptr: nil, count: 0, cap: 0)
    defer { justListFree(h, &keys) }
    guard justOwnKeys(h, obj, [.strings, .enumerableOnly], &keys) else { return nil }
    return (0..<keys.count).map { justDOMStr(h, keys.ptr![$0]) }
}

private nonisolated func justAnimationValues(_ h: JustHeapPtr, _ v: JustValue, _ read: (JustValue, Int, Int) -> Bool) -> Bool {
    let isArray = justIsArray(h, v)
    if isArray < 0 { return false }
    if isArray == 0 { return read(v, 0, 1) }
    guard let count = justTALengthOfArrayLike(h, v.objPtr) else { return false }
    for i in 0..<count {
        let item = justGetIndex(h, v.objPtr, UInt32(i))
        if item.isException { return false }
        defer { justFree(h, item) }
        if !read(item, i, count) { return false }
    }
    return true
}

private nonisolated func justAnimationCSSName(_ name: String) -> String {
    if name.hasPrefix("--") { return name }
    if name == "cssFloat" { return "float" }
    if name == "cssOffset" { return "offset" }
    var result = ""
    for scalar in name.unicodeScalars {
        if (65...90).contains(scalar.value) {
            result.append("-")
            result.unicodeScalars.append(UnicodeScalar(scalar.value + 32)!)
        } else { result.unicodeScalars.append(scalar) }
    }
    return result
}

nonisolated func justParseKeyframes(_ h: JustHeapPtr, _ input: JustValue) -> [JustWebKeyframe]? {
    if input.isUndefinedOrNull { return [] }
    guard input.isObj else { _ = justThrow(h, .typeError, "Keyframes must be an object"); return nil }
    var frames: [JustWebKeyframe] = []
    let isArray = justIsArray(h, input)
    if isArray < 0 { return nil }
    if isArray != 0 {
        guard justAnimationValues(h, input, { value, _, _ in
            if value.isUndefinedOrNull { frames.append(JustWebKeyframe()); return true }
            guard value.isObj else { _ = justThrow(h, .typeError, "A keyframe must be an object"); return false }
            guard let keys = justFrameKeys(h, value.objPtr) else { return false }
            var frame = JustWebKeyframe()
            for key in keys {
                let v = justGet(h, value.objPtr, justAtom(h, key))
                if v.isException { return false }
                defer { justFree(h, v) }
                if key == "offset" {
                    if !v.isUndefinedOrNull {
                        guard let offset = justToNumber(h, v) else { return false }
                        frame.offset = offset
                    }
                } else if key != "composite" {
                    guard let text = justAnimationString(h, v) else { return false }
                    if key == "easing" { frame.easing = text } else { frame.properties[key] = text }
                }
            }
            frames.append(frame)
            return true
        }) else { return nil }
    } else {
        guard let keys = justFrameKeys(h, input.objPtr) else { return nil }
        var indexed: [Double: JustWebKeyframe] = [:], offsets: [Double?] = [], easings: [String] = []
        for key in keys where key != "composite" {
            let value = justGet(h, input.objPtr, justAtom(h, key))
            if value.isException { return nil }
            defer { justFree(h, value) }
            guard justAnimationValues(h, value, { item, index, count in
                if key == "offset" {
                    if item.isUndefinedOrNull { offsets.append(nil) }
                    else if let n = justToNumber(h, item) { offsets.append(n) } else { return false }
                } else {
                    guard let text = justAnimationString(h, item) else { return false }
                    if key == "easing" { easings.append(text) }
                    else {
                        let at = count == 1 ? 1.0 : Double(index) / Double(count - 1)
                        indexed[at, default: JustWebKeyframe()].properties[key] = text
                    }
                }
                return true
            }) else { return nil }
        }
        for (i, key) in indexed.keys.sorted().enumerated() {
            var f = indexed[key]!
            f.offset = offsets.isEmpty ? key : (i < offsets.count ? offsets[i] : nil)
            if !easings.isEmpty { f.easing = easings[i % easings.count] }
            frames.append(f)
        }
    }
    guard !frames.isEmpty else { return frames }
    var previous = 0.0
    for f in frames {
        if let x = f.offset {
            guard x >= previous && x <= 1 else { _ = justThrow(h, .typeError, "Keyframe offsets must be ordered between zero and one"); return nil }
            previous = x
        }
    }
    let last = frames.count - 1
    frames[0].computed = frames[0].offset ?? (last == 0 ? 1 : 0)
    var anchor = 0
    for i in frames.indices.dropFirst() where frames[i].offset != nil || i == last {
        let end = frames[i].offset ?? 1, start = frames[anchor].computed
        for j in (anchor + 1)...i { frames[j].computed = start + (end - start) * Double(j - anchor) / Double(i - anchor) }
        anchor = i
    }
    return frames
}

nonisolated struct JustWebTiming {
    var duration = 0.0, delay = 0.0, endDelay = 0.0, iterations = 1.0, iterationStart = 0.0
    var direction = "normal", fill = "auto", easing = "linear", id = ""
    var activeDuration: Double { duration == 0 || iterations == 0 ? 0 : duration * iterations }
    var end: Double { max(0, delay + activeDuration + endDelay) }
    func progress(_ time: Double) -> Double? {
        let active = time - delay
        if active < 0 && !(fill == "backwards" || fill == "both") { return nil }
        if active >= activeDuration && !(fill == "forwards" || fill == "both") { return nil }
        let position = iterationStart + (duration > 0 ? max(0, min(activeDuration, active)) / duration : (time < delay ? 0 : iterations))
        guard position.isFinite else { return nil }
        var whole = floor(position), fraction = position - whole
        if active >= activeDuration && fraction == 0 && iterations > 0 { whole = max(0, whole - 1); fraction = 1 }
        let odd = whole.truncatingRemainder(dividingBy: 2) != 0
        let reverse = direction == "reverse" || (direction == "alternate" && odd) || (direction == "alternate-reverse" && !odd)
        return reverse ? 1 - fraction : fraction
    }
    mutating func update(_ h: JustHeapPtr, _ options: JustValue) -> Bool {
        if options.isUndefinedOrNull { return true }
        if options.isNumber { duration = options.number }
        else {
            var d = JustIDLDict_JustAnimationTiming()
            defer { justIDLFree_JustAnimationTiming(h, &d) }
            guard justIDLConvert_JustAnimationTiming(h, options, &d) else { return false }
            delay = d.delay ?? delay; endDelay = d.endDelay ?? endDelay
            iterations = d.iterations ?? iterations; iterationStart = d.iterationStart ?? iterationStart
            if !d.duration.isUndefined {
                if d.duration.isString && justDOMStr(h, d.duration) == "auto" { duration = 0 }
                else if let n = justToNumber(h, d.duration) { duration = n } else { return false }
            }
            if !d.direction.isUndefined { direction = justDOMStr(h, d.direction) }
            if !d.fill.isUndefined { fill = justDOMStr(h, d.fill) }
            if !d.easing.isUndefined { easing = justDOMStr(h, d.easing) }
            if !d.id.isUndefined { id = justDOMStr(h, d.id) }
        }
        guard duration.isFinite, duration >= 0, iterations >= 0, iterationStart >= 0,
              ["normal", "reverse", "alternate", "alternate-reverse"].contains(direction),
              ["auto", "none", "forwards", "backwards", "both"].contains(fill) else {
            _ = justThrow(h, .typeError, "Invalid animation timing")
            return false
        }
        return true
    }
}

nonisolated final class JustKeyframeEffectImpl: JustWrapperImpl {
    var target: JustValue = .null
    var frames: [JustWebKeyframe] = []
    var timing = JustWebTiming()
    var saved: [String: (value: String, priority: String)] = [:], applied: [String: String] = [:]
    weak var player: JustWebAnimation?
    override func release(_ h: JustHeapPtr) { let t = target; target = .null; justFree(h, t) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, target) }

    func sample(_ h: JustHeapPtr, at time: Double?) {
        guard target.isObj, let node = justDOMHostNode(h, target) else { return }
        var block = JustCSSBlock()
        let original = justDOMAttrByNS(node, nil, "style")?.value ?? ""
        block.parse(original)
        let w = justHostWindow(h.pointee.realm)
        let progress = time.flatMap(timing.progress).map { w.animationEasing?(timing.easing, $0) ?? $0 }
        var values: [String: String] = [:]
        if let p = progress {
            let names = Set(frames.flatMap { $0.properties.keys })
            for key in names {
                let css = justAnimationCSSName(key)
                var stops = frames.compactMap { f in f.properties[key].map { (f.computed, $0, f.easing) } }
                let original = saved[css]?.value ?? block.value(css)
                if let first = stops.first, first.0 > 0 {
                    let underlying = original.isEmpty ? (justInteractionState(h).host?.justComputedStyle(node, css) ?? "") : original
                    stops.insert((0, underlying, "linear"), at: 0)
                }
                guard let first = stops.first, let last = stops.last else { continue }
                if p < first.0 { values[css] = first.1; continue }
                guard let hi = stops.firstIndex(where: { $0.0 > p }), hi > 0 else { values[css] = last.1; continue }
                let a = stops[hi-1], b = stops[hi]
                let fraction = (p - a.0) / (b.0 - a.0)
                let fractionEased = w.animationEasing?(a.2, fraction) ?? fraction
                let numeric = Double(a.1).flatMap { a in Double(b.1).map { justNumberToString(a + ($0 - a) * fractionEased) } }
                values[css] = w.animationInterpolate?(css, a.1, b.1, fractionEased) ?? numeric ?? (fractionEased < 0.5 ? a.1 : b.1)
            }
        }
        guard !values.isEmpty || !applied.isEmpty else { return }
        for key in applied.keys where values[key] == nil {
            if block.value(key) == applied[key], let old = saved[key] {
                _ = block.setProperty(key, old.value, old.priority)
            }
            saved.removeValue(forKey: key)
        }
        for (property, value) in values {
            if saved[property] == nil { saved[property] = (block.value(property), block.priority(property)) }
            _ = block.setProperty(property, value, "")
        }
        applied.removeAll(keepingCapacity: true)
        for key in values.keys { applied[key] = block.value(key) }
        if block.cssText != original { justDOMSetAttr(h, node, JustHostAttribute("style", block.cssText)) }
    }
}
