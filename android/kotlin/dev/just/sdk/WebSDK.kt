package dev.just.sdk

import dev.just.JustLibrary
import dev.just.SharedHandle
import org.json.JSONArray
import org.json.JSONObject

/*
 * JustSDK for Kotlin: run web SDKs and website scripts headless on Just, the same API as Swift's JustSDK
 * (WebSDKHost / WebSDK / WebSDKScript / events), with values and events as JSON (org.json on Android).
 *
 * Threading: load / evaluate / call / cookies wait for the page, so call them off the main thread (a coroutine on
 * Dispatchers.IO, an executor). Callbacks arrive on Just's background threads; post to the main thread yourself.
 * Every method may be called from any thread, close() included: a close() while another thread is inside evaluate()
 * (or a callback calling close()) begins closing the page at once, and the native object is freed when that call returns.
 */

class WebSDKException(message: String) : RuntimeException(message)

/** Internal: every native callback is one of these (JSON in, JSON or null out). */
fun interface JsonCallback { fun invoke(json: String): String? }

/** One script of a page, in the order it runs (like `<script>` tags in the page's head). */
class WebSDKScript private constructor(internal val json: JSONObject) {
    companion object {
        /** Fetched like `<script src>` (reported as a request; the request handler can answer it). */
        @JvmStatic @JvmOverloads fun url(url: String, attributes: Map<String, String> = emptyMap(), module: Boolean = false) =
            make("url", url, attributes, module)
        /** A script file on the device (a file you bundled and copied out of assets). */
        @JvmStatic @JvmOverloads fun file(path: String, attributes: Map<String, String> = emptyMap(), module: Boolean = false) =
            make("file", path, attributes, module)
        /** Source text. */
        @JvmStatic @JvmOverloads fun text(source: String, attributes: Map<String, String> = emptyMap(), module: Boolean = false) =
            make("text", source, attributes, module)
        /**
         * A `.justbc` file compiled ahead of time (`just --compile site.js`, or [dev.just.JustBytecode.compile]):
         * nothing is parsed on the device. A file of another instruction set runs the source stored in it; for a
         * file with its source stripped, [source] (a .js file) runs instead, and without it the load throws.
         * Classic scripts only.
         */
        @JvmStatic @JvmOverloads fun precompiled(bytecodePath: String, source: String? = null): WebSDKScript {
            val o = JSONObject().put("bytecode", bytecodePath)
            if (source != null) o.put("source", source)
            return WebSDKScript(o)
        }
        private fun make(kind: String, value: String, attributes: Map<String, String>, module: Boolean): WebSDKScript {
            val o = JSONObject().put(kind, value)
            if (attributes.isNotEmpty()) o.put("attributes", JSONObject(attributes))
            if (module) o.put("module", true)
            return WebSDKScript(o)
        }
    }
}

/** One thing a page's script did. [type] is the Swift case name; [json] has its fields (see docs/ANDROID.md). */
class WebSDKEvent(val json: JSONObject) {
    val type: String get() = json.getString("type")
    override fun toString() = json.toString()
}

/** What happens to a request: [proceed], [block], [respond] locally, or [rewrite] it. */
class WebSDKDecision private constructor(internal val json: JSONObject) {
    companion object {
        @JvmStatic val proceed = WebSDKDecision(JSONObject().put("action", "proceed"))
        @JvmStatic val block = WebSDKDecision(JSONObject().put("action", "block"))
        @JvmStatic @JvmOverloads fun respond(status: Int = 200, body: String = "", headers: List<Pair<String, String>> = emptyList()) =
            WebSDKDecision(JSONObject().put("action", "respond").put("status", status).put("body", body).put("headers", headers.toJSON()))
        /** Send it changed: any argument left null keeps the original. */
        @JvmStatic @JvmOverloads fun rewrite(url: String? = null, method: String? = null, body: String? = null,
                                             headers: List<Pair<String, String>>? = null): WebSDKDecision {
            val o = JSONObject().put("action", "rewrite")
            url?.let { o.put("url", it) }; method?.let { o.put("method", it) }; body?.let { o.put("body", it) }
            headers?.let { o.put("headers", it.toJSON()) }
            return WebSDKDecision(o)
        }
        private fun List<Pair<String, String>>.toJSON() = JSONArray(map { JSONArray(listOf(it.first, it.second)) })
    }
}

