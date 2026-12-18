import CStrafe
import XCTest
@testable import strafe

/// The Dock ignores switches for about 1 s after Mission Control closes, so no
/// Space-change confirmation arrives. Unconfirmed predictions must expire, or
/// every later switch in that direction is blocked at a false edge (#21).
final class PredictionExpiryTests: XCTestCase {
    func testIgnoredSwitchesDoNotBlockLaterSwitches() throws {
        let clock = TestClock()
        let posts = PostRecorder()
        // The live index never moves: the Dock ignores every post.
        let engine = GestureSwitchEngine(
            spaceInfo: { Self.info(index: 2, count: 7) },
            now: { clock.time },
            post: { _, _ in posts.record() }
        )

        // Spam right while the Dock ignores posts. The prediction reaches the
        // last Space after 4 posts; later presses hit the (false) edge.
        for step in 0..<10 {
            clock.time = Double(step) * 0.1
            try? engine.switchSpace(.right)
        }
        XCTAssertEqual(posts.count, 4)
        XCTAssertThrowsError(try engine.switchSpace(.right))

        // Once the last prediction is older than its lifetime, the engine
        // trusts the live index again and posts.
        clock.time = 0.3 + GestureSwitchEngine.predictionLifetime + 0.01
        XCTAssertNoThrow(try engine.switchSpace(.right))
        XCTAssertEqual(posts.count, 5)
    }

    func testFreshPredictionStillGuardsRapidSwitches() {
        let clock = TestClock()
        let posts = PostRecorder()
        // Live index lags behind: it still reports the second-to-last Space.
        let engine = GestureSwitchEngine(
            spaceInfo: { Self.info(index: 5, count: 7) },
            now: { clock.time },
            post: { _, _ in posts.record() }
        )
        XCTAssertNoThrow(try engine.switchSpace(.right))
        clock.time = 0.05
        XCTAssertThrowsError(try engine.switchSpace(.right), "A fresh prediction must stop overshoot")
        XCTAssertEqual(posts.count, 1)
    }

    func testTwoSpacesAllowImmediateReversalButNeverOvershoot() throws {
        let posts = PostRecorder()
        let engine = GestureSwitchEngine(
            spaceInfo: { Self.info(index: 0, count: 2) },
            now: { 0 },
            post: { _, _ in posts.record() }
        )
        for _ in 0..<3 {
            XCTAssertThrowsError(try engine.switchSpace(.left))
            try engine.switchSpace(.right)
            XCTAssertThrowsError(try engine.switchSpace(.right))
            try engine.switchSpace(.left)
        }
        XCTAssertEqual(posts.count, 6)
    }

    private static func info(index: UInt32, count: UInt32) -> StrafeInfo {
        var info = StrafeInfo()
        info.currentIndex = index
        info.spaceCount = count
        return info
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0
    var time: TimeInterval {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

private final class PostRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var posts = 0
    var count: Int { lock.withLock { posts } }
    func record() -> Bool {
        lock.withLock { posts += 1 }
        return true
    }
}
