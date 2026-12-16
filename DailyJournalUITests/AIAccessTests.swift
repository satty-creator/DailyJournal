//
//  AIAccessTests.swift
//  DailyJournalUITests
//
//  Server-side enforcement, end to end: the emulator's geminiProxy runs the
//  real Spilr Pro gate (functions/lib/entitlement.js). A user whose free
//  preview is over gets a 402. The app never auto-presents a paywall for
//  that — the chat shows an inline "keep writing" notice and an unlock
//  button, and the paywall appears only when the user taps unlock. The owner
//  is never gated.
//

import XCTest

final class AIAccessTests: SpilrUITestCase {

    func testPreviewEndedUserGetsNoAutoPaywallButCanUnlockFromChat() {
        launch(as: .previewEnded, onboardingDone: true)
        assertInMainApp()

        // The 402 on the first AI call is cached silently — no paywall pops on
        // its own anywhere (Home, or on load).
        assertDoesNotAppear("paywall", within: 5)

        openChatFromHome()
        sendChatMessage("Long day. Mostly thinking about the interview.")

        // 402 preview_ended → inline notice, not a paywall. The notice says the
        // preview ended but writing continues ("keep writing").
        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'keep writing'")).firstMatch
                .waitForExistence(timeout: 20),
            "Expected the inline preview-ended notice, not an auto-paywall")
        assertDoesNotAppear("paywall", within: 2)

        // The explicit path is retained: tapping unlock presents the paywall.
        app.buttons["Unlock replies with Spilr Pro"].firstMatch.tap()
        assertAppears("paywall.headline", timeout: 10)
        XCTAssertTrue(app.staticTexts["Your free preview has ended."].exists)
        tap("paywall.notYet", timeout: 5)
        assertInMainApp()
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
