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

    /// Build from the server's `X-Spilr-Preview-*` headers. `lookup` returns a
    /// header value by name (case-insensitive at the HTTPURLResponse layer).
    /// Returns nil when the state header is absent or unrecognised, so a response
    /// without preview headers (503, non-proxy) leaves the cached status untouched.
    /// Pure, so it's unit-testable without the networking stack.
    static func fromHeaders(_ lookup: (String) -> String?) -> PreviewStatus? {
        guard let raw = lookup("X-Spilr-Preview-State"),
              let state = PreviewState(rawValue: raw) else { return nil }
        func date(_ field: String) -> Date? {
            guard let s = lookup(field), let ms = Double(s) else { return nil }
            return Date(timeIntervalSince1970: ms / 1000)
        }
        return PreviewStatus(
            state: state,
            endsAt: date("X-Spilr-Preview-Ends-At"),
            planLabel: lookup("X-Spilr-Plan"),
            renewsAt: date("X-Spilr-Renews-At")
        )
    }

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

/// The exact strings each surface shows. Pure and unit-tested, the way
/// `PaywallCopy` is — these are the lines the user reads, so they're pinned.
enum PreviewStatusCopy {

    private static let endsFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "d MMM"; return f
    }()
    private static let renewsFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "d MMM yyyy"; return f
    }()

    /// One Profile row, four states. `isManage` true ⇒ the action manages an
    /// existing subscription; false ⇒ it opens the paywall.
    struct ProfileRow: Equatable {
        let title: String
        let subtitle: String?
        let action: String
        let isManage: Bool
    }

    static func profile(_ s: PreviewStatus, now: Date = Date()) -> ProfileRow {
        switch s.resolvedState(now: now) {
        case .notStarted:
            return ProfileRow(title: "14-day AI preview",
                              subtitle: "Starts when you first use AI.",
                              action: "Explore Spilr Pro", isManage: false)
        case .active:
            let n = s.daysRemaining(now: now) ?? 0
            let subtitle = s.endsAt.map { "Ends \(endsFmt.string(from: $0)) · Writing stays free" }
            return ProfileRow(title: "AI preview · \(n) day\(n == 1 ? "" : "s") left",
                              subtitle: subtitle,
                              action: "Explore Spilr Pro", isManage: false)
        case .ended:
            return ProfileRow(title: "AI preview ended",
                              subtitle: "Your journal stays free.",
                              action: "Explore Spilr Pro", isManage: false)
        case .paid:
            let subtitle: String?
            if let plan = s.planLabel, let renews = s.renewsAt {
                subtitle = "\(plan.capitalized) · renews \(renewsFmt.string(from: renews))"
            } else if let renews = s.renewsAt {
                subtitle = "Renews \(renewsFmt.string(from: renews))"
            } else {
                subtitle = nil
            }
            return ProfileRow(title: "You're on Spilr Pro", subtitle: subtitle,
                              action: "Manage subscription", isManage: true)
        case .owner:
            return ProfileRow(title: "You're on Spilr Pro", subtitle: nil,
                              action: "Manage subscription", isManage: true)
        }
    }

    /// The one secondary-text line under the Mirror heading, or nil to show
    /// nothing. Active shows a quiet end date only in the final 48h; ended shows
    /// a tappable "insights paused" line (→ Pro); paid/owner/not-started show
    /// nothing. `lastUpdate` is the most recent generated Mirror content date.
    static func mirrorLine(_ s: PreviewStatus, now: Date = Date(), lastUpdate: Date?) -> (text: String, tappable: Bool)? {
        switch s.resolvedState(now: now) {
        case .active:
            guard s.isWithinFinal48h(now: now), let endsAt = s.endsAt else { return nil }
            return ("AI preview ends \(endsFmt.string(from: endsAt))", false)
        case .ended:
            if let lastUpdate {
                return ("AI insights paused · Updated \(endsFmt.string(from: lastUpdate))", true)
            }
            return ("AI insights paused", true)
        case .notStarted, .paid, .owner:
            return nil
        }
    }

    /// Whether to show the one-time "preview ended, writing stays free" note.
    /// True only once: the preview has ended and we haven't shown it before.
    static func shouldShowEndedNote(_ s: PreviewStatus, now: Date = Date(), alreadyShown: Bool) -> Bool {
        s.resolvedState(now: now) == .ended && !alreadyShown
    }
}
