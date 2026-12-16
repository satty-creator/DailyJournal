# Growth & Retention Analytics (client events, pass 1) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Capture the client-side growth/retention events and user properties the funnel needs, extending the existing Firebase-Analytics catalog.

**Architecture:** Add `AnalyticsEvent` cases + `track…()` convenience methods on `AnalyticsManager`, fired at one call site each. "First-time" events dedupe through a small pure `AnalyticsOnceGuard` over `UserDefaults`. Preview start/expiry fire from `EntitlementService.notePreviewStatus` via pure transition predicates. Two user properties (`source`, `tier`) for segmentation.

**Tech Stack:** Swift, SwiftUI, FirebaseAnalytics.

**Spec:** docs/superpowers/specs/2026-12-16-growth-retention-analytics-design.md

## Global Constraints

- Analytics goes through `AnalyticsManager` / `Analytics.logEvent`. Never call Firebase directly from feature code.
- **Privacy:** event params are counts, enums, booleans (via `flag(_:)`) only — never entry text, names, emotional detail, or prompts.
- **No renames:** existing event names stay. New events use exactly these raw strings: `onboarding_skipped`, `first_entry_saved`, `first_reflection_viewed`, `ai_preview_started`, `preview_expired`, `template_completed`, `reminder_enabled`.
- Avoid GA4 reserved prefixes (`firebase_`, `google_`, `ga_`).
- Analytics is fire-and-forget: never block UI or AI on a log call.
- "Once per install" events fire exactly once, guarded by a `UserDefaults` key under the `spilr.analytics.` namespace.

## Review Focus

- A once-event fires more than once — wrong/missing guard key, or guard checked after the log. (Pinned: Task 1 `AnalyticsOnceGuard.claim` dedup test.)
- `ai_preview_started` / `preview_expired` fire on the wrong transition — e.g. on every header refresh while already active, not just the edge. (Pinned: Task 4 transition-predicate tests.)
- `preview_expired` fires for a user who was never on preview — owner/paid whose status resolves `.ended`/`.owner`/`.paid`. (Pinned: Task 4 predicate test — expired only on active/not_started → ended.)
- A param leaks raw text (privacy) — any new or existing event carrying a string the user typed. (Pinned: Task 6 param-shape audit.)
- `tier` user property goes stale — not updated on a lapse, sign-out, or account switch, so events mis-segment. (Pinned: Task 5 — set on every `isPro`/owner/paid resolution and on auth change.)

---

### Task 1: AnalyticsManager foundation — events, once-guard, convenience methods

**Files:**
- Modify: `DailyJournal/Analytics/AnalyticsManager.swift`
- Create: `DailyJournal/Analytics/AnalyticsOnceGuard.swift`
- Test: `DailyJournalTests/AnalyticsOnceGuardTests.swift`

**Interfaces:**
- Produces:
  - `enum AnalyticsOnceGuard { static func claim(_ key: String, in defaults: UserDefaults = .standard) -> Bool }` — returns `true` the first time a key is seen and persists it, `false` after.
  - New `AnalyticsEvent` cases: `onboardingSkipped`, `firstEntrySaved`, `firstReflectionViewed`, `aiPreviewStarted`, `previewExpired`, `templateCompleted`, `reminderEnabled` (raw values per Global Constraints).
  - `AnalyticsManager.trackFirstEntrySavedOnce(sessionType:aiAvailable:)`, `trackFirstReflectionViewedOnce(source:)`, `trackOnboardingSkipped()`, `trackTemplateCompleted(templateId:stepCount:)`, `trackReminderEnabledOnce()`, `trackAIPreviewStarted()`, `trackPreviewExpired()`.
  - `AnalyticsManager.setUserProperty` already exists; reused in Task 5.

- [ ] **Step 1: Write the failing test** for the once-guard, using an isolated suite so it never touches real defaults.

