// Script-created animations advance at the document's rendering update, before rAF callbacks.
import Foundation

nonisolated final class JustWebAnimations {
    var active: [JustWebAnimation] = []
    var timeline: JustValue = .undefined
    func release(_ h: JustHeapPtr) {
        let old = active
        active.removeAll()
        for a in old { a.unroot(h) }
        let t = timeline; timeline = .undefined; justFree(h, t)
    }
    func documentTimeline(_ h: JustHeapPtr) -> JustValue {
        if timeline.isUndefined {
            let value = justImplNewWrapper(h, "DocumentTimeline", JustWrapperImpl())
            if value.isException { return value }
            timeline = value
        }
        return justDupped(timeline)
    }
}

nonisolated final class JustWebAnimation: JustEventTargetImpl {
    var effect: JustValue = .null, timeline: JustValue = .null
    var ready: JustValue = .undefined, finished: JustValue = .undefined
    var id = "", state = "idle"
    var localTime: Double?, start: Double?, rate = 1.0
    var keyframes: JustKeyframeEffectImpl? { effect.isObj ? justImplOf(effect.objPtr, JustKeyframeEffectImpl.self) : nil }
    var end: Double { keyframes?.timing.end ?? 0 }

    override func release(_ h: JustHeapPtr) {
        let refs = [effect, timeline, ready, finished]
        effect = .null; timeline = .null; ready = .undefined; finished = .undefined
        for v in refs { justFree(h, v) }
        super.release(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        for v in [effect, timeline, ready, finished] { justVisitValue(visit, ctx, v) }
    }
    func apply(_ h: JustHeapPtr) { keyframes?.sample(h, at: localTime) }
    func resetFinished(_ h: JustHeapPtr) { let p = finished; finished = .undefined; justFree(h, p) }
    func current(_ h: JustHeapPtr) -> Double? {
        if state == "running", let start { return (justPerfNow(h, justIDLCache(h)) - start) * rate }
        return localTime
    }
    func setTime(_ h: JustHeapPtr, _ time: Double?) {
        localTime = time
        if state == "finished", let t = time, (rate > 0 && t < end) || (rate < 0 && t > 0) {
            state = "paused"
            resetFinished(h)
        }
        if state == "running", let t = time, rate != 0 { start = justPerfNow(h, justIDLCache(h)) - t / rate }
        apply(h)
    }
    func play(_ h: JustHeapPtr) {
        if state == "running" { return }
        if state == "finished" { resetFinished(h) }
        if rate < 0 && !end.isFinite { _ = justThrowDOMException(h, "InvalidStateError"); return }
        if localTime == nil || (rate >= 0 && localTime! >= end) || (rate < 0 && localTime! <= 0) {
            localTime = rate < 0 ? end : 0
        }
        let w = justHostWindow(h.pointee.realm)
        if !w.animations.active.contains(where: { $0 === self }) { w.animations.active.append(self); root(h) }
        state = "running"
        start = rate == 0 ? nil : justPerfNow(h, justIDLCache(h)) - (localTime ?? 0) / rate
        apply(h)
        w.frameScheduler?.scheduleAnimationFrame()
    }
    func remove(_ h: JustHeapPtr) {
        justHostWindow(h.pointee.realm).animations.active.removeAll { $0 === self }
        unroot(h)
    }
    func finish(_ h: JustHeapPtr) {
        guard rate != 0 && (rate < 0 || end.isFinite) else { _ = justThrowDOMException(h, "InvalidStateError"); return }
        if state == "finished" { return }
        let selfValue = value()
        defer { justFree(h, selfValue) }
        localTime = rate < 0 ? 0 : end
        state = "finished"
        apply(h)
        if finished.isObj { justPromiseSettleAndTrigger(h, finished.objPtr, rejected: false, value: justDupped(selfValue)) }
        remove(h)
        justFireSimpleEvent(h, self, "finish")
    }
    func cancel(_ h: JustHeapPtr) {
        guard state != "idle" else { return }
        let selfValue = value()
        defer { justFree(h, selfValue) }
        state = "idle"; start = nil; localTime = nil; apply(h)
        if finished.isObj {
            justPromiseRecord(finished.objPtr).pointee.isHandled = true
            justPromiseSettleAndTrigger(h, finished.objPtr, rejected: true, value: justNewDOMException(h, "AbortError"))
            resetFinished(h)
        }
        remove(h)
        justFireSimpleEvent(h, self, "cancel")
    }
    func tick(_ h: JustHeapPtr) {
        guard state == "running", let t = current(h) else { return }
        localTime = t
        if (rate > 0 && t >= end) || (rate < 0 && t <= 0) { finish(h) } else { apply(h) }
    }
}

private nonisolated func player(_ o: JustObjPtr) -> JustWebAnimation { justImplOf(o, JustWebAnimation.self) }
private nonisolated func effect(_ o: JustObjPtr) -> JustKeyframeEffectImpl { justImplOf(o, JustKeyframeEffectImpl.self) }
private nonisolated func ref(_ o: JustObjPtr?) -> JustValue { o.map { justDupped(.obj($0)) } ?? .null }
private nonisolated func waObject(_ h: JustHeapPtr, _ fields: [(String, JustValue)]) -> JustValue {
    let o = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
    for (key, value) in fields { _ = justDefineValue(h, o.objPtr, justAtom(h, key), value, flags: JP.cwe) }
    return o
}

nonisolated func justImpl_KeyframeEffect_constructor(_ h: JustHeapPtr, _ nt: JustValue, _ target: JustObjPtr?, _ frames: JustValue, _ options: JustValue) -> JustValue {
    guard let frames = justParseKeyframes(h, frames) else { return .exception }
    let e = JustKeyframeEffectImpl()
    guard e.timing.update(h, options) else { return .exception }
    e.target = ref(target); e.frames = frames
    return justImplNewWrapper(h, "KeyframeEffect", e, newTarget: nt)
}
nonisolated func justImpl_KeyframeEffect_get_target(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(effect(o).target) }
nonisolated func justImpl_KeyframeEffect_set_target(_ h: JustHeapPtr, _ o: JustObjPtr, _ t: JustObjPtr?) {
    let e = effect(o)
    e.sample(h, at: nil)
    let old = e.target; e.target = ref(t); justFree(h, old)
    e.player?.apply(h)
}
nonisolated func justImpl_KeyframeEffect_updateTiming(_ h: JustHeapPtr, _ o: JustObjPtr, _ options: JustValue) {
    let e = effect(o)
    var timing = e.timing
    if timing.update(h, options) { e.timing = timing; e.player?.apply(h) }
}
nonisolated func justImpl_KeyframeEffect_getTiming(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let t = effect(o).timing
    return waObject(h, [("duration", .double(t.duration)), ("iterations", .double(t.iterations)), ("iterationStart", .double(t.iterationStart)),
                        ("delay", .double(t.delay)), ("endDelay", .double(t.endDelay)), ("fill", justNewString(h, t.fill)),
                        ("direction", justNewString(h, t.direction)), ("easing", justNewString(h, t.easing))])
}
nonisolated func justImpl_KeyframeEffect_getComputedTiming(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let e = effect(o), t = e.timing
    let value = justImpl_KeyframeEffect_getTiming(h, o)
    let time = e.player?.current(h)
    for (key, n) in [("localTime", time), ("progress", time.flatMap(t.progress)), ("endTime", Optional(t.end)), ("activeDuration", Optional(t.activeDuration))] {
        _ = justDefineValue(h, value.objPtr, justAtom(h, key), n.map(JustValue.double) ?? .null, flags: JP.cwe)
    }
    return value
}
nonisolated func justImpl_KeyframeEffect_getKeyframes(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let frames = effect(o).frames.map { frame -> JustValue in
        let fields = frame.properties.keys.sorted().map { ($0, justNewString(h, frame.properties[$0]!)) }
        return waObject(h, fields + [("offset", frame.offset.map(JustValue.double) ?? .null), ("computedOffset", .double(frame.computed)),
                                     ("easing", justNewString(h, frame.easing)), ("composite", justNewString(h, "auto"))])
    }
    return justObserverArray(h, frames)
}
nonisolated func justImpl_KeyframeEffect_setKeyframes(_ h: JustHeapPtr, _ o: JustObjPtr, _ input: JustValue) {
    guard let frames = justParseKeyframes(h, input) else { return }
    let e = effect(o); e.frames = frames; e.player?.apply(h)
}

nonisolated func justImpl_DocumentTimeline_constructor(_ h: JustHeapPtr, _ nt: JustValue) -> JustValue {
    justImplNewWrapper(h, "DocumentTimeline", JustWrapperImpl(), newTarget: nt)
}
nonisolated func justImpl_AnimationTimeline_get_currentTime(_ h: JustHeapPtr, _ o: JustObjPtr) -> Double? { justPerfNow(h, justIDLCache(h)) }
nonisolated func justImpl_Document_get_timeline(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justHostWindowOf(h, o).animations.documentTimeline(h)
}
nonisolated func justImpl_Animation_constructor(_ h: JustHeapPtr, _ nt: JustValue, _ e: JustObjPtr?, _ t: JustObjPtr?) -> JustValue {
    let a = JustWebAnimation()
    a.effect = ref(e)
    a.timeline = t.map { justDupped(.obj($0)) } ?? justHostWindow(h.pointee.realm).animations.documentTimeline(h)
    let v = justImplNewWrapper(h, "Animation", a, newTarget: nt)
    if !v.isException { a.keyframes?.player = a }
    return v
}
nonisolated func justImpl_Element_animate(_ h: JustHeapPtr, _ o: JustObjPtr, _ frames: JustValue, _ options: JustValue) -> JustValue {
    let e = justImpl_KeyframeEffect_constructor(h, .undefined, o, frames, options)
    guard !e.isException else { return e }
    defer { justFree(h, e) }
    let a = justImpl_Animation_constructor(h, .undefined, e.objPtr, nil)
    if !a.isException { player(a.objPtr).id = effect(e.objPtr).timing.id; player(a.objPtr).play(h) }
    return a
}
nonisolated func justImpl_Document_getAnimations(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let doc = justDOMN(o)
    return justObserverArray(h, justHostWindowOf(h, o).animations.active.compactMap { a in
        guard let target = a.keyframes?.target, let n = justDOMHostNode(h, target), justDOMRoot(n, composed: true) === doc else { return nil }
        return a.value()
    })
}
nonisolated func justImpl_Element_getAnimations(_ h: JustHeapPtr, _ o: JustObjPtr, _ options: JustIDLDict_GetAnimationsOptions) -> JustValue {
    let node = justDOMN(o)
    return justObserverArray(h, justHostWindowOf(h, o).animations.active.compactMap { a in
        guard let target = a.keyframes?.target, let n = justDOMHostNode(h, target) else { return nil }
        if n === node || (options.subtree && justDOMIsInclusiveAncestor(node, of: n, includingShadowHosts: true)) { return a.value() }
        return nil
    })
}
nonisolated func justImpl_Animation_get_effect(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(player(o).effect) }
nonisolated func justImpl_Animation_set_effect(_ h: JustHeapPtr, _ o: JustObjPtr, _ new: JustObjPtr?) {
    let a = player(o), old = a.effect
    a.keyframes?.sample(h, at: nil); a.keyframes?.player = nil
    a.effect = ref(new); a.keyframes?.player = a; justFree(h, old)
    a.apply(h)
}
nonisolated func justImpl_Animation_get_timeline(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(player(o).timeline) }
nonisolated func justImpl_Animation_get_id(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justNewString(h, player(o).id) }
nonisolated func justImpl_Animation_set_id(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { player(o).id = justDOMStr(h, v) }
nonisolated func justImpl_Animation_get_currentTime(_ h: JustHeapPtr, _ o: JustObjPtr) -> Double? { player(o).current(h) }
nonisolated func justImpl_Animation_set_currentTime(_ h: JustHeapPtr, _ o: JustObjPtr, _ n: Double?) { player(o).setTime(h, n) }
nonisolated func justImpl_Animation_get_startTime(_ h: JustHeapPtr, _ o: JustObjPtr) -> Double? { player(o).start }
nonisolated func justImpl_Animation_set_startTime(_ h: JustHeapPtr, _ o: JustObjPtr, _ n: Double?) {
    let a = player(o)
    a.localTime = a.current(h); a.start = n
    if n == nil { a.state = "paused" } else { a.tick(h) }
}
nonisolated func justImpl_Animation_get_playbackRate(_ h: JustHeapPtr, _ o: JustObjPtr) -> Double { player(o).rate }
nonisolated func justImpl_Animation_set_playbackRate(_ h: JustHeapPtr, _ o: JustObjPtr, _ rate: Double) {
    let a = player(o), t = a.current(h); a.rate = rate; a.setTime(h, t)
    if rate == 0 { a.start = nil } else if a.state == "running" { justHostWindowOf(h, o).frameScheduler?.scheduleAnimationFrame() }
}
nonisolated func justImpl_Animation_updatePlaybackRate(_ h: JustHeapPtr, _ o: JustObjPtr, _ r: Double) { justImpl_Animation_set_playbackRate(h, o, r) }
nonisolated func justImpl_Animation_get_pending(_ h: JustHeapPtr, _ o: JustObjPtr) -> Bool { false }
nonisolated func justImpl_Animation_get_playState(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justNewString(h, player(o).state) }
nonisolated func justImpl_Animation_get_ready(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let a = player(o)
    if a.ready.isUndefined { a.ready = justPromiseResolve(h, .obj(o)) }
    return justDupped(a.ready)
}
nonisolated func justImpl_Animation_get_finished(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let a = player(o)
    if a.finished.isUndefined { a.finished = a.state == "finished" ? justPromiseResolve(h, .obj(o)) : justNewPromiseValue(h) }
    return justDupped(a.finished)
}
nonisolated func justImpl_Animation_play(_ h: JustHeapPtr, _ o: JustObjPtr) { player(o).play(h) }
nonisolated func justImpl_Animation_pause(_ h: JustHeapPtr, _ o: JustObjPtr) {
    let a = player(o); a.localTime = a.current(h) ?? 0; a.state = "paused"; a.start = nil; a.apply(h)
}
nonisolated func justImpl_Animation_cancel(_ h: JustHeapPtr, _ o: JustObjPtr) { player(o).cancel(h) }
nonisolated func justImpl_Animation_finish(_ h: JustHeapPtr, _ o: JustObjPtr) { player(o).finish(h) }
nonisolated func justImpl_Animation_reverse(_ h: JustHeapPtr, _ o: JustObjPtr) {
    let a = player(o); a.localTime = a.current(h); a.rate = -a.rate
    if a.state == "running" { a.state = "paused" }
    a.play(h)
}
nonisolated func justImpl_Animation_get_onfinish(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, player(o), "finish") }
nonisolated func justImpl_Animation_set_onfinish(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, player(o), "finish", v) }
nonisolated func justImpl_Animation_get_oncancel(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, player(o), "cancel") }
nonisolated func justImpl_Animation_set_oncancel(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, player(o), "cancel", v) }
