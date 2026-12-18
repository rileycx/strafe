import CStrafe
import XCTest
@testable import strafe

final class TransitionRampTests: XCTestCase {
    func testInstantNeverStartsARampAndRetiredPresetStaysRetired() {
        XCTAssertNil(TransitionRamp(speed: .instant, direction: .right, spaceCount: 2))
        XCTAssertEqual(TransitionSpeed.from(rawValue: 3), .instant)
        for speed in TransitionSpeed.allCases {
            XCTAssertEqual(TransitionSpeed(name: speed.name), speed)
        }
    }

    func testModernPresetsFinishOneSpaceAtDistinctDeadlines() throws {
        for (speed, duration) in [(TransitionSpeed.quick, UInt64(30_000_000)), (.smooth, 60_000_000)] {
            for (direction, sign) in [(SwitchDirection.left, -1.0), (.right, 1.0)] {
                for count: UInt32 in [2, 3, 8] {
                    let ramp = try XCTUnwrap(TransitionRamp(speed: speed, direction: direction,
                                                           spaceCount: count, usesPayload: true))
                    var time: UInt64 = 0
                    var progress: [Double] = []
                    var phases: [Int64] = []
                    ramp.play(post: { phase, position, velocity in
                        phases.append(phase)
                        progress.append(position * sign)
                        XCTAssertEqual(velocity, 0)
                        if phase == 2 { time += 500_000 } // simulate event construction
                        return true
                    }, now: { time }, sleep: { time += UInt64($0) * 1_000 })
                    XCTAssertEqual(time, duration)
                    XCTAssertEqual(phases, [1] + Array(repeating: 2, count: 8) + [4])
                    XCTAssertEqual(progress.first, 0)
                    XCTAssertEqual(progress.last, Double(count) / Double(count - 1))
                    XCTAssertEqual(progress, progress.sorted())
                    XCTAssertEqual(progress[8], progress[9])
                }
            }
        }
    }

    func testLegacyAndUnknownTopologyKeepTheirMeasuredShape() throws {
        for (modern, count) in [(false, UInt32?(3)), (true, nil), (true, 1)] {
            let ramp = try XCTUnwrap(TransitionRamp(speed: .smooth, direction: .left,
                                                   spaceCount: count, usesPayload: modern))
            var ended = false
            ramp.play(post: { phase, progress, velocity in
                if phase == 4 {
                    ended = true
                    XCTAssertEqual(progress, -0.35)
                    XCTAssertEqual(velocity, -130)
                }
                return true
            }, now: { 0 }, sleep: { _ in })
            XCTAssertTrue(ended)
        }
    }

    func testFailedChangeCancelsAnOpenRamp() throws {
        let ramp = try XCTUnwrap(TransitionRamp(speed: .quick, direction: .right, spaceCount: 2))
        var phases: [Int64] = []
        ramp.play(post: { phase, _, _ in
            phases.append(phase)
            return phase != 2
        }, now: { 0 }, sleep: { _ in XCTFail("Should stop on failure") })
        XCTAssertEqual(phases, [1, 2, 8])
    }
}
