// Smoke test + benchmark driver for the Kotlin API on a device / emulator (run with app_process, see build.sh).
//   Main            : API smoke test
//   Main bench F.js : runs the calibrated real-world benchmark file through JustRuntime (print -> stdout)
//   Main calls N    : Kotlin -> JS and JS -> Kotlin call overhead
import dev.just.JustException
import dev.just.JustRuntime

fun main(args: Array<String>) {
    when (args.firstOrNull()) {
        "bench" -> JustRuntime(JustRuntime.Scope.ECMASCRIPT).use { js ->
            js.eval(java.io.File(args[1]).readText(), args[1])
            js.runLoop()
        }
        "calls" -> calls(args.getOrNull(1)?.toInt() ?: 100_000)
        "aot" -> aot(args[1])
        "compile" -> compileOnDevice(args[1], args[2])
        "sdk" -> sdk(args[1])
        "thread" -> { // a script on a small-stack worker thread (deep recursion must throw, not crash)
            val t = Thread(null, {
                JustRuntime(JustRuntime.Scope.WINDOW).use { js ->
                    js.setConsole { _, text -> println(text) }
                    js.eval(java.io.File(args[1]).readText(), args[1])
                }
            }, "small-stack", 512L * 1024)
            t.start(); t.join(); println("thread ok")
        }
        else -> smoke()
    }
}

fun smoke() {
    println("Just ${JustRuntime.version} via Kotlin, thread ${Thread.currentThread().name}")
    JustRuntime().use { js ->
        js.setConsole { level, text -> println("console[$level] $text") }
        js.register("kotlinAdd") { a -> (a[0]!!.toDouble() + a[1]!!.toDouble()).toString() }
        js.register("kotlinFail") { _ -> throw IllegalStateException("from Kotlin") }
        println("eval: " + js.eval("kotlinAdd(2, 3) * 10"))
        println("json: " + js.evalJson("({engine: 'Just', list: [1, 2, 3].map(x => x * x), nested: {ok: true}})"))
        println("undefined -> " + js.eval("void 0"))
        js.eval("console.log('hello from console', [1, 2]); setTimeout(() => console.warn('timer fired'), 5); Promise.resolve(7).then(v => console.info('promise', v))")
        println("loop turns: " + js.runLoop())
        try { js.eval("throw new TypeError('bad input')") } catch (e: JustException) { println("caught: ${e.message}") }
        println("kotlin error in JS: " + js.eval("try { kotlinFail() } catch (e) { String(e) }"))
        try { js.eval("syntax error here") } catch (e: JustException) { println("syntax: ${e.message}") }
        println("unicode: " + js.eval("'héllo ✓ 😀'.toUpperCase()"))
        val other = Thread { try { js.eval("1") } catch (e: IllegalStateException) { println("other thread: ${e.message}") } }
        other.start(); other.join()
    }
    println("smoke ok")
}

fun calls(n: Int) {
    JustRuntime(JustRuntime.Scope.ECMASCRIPT).use { js ->
        js.register("k") { a -> a[0] }
        js.eval("function f(x) { return x + 1 }")
        var t = System.nanoTime()
        for (i in 0 until n) js.eval("f($i)")
        val evalUs = (System.nanoTime() - t) / 1000.0 / n
        t = System.nanoTime()
        js.eval("for (var i = 0; i < $n; i++) k('x')")
        val cbUs = (System.nanoTime() - t) / 1000.0 / n
        println("kotlin->js eval(\"f(i)\"): %.2f us/call   js->kotlin k('x'): %.2f us/call".format(evalUs, cbUs))
    }
}

// ---- AOT and JustSDK checks (docs/ANDROID.md) ----

/** Main aot FILE.justbc : runs a precompiled script in a window-scope runtime, console to stdout. */
fun aot(path: String) {
    println("engine build ${dev.just.JustBytecode.engineIdentity}")
    JustRuntime(JustRuntime.Scope.WINDOW).use { js ->
        js.setConsole { _, text -> println(text) }
        val t = System.nanoTime()
        js.evalBytecode(java.io.File(path).readBytes(), path)
        js.runLoop()
        System.err.println("ran in %.1f ms".format((System.nanoTime() - t) / 1e6))
    }
}