/** A request about to leave the device: id, kind, url, method, headers [[name, value]...], body (text or {base64}). */
class WebSDKRequest(val json: JSONObject) {
    val url: String get() = json.getString("url")
    val method: String get() = json.getString("method")
    val kind: String get() = json.getString("kind")
    val bodyText: String? get() = json.opt("body") as? String
    override fun toString() = json.toString()
}

/**
 * Hosts headless pages. One [load] = one page with its own JS thread, heap, globals, cookies and storage.
 * Android has no app-lifecycle hook here: call [setVisible] from your Activity / ProcessLifecycleOwner
 * (most analytics SDKs flush when the page turns hidden).
 */
class WebSDKHost @JvmOverloads constructor(config: Configuration = Configuration()) : AutoCloseable {
    /** Same fields as Swift's WebSDKHost.Configuration. storageDirectory = where localStorage / cookies persist. */
    data class Configuration(
        val appName: String? = null, val appVersion: String? = null, val userAgent: String? = null,
        val languages: List<String>? = null, val storageDirectory: String? = null,
        val enforcesCORS: Boolean = false, val memoryLimit: Long = 0,
    ) {
        internal fun toJSON(): String {
            val o = JSONObject()
            appName?.let { o.put("appName", it) }; appVersion?.let { o.put("appVersion", it) }
            userAgent?.let { o.put("userAgent", it) }; languages?.let { o.put("languages", JSONArray(it)) }
            storageDirectory?.let { o.put("storageDirectory", it) }
            o.put("enforcesCORS", enforcesCORS); o.put("memoryLimit", memoryLimit)
            return o.toString()
        }
    }

    private val handle: SharedHandle

    init { JustLibrary.load(); handle = SharedHandle(nativeNew(config.toJSON()), "WebSDKHost", ::nativeFree) }

    /**
     * Opens a page at [page] (the URL the scripts believe they run on: their origin) and runs [scripts] in order.
     * Returns once the last script ran and `load` fired. [onEvent] and [onRequest] are set before the first script.
     */
    @JvmOverloads
    fun load(scripts: List<WebSDKScript>, page: String, name: String? = null,
             onRequest: ((WebSDKRequest) -> WebSDKDecision)? = null, onEvent: ((WebSDKEvent) -> Unit)? = null): WebSDK {
        val ev = onEvent?.let { f -> JsonCallback { j -> f(WebSDKEvent(JSONObject(j))); null } }
        val rq = onRequest?.let { f -> JsonCallback { j -> f(WebSDKRequest(JSONObject(j))).json.toString() } }
        val list = JSONArray(scripts.map { it.json }).toString()
        return WebSDK(handle.use { nativeLoad(it, list, page, name, ev, rq) })
    }

    /** Pages go `hidden` / `visible` (visibilitychange). */
    fun setVisible(visible: Boolean) = handle.use { nativeSetVisible(it, visible) }
    fun setOnline(online: Boolean) = handle.use { nativeSetOnline(it, online) }

    /** Closes every page (once a [load] running on another thread has returned, that page too). */
    override fun close() = handle.close()

    private companion object {
        @JvmStatic external fun nativeNew(config: String): Long
        @JvmStatic external fun nativeLoad(host: Long, scripts: String, page: String, name: String?, onEvent: JsonCallback?, onRequest: JsonCallback?): Long
        @JvmStatic external fun nativeSetVisible(host: Long, visible: Boolean)
        @JvmStatic external fun nativeSetOnline(host: Long, online: Boolean)
        @JvmStatic external fun nativeFree(host: Long)
    }
}

