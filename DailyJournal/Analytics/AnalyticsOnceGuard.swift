//
//  AnalyticsOnceGuard.swift
//  DailyJournal
//
//  Fires "first-time" analytics events exactly once per install. `claim`
//  returns true the first time a key is seen (persisting it), false after —
//  so a milestone like `first_entry_saved` logs on the first save and never
//  again, even though its call site runs on every save.
//

import Foundation

enum AnalyticsOnceGuard {
    /// Returns `true` the first time `key` is claimed and records it; `false`
    /// on every later call. Namespaced keys live under `spilr.analytics.`.
    static func claim(_ key: String, in defaults: UserDefaults = .standard) -> Bool {
        if defaults.bool(forKey: key) { return false }
        defaults.set(true, forKey: key)
        return true
    }
}
