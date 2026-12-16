//
//  AnalyticsOnceGuardTests.swift
//  DailyJournalTests
//

import XCTest
@testable import DailyJournal

final class AnalyticsOnceGuardTests: XCTestCase {
    private let suite = "once.guard.test"
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testClaimReturnsTrueOnceThenFalse() {
        let key = "spilr.analytics.firstEntrySaved"
        XCTAssertTrue(AnalyticsOnceGuard.claim(key, in: defaults))
        XCTAssertFalse(AnalyticsOnceGuard.claim(key, in: defaults))
        XCTAssertFalse(AnalyticsOnceGuard.claim(key, in: defaults))
    }

    func testDistinctKeysAreIndependent() {
        XCTAssertTrue(AnalyticsOnceGuard.claim("a", in: defaults))
        XCTAssertTrue(AnalyticsOnceGuard.claim("b", in: defaults))
        XCTAssertFalse(AnalyticsOnceGuard.claim("a", in: defaults))
    }
}
