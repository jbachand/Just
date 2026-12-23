// JNI glue: dev.just.JustRuntime's native methods over the JustC ABI (Sources/JustC/JustC.swift).
// Strings cross as standard UTF-8 with lengths (the `_n` calls): this file converts Java's UTF-16 itself, so U+0000
// and characters outside the BMP (emoji) arrive whole; JNI's own "modified UTF-8" would cut at NUL and mangle them.
// Lone surrogates become U+FFFD both ways. The Kotlin classes, interfaces and methods called from here are found once
// in JNI_OnLoad; android/consumer-rules.pro keeps their names when an app is minified with R8.
// A registered Kotlin function is held as a global ref and released with the runtime.
#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef char* (*JustCFunctionN)(void* ud, const char** args, const size_t* lens, int32_t argc, size_t* outLen, int32_t* isError);
typedef void (*JustCConsoleN)(void* ud, int32_t level, const char* text, size_t len);
extern const char* just_version(void);
extern void* just_runtime_new(int32_t scope);
extern void just_runtime_free(void* rt);
extern int32_t just_eval_n(void* rt, const char* src, long srcLen, const char* filename, int32_t mode, char** out, size_t* outLen);
extern int32_t just_run_loop(void* rt);
extern int32_t just_register_function_n(void* rt, const char* name, JustCFunctionN fn, void* ud);
extern int32_t just_set_console_n(void* rt, JustCConsoleN fn, void* ud);
extern void just_string_free(char* s);
extern int32_t just_compile_n(const char* src, long srcLen, const char* filename, int32_t strict, char** out, size_t* outLen);
extern int32_t just_eval_bytecode_n(void* rt, const void* bytes, size_t len, const char* filename, int32_t mode, char** out, size_t* outLen);
extern const char* just_bytecode_isa(void);
typedef char* (*JustSDKJSONCallback)(void* ud, const char* json);
typedef void (*JustSDKEventCallback)(void* ud, const char* json);
typedef void (*JustSDKReleaseCallback)(void* ud);
extern void* just_sdk_host_new(const char* config);
extern void just_sdk_host_set_visible(void* h, int32_t v);
extern void just_sdk_host_set_online(void* h, int32_t v);
extern void just_sdk_host_free(void* h);
extern void* just_sdk_load(void* h, const char* scripts, const char* page, const char* name, JustSDKEventCallback ev,
                           JustSDKJSONCallback rq, void* ud, JustSDKReleaseCallback release, char** error);
extern char* just_sdk_evaluate_n(void* s, const char* src, long srcLen, char** error);
extern char* just_sdk_call(void* s, const char* path, const char* args, char** error);
extern void just_sdk_expose(void* s, const char* path, JustSDKJSONCallback fn, void* ud, JustSDKReleaseCallback release);
extern void just_sdk_add_message_handler(void* s, const char* name, JustSDKEventCallback fn, void* ud, JustSDKReleaseCallback release);
extern void just_sdk_add_event_listener(void* s, const char* type, const char* target, JustSDKEventCallback fn, void* ud,
                                        JustSDKReleaseCallback release);
extern void just_sdk_dispatch_event(void* s, const char* type, const char* target, const char* detail);
extern void just_sdk_set_visible(void* s, int32_t v);
extern void just_sdk_set_online(void* s, int32_t v);
extern char* just_sdk_cookies(void* s);
extern char* just_sdk_load_errors(void* s);
extern void just_sdk_end(void* s);
extern void just_sdk_close(void* s);

static JavaVM* gVM;

// One per runtime: the Java-side objects its callbacks call into.
typedef struct Callback { jobject target; struct Callback* next; } Callback;
typedef struct Handle { void* rt; Callback* callbacks; jobject console; } Handle;

// Found once, on the thread that loads the library (its class loader sees the app's classes; threads Just attaches later
// see only the system ones). Interface method IDs work on every implementation, lambdas included.
static jclass gString, gJustException, gSdkException;
static jmethodID gFunctionCall, gConsoleMessage, gJsonInvoke, gToString;

