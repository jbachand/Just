// Options.swift — embedder configuration (D81, MISC-12). One plain struct, filled by the embedder.
// JUST_* environment overrides exist only for just-cli and tests, via `applyingEnvironment(_:)`; the engine
// itself never reads the environment. No A/B keys, no plist.

nonisolated public struct JustOptions: Sendable, Equatable {
    /// Maximum JS call depth before RangeError "Maximum call stack size exceeded."
    public var maxCallDepth = 100_000
    /// Heap byte limit; 0 = unlimited.
    public var memoryLimit = 0
    /// Bytes allocated between cycle-collector runs.
    public var cycleThreshold = 4 << 20
    /// Maximum jobs run per `drainTasks()` call.
    public var maxJobsPerDrain = 1000
    /// Regex backtracking step budget.
    public var regexStepLimit = 10_000_000
    /// Whether synchronous XMLHttpRequest is allowed.
    public var allowsSyncXHR = false
    /// Lazy browser-surface families to instantiate eagerly at startup.
    public var prewarm: [String] = []
    /// navigator.userAgent override; nil = engine default.
    public var userAgent: String? = nil
    /// Intl default locale override (BCP 47); nil = system.
    public var locale: String? = nil
    /// Default IANA time zone override; nil = system.
    public var timeZone: String? = nil
    /// Per-origin storage quota in bytes; 0 = engine default.
    public var storageQuota = 0
    /// Feature switches, only for build profiles (e.g. "fetch", "dom", "idb"); empty = profile default.
    public var disabledFeatures: Set<String> = []
    /// Debug builds only (a no-op in release): freed records and blocks are filled with 0xDD and quarantined instead
    /// of recycled, so a use-after-free crashes at the first touch (CORE-25).
    public var poisonFreed = false
    /// The lowering passes (docs/JUST.md §2–§3e), all on by default. Switching one off is for tests and A/B runs
    /// (just-cli: JUST_BORROW/JUST_FUSE/JUST_ESCAPE/JUST_REGISTER=0); the heap keeps them as its lowering flags and
    /// every compile on it (scripts, eval, Function, lazy bodies, modules) uses them.
    public var passes = JustPassSwitches()
    /// BRG-01/03: the web surface on every realm's global (lazy IDL globals: DOMException, console, ...).
    /// `.none` (default) = the ECMAScript global only, as jsc. just-cli uses `.window`. Env JUST_GLOBAL_SCOPE.
    public var globalScope: JustGlobalScope = .none
    /// HOST-03: web-surface families `justInstallWebSurface` installs (core always; API/Profiles.swift). `.all` default;
    /// `JustWebProfile.<step>.features` for a profile. Families named in `disabledFeatures` are left out too.
    /// Env JUST_PROFILE (core / fetch / storage / net / dom-lite / dom / idb / modules / all) or JUST_FEATURES (comma list).
    public var features: JustWebFeatures = .all

    public init() {}

    /// Apply `JUST_*` overrides from `env` (just-cli and tests pass `ProcessInfo.processInfo.environment`).
    /// Unparseable or out-of-range values are ignored. Keys: JUST_MAX_CALL_DEPTH, JUST_MEMORY_LIMIT,
    /// JUST_CYCLE_THRESHOLD, JUST_MAX_JOBS_PER_DRAIN, JUST_REGEX_STEP_LIMIT, JUST_ALLOWS_SYNC_XHR (1/0/true/false),
    /// JUST_PREWARM (comma list), JUST_USER_AGENT, JUST_LOCALE, JUST_TIME_ZONE, JUST_STORAGE_QUOTA,
    /// JUST_DISABLED_FEATURES (comma list), JUST_POISON (1/true; debug builds), JUST_BORROW / JUST_FUSE /
    /// JUST_ESCAPE / JUST_REGISTER (0 off, 1 on), JUST_GLOBAL_SCOPE (none / window / worker), JUST_PROFILE,
    /// JUST_FEATURES (HOST-03).
    public func applyingEnvironment(_ env: [String: String]) -> JustOptions {
        var o = self
        func int(_ k: String, min: Int, _ set: (Int) -> Void) {
            if let s = env[k], let v = Int(s), v >= min { set(v) }
        }
        func list(_ s: String) -> [String] {
            s.split(separator: ",").map { String($0) }.filter { !$0.isEmpty }
        }
        int("JUST_MAX_CALL_DEPTH", min: 1) { o.maxCallDepth = $0 }
        int("JUST_MEMORY_LIMIT", min: 0) { o.memoryLimit = $0 }
        int("JUST_CYCLE_THRESHOLD", min: 1) { o.cycleThreshold = $0 }
        int("JUST_MAX_JOBS_PER_DRAIN", min: 1) { o.maxJobsPerDrain = $0 }
        int("JUST_REGEX_STEP_LIMIT", min: 1) { o.regexStepLimit = $0 }
        int("JUST_STORAGE_QUOTA", min: 0) { o.storageQuota = $0 }
        if let s = env["JUST_ALLOWS_SYNC_XHR"] {
            switch s.lowercased() {
            case "1", "true": o.allowsSyncXHR = true
            case "0", "false": o.allowsSyncXHR = false
            default: break
            }
        }
        if let s = env["JUST_POISON"] { o.poisonFreed = s == "1" || s.lowercased() == "true" }
        func pass(_ k: String, _ set: (Bool) -> Void) {
            if let s = env[k], s == "0" || s == "1" { set(s == "1") }
        }
        pass("JUST_BORROW") { o.passes.borrow = $0 }
        pass("JUST_FUSE") { o.passes.fuse = $0 }
        pass("JUST_ESCAPE") { o.passes.escape = $0 }
        pass("JUST_REGISTER") { o.passes.register = $0 }
        if let s = env["JUST_PREWARM"] { o.prewarm = list(s) }
        if let s = env["JUST_DISABLED_FEATURES"] { o.disabledFeatures = Set(list(s)) }
        if let s = env["JUST_USER_AGENT"], !s.isEmpty { o.userAgent = s }
        if let s = env["JUST_LOCALE"], !s.isEmpty { o.locale = s }
        if let s = env["JUST_TIME_ZONE"], !s.isEmpty { o.timeZone = s }
        if let s = env["JUST_GLOBAL_SCOPE"], let g = JustGlobalScope(rawValue: s.lowercased()) { o.globalScope = g }
        if let s = env["JUST_PROFILE"] {
            if s.lowercased() == "all" { o.features = .all }
            else if let p = JustWebProfile(rawValue: s.lowercased()) { o.features = p.features }
        }
        if let s = env["JUST_FEATURES"], let f = JustWebFeatures(list: s) { o.features = f }
        return o
    }
}

/// Which lowering passes run (`JustOptions.passes`). `fuse` off also leaves out templates, escape analysis and the
/// register form (they work on fused code).
nonisolated public struct JustPassSwitches: Sendable, Equatable {
    /// Borrowed pushes (no dup / free for a value whose slot provably keeps it).
    public var borrow = true
    /// Fusion: property reads, object-literal templates, statement shapes.
    public var fuse = true
    /// Escape analysis + scalar replacement.
    public var escape = true
    /// Register form (`rbin` / `rcmpBr`).
    public var register = true
    public init() {}
    public init(borrow: Bool, fuse: Bool, escape: Bool, register: Bool) {
        self.borrow = borrow; self.fuse = fuse; self.escape = escape; self.register = register
    }
    /// Every pass off.
    public static let none = JustPassSwitches(borrow: false, fuse: false, escape: false, register: false)
}