```swift
final class AnalyticsOnceGuardTests: XCTestCase {
    private var defaults: UserDefaults!
    override func setUp() { defaults = UserDefaults(suiteName: "once.guard.test")!; defaults.removePersistentDomain(forName: "once.guard.test") }

    func testClaimReturnsTrueOnceThenFalse() {
        XCTAssertTrue(AnalyticsOnceGuard.claim("spilr.analytics.firstEntrySaved", in: defaults))
        XCTAssertFalse(AnalyticsOnceGuard.claim("spilr.analytics.firstEntrySaved", in: defaults))
        XCTAssertFalse(AnalyticsOnceGuard.claim("spilr.analytics.firstEntrySaved", in: defaults))
    }

    func testDistinctKeysAreIndependent() {
        XCTAssertTrue(AnalyticsOnceGuard.claim("a", in: defaults))
        XCTAssertTrue(AnalyticsOnceGuard.claim("b", in: defaults))
    }
}
```

- [ ] **Step 2: Run it (standalone swiftc harness against `AnalyticsOnceGuard.swift`, since the XCTest runner can't execute here) — verify it fails** (type not defined).

- [ ] **Step 3: Implement `AnalyticsOnceGuard`** — `claim` returns `false` if `defaults.bool(forKey:)` is already true, else sets it true and returns `true`.

- [ ] **Step 4: Add the 7 `AnalyticsEvent` cases** (raw strings per Global Constraints) and the 7 `track…()` convenience methods. The `…Once` variants call `AnalyticsOnceGuard.claim` and only `logEvent` on `true`.

- [ ] **Step 5: Verify** — standalone harness passes; `xcodebuild build` succeeds.

Run: `xcodebuild build -scheme DailyJournal -destination 'platform=iOS Simulator,name=iPhone 17' -quiet`
Expected: BUILD SUCCEEDED

- [ ] **Step 6: Commit** `feat(analytics): event cases + once-guard foundation`.

---

### Task 2: Activation milestones — first_entry_saved, first_reflection_viewed

**Files:**
- Modify: `DailyJournal/Journal/EntryEnrichment.swift` (inside the `if let sessionType` block beside `trackEntryCreated`, ~lines 68-77)
- Modify: `DailyJournal/Onboarding/SecondLookView.swift` (the `else if !insights.bullets.isEmpty` branch, ~lines 129-138)
- Modify: `DailyJournal/Journal/JournalEditorView.swift:476` (inside the `if hasInsights` block, beside `aiInsightsViewed`)
- Optional: `DailyJournal/Onboarding/OnboardingView.swift` `FirstEntryCelebrationSheet` (same `EntryInsightsObserver`/`SpilrHeardCard`) — hook with `source: "onboarding"` so a user who skips the guided entry and writes from Home still counts their first reflection.

**Interfaces:**
- Consumes: `AnalyticsManager.trackFirstEntrySavedOnce(sessionType: String, aiAvailable: Bool)`, `trackFirstReflectionViewedOnce(source: String)` (Task 1).

- [ ] **Step 1:** In `EntryEnrichment.run`, **inside the same `if let sessionType { … }` block** where `trackEntryCreated(...)` is called (so it inherits the "genuinely new entry + known session type" gate), add `AnalyticsManager.shared.trackFirstEntrySavedOnce(sessionType: sessionType.analyticsName, aiAvailable: AIService.shared.isAIAvailable)`.
- [ ] **Step 2:** In `SecondLookView`, in the `else if !insights.bullets.isEmpty { SpilrHeardCard(...) }` branch (a `@ViewBuilder` — a bare call won't compile), attach `.onAppear { AnalyticsManager.shared.trackFirstReflectionViewedOnce(source: "onboarding") }` to the `SpilrHeardCard`. Hook on card-appear, never on view construction.
- [ ] **Step 3:** At `JournalEditorView.swift:476`, **inside the `if hasInsights` block** beside `logEvent(.aiInsightsViewed)`, add `AnalyticsManager.shared.trackFirstReflectionViewedOnce(source: "editor")`.
- [ ] **Step 4: Verify** — `xcodebuild build` succeeds.
Run: `xcodebuild build -scheme DailyJournal -destination 'platform=iOS Simulator,name=iPhone 17' -quiet`
Expected: BUILD SUCCEEDED
- [ ] **Step 5: Commit** `feat(analytics): first_entry_saved + first_reflection_viewed`.

---

### Task 3: Onboarding & template — onboarding_skipped, template_completed

**Files:**
- Modify: `DailyJournal/Onboarding/OnboardingView.swift` (`finishOnboarding`)
- Modify: `DailyJournal/Home/TemplateRunnerViewModel.swift` (success finish, beside its `EntryEnrichment.run`)

**Interfaces:**
- Consumes: `AnalyticsManager.trackOnboardingSkipped`, `trackTemplateCompleted` (Task 1).

- [ ] **Step 1:** In `finishOnboarding(wroteEntry:)`, when `wroteEntry == false`, call `AnalyticsManager.shared.trackOnboardingSkipped()`. (Keep the existing `trackOnboardingCompleted(...)` call; skipped is the distinct milestone.)
- [ ] **Step 2:** In `TemplateRunnerViewModel`, at the one success path where the run finishes and `EntryEnrichment.run` is invoked, call `trackTemplateCompleted(templateId: <the run's template id>, stepCount: <steps>)` — identifiers only, no content.
- [ ] **Step 3: Verify** — `xcodebuild build` succeeds.
Run: `xcodebuild build -scheme DailyJournal -destination 'platform=iOS Simulator,name=iPhone 17' -quiet`
Expected: BUILD SUCCEEDED
- [ ] **Step 4: Commit** `feat(analytics): onboarding_skipped + template_completed`.

---

### Task 4: Preview lifecycle — ai_preview_started, preview_expired

**Files:**
- Create: `DailyJournal/Analytics/PreviewTransitions.swift`
- Modify: `DailyJournal/Auth/EntitlementService.swift` (`notePreviewStatus`)
- Test: `DailyJournalTests/PreviewTransitionsTests.swift`

**Interfaces:**
- Consumes: `PreviewState` (`DailyJournal/Auth/PreviewStatus.swift`), `AnalyticsManager.trackAIPreviewStarted`, `trackPreviewExpired`, `AnalyticsOnceGuard`.
- Produces:
  - `enum PreviewTransitions { static func started(old: PreviewState, new: PreviewState) -> Bool; static func expired(old: PreviewState, new: PreviewState) -> Bool }`
  - `started` == `old != .active && new == .active`.
  - `expired` == `new == .ended && (old == .active || old == .notStarted)` — never for `.owner`/`.paid` origins.

- [ ] **Step 1: Write the failing tests** for the predicates:

```swift
func testStartedOnlyOnEdgeIntoActive() {
    XCTAssertTrue(PreviewTransitions.started(old: .notStarted, new: .active))
    XCTAssertFalse(PreviewTransitions.started(old: .active, new: .active)) // refresh, not an edge
    XCTAssertFalse(PreviewTransitions.started(old: .active, new: .ended))
}
func testExpiredOnlyFromAPreviewOrigin() {
    XCTAssertTrue(PreviewTransitions.expired(old: .active, new: .ended))
    XCTAssertTrue(PreviewTransitions.expired(old: .notStarted, new: .ended))
    XCTAssertFalse(PreviewTransitions.expired(old: .paid, new: .ended))
    XCTAssertFalse(PreviewTransitions.expired(old: .ended, new: .ended)) // already expired
}
```

- [ ] **Step 2: Run (standalone harness against `PreviewTransitions.swift` + `PreviewStatus.swift`) — verify it fails.**
- [ ] **Step 3: Implement `PreviewTransitions`.**
- [ ] **Step 4:** In `notePreviewStatus(_:)`, capture `old = previewStatus.resolvedState(now:)` before the `previewStatus = status` assignment (it's a readable `@Published` field), compute `new = status.resolvedState(now:)` after; `if PreviewTransitions.started(old: old, new: new) { AnalyticsManager.shared.trackAIPreviewStarted() }` and `if PreviewTransitions.expired(old: old, new: new) { AnalyticsManager.shared.trackPreviewExpired() }`. The once-guard lives **inside** those methods (single source of truth), so the call site only applies the edge predicate.
  - **Known limitation (document, not a bug):** `notePreviewStatus` is driven only by a `geminiProxy` response (`AIService.swift:211-213`, for both 200 and 402). A preview that lapses purely by elapsed time fires `preview_expired` on the *next* AI response, not at the wall-clock instant. Acceptable for client-only scope. Owner/paid mutations go through `updateOwner`/`reflectPaidIfNotOwner`, which bypass `notePreviewStatus`, so they can never trip these hooks.
- [ ] **Step 5: Verify** — standalone passes; `xcodebuild build` succeeds.
Run: `xcodebuild build -scheme DailyJournal -destination 'platform=iOS Simulator,name=iPhone 17' -quiet`
Expected: BUILD SUCCEEDED
- [ ] **Step 6: Commit** `feat(analytics): ai_preview_started + preview_expired`.

---

### Task 5: reminder_enabled + user properties (source, tier)

**Files:**
- Modify: `DailyJournal/Notifications/PushNotificationManager.swift` (`requestAuthorization` completion)
- Modify: `DailyJournal/Analytics/AnalyticsManager.swift` (`trackAttributionSelected` sets `source`; a `setTier(_:)` helper)
- Modify: `DailyJournal/Auth/EntitlementService.swift` (set `tier` on every resolution + auth change)

**Interfaces:**
- Consumes: `AnalyticsManager.trackReminderEnabledOnce`, `setUserProperty`.
- Produces: `AnalyticsManager.setTier(_ tier: String)` → `setUserProperty(tier, forName: "tier")`.

- [ ] **Step 1:** In `requestAuthorization`'s completion (`PushNotificationManager.swift:71-82`, a background closure), in the `granted == true` path beside the existing `guard granted`, call `AnalyticsManager.shared.trackReminderEnabledOnce()`. Mirror the existing `trackError(...)` calls in that same closure (lines 73/76) for the `@MainActor` hop — established pattern, no new concurrency risk.
- [ ] **Step 2:** In `trackAttributionSelected(channel:)`, also `setUserProperty(channel, forName: "source")`. (If an ASC `ct` token is readily available at launch, set it there too; otherwise self-report only — builder's call per the spec.)
- [ ] **Step 3:** Add `setTier(_:)` → `setUserProperty(tier, forName: "tier")`; call it from `EntitlementService` at every resolution point — `refresh()` (105), `observeCustomerInfo()` (183), `updateOwner(_:)` (208), `reflectPaidIfNotOwner()` (219), and `handleAuthChange(_:)` (199). Mapping: owner → `"owner"`; `isPro` (incl. `debugProGranted`/`TestLaunchConfig.debugBuildBypassesPaywall`) → `"pro"`; else `"free"`.
- [ ] **Step 4: Verify** — `xcodebuild build` succeeds.
Run: `xcodebuild build -scheme DailyJournal -destination 'platform=iOS Simulator,name=iPhone 17' -quiet`
Expected: BUILD SUCCEEDED
- [ ] **Step 5: Commit** `feat(analytics): reminder_enabled + source/tier user properties`.

---

### Task 6: Privacy param audit

**Files:**
- Modify (only if an offender is found): wherever a `logEvent` param carries a string the user typed.

- [ ] **Step 1:** Enumerate every `logEvent(...)` / `Analytics.logEvent(...)` call and its params across the app.
- [ ] **Step 2:** For each param, assert the value is a count, enum, bool, duration, or other non-identifying scalar — never entry text, a name, emotional detail, or a prompt. Record the list in the ledger.
- [ ] **Step 3:** Reduce any offender to a non-identifying shape (e.g. a length or category), matching `journal_searched`'s `query_length` precedent.
- [ ] **Step 4: Verify** — if any code changed, `xcodebuild build` succeeds; otherwise record "audit clean, no changes".
- [ ] **Step 5: Commit** (only if changes) `chore(analytics): privacy param audit`.

---

## Self-review notes

- Spec coverage: all 7 client events + 2 user properties + privacy requirement map to Tasks 1–6. Deferred items (subscription lifecycle, AI cost, renames, first_pattern_viewed) are out of scope by the approved design.
- Type consistency: `AnalyticsOnceGuard.claim`, `PreviewTransitions.started/expired`, and the `track…()` signatures are used with the same names/types in Tasks 2–5 as defined in Tasks 1/4.
- Review Focus: each line is pinned to a test (Tasks 1, 4) or the audit (Task 6); wiring-only call sites are covered by build + the once-guard/predicate unit tests.