static jclass global_class(JNIEnv* env, const char* name) {
    jclass c = (*env)->FindClass(env, name);
    if (!c) { (*env)->ExceptionClear(env); return NULL; }     // a class the app's minifier removed: its API is unused
    jclass g = (*env)->NewGlobalRef(env, c);
    (*env)->DeleteLocalRef(env, c);
    return g;
}
static jmethodID method(JNIEnv* env, const char* cls, const char* name, const char* sig) {
    jclass c = (*env)->FindClass(env, cls);
    if (!c) { (*env)->ExceptionClear(env); return NULL; }
    jmethodID m = (*env)->GetMethodID(env, c, name, sig);
    if (!m) (*env)->ExceptionClear(env);
    (*env)->DeleteLocalRef(env, c);
    return m;
}

JNIEXPORT jint JNI_OnLoad(JavaVM* vm, void* reserved) {
    gVM = vm;
    JNIEnv* env = NULL;
    if ((*vm)->GetEnv(vm, (void**)&env, JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    gString = global_class(env, "java/lang/String");
    gJustException = global_class(env, "dev/just/JustException");
    gSdkException = global_class(env, "dev/just/sdk/WebSDKException");
    gFunctionCall = method(env, "dev/just/JustFunction", "call", "([Ljava/lang/String;)Ljava/lang/String;");
    gConsoleMessage = method(env, "dev/just/JustConsole", "message", "(ILjava/lang/String;)V");
    gJsonInvoke = method(env, "dev/just/sdk/JsonCallback", "invoke", "(Ljava/lang/String;)Ljava/lang/String;");
    gToString = method(env, "java/lang/Object", "toString", "()Ljava/lang/String;");
    return JNI_VERSION_1_6;
}

// The calling thread's JNIEnv. Just's callback threads (JustSDK's callback queue, page threads) are attached on first
// use as daemon threads and stay attached; they are long-lived.
static JNIEnv* env_now(void) {
    JNIEnv* env = NULL;
    if ((*gVM)->GetEnv(gVM, (void**)&env, JNI_VERSION_1_6) == JNI_EDETACHED) {
        (*gVM)->AttachCurrentThreadAsDaemon(gVM, &env, NULL);
    }
    return env;
}

// ---- Strings: Java UTF-16 <-> standard UTF-8 with lengths ----

// malloc'ed UTF-8 of `s`, NUL-terminated, byte count in *len (NULL for a null string). Lone surrogates -> U+FFFD.
static char* utf8_of(JNIEnv* env, jstring s, size_t* len) {
    if (len) *len = 0;
    if (!s) return NULL;
    jsize n = (*env)->GetStringLength(env, s);
    const jchar* u = (*env)->GetStringCritical(env, s, NULL);
    char* out = malloc((size_t)n * 3 + 1);
    size_t o = 0;
    for (jsize i = 0; i < n; i++) {
        uint32_t c = u[i];
        if (c >= 0xD800 && c <= 0xDBFF && i + 1 < n && u[i + 1] >= 0xDC00 && u[i + 1] <= 0xDFFF) {
            c = 0x10000 + ((c - 0xD800) << 10) + (u[++i] - 0xDC00);
        } else if (c >= 0xD800 && c <= 0xDFFF) {
            c = 0xFFFD;
        }
        if (c < 0x80) out[o++] = (char)c;
        else if (c < 0x800) { out[o++] = (char)(0xC0 | (c >> 6)); out[o++] = (char)(0x80 | (c & 0x3F)); }
        else if (c < 0x10000) { out[o++] = (char)(0xE0 | (c >> 12)); out[o++] = (char)(0x80 | ((c >> 6) & 0x3F)); out[o++] = (char)(0x80 | (c & 0x3F)); }
        else { out[o++] = (char)(0xF0 | (c >> 18)); out[o++] = (char)(0x80 | ((c >> 12) & 0x3F)); out[o++] = (char)(0x80 | ((c >> 6) & 0x3F)); out[o++] = (char)(0x80 | (c & 0x3F)); }
    }
    (*env)->ReleaseStringCritical(env, s, u);
    out[o] = 0;
    if (len) *len = o;
    return out;
}

// A Java String from `len` bytes of UTF-8 (NULs included). Malformed sequences -> U+FFFD.
static jstring jstring_of(JNIEnv* env, const char* p, size_t len) {
    if (!p) return NULL;
    const unsigned char* s = (const unsigned char*)p;
    jchar* u = malloc((len + 1) * sizeof(jchar));
    size_t n = 0, i = 0;
    while (i < len) {
        uint32_t c = s[i], need = 0, min = 0;
        if (c < 0x80) { u[n++] = (jchar)c; i++; continue; }
        else if (c >= 0xC2 && c <= 0xDF) { need = 1; c &= 0x1F; min = 0x80; }
        else if (c >= 0xE0 && c <= 0xEF) { need = 2; c &= 0x0F; min = 0x800; }
        else if (c >= 0xF0 && c <= 0xF4) { need = 3; c &= 0x07; min = 0x10000; }
        else { u[n++] = 0xFFFD; i++; continue; }
        size_t j = 1;
        for (; j <= need; j++) {
            if (i + j >= len || (s[i + j] & 0xC0) != 0x80) break;
            c = (c << 6) | (s[i + j] & 0x3F);
        }
        if (j <= need || c < min || c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF)) { u[n++] = 0xFFFD; i += j; continue; }
        i += j;
        if (c >= 0x10000) { c -= 0x10000; u[n++] = (jchar)(0xD800 + (c >> 10)); u[n++] = (jchar)(0xDC00 + (c & 0x3FF)); }
        else u[n++] = (jchar)c;
    }
    jstring r = (*env)->NewString(env, u, (jsize)n);
    free(u);
    return r;
}
static jstring new_jstring(JNIEnv* env, const char* s) { return s ? jstring_of(env, s, strlen(s)) : NULL; }

// Not ThrowNew: it reads modified UTF-8, which an emoji in a script's error message is not.
static void throw_class_n(JNIEnv* env, jclass c, const char* msg, size_t len) {
    jclass cls = c ? c : (*env)->FindClass(env, "java/lang/RuntimeException");
    jmethodID init = (*env)->GetMethodID(env, cls, "<init>", "(Ljava/lang/String;)V");
    jstring m = msg ? jstring_of(env, msg, len) : new_jstring(env, "Error");
    jthrowable t = (jthrowable)(*env)->NewObject(env, cls, init, m);
    (*env)->DeleteLocalRef(env, m);
    if (t) (*env)->Throw(env, t);
}
static void throw_class(JNIEnv* env, jclass c, const char* msg) { throw_class_n(env, c, msg, msg ? strlen(msg) : 0); }
// A script's error text with its byte count (it may hold U+0000).
static void throw_js(JNIEnv* env, const char* msg, size_t len) { throw_class_n(env, gJustException, msg, len); }

JNIEXPORT jstring JNICALL Java_dev_just_JustRuntime_nativeVersion(JNIEnv* env, jclass cls) {
    return new_jstring(env, just_version());
}

JNIEXPORT jlong JNICALL Java_dev_just_JustRuntime_nativeCreate(JNIEnv* env, jclass cls, jint scope) {
    Handle* h = calloc(1, sizeof(Handle));
    h->rt = just_runtime_new(scope);
    return (jlong)(intptr_t)h;
}

JNIEXPORT void JNICALL Java_dev_just_JustRuntime_nativeDestroy(JNIEnv* env, jclass cls, jlong handle) {
    Handle* h = (Handle*)(intptr_t)handle;
    if (!h) return;
    just_runtime_free(h->rt);
    for (Callback* c = h->callbacks; c;) { Callback* n = c->next; (*env)->DeleteGlobalRef(env, c->target); free(c); c = n; }
    if (h->console) (*env)->DeleteGlobalRef(env, h->console);
    free(h);
}

JNIEXPORT jstring JNICALL Java_dev_just_JustRuntime_nativeEval(JNIEnv* env, jclass cls, jlong handle, jstring source,
                                                               jstring filename, jint mode) {
    Handle* h = (Handle*)(intptr_t)handle;
    size_t srcLen = 0, outLen = 0;
    char* src = utf8_of(env, source, &srcLen);
    char* fn = utf8_of(env, filename, NULL);
    char* out = NULL;
    int32_t rc = just_eval_n(h->rt, src, (long)srcLen, fn, mode, &out, &outLen);
    free(src); free(fn);
    if ((*env)->ExceptionCheck(env)) { just_string_free(out); return NULL; }   // a Kotlin callback threw
    if (rc != 0) { throw_js(env, out, outLen); just_string_free(out); return NULL; }
    jstring r = jstring_of(env, out, outLen);
    just_string_free(out);
    return r;
}

JNIEXPORT jint JNICALL Java_dev_just_JustRuntime_nativeRunLoop(JNIEnv* env, jclass cls, jlong handle) {
    Handle* h = (Handle*)(intptr_t)handle;
    return just_run_loop(h->rt);
}

// JS -> Kotlin: JustFunction.call(Array<String?>): String?
static char* call_kotlin(void* ud, const char** args, const size_t* lens, int32_t argc, size_t* outLen, int32_t* isError) {
    JNIEnv* env = env_now();
    jobject target = (jobject)ud;
    jobjectArray arr = (*env)->NewObjectArray(env, argc, gString, NULL);
    for (int32_t i = 0; i < argc; i++) {
        if (args[i]) { jstring s = jstring_of(env, args[i], lens[i]); (*env)->SetObjectArrayElement(env, arr, i, s); (*env)->DeleteLocalRef(env, s); }
    }
    jstring r = (jstring)(*env)->CallObjectMethod(env, target, gFunctionCall, arr);
    (*env)->DeleteLocalRef(env, arr);
    if ((*env)->ExceptionCheck(env)) {
        // The Kotlin exception becomes a JS Error with its message; it is not left pending on the Java side.
        jthrowable t = (*env)->ExceptionOccurred(env);
        (*env)->ExceptionClear(env);
        jstring msg = (jstring)(*env)->CallObjectMethod(env, t, gToString);
        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); msg = NULL; }
        char* copy = msg ? utf8_of(env, msg, outLen) : strdup("Kotlin exception");
        if (!msg) *outLen = strlen(copy);
        *isError = 1;
        return copy;
    }
    if (!r) return NULL;
    char* copy = utf8_of(env, r, outLen);
    (*env)->DeleteLocalRef(env, r);
    return copy;
}

