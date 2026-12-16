//
//  AIAccessTests.swift
//  DailyJournalUITests
//
//  Server-side enforcement, end to end: the emulator's geminiProxy runs the
//  real Spilr Pro gate (functions/lib/entitlement.js). A user whose free
//  preview is over gets a 402 and the app never auto-presents a paywall for
//  it; the owner is never gated.
//

import XCTest

final class AIAccessTests: SpilrUITestCase {

    func testPreviewEndedUserGetsNoAutoPaywallFromDailyChat() {
        launch(as: .previewEnded, onboardingDone: true)
        assertInMainApp()
        // The 402 on the first AI call is cached silently — no paywall pops on
        // its own anywhere (Home, or on load).
        assertDoesNotAppear("paywall", within: 5)

        openChatFromHome()
        sendChatMessage("Long day. Mostly thinking about the interview.")

        // 402 preview_ended → chat says so honestly; writing is never gated and
        // no paywall appears on its own.
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'keep writing'")).firstMatch
                        .waitForExistence(timeout: 20))
        assertDoesNotAppear("paywall", within: 3)
    }

    func testOwnerNeverSeesThePaywallAndGetsAIReplies() {
        launch(as: .owner)
        walkOnboardingToFirstQuestion()
        tap("onboarding.later")
        assertInMainApp()
        assertDoesNotAppear("paywall", within: 5)

        openChatFromHome()
        sendChatMessage("Testing the owner bypass.")
        XCTAssertTrue(app.staticTexts["What part of that stayed with you most?"].waitForExistence(timeout: 20))
        assertDoesNotAppear("paywall", within: 3)
    }
}
