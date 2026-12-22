import XCTest
@testable import Just

final class WebAnimationsTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!
    private var document: FakeNode!

    override func setUp() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        runtime = JustRuntime(options: options)
        context = runtime.newContext()
        document = FakeNode.document()
        context.attachDocument(document)
    }
    override func tearDown() {
        context = nil
        runtime.teardown()
        runtime = nil
        document = nil
    }
    private func check(_ script: String, line: UInt = #line) {
        let v = context.eval(source: script, filename: "web-animations.js")
        defer { context.release(v) }
        if v.isException {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "Animation script threw", line: line)
        } else {
            XCTAssertTrue(context.toBool(v), script, line: line)
        }
    }

    func testSeekAndRestoreStyle() {
        check("""
            const node = document.createElement('div');
            document.body.appendChild(node);
            node.style.opacity = '0.25';
            const a = node.animate({opacity:[0,1]}, {duration:100, fill:'both', id:'fade'});
            a.pause(); a.currentTime = 50;
            a.id === 'fade' && a.timeline === document.timeline && a.effect.target === node &&
              a.playState === 'paused' && +node.style.opacity === 0.5 &&
              a.effect.getComputedTiming().progress === 0.5 && a.effect.getKeyframes()[1].computedOffset === 1 &&
              document.getAnimations()[0] === a && document.body.getAnimations().length === 0 &&
              document.body.getAnimations({subtree:true})[0] === a
            """)
        check("""
            let aborted = '';
            const previous = a.finished;
            previous.catch(e => aborted = e.name);
            a.cancel();
            a.playState === 'idle' && +node.style.opacity === 0.25 && a.currentTime === null &&
              a.finished !== previous && node.getAnimations().length === 0
            """)
        context.drainMicrotasks()
        check("aborted === 'AbortError'")
    }

    func testFinishAndReplay() {
        check("""
            const el = document.body, events = [];
            const effect = new KeyframeEffect(el, [{opacity:0},{opacity:1}],{duration:40,iterations:2,fill:'forwards'});
            const anim = new Animation(effect, document.timeline);
            anim.onfinish = e => events.push(e.target === anim ? 'event' : 'bad');
            anim.ready.then(a => events.push(a === anim ? 'ready' : 'bad'));
            anim.play();
            const first = anim.finished;
            first.then(a => events.push(a === anim ? 'finished' : 'bad'));
            anim.finish();
            anim.playState === 'finished' && anim.currentTime === 80 && +el.style.opacity === 1 &&
              effect.getComputedTiming().endTime === 80
            """)
        context.drainMicrotasks()
        check("['event','ready','finished'].every(e => events.includes(e)) && anim.finished === first")
        check("anim.play(); anim.finished !== first && anim.playState === 'running'")
    }

    func testFrameDriverAndAlternateDirection() {
        check("""
            const el=document.body, instant=el.animate([{opacity:0},{opacity:1}],{duration:0,fill:'forwards'});
            let done=false;
            instant.finished.then(a => done=a===instant);
            instant.playState==='running'
            """)
        context.runAnimationFrame(timestamp: 10)
        context.drainMicrotasks()
        check("done && instant.playState==='finished' && +el.style.opacity===1")
        check("""
            const alternate = el.animate([{opacity:0},{opacity:1}],{duration:100,iterations:2,direction:'alternate'});
            alternate.pause(); alternate.currentTime = 125;
            let threw = false;
            try { alternate.effect.setKeyframes([{offset:1},{offset:0}]); } catch(e){ threw=e.name==='TypeError'; }
            +el.style.opacity===0.75 && alternate.effect.getComputedTiming().progress===0.75 && threw
            """)
    }

    func testRendererCSSStyleEvents() {
        check("""
            const transition = new TransitionEvent('transitionend', {propertyName:'width', elapsedTime:0.2, pseudoElement:'::before'});
            const animation = new AnimationEvent('animationiteration', {animationName:'fade'});
            const seen = [];
            document.addEventListener('transitionend', e => seen.push(e instanceof TransitionEvent &&
              e.propertyName === 'transform' && e.elapsedTime===0.25 && e.isTrusted && e.target===document.body));
            document.body.onanimationend = e => seen.push(e instanceof AnimationEvent && e.animationName==='fade' && e.isTrusted);
            transition instanceof Event && !transition.isTrusted && transition.pseudoElement==='::before' &&
              transition.propertyName==='width' && transition.elapsedTime===0.2 && animation.elapsedTime===0
            """)
        let body = document.kids[0].kids[1]
        var transition = JustHostEvent(.transition, "transitionend", bubbles: true)
        transition.cssName = "transform"
        transition.elapsedTime = 0.25
        context.dispatchHostEvent(transition, target: body)
        var animation = JustHostEvent(.animation, "animationend", bubbles: true)
        animation.cssName = "fade"
        context.dispatchHostEvent(animation, target: body)
        check("seen.length===2 && seen.every(Boolean)")
    }
}