JNIEXPORT void JNICALL Java_dev_just_JustRuntime_nativeRegister(JNIEnv* env, jclass cls, jlong handle, jstring name, jobject fn) {
    Handle* h = (Handle*)(intptr_t)handle;
    Callback* cb = calloc(1, sizeof(Callback));
    cb->target = (*env)->NewGlobalRef(env, fn);
    cb->next = h->callbacks; h->callbacks = cb;
    char* n = utf8_of(env, name, NULL);
    just_register_function_n(h->rt, n, call_kotlin, cb->target);
    free(n);
}

// console -> JustConsole.message(level: Int, text: String)
static void console_kotlin(void* ud, int32_t level, const char* text, size_t len) {
    JNIEnv* env = env_now();
    jstring s = jstring_of(env, text, len);
    (*env)->CallVoidMethod(env, (jobject)ud, gConsoleMessage, level, s);
    (*env)->DeleteLocalRef(env, s);
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
}

JNIEXPORT void JNICALL Java_dev_just_JustRuntime_nativeSetConsole(JNIEnv* env, jclass cls, jlong handle, jobject fn) {
    Handle* h = (Handle*)(intptr_t)handle;
    if (h->console) { (*env)->DeleteGlobalRef(env, h->console); h->console = NULL; }
    if (!fn) { just_set_console_n(h->rt, NULL, NULL); return; }
    h->console = (*env)->NewGlobalRef(env, fn);
    just_set_console_n(h->rt, console_kotlin, h->console);
}