/** Main compile SRC OUT : compiles on the device (to check the file matches one compiled on a Mac). */
fun compileOnDevice(src: String, out: String) {
    val bytes = dev.just.JustBytecode.compile(java.io.File(src).readText(), java.io.File(src).name)
    java.io.File(out).writeBytes(bytes)
    println("compiled ${bytes.size} bytes")
}

/** A pagehide listener holding a 1 MB token; the weak reference clears once Just has released the callback. */
fun listenWithToken(page: dev.just.sdk.WebSDK): java.lang.ref.WeakReference<ByteArray> {
    val token = ByteArray(1 shl 20)
    page.addEventListener("pagehide") { _ -> println("dom pagehide after close (${token.size})") }
    return java.lang.ref.WeakReference(token)
}

/** Main sdk DIR : JustSDK end to end with scripts compiled ahead of time on the Mac (lodash.justbc, posthog.justbc). */
fun sdk(dir: String) {
    val host = dev.just.sdk.WebSDKHost(dev.just.sdk.WebSDKHost.Configuration(appName = "JustDemo", appVersion = "1.0"))
    val sent = java.util.concurrent.CopyOnWriteArrayList<String>()
    val page = host.load(
        listOf(dev.just.sdk.WebSDKScript.precompiled("$dir/lodash-sdk.justbc", "$dir/lodash-sdk.js"),
               dev.just.sdk.WebSDKScript.precompiled("$dir/posthog-sdk.justbc", "$dir/posthog-sdk.js")),
        page = "https://shop.example.com/checkout",
        onRequest = { r ->
            if (r.url.contains("ph.invalid")) { sent.add("${r.method} ${r.url.substringBefore('?')} ${r.kind} body=${r.json.opt("body").toString().length}ch"); dev.just.sdk.WebSDKDecision.respond(200, "{}") }
            else dev.just.sdk.WebSDKDecision.block
        },
        onEvent = { e -> if (e.type != "request" && e.type != "response") println("event ${e.type}: ${e.json.toString().take(160)}") })
    check(page.loadErrors.isEmpty()) { "load errors: " + page.loadErrors.map { it.json } }
    println("load errors none")
    println("ua " + page.evaluate("navigator.userAgent"))
    println("lodash " + page.evaluate("_.VERSION + ' ' + JSON.stringify(_.chunk([1,2,3,4,5], 2))"))
    page.expose("app.device.token") { args -> "tok-" + args.optString(0) }
    println("exposed " + page.evaluate("app.device.token('abc')"))
    page.addMessageHandler("bridge") { body -> println("message bridge $body") }
    page.evaluate("JustBridge.postMessage('bridge', {cart: 3}); webkit.messageHandlers.bridge.postMessage('ios-style')")
    page.addEventListener("purchase") { detail -> println("dom purchase $detail") }
    page.evaluate("window.dispatchEvent(new CustomEvent('purchase', {detail: {total: 42}}))")
    println("posthog " + page.evaluate("""
        posthog.init('phc_demo', {api_host: 'https://ph.invalid', autocapture: false, capture_pageview: false,
          disable_session_recording: true, advanced_disable_flags: true, persistence: 'localStorage', request_batching: false});
        posthog.identify('user-42'); posthog.capture('checkout', {total: 42});
        posthog.get_distinct_id()"""))
    println("call " + page.call("posthog.get_property", "\$user_id"))
    page.evaluate("document.cookie = 'seen=1; path=/'; localStorage.setItem('k', 'v')")
    println("cookies " + page.cookies())
    page.setVisible(false)
    Thread.sleep(1500)
    println("requests " + sent.size + ": " + sent.take(4).joinToString(" | "))
    // A closing page still calls back (pagehide, final beacons); the callbacks are released only after that.
    val weak = listenWithToken(page)
    page.close(); host.close()
    var released = false
    for (i in 1..30) { System.gc(); Thread.sleep(500); if (weak.get() == null) { released = true; break } }
    println("callbacks released $released")
    println("sdk ok")
}
