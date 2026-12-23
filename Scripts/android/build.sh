#!/bin/bash
# Build Just for Android (arm64) and the Kotlin API, and push both to a connected device / emulator.
#   Scripts/android/build.sh            build libJustAndroid.so + just CLI + just-android.dex, push to /data/local/tmp/just
#   Scripts/android/build.sh run [args]  run the Kotlin demo (android/demo/Main.kt) on the device
# Needs (see ANDROID.md): a macOS host, the swift.org 6.4.1 toolchain + swift-6.4.1-RELEASE_android Swift SDK, an NDK (ANDROID_NDK_HOME),
# build-tools (d8) + platform android-35, kotlinc (Android Studio's bundled one is used when kotlinc is not on PATH).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TOOLCHAIN=${SWIFT_TOOLCHAIN:-$HOME/Library/Developer/Toolchains/swift-6.4.1-RELEASE.xctoolchain}
SDK=${ANDROID_HOME:-$HOME/Library/Android/sdk}
KOTLINC=${KOTLINC:-$(command -v kotlinc || echo "/Applications/Android Studio.app/Contents/plugins/Kotlin/kotlinc/bin/kotlinc")}
DEV=/data/local/tmp/just
OUT=$ROOT/.build/android
PRODUCTS=$ROOT/.build/out/Products/Release-android-aarch64

if [ "${1:-}" = run ]; then
    shift
    adb shell "cd $DEV && CLASSPATH=$DEV/just-android.dex app_process -Djust.library=$DEV/libJustAndroid.so $DEV MainKt $*"
    exit
fi

export ANDROID_NDK_HOME=${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME to an Android NDK (checked with r30)}
mkdir -p "$OUT"
cd "$ROOT"

# ICU data (ANDROID.md, "Size"): Foundation links ICU with every locale (34 MB). By default the library links a trimmed
# table instead: English, plus the languages in JUST_ICU_LOCALES ("fr,de,ja"); JUST_ICU_LOCALES=all keeps the full one.
LLVM_BIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64/bin"
ICU_DIR="$ROOT/Sources/JustICUData/icu-data"
rm -rf "$ICU_DIR"
if [ "${JUST_ICU_LOCALES:-en}" != all ]; then
    ICU_LIB=$(find "$HOME/Library/org.swift.swiftpm/swift-sdks" "$HOME/.swiftpm/swift-sdks" -path '*swift-6.4.1-RELEASE_android*' \
              -path '*aarch64*' -name lib_FoundationICU.a 2>/dev/null | head -1)
    [ -n "$ICU_LIB" ] || { echo "lib_FoundationICU.a not found in the Android Swift SDK" >&2; exit 1; }
    mkdir -p "$ICU_DIR"
    LLVM_BIN="$LLVM_BIN" python3 "$ROOT/Scripts/android/icu_data.py" extract "$ICU_LIB" "$OUT/icudt76l-full.dat"
    python3 "$ROOT/Scripts/android/icu_data.py" trim "$OUT/icudt76l-full.dat" "$ICU_DIR/icudt76l.dat" --locales "${JUST_ICU_LOCALES:-en}"
    rm -f "$OUT/icudt76l-full.dat"
fi
touch "$ROOT/Sources/JustICUData/JustICUData.c"     # rebuild it when the table changed
for product in JustAndroid just; do
    "$TOOLCHAIN/usr/bin/swift" build --swift-sdk swift-6.4.1-RELEASE_android --triple aarch64-unknown-linux-android28 \
        --static-swift-stdlib -c release --product $product -j 6 -Xlinker -lssl -Xlinker -lcrypto -Xlinker -lz
done
"$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64/bin/llvm-strip" -o "$OUT/libJustAndroid.so" "$PRODUCTS/libJustAndroid.so"
"$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64/bin/llvm-strip" -o "$OUT/just" "$PRODUCTS/just"

bash "$KOTLINC" -nowarn -include-runtime -classpath "$SDK/platforms/android-35/android.jar" -d "$OUT/just-android.jar" \
    android/kotlin/dev/just/JustRuntime.kt android/kotlin/dev/just/sdk/WebSDK.kt android/demo/Main.kt
BT=$(ls -d "$SDK"/build-tools/* | sort -V | tail -1)
"$BT/d8" --release --min-api 28 --lib "$SDK/platforms/android-35/android.jar" --output "$OUT" "$OUT/just-android.jar"
mv "$OUT/classes.dex" "$OUT/just-android.dex"

if adb get-state >/dev/null 2>&1; then
    adb shell mkdir -p $DEV
    adb push "$OUT/libJustAndroid.so" "$OUT/just" "$OUT/just-android.dex" \
        "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so" $DEV/ >/dev/null
    echo "pushed to $DEV"
fi
ls -la "$OUT"