// ---- AOT bytecode ----

// Short strings (names, paths, JSON) that are passed NUL-terminated: JSON from org.json and Just escapes U+0000.
static char* utf(JNIEnv* env, jstring s) { return utf8_of(env, s, NULL); }
static void unutf(JNIEnv* env, jstring s, char* c) { free(c); }

JNIEXPORT jbyteArray JNICALL Java_dev_just_JustBytecode_nativeCompile(JNIEnv* env, jclass cls, jstring source, jstring filename, jboolean strict) {
    size_t srcLen = 0;
    char* src = utf8_of(env, source, &srcLen); char* fn = utf(env, filename);
    char* out = NULL; size_t len = 0;
    int32_t rc = just_compile_n(src, (long)srcLen, fn, strict ? 1 : 0, &out, &len);
    free(src); free(fn);
    if (rc != 0) { throw_js(env, out, len); just_string_free(out); return NULL; }
    jbyteArray a = (*env)->NewByteArray(env, (jsize)len);
    (*env)->SetByteArrayRegion(env, a, 0, (jsize)len, (const jbyte*)out);
    just_string_free(out);
    return a;
}

JNIEXPORT jstring JNICALL Java_dev_just_JustBytecode_nativeIsa(JNIEnv* env, jclass cls) {
    return new_jstring(env, just_bytecode_isa());
}

