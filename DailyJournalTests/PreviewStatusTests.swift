//
//  PreviewStatusTests.swift
//  DailyJournalTests
//
//  The AI-preview display rules (days left, the 48h window, offline-expiry
//  fallback, persistence). Pure value-type tests — EntitlementService itself
//  is a Firebase/RevenueCat singleton and isn't unit-instantiable, so its
//  reset-to-notStarted behaviour is pinned here via the shared default value
//  it uses (see the design doc's auth-change note).
//

import XCTest
@testable import DailyJournal

final class PreviewStatusTests: XCTestCase {

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let day = 86_400.0

    func testResolvedEndedWhenEndsAtPast() {
        let s = PreviewStatus(state: .active, endsAt: now.addingTimeInterval(-3600))
        XCTAssertEqual(s.resolvedState(now: now), .ended,
                       "A cached active preview whose end date has passed must read as ended.")
    }

    func testDaysRemainingRoundsUp() {
        let s = PreviewStatus(state: .active, endsAt: now.addingTimeInterval(2.5 * day))
        XCTAssertEqual(s.daysRemaining(now: now), 3, "2.5 days left shows as 3 days left.")
    }

    func testWithinFinal48h() {
        XCTAssertTrue(PreviewStatus(state: .active, endsAt: now.addingTimeInterval(36 * 3600)).isWithinFinal48h(now: now))
        XCTAssertFalse(PreviewStatus(state: .active, endsAt: now.addingTimeInterval(72 * 3600)).isWithinFinal48h(now: now))
    }

    func testNotStartedHasNoDate() {
        let s = PreviewStatus(state: .notStarted)
        XCTAssertNil(s.endsAt)
        XCTAssertNil(s.daysRemaining(now: now))
    }

    func testResetDefaultIsNotStarted() {
        // EntitlementService resets to this value on sign-out / account switch.
        XCTAssertEqual(PreviewStatus.notStarted.state, .notStarted)
    }

    func testCodableRoundTrip() {
        // UserDefaults persistence relies on Codable.
        let original = PreviewStatus(state: .active, endsAt: now, planLabel: "annual", renewsAt: now)
        let data = try! JSONEncoder().encode(original)
        let decoded = try! JSONDecoder().decode(PreviewStatus.self, from: data)
        XCTAssertEqual(decoded, original)
    }
}
