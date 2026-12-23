# Just for Android: keep rules for apps minified with R8 / ProGuard. An Android library (AAR) that ships Just lists
# this file as its consumerProguardFiles; an app that adds the Kotlin sources itself copies it into its own rules.
# libJustAndroid.so finds these by name (Sources/JustJNI/JustJNI.c): the native methods, the callback interfaces and
# the methods it calls on them, and the exception classes it throws.

-keepclasseswithmembernames,includedescriptorclasses class dev.just.** {
    native <methods>;
}
-keep interface dev.just.JustFunction { java.lang.String call(java.lang.String[]); }
-keep interface dev.just.JustConsole { void message(int, java.lang.String); }
-keep interface dev.just.sdk.JsonCallback { java.lang.String invoke(java.lang.String); }
-keep class dev.just.JustException { <init>(java.lang.String); }
-keep class dev.just.sdk.WebSDKException { <init>(java.lang.String); }
