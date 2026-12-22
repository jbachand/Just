// JNI glue: dev.just.JustRuntime's native methods over the JustC ABI (Sources/JustC/JustC.swift).
// Strings cross as Java Strings <-> modified UTF-8 via GetStringUTFChars (JS lone surrogates are replaced by Just's
// UTF-8 conversion). A registered Kotlin function is held as a global ref and released with the runtime.
#ifdef __ANDROID__
#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef char* (*JustCFunction)(void* ud, const char** args, int32_t argc, int32_t* isError);
typedef void (*JustCConsole)(void* ud, int32_t level, const char* text);
extern const char* just_version(void);
extern void* just_runtime_new(int32_t scope);
extern void just_runtime_free(void* rt);
extern int32_t just_eval(void* rt, const char* src, const char* filename, int32_t mode, char** out);
extern int32_t just_run_loop(void* rt);
extern int32_t just_register_function(void* rt, const char* name, JustCFunction fn, void* ud);
extern int32_t just_set_console(void* rt, JustCConsole fn, void* ud);
extern void just_string_free(char* s);
extern int32_t just_compile(const char* src, const char* filename, int32_t strict, char** out, size_t* outLen);
extern int32_t just_eval_bytecode(void* rt, const void* bytes, size_t len, const char* filename, int32_t mode, char** out);
extern const char* just_bytecode_engine_identity(void);
typedef char* (*JustSDKJSONCallback)(void* ud, const char* json);
typedef void (*JustSDKEventCallback)(void* ud, const char* json);
typedef void (*JustSDKReleaseCallback)(void* ud);
extern void* just_sdk_host_new(const char* config);
extern void just_sdk_host_set_visible(void* h, int32_t v);
extern void just_sdk_host_set_online(void* h, int32_t v);
extern void just_sdk_host_free(void* h);
extern void* just_sdk_load(void* h, const char* scripts, const char* page, const char* name, JustSDKEventCallback ev,
                           JustSDKJSONCallback rq, void* ud, JustSDKReleaseCallback release, char** error);
extern char* just_sdk_evaluate(void* s, const char* src, char** error);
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
extern void just_sdk_close(void* s);

static JavaVM* gVM;

// One per runtime: the Java-side objects its callbacks call into.
typedef struct Callback { jobject target; struct Callback* next; } Callback;
typedef struct Handle { void* rt; Callback* callbacks; jobject console; } Handle;

JNIEXPORT jint JNI_OnLoad(JavaVM* vm, void* reserved) { gVM = vm; return JNI_VERSION_1_6; }

// The calling thread's JNIEnv. Just's callback threads (JustSDK's callback queue, page threads) are attached on first
// use as daemon threads and stay attached; they are long-lived.
static JNIEnv* env_now(void) {
    JNIEnv* env = NULL;
    if ((*gVM)->GetEnv(gVM, (void**)&env, JNI_VERSION_1_6) == JNI_EDETACHED) {
        (*gVM)->AttachCurrentThreadAsDaemon(gVM, &env, NULL);
    }
    return env;
}

static jstring new_jstring(JNIEnv* env, const char* s) { return s ? (*env)->NewStringUTF(env, s) : NULL; }

static void throw_js(JNIEnv* env, const char* msg) {
    jclass c = (*env)->FindClass(env, "dev/just/JustException");
    if (c) (*env)->ThrowNew(env, c, msg ? msg : "Error");
}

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
    const char* src = (*env)->GetStringUTFChars(env, source, NULL);
    const char* fn = filename ? (*env)->GetStringUTFChars(env, filename, NULL) : NULL;
    char* out = NULL;
    int32_t rc = just_eval(h->rt, src, fn, mode, &out);
    (*env)->ReleaseStringUTFChars(env, source, src);
    if (fn) (*env)->ReleaseStringUTFChars(env, filename, fn);
    if ((*env)->ExceptionCheck(env)) { just_string_free(out); return NULL; }   // a Kotlin callback threw
    if (rc != 0) { throw_js(env, out); just_string_free(out); return NULL; }
    jstring r = new_jstring(env, out);
    just_string_free(out);
    return r;
}

JNIEXPORT jint JNICALL Java_dev_just_JustRuntime_nativeRunLoop(JNIEnv* env, jclass cls, jlong handle) {
    Handle* h = (Handle*)(intptr_t)handle;
    return just_run_loop(h->rt);
}

