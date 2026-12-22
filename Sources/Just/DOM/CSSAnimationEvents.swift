// CSS transitions and CSS keyframes report progress on the element whose style changed.
nonisolated final class JustCSSAnimationEvent: JustEventImpl {
    var name: JustValue = .undefined
    var pseudo: JustValue = .undefined
    var elapsedTime = 0.0

    override func release(_ h: JustHeapPtr) {
        justFree(h, name); name = .undefined
        justFree(h, pseudo); pseudo = .undefined
        super.release(h)
    }
}

nonisolated func justImpl_TransitionEvent_constructor(_ h: JustHeapPtr, _ nt: JustValue, _ type: JustValue,
                                                     _ initDict: JustIDLDict_TransitionEventInit) -> JustValue {
    let e = JustCSSAnimationEvent()
    justEventInit(h, e, type: type, bubbles: initDict.bubbles, cancelable: initDict.cancelable, composed: initDict.composed, trusted: false)
    e.name = justDupped(initDict.propertyName); e.pseudo = justDupped(initDict.pseudoElement); e.elapsedTime = initDict.elapsedTime
    return justImplNewWrapper(h, "TransitionEvent", e, newTarget: nt)
}
nonisolated func justImpl_AnimationEvent_constructor(_ h: JustHeapPtr, _ nt: JustValue, _ type: JustValue,
                                                    _ initDict: JustIDLDict_AnimationEventInit) -> JustValue {
    let e = JustCSSAnimationEvent()
    justEventInit(h, e, type: type, bubbles: initDict.bubbles, cancelable: initDict.cancelable, composed: initDict.composed, trusted: false)
    e.name = justDupped(initDict.animationName); e.pseudo = justDupped(initDict.pseudoElement); e.elapsedTime = initDict.elapsedTime
    return justImplNewWrapper(h, "AnimationEvent", e, newTarget: nt)
}
nonisolated func justImpl_TransitionEvent_get_propertyName(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justDupped(justImplOf(o, JustCSSAnimationEvent.self).name)
}
nonisolated func justImpl_TransitionEvent_get_elapsedTime(_ h: JustHeapPtr, _ o: JustObjPtr) -> Double {
    justImplOf(o, JustCSSAnimationEvent.self).elapsedTime
}
nonisolated func justImpl_TransitionEvent_get_pseudoElement(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justDupped(justImplOf(o, JustCSSAnimationEvent.self).pseudo)
}
nonisolated func justImpl_AnimationEvent_get_animationName(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justDupped(justImplOf(o, JustCSSAnimationEvent.self).name)
}
nonisolated func justImpl_AnimationEvent_get_elapsedTime(_ h: JustHeapPtr, _ o: JustObjPtr) -> Double {
    justImplOf(o, JustCSSAnimationEvent.self).elapsedTime
}
nonisolated func justImpl_AnimationEvent_get_pseudoElement(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justDupped(justImplOf(o, JustCSSAnimationEvent.self).pseudo)
}
