import XCTest
@testable import Just

final class OptionsTests: XCTestCase {
    func testDefaults() {
        let o = JustOptions()
        XCTAssertEqual(o.maxCallDepth, 100_000)
        XCTAssertEqual(o.memoryLimit, 0)
        XCTAssertEqual(o.cycleThreshold, 4 << 20)
        XCTAssertEqual(o.maxJobsPerDrain, 1000)
        XCTAssertEqual(o.regexStepLimit, 10_000_000)
        XCTAssertFalse(o.allowsSyncXHR)
        XCTAssertTrue(o.prewarm.isEmpty)
        XCTAssertNil(o.userAgent)
    }
    func testEnvOverrides() {
        let o = JustOptions().applyingEnvironment([
            "JUST_MAX_CALL_DEPTH": "500", "JUST_MEMORY_LIMIT": "1048576", "JUST_ALLOWS_SYNC_XHR": "TRUE",
            "JUST_PREWARM": "fetch,,dom", "JUST_USER_AGENT": "UA/1", "JUST_TIME_ZONE": "UTC",
            "JUST_DISABLED_FEATURES": "idb,net",
        ])
        XCTAssertEqual(o.maxCallDepth, 500)
        XCTAssertEqual(o.memoryLimit, 1_048_576)
        XCTAssertTrue(o.allowsSyncXHR)
        XCTAssertEqual(o.prewarm, ["fetch", "dom"])
        XCTAssertEqual(o.userAgent, "UA/1")
        XCTAssertEqual(o.timeZone, "UTC")
        XCTAssertEqual(o.disabledFeatures, ["idb", "net"])
    }
    func testBadEnvIgnored() {
        let o = JustOptions().applyingEnvironment([
            "JUST_MAX_CALL_DEPTH": "abc", "JUST_MAX_JOBS_PER_DRAIN": "0", "JUST_ALLOWS_SYNC_XHR": "maybe", "JUST_LOCALE": "",
        ])
        XCTAssertEqual(o, JustOptions())
    }
}