// JS -> Kotlin: JustFunction.call(Array<String?>): String?
static char* call_kotlin(void* ud, const char** args, int32_t argc, int32_t* isError) {
    JNIEnv* env = env_now();
    jobject target = (jobject)ud;
    jclass strCls = (*env)->FindClass(env, "java/lang/String");
    jobjectArray arr = (*env)->NewObjectArray(env, argc, strCls, NULL);
    for (int32_t i = 0; i < argc; i++) {
        if (args[i]) { jstring s = (*env)->NewStringUTF(env, args[i]); (*env)->SetObjectArrayElement(env, arr, i, s); (*env)->DeleteLocalRef(env, s); }
    }
    jclass fc = (*env)->GetObjectClass(env, target);
    jmethodID m = (*env)->GetMethodID(env, fc, "call", "([Ljava/lang/String;)Ljava/lang/String;");
    jstring r = (jstring)(*env)->CallObjectMethod(env, target, m, arr);
    (*env)->DeleteLocalRef(env, arr); (*env)->DeleteLocalRef(env, fc); (*env)->DeleteLocalRef(env, strCls);
    if ((*env)->ExceptionCheck(env)) {
        // The Kotlin exception becomes a JS Error with its message; it is not left pending on the Java side.
        jthrowable t = (*env)->ExceptionOccurred(env);
        (*env)->ExceptionClear(env);
        jclass tc = (*env)->GetObjectClass(env, t);
        jmethodID ts = (*env)->GetMethodID(env, tc, "toString", "()Ljava/lang/String;");
        jstring msg = (jstring)(*env)->CallObjectMethod(env, t, ts);
        const char* c = msg ? (*env)->GetStringUTFChars(env, msg, NULL) : "Kotlin exception";
        char* copy = strdup(c);
        if (msg) (*env)->ReleaseStringUTFChars(env, msg, c);
        *isError = 1;
        return copy;
    }
    if (!r) return NULL;
    const char* c = (*env)->GetStringUTFChars(env, r, NULL);
    char* copy = strdup(c);
    (*env)->ReleaseStringUTFChars(env, r, c);
    (*env)->DeleteLocalRef(env, r);
    return copy;
}

JNIEXPORT void JNICALL Java_dev_just_JustRuntime_nativeRegister(JNIEnv* env, jclass cls, jlong handle, jstring name, jobject fn) {
    Handle* h = (Handle*)(intptr_t)handle;
    Callback* cb = calloc(1, sizeof(Callback));
    cb->target = (*env)->NewGlobalRef(env, fn);
    cb->next = h->callbacks; h->callbacks = cb;
    const char* n = (*env)->GetStringUTFChars(env, name, NULL);
    just_register_function(h->rt, n, call_kotlin, cb->target);
    (*env)->ReleaseStringUTFChars(env, name, n);
}

// console -> JustConsole.message(level: Int, text: String)
static void console_kotlin(void* ud, int32_t level, const char* text) {
    JNIEnv* env = env_now();
    jobject target = (jobject)ud;
    jclass c = (*env)->GetObjectClass(env, target);
    jmethodID m = (*env)->GetMethodID(env, c, "message", "(ILjava/lang/String;)V");
    jstring s = (*env)->NewStringUTF(env, text);
    (*env)->CallVoidMethod(env, target, m, level, s);
    (*env)->DeleteLocalRef(env, s); (*env)->DeleteLocalRef(env, c);
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
}

JNIEXPORT void JNICALL Java_dev_just_JustRuntime_nativeSetConsole(JNIEnv* env, jclass cls, jlong handle, jobject fn) {
    Handle* h = (Handle*)(intptr_t)handle;
    if (h->console) { (*env)->DeleteGlobalRef(env, h->console); h->console = NULL; }
    if (!fn) { just_set_console(h->rt, NULL, NULL); return; }
    h->console = (*env)->NewGlobalRef(env, fn);
    just_set_console(h->rt, console_kotlin, h->console);
}

// ---- AOT bytecode ----

static const char* utf(JNIEnv* env, jstring s) { return s ? (*env)->GetStringUTFChars(env, s, NULL) : NULL; }
static void unutf(JNIEnv* env, jstring s, const char* c) { if (s && c) (*env)->ReleaseStringUTFChars(env, s, c); }

JNIEXPORT jbyteArray JNICALL Java_dev_just_JustBytecode_nativeCompile(JNIEnv* env, jclass cls, jstring source, jstring filename, jboolean strict) {
    const char* src = utf(env, source); const char* fn = utf(env, filename);
    char* out = NULL; size_t len = 0;
    int32_t rc = just_compile(src, fn, strict ? 1 : 0, &out, &len);
    unutf(env, source, src); unutf(env, filename, fn);
    if (rc != 0) { throw_js(env, out); just_string_free(out); return NULL; }
    jbyteArray a = (*env)->NewByteArray(env, (jsize)len);
    (*env)->SetByteArrayRegion(env, a, 0, (jsize)len, (const jbyte*)out);
    just_string_free(out);
    return a;
}

JNIEXPORT jstring JNICALL Java_dev_just_JustBytecode_nativeEngineIdentity(JNIEnv* env, jclass cls) {
    return new_jstring(env, just_bytecode_engine_identity());
}

