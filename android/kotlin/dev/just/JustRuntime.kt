package dev.just

/** A JavaScript error thrown by script, with Just's "Name: message" text. */
class JustException(message: String) : RuntimeException(message)

/** A Kotlin function callable from JavaScript. Arguments arrive as strings (null for undefined / null). */
fun interface JustFunction { fun call(args: Array<String?>): String? }

/** Receives console.log / info / warn / error / debug from script. */
fun interface JustConsole { fun message(level: Int, text: String) }

/**
 * One Just engine instance (heap + global object). Like the Swift API, a runtime belongs to the thread that created
 * it: every call must come from that thread. [close] frees it; using it afterwards throws.
 *
 * ```
 * JustRuntime().use { js ->
 *     js.register("add") { a -> ((a[0]!!.toDouble()) + (a[1]!!.toDouble())).toString() }
 *     println(js.eval("add(2, 3) * 10"))         // "50"
 *     println(js.evalJson("({a: [1, 2]})"))      // {"a":[1,2]}
 * }
 * ```
 */
class JustRuntime(scope: Scope = Scope.WORKER) : AutoCloseable {
    /** Which global the runtime gets: ECMAScript only (plus print), a worker's, or a window's (web surface). */
    enum class Scope(val code: Int) { ECMASCRIPT(0), WORKER(1), WINDOW(2) }

    private var handle: Long = nativeCreate(scope.code)
    private val owner: Thread = Thread.currentThread()

    private fun live(): Long {
        check(handle != 0L) { "JustRuntime is closed" }
        check(Thread.currentThread() === owner) { "JustRuntime used on a thread other than the one that created it" }
        return handle
    }

    /** Runs [source] as a classic script; returns String(completion value), or null for undefined. */
    fun eval(source: String, filename: String = "<eval>"): String? = nativeEval(live(), source, filename, 0)

    /** Runs [source]; returns JSON.stringify of the completion value (null when it has no JSON form). */
    fun evalJson(source: String, filename: String = "<eval>"): String? = nativeEval(live(), source, filename, 1)

    /**
     * Runs a `.justbc` file made by [JustBytecode.compile] or `just --compile` (on any platform, by any Just release
     * whose instruction set this build runs: see [JustBytecode.isa]). Returns String(completion value) like [eval]. A
     * file this build cannot run is run from the source stored in it; with the source stripped it throws
     * [JustException] ("Just bytecode: the file needs instruction set ...").
     */
    fun evalBytecode(bytecode: ByteArray, filename: String? = null): String? = nativeEvalBytecode(live(), bytecode, filename, 0)

    /** [evalBytecode] with the completion value as JSON. */
    fun evalBytecodeJson(bytecode: ByteArray, filename: String? = null): String? = nativeEvalBytecode(live(), bytecode, filename, 1)

    /** Runs timers, tasks and promise jobs until none are left; returns the number of turns. */
    fun runLoop(): Int = nativeRunLoop(live())

    /** Defines a global JavaScript function [name] that calls [fn]. A Kotlin exception becomes a JS Error. */
    fun register(name: String, fn: JustFunction) = nativeRegister(live(), name, fn)

    /** Routes console output to [sink] (null: drop it). */
    fun setConsole(sink: JustConsole?) = nativeSetConsole(live(), sink)

    override fun close() {
        if (handle != 0L) { check(Thread.currentThread() === owner) { "close() on the wrong thread" }; nativeDestroy(handle); handle = 0L }
    }

    companion object {
        init { JustLibrary.load() }
        /** The engine version, e.g. "0.4.0". */
        @JvmStatic val version: String get() = nativeVersion()

        @JvmStatic private external fun nativeVersion(): String
        @JvmStatic private external fun nativeCreate(scope: Int): Long
        @JvmStatic private external fun nativeDestroy(handle: Long)
        @JvmStatic private external fun nativeEval(handle: Long, source: String, filename: String?, mode: Int): String?
        @JvmStatic private external fun nativeEvalBytecode(handle: Long, bytes: ByteArray, filename: String?, mode: Int): String?
        @JvmStatic private external fun nativeRunLoop(handle: Long): Int
        @JvmStatic private external fun nativeRegister(handle: Long, name: String, fn: JustFunction)
        @JvmStatic private external fun nativeSetConsole(handle: Long, sink: JustConsole?)
    }
}

/**
 * A native handle that several threads may use while one of them closes it. [use] runs a native call with the handle
 * (throwing "<what> is closed" once [close] was called); the handle is freed by [close] when no call is running, else
 * by the last running call as it returns, so a call never sees freed memory. [close] never waits for running calls:
 * it may be called from inside a callback of one of them. [end] (optional) is called at once in that case, to begin
 * closing while those calls finish.
 */
internal class SharedHandle(handle: Long, private val what: String, private val free: (Long) -> Unit,
                            private val end: ((Long) -> Unit)? = null) {
    private var handle = handle
    private var users = 0
    private var closing = false

    fun <T> use(body: (Long) -> T): T {
        val h = synchronized(this) { check(!closing) { "$what is closed" }; users++; handle }
        try { return body(h) } finally { release() }
    }

    val isClosed: Boolean get() = synchronized(this) { closing }

    fun close() {
        var toFree = 0L; var toEnd = 0L
        synchronized(this) {
            if (closing) return
            closing = true
            if (users == 0) { toFree = handle; handle = 0L } else toEnd = handle
        }
        if (toEnd != 0L) end?.invoke(toEnd)
        if (toFree != 0L) free(toFree)
    }

    private fun release() {
        var toFree = 0L
        synchronized(this) { users--; if (closing && users == 0 && handle != 0L) { toFree = handle; handle = 0L } }
        if (toFree != 0L) free(toFree)
    }
}

/** Loads libJustAndroid.so once (System.loadLibrary, or the absolute path in the system property `just.library`). */
object JustLibrary {
    @Volatile private var loaded = false
    @JvmStatic @Synchronized fun load() {
        if (loaded) return
        val path = System.getProperty("just.library")
        if (path != null) System.load(path) else System.loadLibrary("JustAndroid")
        loaded = true
    }
}

/**
 * Ahead-of-time compilation to `.justbc` files: the same format `just --compile` writes on a Mac and that
 * `JustContext.eval(bytecode:)` / `WebSDKScript.precompiled` load on iOS. A file runs on every build whose instruction
 * set ([isa]) has its major and at least its minor; it is trusted input: bundle files your own build made, never
 * downloaded ones.
 */
object JustBytecode {
    init { JustLibrary.load() }

    /** The instruction set this build runs, "major.minor" (also printed by `just --bc-info`). */
    @JvmStatic val isa: String get() = nativeIsa()

    /** Compiles a classic script to `.justbc` bytes. Throws [JustException] with the SyntaxError. */
    @JvmStatic @JvmOverloads
    fun compile(source: String, filename: String = "<input>", strict: Boolean = false): ByteArray =
        nativeCompile(source, filename, strict)

    @JvmStatic private external fun nativeCompile(source: String, filename: String, strict: Boolean): ByteArray
    @JvmStatic private external fun nativeIsa(): String
}
