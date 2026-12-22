// Shims for Darwin-only APIs on Android / Linux. Apple platforms compile none of this except `justCFree`.
#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif

/// libc `free` (spelled `Darwin.free` before the Android port).
@inline(__always) nonisolated func justCFree(_ p: UnsafeMutableRawPointer?) { free(p) }

#if !canImport(Darwin)
#if canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif

/// `os_unfair_lock` stand-in: a pthread mutex. A zeroed `pthread_mutex_t` is `PTHREAD_MUTEX_INITIALIZER` on bionic
/// and glibc, so `os_unfair_lock_s()` (the zero initializer) gives a ready lock, as on Darwin.
typealias os_unfair_lock_s = pthread_mutex_t
@inline(__always) nonisolated func os_unfair_lock_lock(_ l: UnsafeMutablePointer<pthread_mutex_t>) { pthread_mutex_lock(l) }
@inline(__always) nonisolated func os_unfair_lock_unlock(_ l: UnsafeMutablePointer<pthread_mutex_t>) { pthread_mutex_unlock(l) }
#endif

#if os(Android)
/// Darwin's `pthread_get_stackaddr_np` (the stack's high end) and `pthread_get_stacksize_np` on bionic, through
/// `pthread_getattr_np`, so the native-stack guards (Heap.swift FIX-DEEPNEST, JustVM) work on Android too.
nonisolated func pthread_get_stackaddr_np(_ t: pthread_t) -> UnsafeMutableRawPointer? {
    let (low, size) = justAndroidStackBounds(t)
    return UnsafeMutableRawPointer(bitPattern: low &+ size)
}
nonisolated func pthread_get_stacksize_np(_ t: pthread_t) -> Int { Int(justAndroidStackBounds(t).1) }

/// Cached per thread: bionic's pthread_getattr_np reads /proc/self/maps for the main thread (milliseconds), and the
/// stack guards ask on every parse and every native re-entry.
private nonisolated let justStackBoundsKey: pthread_key_t = {
    var k = pthread_key_t()
    pthread_key_create(&k) { p in p?.deallocate() }
    return k
}()

private nonisolated func justAndroidStackBounds(_ t: pthread_t) -> (UInt, UInt) {
    if t == pthread_self() {
        if let p = pthread_getspecific(justStackBoundsKey) {
            let b = p.assumingMemoryBound(to: UInt.self)
            return (b[0], b[1])
        }
        let r = justAndroidStackBoundsUncached(t)
        let b = UnsafeMutablePointer<UInt>.allocate(capacity: 2)
        b[0] = r.0; b[1] = r.1
        pthread_setspecific(justStackBoundsKey, b)
        return r
    }
    return justAndroidStackBoundsUncached(t)
}

private nonisolated func justAndroidStackBoundsUncached(_ t: pthread_t) -> (UInt, UInt) {
    var attr = pthread_attr_t()
    guard pthread_getattr_np(t, &attr) == 0 else { return (0, 0) }
    defer { pthread_attr_destroy(&attr) }
    var addr: UnsafeMutableRawPointer? = nil
    var size = 0
    pthread_attr_getstack(&attr, &addr, &size)
    return (UInt(bitPattern: addr), UInt(size))
}
#endif

#if os(Android)
/// Darwin's relative timed wait: an absolute CLOCK_REALTIME deadline for `pthread_cond_timedwait`.
@discardableResult
nonisolated func pthread_cond_timedwait_relative_np(_ c: UnsafeMutablePointer<pthread_cond_t>, _ m: UnsafeMutablePointer<pthread_mutex_t>,
                                                    _ rel: UnsafePointer<timespec>) -> Int32 {
    var now = timespec()
    clock_gettime(CLOCK_REALTIME, &now)
    var abs = timespec(tv_sec: now.tv_sec + rel.pointee.tv_sec, tv_nsec: now.tv_nsec + rel.pointee.tv_nsec)
    if abs.tv_nsec >= 1_000_000_000 { abs.tv_sec += 1; abs.tv_nsec -= 1_000_000_000 }
    return pthread_cond_timedwait(c, m, &abs)
}

