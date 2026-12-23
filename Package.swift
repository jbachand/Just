// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Just",
    // iOS 18 / macOS 15 for the Synchronization module (`Atomic`, `Mutex`): the DOM's cross-thread state.
    platforms: [
        .iOS("18.0"),
        .macOS("15.0"),
        .watchOS("11.0"),
        .tvOS("18.0"),
        .visionOS("2.0"),
    ],
    products: [
        .library(name: "Just", targets: ["Just"]),
        .executable(name: "just", targets: ["just-cli"]),
        // JustSDK: run web SDKs and scripts headless in a native app, with native event hooks.
        .library(name: "JustSDK", targets: ["JustSDK"]),
        .executable(name: "just-sdk", targets: ["just-sdk"]),
        // Android: libJustAndroid.so, the C ABI + JNI glue under the Kotlin API in android/kotlin (ANDROID.md).
        .library(name: "JustAndroid", type: .dynamic, targets: ["JustC", "JustJNI"]),
    ],
    targets: [
        .target(
            name: "Just",
            // Android only: the VM's `import os` (os_unfair_lock) resolves to this empty module, so the files behind
            // the bytecode identity stay the same on every platform and one .justbc file loads on iOS and Android.
            dependencies: [.target(name: "JustOSShim", condition: .when(platforms: [.android]))],
            path: "Sources/Just",
            swiftSettings: [
                .unsafeFlags(["-module-alias", "os=JustOSShim"], .when(platforms: [.android])),
                // One JS thread per runtime: Swift's DYNAMIC exclusivity checks guard an aliasing class of bug that
                // cannot occur here, and they cost 1.5-2.3x in the interpreter. Static checks stay on.
                //
                // KNOWN PROBLEM: SwiftPM refuses a package whose target uses `unsafeFlags` when it is a remote
                // dependency pinned by version (it is accepted for a local path, and for a branch or revision
                // pin). The compiler has no other spelling for this switch, so the flag could not be dropped
                // without giving up that speed. Until this is settled, depend on Just by branch or revision, or
                // delete this line (and the one on just-cli) for a slower build that can be pinned by version.
                .unsafeFlags(["-enforce-exclusivity=unchecked"], .when(configuration: .release)),
            ]
        ),
        .executableTarget(
            name: "just-cli",
            dependencies: ["Just", .target(name: "JustICUData", condition: .when(platforms: [.android]))],
            path: "Sources/just-cli",
            swiftSettings: [
                .unsafeFlags(["-enforce-exclusivity=unchecked"], .when(configuration: .release)),
            ]
        ),
        .target(
            name: "JustSDK",
            dependencies: ["Just"],
            path: "Sources/JustSDK"
        ),
        .executableTarget(
            name: "just-sdk",
            dependencies: ["JustSDK"],
            path: "Sources/just-sdk"
        ),
        .target(name: "JustOSShim", path: "Sources/JustOSShim"),
        // Android: the trimmed ICU data table (Scripts/android/icu_data.py), linked in place of Foundation's full one.
        .target(name: "JustICUData", path: "Sources/JustICUData", exclude: ["icu-data", ".gitignore"]),
        .target(
            name: "JustC",
            dependencies: ["Just", "JustSDK", .target(name: "JustICUData", condition: .when(platforms: [.android]))],
            path: "Sources/JustC",
            swiftSettings: [
                .unsafeFlags(["-enforce-exclusivity=unchecked"], .when(configuration: .release)),
            ]
        ),
        .target(name: "JustJNI", dependencies: ["JustC"], path: "Sources/JustJNI"),
        .testTarget(
            name: "JustSDKTests",
            dependencies: ["JustSDK"],
            path: "Tests/JustSDKTests"
        ),
        .testTarget(
            name: "JustTests",
            dependencies: ["Just"],
            path: "Tests/JustTests",
            // captured expectations and helper scripts the tests read from disk by path; not compiled
            exclude: ["Golden"]
        ),
    ]
)