JNIEXPORT jstring JNICALL Java_dev_just_JustRuntime_nativeEvalBytecode(JNIEnv* env, jclass cls, jlong handle, jbyteArray bytes,
                                                                       jstring filename, jint mode) {
    Handle* h = (Handle*)(intptr_t)handle;
    jsize n = (*env)->GetArrayLength(env, bytes);
    jbyte* b = (*env)->GetByteArrayElements(env, bytes, NULL);
    const char* fn = utf(env, filename);
    char* out = NULL;
    int32_t rc = just_eval_bytecode(h->rt, b, (size_t)n, fn, mode, &out);
    (*env)->ReleaseByteArrayElements(env, bytes, b, JNI_ABORT);
    unutf(env, filename, fn);
    if ((*env)->ExceptionCheck(env)) { just_string_free(out); return NULL; }
    if (rc != 0) { throw_js(env, out); just_string_free(out); return NULL; }
    jstring r = new_jstring(env, out);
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
    jobject target = (jobject)ud;
    jclass c = (*env)->GetObjectClass(env, target);
    jmethodID m = (*env)->GetMethodID(env, c, "invoke", "(Ljava/lang/String;)Ljava/lang/String;");
    jstring arg = (*env)->NewStringUTF(env, json ? json : "null");
    jstring r = (jstring)(*env)->CallObjectMethod(env, target, m, arg);
    (*env)->DeleteLocalRef(env, arg); (*env)->DeleteLocalRef(env, c);
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env); return NULL; }
    if (!r) return NULL;
    const char* s = (*env)->GetStringUTFChars(env, r, NULL);
    char* copy = strdup(s);
    (*env)->ReleaseStringUTFChars(env, r, s); (*env)->DeleteLocalRef(env, r);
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
    const char* c = utf(env, config);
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
    const char* sc = utf(env, scripts); const char* pg = utf(env, page); const char* nm = utf(env, name);
    char* err = NULL;
    void* sdk = just_sdk_load((void*)(intptr_t)host, sc, pg, nm, page_event, onRequest ? page_request : NULL, p, page_release, &err);
    unutf(env, scripts, sc); unutf(env, page, pg); unutf(env, name, nm);
    if (!sdk) {
        jclass ec = (*env)->FindClass(env, "dev/just/sdk/WebSDKException");
        (*env)->ThrowNew(env, ec, err ? err : "load failed");
        just_string_free(err);
        return 0;
    }
    SdkHandle* h = calloc(1, sizeof(SdkHandle));
    h->sdk = sdk;
    return (jlong)(intptr_t)h;
}

static jstring sdk_result(JNIEnv* env, char* r, char* err) {
    if (!r) {
        jclass ec = (*env)->FindClass(env, "dev/just/sdk/WebSDKException");
        (*env)->ThrowNew(env, ec, err ? err : "failed");
        just_string_free(err);
        return NULL;
    }
    jstring s = new_jstring(env, r); just_string_free(r); return s;
}

JNIEXPORT jstring JNICALL Java_dev_just_sdk_WebSDK_nativeEvaluate(JNIEnv* env, jclass cls, jlong sdk, jstring source) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    const char* s = utf(env, source); char* err = NULL;
    char* r = just_sdk_evaluate(h->sdk, s, &err);
    unutf(env, source, s);
    return sdk_result(env, r, err);
}

JNIEXPORT jstring JNICALL Java_dev_just_sdk_WebSDK_nativeCall(JNIEnv* env, jclass cls, jlong sdk, jstring path, jstring args) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    const char* p = utf(env, path); const char* a = utf(env, args); char* err = NULL;
    char* r = just_sdk_call(h->sdk, p, a, &err);
    unutf(env, path, p); unutf(env, args, a);
    return sdk_result(env, r, err);
}

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeExpose(JNIEnv* env, jclass cls, jlong sdk, jstring path, jobject fn) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    jobject g = (*env)->NewGlobalRef(env, fn);
    const char* p = utf(env, path);
    just_sdk_expose(h->sdk, p, call_json, g, release_global);
    unutf(env, path, p);
}

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeAddMessageHandler(JNIEnv* env, jclass cls, jlong sdk, jstring name, jobject fn) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    jobject g = (*env)->NewGlobalRef(env, fn);
    const char* n = utf(env, name);
    just_sdk_add_message_handler(h->sdk, n, call_json_void, g, release_global);
    unutf(env, name, n);
}

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeAddEventListener(JNIEnv* env, jclass cls, jlong sdk, jstring type, jstring target, jobject fn) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    jobject g = (*env)->NewGlobalRef(env, fn);
    const char* t = utf(env, type); const char* tg = utf(env, target);
    just_sdk_add_event_listener(h->sdk, t, tg, call_json_void, g, release_global);
    unutf(env, type, t); unutf(env, target, tg);
}

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeDispatchEvent(JNIEnv* env, jclass cls, jlong sdk, jstring type, jstring target, jstring detail) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    const char* t = utf(env, type); const char* tg = utf(env, target); const char* d = utf(env, detail);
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

JNIEXPORT void JNICALL Java_dev_just_sdk_WebSDK_nativeClose(JNIEnv* env, jclass cls, jlong sdk) {
    SdkHandle* h = (SdkHandle*)(intptr_t)sdk;
    if (!h) return;
    just_sdk_close(h->sdk);   // the callbacks' global refs are released by Just once the page has finished
    free(h);
}
#endif
