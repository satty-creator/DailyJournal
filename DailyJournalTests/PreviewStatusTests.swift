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

    // MARK: fromHeaders (server → client)

    func testParsesActiveHeaders() {
        let endsMs = 1_800_000_000_000
        let s = PreviewStatus.fromHeaders {
            ["X-Spilr-Preview-State": "active", "X-Spilr-Preview-Ends-At": String(endsMs)][$0]
        }
        XCTAssertEqual(s?.state, .active)
        XCTAssertEqual(s?.endsAt, Date(timeIntervalSince1970: Double(endsMs) / 1000))
    }

    func testParsesPaidPlan() {
        let s = PreviewStatus.fromHeaders {
            ["X-Spilr-Preview-State": "paid", "X-Spilr-Plan": "annual", "X-Spilr-Renews-At": "1800000000000"][$0]
        }
        XCTAssertEqual(s?.state, .paid)
        XCTAssertEqual(s?.planLabel, "annual")
        XCTAssertNotNil(s?.renewsAt)
    }

    func testMissingHeadersKeepCache() {
        // No state header → nil, so AIService leaves the cached status untouched.
        XCTAssertNil(PreviewStatus.fromHeaders { _ in nil })
        // Unrecognised state → nil (defensive).
        XCTAssertNil(PreviewStatus.fromHeaders { $0 == "X-Spilr-Preview-State" ? "wat" : nil })
    }

    // MARK: Profile copy (the lines the user reads)

    func testProfileCopyPerState() {
        XCTAssertEqual(PreviewStatusCopy.profile(PreviewStatus(state: .notStarted), now: now),
                       .init(title: "14-day AI preview", subtitle: "Starts when you first use AI.",
                             action: "Explore Spilr Pro", isManage: false))

        let active = PreviewStatusCopy.profile(PreviewStatus(state: .active, endsAt: now.addingTimeInterval(2.5 * day)), now: now)
        XCTAssertEqual(active.title, "AI preview · 3 days left")
        XCTAssertTrue(active.subtitle?.hasPrefix("Ends ") == true)
        XCTAssertTrue(active.subtitle?.contains("Writing stays free") == true)
        XCTAssertFalse(active.isManage)

        XCTAssertEqual(PreviewStatusCopy.profile(PreviewStatus(state: .ended, endsAt: now.addingTimeInterval(-day)), now: now),
                       .init(title: "AI preview ended", subtitle: "Your journal stays free.",
                             action: "Explore Spilr Pro", isManage: false))

        let paid = PreviewStatusCopy.profile(PreviewStatus(state: .paid, planLabel: "annual", renewsAt: now), now: now)
        XCTAssertEqual(paid.title, "You're on Spilr Pro")
        XCTAssertTrue(paid.isManage)
        XCTAssertEqual(paid.action, "Manage subscription")
        XCTAssertTrue(paid.subtitle?.contains("Annual") == true && paid.subtitle?.contains("renews") == true)

        XCTAssertNil(PreviewStatusCopy.profile(PreviewStatus(state: .paid), now: now).subtitle)

        let owner = PreviewStatusCopy.profile(PreviewStatus(state: .owner), now: now)
        XCTAssertEqual(owner.title, "You're on Spilr Pro")
        XCTAssertNil(owner.subtitle)
        XCTAssertTrue(owner.isManage)
    }

    // MARK: Mirror line

    func testMirrorLinePerState() {
        let h = 3600.0
        // Active beyond 48h → nothing.
        XCTAssertNil(PreviewStatusCopy.mirrorLine(
            PreviewStatus(state: .active, endsAt: now.addingTimeInterval(72 * h)), now: now, lastUpdate: nil))
        // Active within 48h → quiet, non-tappable end date.
        let soon = PreviewStatusCopy.mirrorLine(
            PreviewStatus(state: .active, endsAt: now.addingTimeInterval(36 * h)), now: now, lastUpdate: nil)
        XCTAssertTrue(soon?.text.hasPrefix("AI preview ends") == true)
        XCTAssertEqual(soon?.tappable, false)
        // Ended with a last-update date → tappable paused line.
        let ended = PreviewStatusCopy.mirrorLine(
            PreviewStatus(state: .ended, endsAt: now.addingTimeInterval(-24 * h)), now: now, lastUpdate: now.addingTimeInterval(-24 * h))
        XCTAssertTrue(ended?.text.hasPrefix("AI insights paused") == true && ended?.text.contains("Updated") == true)
        XCTAssertEqual(ended?.tappable, true)
        // Ended with no content date → paused, no date.
        XCTAssertEqual(PreviewStatusCopy.mirrorLine(
            PreviewStatus(state: .ended, endsAt: now.addingTimeInterval(-h)), now: now, lastUpdate: nil)?.text,
            "AI insights paused")
        // Never shown for paid / owner / not started.
        for state in [PreviewState.notStarted, .paid, .owner] {
            XCTAssertNil(PreviewStatusCopy.mirrorLine(PreviewStatus(state: state), now: now, lastUpdate: now))
        }
    }

    // MARK: One-time ended note

    func testShouldShowEndedNote() {
        let ended = PreviewStatus(state: .ended, endsAt: now.addingTimeInterval(-3600))
        XCTAssertTrue(PreviewStatusCopy.shouldShowEndedNote(ended, now: now, alreadyShown: false))
        XCTAssertFalse(PreviewStatusCopy.shouldShowEndedNote(ended, now: now, alreadyShown: true))
        // A cached active whose end date passed also counts as ended.
        XCTAssertTrue(PreviewStatusCopy.shouldShowEndedNote(
            PreviewStatus(state: .active, endsAt: now.addingTimeInterval(-1)), now: now, alreadyShown: false))
        // Never for active / paid / owner / not started.
        XCTAssertFalse(PreviewStatusCopy.shouldShowEndedNote(
            PreviewStatus(state: .active, endsAt: now.addingTimeInterval(86_400)), now: now, alreadyShown: false))
        for state in [PreviewState.notStarted, .paid, .owner] {
            XCTAssertFalse(PreviewStatusCopy.shouldShowEndedNote(PreviewStatus(state: state), now: now, alreadyShown: false))
        }
    }
}