/** One loaded page. Values cross as JSON text. */
class WebSDK internal constructor(handle: Long) : AutoCloseable {
    private val handle = SharedHandle(handle, "WebSDK", ::nativeClose, ::nativeEnd)

    /** Runs [source] in the page; promises are awaited. Returns the result as JSON. Throws [WebSDKException]. */
    fun evaluate(source: String): String = handle.use { nativeEvaluate(it, source) }

    /** Calls the page's function at [path] ("analytics.track") with JSON-encodable arguments. Returns JSON. */
    fun call(path: String, vararg args: Any?): String = handle.use { nativeCall(it, path, JSONArray(args.map { it ?: JSONObject.NULL }).toString()) }

    /** Makes [function] callable from script at [path] ("app.device.token"): gets the arguments, returns a JSON value. */
    fun expose(path: String, function: (JSONArray) -> Any?) =
        handle.use { nativeExpose(it, path, JsonCallback { j -> JSONArray(listOf(function(JSONArray(j)) ?: JSONObject.NULL)).toString().let { it.substring(1, it.length - 1) } }) }

    /** `JustBridge.postMessage(name, body)` and `webkit.messageHandlers[name].postMessage(body)`; body as JSON text. */
    fun addMessageHandler(name: String, handler: (String) -> Unit) = handle.use { nativeAddMessageHandler(it, name, JsonCallback { j -> handler(j); null }) }

    /** A DOM event of the page; [target] is "window", "document", "body" or a CSS selector. Data as JSON text. */
    @JvmOverloads fun addEventListener(type: String, target: String = "window", handler: (String) -> Unit) =
        handle.use { nativeAddEventListener(it, type, target, JsonCallback { j -> handler(j); null }) }

    /** Sends a CustomEvent into the page with [detailJSON] as its detail. */
    @JvmOverloads fun dispatchEvent(type: String, target: String = "window", detailJSON: String = "null") =
        handle.use { nativeDispatchEvent(it, type, target, detailJSON) }

    fun setVisible(visible: Boolean) = handle.use { nativeSetVisible(it, visible) }
    fun setOnline(online: Boolean) = handle.use { nativeSetOnline(it, online) }

    /** The page's document.cookie. */
    fun cookies(): String = handle.use { nativeCookies(it) }

    /** Errors scripts threw while [WebSDKHost.load] ran them (also delivered as "error" events); empty = every script ran. */
    val loadErrors: List<WebSDKEvent>
        get() = JSONArray(handle.use { nativeLoadErrors(it) }).let { a -> List(a.length()) { WebSDKEvent(a.getJSONObject(it)) } }

    /** Ends the page (pagehide, a short wait for final beacons). */
    override fun close() = handle.close()

    private companion object {
        @JvmStatic external fun nativeEvaluate(sdk: Long, source: String): String
        @JvmStatic external fun nativeCall(sdk: Long, path: String, args: String): String
        @JvmStatic external fun nativeExpose(sdk: Long, path: String, fn: JsonCallback)
        @JvmStatic external fun nativeAddMessageHandler(sdk: Long, name: String, fn: JsonCallback)
        @JvmStatic external fun nativeAddEventListener(sdk: Long, type: String, target: String, fn: JsonCallback)
        @JvmStatic external fun nativeDispatchEvent(sdk: Long, type: String, target: String, detail: String)
        @JvmStatic external fun nativeSetVisible(sdk: Long, visible: Boolean)
        @JvmStatic external fun nativeSetOnline(sdk: Long, online: Boolean)
        @JvmStatic external fun nativeCookies(sdk: Long): String
        @JvmStatic external fun nativeLoadErrors(sdk: Long): String
        @JvmStatic external fun nativeEnd(sdk: Long)
        @JvmStatic external fun nativeClose(sdk: Long)
    }
}