/// mach_continuous_time on Android: CLOCK_BOOTTIME (monotonic, counts during sleep) in nanoseconds, timebase 1/1.
nonisolated struct mach_timebase_info_data_t { var numer: UInt32 = 1; var denom: UInt32 = 1 }
@discardableResult nonisolated func mach_timebase_info(_ t: UnsafeMutablePointer<mach_timebase_info_data_t>) -> Int32 {
    t.pointee = mach_timebase_info_data_t(); return 0
}
nonisolated func mach_continuous_time() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_BOOTTIME, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}
nonisolated func mach_absolute_time() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Darwin's `pthread_threadid_np(nil, &tid)`: the kernel thread id of the calling thread.
@discardableResult nonisolated func pthread_threadid_np(_ t: pthread_t?, _ out: UnsafeMutablePointer<UInt64>) -> Int32 {
    out.pointee = UInt64(gettid()); return 0
}
#endif

#if !canImport(Darwin)
import Foundation

/// corelibs Foundation has no RelativeDateTimeFormatter: an English one (ECMA-402 en patterns) for Intl.RelativeTimeFormat.
nonisolated final class RelativeDateTimeFormatter {
    enum UnitsStyle { case full, short, abbreviated, spellOut }
    enum DateTimeStyle { case numeric, named }
    var locale: Locale = Locale(identifier: "en_US")
    var unitsStyle: UnitsStyle = .full
    var dateTimeStyle: DateTimeStyle = .numeric

    func localizedString(from c: DateComponents) -> String {
        let pairs: [(Int?, String, String, String)] = [
            (c.year, "year", "yr.", "y"), (c.month, "month", "mo.", "m"), (c.weekOfYear, "week", "wk.", "w"),
            (c.day, "day", "day", "d"), (c.hour, "hour", "hr.", "h"), (c.minute, "minute", "min.", "m"),
            (c.second, "second", "sec.", "s"),
        ]
        guard let (v0, long, short, narrow) = pairs.first(where: { $0.0 != nil }), let v = v0 else { return "" }
        if dateTimeStyle == .named {
            switch (long, v) {
            case ("day", 0): return "today"
            case ("day", 1): return "tomorrow"
            case ("day", -1): return "yesterday"
            case ("second", 0): return "now"
            case (_, 0): return "this \(long)"
            case (_, 1): return "next \(long)"
            case (_, -1): return "last \(long)"
            default: break
            }
        }
        let n = abs(v)
        let word: String
        switch unitsStyle {
        case .full, .spellOut: word = n == 1 ? long : long + "s"
        case .short: word = short
        case .abbreviated: word = narrow == "d" ? (n == 1 ? "day" : "days") : short
        }
        return v < 0 ? "\(n) \(word) ago" : "in \(n) \(word)"
    }
}

/// corelibs Foundation has no ListFormatter: English conjunction lists ("a, b, and c").
nonisolated final class ListFormatter {
    var locale: Locale = Locale(identifier: "en_US")
    func string(from items: [String]) -> String? {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + ", and " + items.last!
        }
    }
}
#endif

/// Android tags heap pointers in the top byte; Just NaN-boxes object pointers in 48 bits, which drops the tag and makes
/// `free` abort ("Pointer tag ... was truncated"). Turn tagging off once, before the first heap allocates (the runtime
/// form of the manifest flag `android:allowNativeHeapPointerTagging="false"`, which an app should also set).
@inline(__always) nonisolated func justPreparePlatformHeap() { _ = justPlatformHeapPrepared }
nonisolated private let justPlatformHeapPrepared: Bool = {
    #if os(Android)
    _ = mallopt(-204 /* M_BIONIC_SET_HEAP_TAGGING_LEVEL */, 0 /* M_HEAP_TAGGING_LEVEL_NONE */)
    #endif
    return true
}()

import Foundation

/// The system time zone. On Android corelibs Foundation's `TimeZone.current` is the fixed abbreviation zone ("EST",
/// no daylight time), so the IANA name comes from TZ or the `persist.sys.timezone` property instead.
nonisolated let justSystemTimeZone: TimeZone = {
    #if os(Android)
    if let tz = ProcessInfo.processInfo.environment["TZ"], let z = TimeZone(identifier: tz) { return z }
    var buf = [CChar](repeating: 0, count: 92)   // PROP_VALUE_MAX
    if __system_property_get("persist.sys.timezone", &buf) > 0, let z = TimeZone(identifier: String(cString: buf)) { return z }
    #endif
    return TimeZone.current
}()
