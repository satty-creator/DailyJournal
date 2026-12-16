import XCTest
@testable import DailyJournal

final class PreviewTransitionsTests: XCTestCase {
    func testStartedOnlyOnEdgeIntoActive() {
        XCTAssertTrue(PreviewTransitions.started(old: .notStarted, new: .active))
        XCTAssertFalse(PreviewTransitions.started(old: .active, new: .active))
        XCTAssertFalse(PreviewTransitions.started(old: .active, new: .ended))
    }
    func testExpiredOnlyFromAPreviewOrigin() {
        XCTAssertTrue(PreviewTransitions.expired(old: .active, new: .ended))
        XCTAssertTrue(PreviewTransitions.expired(old: .notStarted, new: .ended))
        XCTAssertFalse(PreviewTransitions.expired(old: .paid, new: .ended))
        XCTAssertFalse(PreviewTransitions.expired(old: .owner, new: .ended))
        XCTAssertFalse(PreviewTransitions.expired(old: .ended, new: .ended))
    }
}