JNIEXPORT jstring JNICALL Java_dev_just_JustRuntime_nativeEvalBytecode(JNIEnv* env, jclass cls, jlong handle, jbyteArray bytes,
                                                                       jstring filename, jint mode) {
    Handle* h = (Handle*)(intptr_t)handle;
    jsize n = (*env)->GetArrayLength(env, bytes);
    jbyte* b = (*env)->GetByteArrayElements(env, bytes, NULL);
    char* fn = utf(env, filename);
    char* out = NULL; size_t outLen = 0;
    int32_t rc = just_eval_bytecode_n(h->rt, b, (size_t)n, fn, mode, &out, &outLen);
    (*env)->ReleaseByteArrayElements(env, bytes, b, JNI_ABORT);
    free(fn);
    if ((*env)->ExceptionCheck(env)) { just_string_free(out); return NULL; }
    if (rc != 0) { throw_js(env, out, outLen); just_string_free(out); return NULL; }
    jstring r = jstring_of(env, out, outLen);
    just_string_free(out);
    return r;
}

// ---- JustSDK ----
// Every Kotlin callback is a dev.just.sdk.JsonCallback { fun invoke(json: String): String? }, held as a global ref.
// Just owns the ref once it is registered and gives it back through the release callback when nothing can call it any
// more: a closing page still delivers pagehide, its last events and its final beacons, after nativeClose returns.

typedef struct SdkHandle { void* sdk; } SdkHandle;
static void release_global(void* ud) { JNIEnv* env = env_now(); if (env && ud) (*env)->DeleteGlobalRef(env, (jobject)ud); }

static char* call_json(void* ud, const char* json) {
    JNIEnv* env = env_now();
    jstring arg = new_jstring(env, json ? json : "null");
    jstring r = (jstring)(*env)->CallObjectMethod(env, (jobject)ud, gJsonInvoke, arg);
    (*env)->DeleteLocalRef(env, arg);
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env); return NULL; }
    if (!r) return NULL;
    char* copy = utf8_of(env, r, NULL);
    (*env)->DeleteLocalRef(env, r);
    return copy;
}
static void call_json_void(void* ud, const char* json) { free(call_json(ud, json)); }

// load(): one Kotlin object with onEvent / onRequest callbacks (dev.just.sdk.PageCallbacks)
typedef struct PageCb { jobject events; jobject requests; } PageCb;
static void page_event(void* ud, const char* json) { PageCb* p = ud; if (p->events) call_json_void(p->events, json); }
static char* page_request(void* ud, const char* json) { PageCb* p = ud; return p->requests ? call_json(p->requests, json) : NULL; }
static void page_release(void* ud) {
    PageCb* p = ud; JNIEnv* env = env_now();
    if (p->events) (*env)->DeleteGlobalRef(env, p->events);
    if (p->requests) (*env)->DeleteGlobalRef(env, p->requests);
    free(p);
}

JNIEXPORT jlong JNICALL Java_dev_just_sdk_WebSDKHost_nativeNew(JNIEnv* env, jclass cls, jstring config) {
    char* c = utf(env, config);
    void* h = just_sdk_host_new(c);
    unutf(env, config, c);
    return (jlong)(intptr_t)h;
}
JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDKHost_nativeSetVisible(JNIEnv* env, jclass cls, jlong h, jboolean v) { just_sdk_host_set_visible((void*)(intptr_t)h, v); }
JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDKHost_nativeSetOnline(JNIEnv* env, jclass cls, jlong h, jboolean v) { just_sdk_host_set_online((void*)(intptr_t)h, v); }
JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDKHost_nativeFree(JNIEnv* env, jclass cls, jlong h) { just_sdk_host_free((void*)(intptr_t)h); }

JNIEXPORT jlong JNICALL Java_dev_just_sdk_WebSDKHost_nativeLoad(JNIEnv* env, jclass cls, jlong host, jstring scripts, jstring page,
                                                                jstring name, jobject onEvent, jobject onRequest) {
    PageCb* p = calloc(1, sizeof(PageCb));   // freed by page_release, which Just calls once the page is gone
    if (onEvent) p->events = (*env)->NewGlobalRef(env, onEvent);
    if (onRequest) p->requests = (*env)->NewGlobalRef(env, onRequest);
    char* sc = utf(env, scripts); char* pg = utf(env, page); char* nm = utf(env, name);
    char* err = NULL;
    void* sdk = just_sdk_load((void*)(intptr_t)host, sc, pg, nm, page_event, onRequest ? page_request : NULL, p, page_release, &err);
    unutf(env, scripts, sc); unutf(env, page, pg); unutf(env, name, nm);
    if (!sdk) {
        throw_class(env, gSdkException, err ? err : "load failed");
        just_string_free(err);
        return 0;
    }
    SdkHandle* h = calloc(1, sizeof(SdkHandle));
    h->sdk = sdk;
    return (jlong)(intptr_t)h;
}

