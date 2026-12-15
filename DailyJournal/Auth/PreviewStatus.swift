//
//  PreviewStatus.swift
//  DailyJournal
//
//  The client's view of the user's AI preview, mirrored from the server's
//  `X-Spilr-Preview-*` response headers (see functions/lib/entitlement.js
//  `previewStatusFor`). Pure value types with no Firebase/RevenueCat in them,
//  so the display rules — days left, the 48h window, the exact copy per state
//  — are unit-testable the way PaywallModels/PaywallCopy are.
//
//  This is UX only. AI access is enforced server-side; a stale status here
//  costs at most one 402 that re-confirms the truth.
//

import Foundation

/// Mirrors the server's `X-Spilr-Preview-State` values verbatim.
enum PreviewState: String, Codable, Equatable {
    case notStarted = "not_started"
    case active
    case ended
    case paid
    case owner
}

/// The cached preview status. `endsAt` is set only for a started free preview
/// (active or ended); `planLabel`/`renewsAt` only for a paid subscriber when the
/// server sends them (today it doesn't — see the Task 2 ruling — but the copy
/// helpers already support them).
struct PreviewStatus: Codable, Equatable {
    var state: PreviewState
    var endsAt: Date?
    var planLabel: String?
    var renewsAt: Date?

    init(state: PreviewState, endsAt: Date? = nil, planLabel: String? = nil, renewsAt: Date? = nil) {
        self.state = state
        self.endsAt = endsAt
        self.planLabel = planLabel
        self.renewsAt = renewsAt
    }

    /// The default / reset value — what a signed-out or never-used-AI client shows.
    static let notStarted = PreviewStatus(state: .notStarted)

    /// The state as it actually is at `now`: a cached `active` whose end date has
    /// since passed reads as `ended`, so Profile/Mirror are correct offline and
    /// across a multi-day gap without a fresh AI call.
    func resolvedState(now: Date = Date()) -> PreviewState {
        if let endsAt, endsAt < now { return .ended }
        return state
    }

    /// Whole days left in an active preview (rounded up — "ends in 2.5 days" reads
    /// as "3 days left"), or nil when not actively previewing.
    func daysRemaining(now: Date = Date()) -> Int? {
        guard resolvedState(now: now) == .active, let endsAt else { return nil }
        return max(0, Int(ceil(endsAt.timeIntervalSince(now) / 86_400)))
    }

    /// True only in the final 48 hours of an active preview — Mirror's one quiet
    /// heads-up appears only inside this window.
    func isWithinFinal48h(now: Date = Date()) -> Bool {
        guard resolvedState(now: now) == .active, let endsAt else { return false }
        let secondsLeft = endsAt.timeIntervalSince(now)
        return secondsLeft >= 0 && secondsLeft <= 48 * 3_600
    }
}
