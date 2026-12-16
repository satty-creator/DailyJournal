//
//  PreviewTransitions.swift
//  DailyJournal
//
//  Pure edge predicates for the AI-preview analytics events, so they fire on
//  the transition — not on every status refresh that merely re-reports it.
//

enum PreviewTransitions {
    /// Edge into an active preview.
    static func started(old: PreviewState, new: PreviewState) -> Bool {
        old != .active && new == .active
    }

    /// Edge into ended, only from a preview origin — never for paid/owner.
    static func expired(old: PreviewState, new: PreviewState) -> Bool {
        new == .ended && (old == .active || old == .notStarted)
    }
}