static jstring sdk_result(JNIEnv* env, char* r, char* err) {
    if (!r) {
        throw_class(env, gSdkException, err ? err : "failed");
        just_string_free(err);
        return NULL;
    }
    jstring s = new_jstring(env, r); just_string_free(r); return s;
}

JNIEXPORT jstring JNICALL Java_dev_just_sdk_WebSDK_nativeEvaluate(JNIEnv* env, jclass cls, jlong sdk, jstring source) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    size_t len = 0; char* s = utf8_of(env, source, &len); char* err = NULL;
    char* r = just_sdk_evaluate_n(h->sdk, s, (long)len, &err);
    free(s);
    return sdk_result(env, r, err);
}

JNIEXPORT jstring JNICALL Java_dev_just_sdk_WebSDK_nativeCall(JNIEnv* env, jclass cls, jlong sdk, jstring path, jstring args) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    char* p = utf(env, path); char* a = utf(env, args); char* err = NULL;
    char* r = just_sdk_call(h->sdk, p, a, &err);
    unutf(env, path, p); unutf(env, args, a);
    return sdk_result(env, r, err);
}

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeExpose(JNIEnv* env, jclass cls, jlong sdk, jstring path, jobject fn) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    jobject g = (*env)->NewGlobalRef(env, fn);
    char* p = utf(env, path);
    just_sdk_expose(h->sdk, p, call_json, g, release_global);
    unutf(env, path, p);
}

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeAddMessageHandler(JNIEnv* env, jclass cls, jlong sdk, jstring name, jobject fn) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    jobject g = (*env)->NewGlobalRef(env, fn);
    char* n = utf(env, name);
    just_sdk_add_message_handler(h->sdk, n, call_json_void, g, release_global);
    unutf(env, name, n);
}

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeAddEventListener(JNIEnv* env, jclass cls, jlong sdk, jstring type, jstring target, jobject fn) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    jobject g = (*env)->NewGlobalRef(env, fn);
    char* t = utf(env, type); char* tg = utf(env, target);
    just_sdk_add_event_listener(h->sdk, t, tg, call_json_void, g, release_global);
    unutf(env, type, t); unutf(env, target, tg);
}

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeDispatchEvent(JNIEnv* env, jclass cls, jlong sdk, jstring type, jstring target, jstring detail) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    char* t = utf(env, type); char* tg = utf(env, target); char* d = utf(env, detail);
    just_sdk_dispatch_event(h->sdk, t, tg, d);
    unutf(env, type, t); unutf(env, target, tg); unutf(env, detail, d);
}

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeSetVisible(JNIEnv* env, jclass cls, jlong sdk, jboolean v) { just_sdk_set_visible(((SdkHandle*)(intptr_t)sdk)->sdk, v); }
JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeSetOnline(JNIEnv* env, jclass cls, jlong sdk, jboolean v) { just_sdk_set_online(((SdkHandle*)(intptr_t)sdk)->sdk, v); }

JNIEXPORT jstring JNICALL Java_dev_just_sdk_WebSDK_nativeCookies(JNIEnv* env, jclass cls, jlong sdk) {
    char* r = just_sdk_cookies(((SdkHandle*)(intptr_t)sdk)->sdk);
    jstring s = new_jstring(env, r ? r : ""); just_string_free(r); return s;
}

JNIEXPORT jstring JNICALL Java_dev_just_sdk_WebSDK_nativeLoadErrors(JNIEnv* env, jclass cls, jlong sdk) {
    char* r = just_sdk_load_errors(((SdkHandle*)(intptr_t)sdk)->sdk);
    jstring s = new_jstring(env, r ? r : "[]"); just_string_free(r); return s;
}

// Starts closing the page while another thread may still be inside a call on it; nativeClose frees it afterwards.
JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeEnd(JNIEnv* env, jclass cls, jlong sdk) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    if (h) just_sdk_end(h->sdk);
}

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeClose(JNIEnv* env, jclass cls, jlong sdk) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    if (!h) return;
    just_sdk_close(h->sdk);   // the callbacks' global refs are released by Just once the page has finished
    free(h);
}
#endif
