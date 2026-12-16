# Growth & Retention Analytics — Design (client events, pass 1)

**Date:** 2026-12-16
**Status:** Awaiting approval
**Branch:** feature/ai-preview-transparency (or a new analytics branch)

## Intent / why

We want a funnel we can actually read: acquisition → activation → engagement
→ retention → the start of monetisation, in GA4/Firebase. Today the catalog is
rich but has gaps at the exact milestones a growth review asks about (first
entry, first reflection, preview start/expiry, reminders). This pass closes the
**client-side** gaps so those funnels compute in reporting.

## Scope (decided with the user)

- **Client events only.** No server infra this pass.
- **Keep existing event names**; map them to the spec's labels in GA4/BigQuery
  reporting (preserves historical continuity — no renames).

### Non-goals (explicitly deferred to later passes)

- Subscription lifecycle (`subscription_trial_started`, `first_payment_received`,
  `subscription_renewed`, `subscription_cancelled`) — needs a RevenueCat webhook
  / App Store Server Notifications → Cloud Function. Separate server sub-project.
- AI cost per user / per feature — server-side per-surface token logging + export.
  Separate server sub-project.
- `first_pattern_viewed` — the pattern-callback engine was cut (CLAUDE.md: Pattern
  dir is crisis-gate only). No live "pattern" surface to fire it from. If wanted,
  the nearest live analogue is `mirror_hypothesis_viewed`; left out pending a call.
- Event renames.

## Already captured (no work)

`signup_completed`, `onboarding_started`, `onboarding_completed`,
`daily_chat_started`, `weekly_letter_opened`, `paywall_dismissed`; `country`
(GA4 auto). Mapped-not-renamed: `journal_entry_saved`=`entry_created`,
`paywall_viewed`=`paywall_shown`, `mirror_question_asked`=`mirror_ask_used`,
`mirror_viewed`=`screen_view(screen=mirror)`.

## Approach

Extend the existing pattern — a `case` in `AnalyticsEvent`, a `track…()`
convenience on `AnalyticsManager`, fired at the one right call site. Follow the
house rules already in `AnalyticsManager`: params are counts/enums/flags only,
never entry text, names, or prompts; flags go through `flag(_:)`; reserved GA4
prefixes avoided.

**"First-time" events** use a `UserDefaults` once-flag so they fire exactly once
per install, set in the same call that logs.

## New events → call site → params

| Event (raw) | Fires at | Params | Once-guard |
|---|---|---|---|
| `onboarding_skipped` | `OnboardingView.finishOnboarding(wroteEntry:false)` | — | no |
| `first_entry_saved` | `EntryEnrichment.run` (the shared post-save tail, beside `trackEntryCreated`) | `session_type`, `ai_available` | `spilr.analytics.firstEntrySaved` |
| `first_reflection_viewed` | both reflection surfaces: `SecondLookView` (bullets appear) and `JournalEditorView:475` (beside `aiInsightsViewed`) | `source` (onboarding/editor) | `spilr.analytics.firstReflectionViewed` |
| `ai_preview_started` | `EntitlementService.notePreviewStatus` when state → `.active` | — | `spilr.analytics.aiPreviewStarted` |
| `preview_expired` | `EntitlementService.notePreviewStatus` when resolved state → `.ended` | — | `spilr.analytics.previewExpired` |
| `template_completed` | `TemplateRunnerViewModel` successful finish (beside its `EntryEnrichment.run`) | `template_id`, `step_count` | no |
| `reminder_enabled` | `PushNotificationManager.requestAuthorization` completion when `granted == true` | — | `spilr.analytics.reminderEnabled` |

## User properties (for segmentation)

- `source` — acquisition channel. Set in `trackAttributionSelected` (self-report)
  and, when available, from the ASC campaign `ct` token at launch. Enables
  "conversion by acquisition source" in reporting.
- `tier` — `owner` / `pro` / `free`. Set in `EntitlementService` wherever `isPro`
  / owner / paid resolves (`refresh`, `observeCustomerInfo`, owner/paid setters).
  First step toward "Apple-trial vs paying"; the trial sub-state is deferred to
  the subscription-lifecycle sub-project.

## Derived metrics — enabled, computed in reporting (no code)

Once the events above exist, these are GA4/BigQuery queries over event
timestamps/properties, not app code:
- Time signup→first entry (`signup_completed` → `first_entry_saved`).
- Time first entry→first reflection (`first_entry_saved` → `first_reflection_viewed`).
- Unique journaling days (distinct days with `entry_created`).
- Conversion by source (`source` property × `paywall_purchased`).

## Privacy

Requirement: exclude journal content, reflections, names, emotional details,
sensitive prompts. Audit confirms the obvious risks are already clean
(`journal_searched` logs `query_length` only; `feedback_sent` has no params).
Implementation will scan every `logEvent` param in the suite and assert
counts/enums/flags only — documented as a checklist item, with any offender
reduced to a non-identifying shape.

## What's left to the builder

- Exact `template_completed` finish point inside `TemplateRunnerViewModel` (one
  success path; builder picks it beside the existing `EntryEnrichment.run`).
- ASC `ct` token read for `source` at launch (reuse existing campaign-attribution
  plumbing; if not readily available, ship self-report only and note it).

## Testing

Pure once-guard logic is unit-testable (standalone-verifiable). Call-site wiring
is verified by `xcodebuild build`. The `DailyJournalTests` XCTest runner can't
execute in this environment (pre-existing), so Swift test *runs* happen in Xcode.
