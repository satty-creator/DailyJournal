//
//  OnboardingPaywallTests.swift
//  DailyJournalUITests
//
//  Onboarding no longer presents a Spilr Pro paywall. A completed guided
//  first entry ends on the Second Look payoff and then lands on Home,
//  uninterrupted. Subscription plans stay reachable in Profile, and the
//  contextual paywall still shows on an explicit gated tap — neither is
//  covered here.
//

import XCTest

final class OnboardingPaywallTests: SpilrUITestCase {

    /// Skipping the guided first entry goes straight to Today — no paywall.
    func testSkippingTheFirstEntryGoesHomeWithoutPaywall() {
        launch(as: .onboardingLater)
        walkOnboardingToFirstQuestion()
        tap("onboarding.later")

        assertInMainApp()
        assertDoesNotAppear("paywall", within: 3)
    }

    /// The full guided-entry path: onboarding intake → guided first entry →
    /// weave → save → Second look → Home. No paywall anywhere.
    func testCompletingTheGuidedFirstEntryEndsOnSecondLookThenHome() {
        launch(as: .onboardingChat)
        walkOnboardingToFirstQuestion()
        tap("onboarding.answer")

        let secondLookContinue = completeGuidedFirstEntry(before: 7, after: 4)
        XCTAssertTrue(secondLookContinue.waitForExistence(timeout: 20), "Second look never appeared")
        // The delta eased (7 → 4), so the payoff's delta line should show.
        XCTAssertTrue(app.staticTexts["You came in at 7, you're leaving at 4."].waitForExistence(timeout: 5))
        secondLookContinue.tap()

        // Lands on Home directly — the onboarding paywall was removed.
        assertInMainApp()
        assertDoesNotAppear("paywall", within: 3)
    }

    /// Declining AI during onboarding still completes: no "SPILR ASKS" label
    /// backed by a model call, no AI bullets on Second look, but the entry
    /// still saves and the delta line still shows (it's the user's own
    /// numbers, not generated text). Still no paywall.
    func testLocalOnlyConsentStillCompletesTheGuidedEntry() {
        launch(as: .onboardingChat)
        walkOnboardingToFirstQuestion(declineAI: true)
        tap("onboarding.answer")

        let secondLookContinue = completeGuidedFirstEntry(before: 6, after: 2)
        XCTAssertTrue(secondLookContinue.waitForExistence(timeout: 20), "Second look never appeared")
        XCTAssertTrue(app.staticTexts["You came in at 6, you're leaving at 2."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["WHAT YOU WROTE"].waitForExistence(timeout: 20),
                      "Local-only consent should fall back to the user's own words, never generated bullets")
        secondLookContinue.tap()

        assertInMainApp()
        assertDoesNotAppear("paywall", within: 3)
    }

    /// Backing out of the guided entry without saving doesn't finish
    /// onboarding — no paywall, and the first-entry card is still there.
    func testExitingTheGuidedEntryWithoutSavingDoesNotQueueThePaywall() {
        launch(as: .onboardingChat)
        walkOnboardingToFirstQuestion()
        tap("onboarding.answer")

        tap("scale.5")
        // Exit immediately via the X button with an answer already given —
        // triggers the confirm alert.
        app.buttons.matching(NSPredicate(format: "label == 'Exit exercise'")).firstMatch.tap()
        app.buttons["Discard answers"].tap()

        assertAppears("onboarding.later")
        assertDoesNotAppear("paywall", within: 2)
    }

    /// Completing the first entry never shows the paywall, and a relaunch
    /// without resetting state still shows none.
    func testCompletingTheFirstEntryNeverShowsThePaywall() {
        launch(as: .onboardingLater)
        walkOnboardingToFirstQuestion()
        tap("onboarding.answer")
        completeGuidedFirstEntry().tap()
        assertInMainApp()
        assertDoesNotAppear("paywall", within: 4)

        // Relaunch WITHOUT resetting state — still no paywall.
        app.terminate()
        let again = XCUIApplication()
        again.launchArguments = ["-UITests", "-UseFirebaseEmulator", "-UITestFixturePaywall",
                                 "-DisableDebugProBypass",
                                 "-UITestSignIn", "\(E2EAccount.onboardingLater.rawValue):\(E2EAccount.password)"]
        again.launch()
        app = again
        assertInMainApp()
        assertDoesNotAppear("paywall", within: 4)
    }
}
