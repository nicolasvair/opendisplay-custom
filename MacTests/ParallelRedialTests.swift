import XCTest

final class ParallelRedialTests: XCTestCase {
    private func action(_ silence: TimeInterval, spareAge: TimeInterval? = nil) -> ParallelRedial.Action {
        ParallelRedial.action(silence: silence, livenessTimeout: 12, spareAge: spareAge)
    }

    func testShortSilenceLeavesTheLiveConnectionAlone() {
        XCTAssertEqual(action(0), .none)
        XCTAssertEqual(action(2.5), .none)
        XCTAssertEqual(action(4), .none)
    }

    func testSilenceDialsOneSpare() {
        XCTAssertEqual(action(4.1), .dial)
        XCTAssertEqual(action(6, spareAge: 1.9), .none)
    }

    func testStuckSpareIsReplaced() {
        XCTAssertEqual(action(9, spareAge: 4), .dial)
    }

    func testWatchdogTakesOverPastTheLivenessTimeout() {
        XCTAssertEqual(action(12.1), .none)
        XCTAssertEqual(action(12.1, spareAge: 5), .none)
    }

    /// The watchdog ticks every 2s: a full stall must cost two dials at most
    /// before it gives up, or the redials would feed the congestion.
    func testAFullStallDialsAtMostTwice() {
        for offset in stride(from: 0.0, to: 2.0, by: 0.1) {
            var dials = 0
            var dialedAt: TimeInterval?
            for silence in stride(from: offset, through: 14, by: 2) {
                if action(silence, spareAge: dialedAt.map { silence - $0 }) == .dial {
                    dials += 1
                    dialedAt = silence
                }
            }
            XCTAssertLessThanOrEqual(dials, 2, "offset \(offset)")
            XCTAssertGreaterThanOrEqual(dials, 1, "offset \(offset)")
        }
    }
}
