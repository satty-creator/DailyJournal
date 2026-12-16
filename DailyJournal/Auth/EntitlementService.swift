//
//  EntitlementService.swift
//  DailyJournal
//
//  Thin wrapper around RevenueCat's CustomerInfo so the rest of the app can ask
//  "does this user have Spilr Pro?" without every call site touching the SDK.
//
//  This is a UI-layer convenience only — it does NOT gate AI calls. The real
//  enforcement is server-side: `geminiProxy` (and the server's own AI jobs)
//  check `aiUsage/{uid}` via functions/lib/entitlement.js, which the
//  `revenueCatWebhook` keeps current. A client-side flag can lag the server
//  (e.g. right after a purchase, before the webhook lands) — never trust this
//  for anything a user could exploit, only for what to show.
//
//  `hasProAccess` is what the UI should read. It is true for:
//    - an active `spilr_ai_mood_journal_pro` entitlement (trial or paid)
//    - the founder's accounts (OwnerAccess — mirrored on the server)
//    - DEBUG builds run from Xcode (see TestLaunchConfig), unless disabled
//
//  See REVENUECAT_SETUP.md.
//

import Foundation
import FirebaseAuth
import RevenueCat

@MainActor
final class EntitlementService: ObservableObject {

    static let shared = EntitlementService()
    private init() {
        aiAccessBlockedReason = UserDefaults.standard.string(forKey: Self.aiAccessBlockedReasonKey)
        if let data = UserDefaults.standard.data(forKey: Self.previewStatusKey),
           let s = try? JSONDecoder().decode(PreviewStatus.self, from: data) {
            previewStatus = s
        }
        lastAuthUid = Auth.auth().currentUser?.uid
        observeCustomerInfo()
        observeAuth()
    }

    /// Must match the identifier created in the RevenueCat dashboard
    /// (Product catalog → Entitlements) — see REVENUECAT_SETUP.md — and
    /// `PRO_ENTITLEMENT_ID` in functions/lib/entitlement.js.
    static let proEntitlementId = "spilr_ai_mood_journal_pro"

    /// RevenueCat says the Pro entitlement is active (includes the free trial).
    @Published private(set) var isPro = false
    /// The signed-in account is one of the founder's (OwnerAccess).
    @Published private(set) var isOwner = false
    /// DEBUG-only: set by the UI tests' fixture store after a "purchase".
    @Published private(set) var debugProGranted = false

    /// The reason a paywall-warranting 402 last gave ("preview_ended" / "expired"),
    /// or nil when AI access is believed usable. Persisted so the gate survives a
    /// relaunch — see `canUseAI`. This is a UX cache only, NOT a security boundary:
    /// the server (functions/lib/entitlement.js) still enforces on every call. A
    /// stale "blocked" here only costs one doomed call that re-confirms via 402;
    /// a stale "usable" is caught server-side.
    @Published private(set) var aiAccessBlockedReason: String?

    private static let aiAccessBlockedReasonKey = "aiAccessBlockedReason"

    /// The user's AI preview state, mirrored from the server's `X-Spilr-Preview-*`
    /// headers (see `AIService` + functions/lib/entitlement.js). UX-only, persisted
    /// so Profile is correct on a cold launch before any AI call. Reset on sign-out
    /// / account switch so a second account can't inherit the first's countdown.
    @Published private(set) var previewStatus: PreviewStatus = .notStarted

    private static let previewStatusKey = "previewStatus"

    /// Tracks the signed-in uid so an account *switch* (not a relaunch with the
    /// same user) resets the cached preview.
    private var lastAuthUid: String?

    private var authHandle: AuthStateDidChangeListenerHandle?

    /// What every paywall/upsell decision should read.
    var hasProAccess: Bool {
        isPro || isOwner || debugProGranted || TestLaunchConfig.debugBuildBypassesPaywall
    }

    /// UX-only gate for *proactively* deciding whether to fire an AI call or show
    /// the paywall on tap. False means "we already know this call will 402, so
    /// don't fire it — present the paywall instead". Never a security boundary;
    /// the server remains the real enforcer. Pro/owner/debug always pass.
    var canUseAI: Bool { hasProAccess || aiAccessBlockedReason == nil }

    /// Label for Profile's Pro row.
    var accessLabel: String {
        if isPro || debugProGranted { return "You\u{2019}re on Spilr Pro" }
        if isOwner { return "Spilr Pro \u{00B7} owner access" }
        return "Spilr Pro \u{00B7} debug build"
    }

    /// Refreshes `isPro` from RevenueCat. Call after sign-in and after a
    /// purchase/restore completes, where the UI wants an immediate read
    /// rather than waiting on the stream below to emit. Degrades silently —
    /// a failed read just means the UI shows "Upgrade" a beat longer than
    /// necessary, never the reverse — but the error itself is logged.
    func refresh() async {
        updateOwner(Auth.auth().currentUser)
        do {
            let info = try await Purchases.shared.customerInfo()
            isPro = info.entitlements[Self.proEntitlementId]?.isActive == true
            publishTier()
            if isPro { clearAIAccessBlock(); reflectPaidIfNotOwner() }
        } catch {
            AnalyticsManager.shared.trackError(error, context: "entitlement_refresh_failed")
        }
    }

    /// Called by AIService when the server answers 402. `reason` is the
    /// server's (functions/lib/entitlement.js `decideAccess`):
    ///   preview_ended / expired → the free preview is over: cache the block
    ///   daily_budget / surface_cap → a PAYING user hit today's safety cap
    /// We never auto-present a paywall here. Expiry is surfaced quietly by the
    /// preview-status UI (Mirror "insights paused" line, the one-time Home note,
    /// Profile); the paywall appears only on an explicit gated tap
    /// (`AIService.requireAIAccess`).
    func noteAIBudgetExceeded(reason: String?) {
        guard Self.budgetReasonWarrantsPaywall(reason) else { return }
        // Cache the verdict so every later tap gates proactively (no more doomed
        // calls) and the locked surfaces render without waiting on a 402.
        cacheAIAccessBlock(reason: reason)
    }

    /// Persists the blocked verdict behind `canUseAI`. Pro users are never
    /// blocked (`canUseAI` short-circuits on `hasProAccess`), but we still store
    /// the reason so a later lapse surfaces correctly.
    func cacheAIAccessBlock(reason: String?) {
        guard Self.budgetReasonWarrantsPaywall(reason) else { return }
        aiAccessBlockedReason = reason
        UserDefaults.standard.set(reason, forKey: Self.aiAccessBlockedReasonKey)
    }

    /// Records the preview status read from a `geminiProxy` response's headers
    /// (`AIService.parsePreviewHeaders`). Server truth; overrides local guesses.
    func notePreviewStatus(_ status: PreviewStatus) {
        let old = previewStatus.resolvedState()
        previewStatus = status
        persistPreviewStatus()
        // Funnel events fire on the edge only; the once-guard lives in the
        // AnalyticsManager methods. Owner/paid mutations bypass this path.
        let new = status.resolvedState()
        if PreviewTransitions.started(old: old, new: new) {
            AnalyticsManager.shared.trackAIPreviewStarted()
        }
        if PreviewTransitions.expired(old: old, new: new) {
            AnalyticsManager.shared.trackPreviewExpired()
        }
    }

    private func persistPreviewStatus() {
        if let data = try? JSONEncoder().encode(previewStatus) {
            UserDefaults.standard.set(data, forKey: Self.previewStatusKey)
        }
    }

    /// Sign-out / account switch: a different (or absent) account must not inherit
    /// the previous user's preview countdown.
    private func resetPreviewStatus() {
        previewStatus = .notStarted
        UserDefaults.standard.removeObject(forKey: Self.previewStatusKey)
    }

    /// Clears the cached block — called when the user becomes Pro so a fresh
    /// subscription immediately restores every AI surface.
    func clearAIAccessBlock() {
        guard aiAccessBlockedReason != nil else { return }
        aiAccessBlockedReason = nil
        UserDefaults.standard.removeObject(forKey: Self.aiAccessBlockedReasonKey)
    }

    /// Pure, so it's unit-tested: only "your free preview is over" earns a
    /// paywall. A paying user's daily cap, a surface cap, or a 402 with no
    /// reason (e.g. Mirror Ask's own daily limit) never does.
    nonisolated static func budgetReasonWarrantsPaywall(_ reason: String?) -> Bool {
        reason == "preview_ended" || reason == "expired"
    }

    #if DEBUG
    func debugGrantPro() { debugProGranted = true }
    #endif

    /// Keeps `isPro` current without a manual `refresh()` call, so a renewal
    /// or expiry that happens while the app isn't showing Profile (or the
    /// paywall) is reflected the moment RevenueCat's cache updates. Runs for
    /// the lifetime of the app — this is a singleton that never deinits.
    private func observeCustomerInfo() {
        Task { [weak self] in
            for await info in Purchases.shared.customerInfoStream {
                let active = info.entitlements[Self.proEntitlementId]?.isActive == true
                self?.isPro = active
                self?.publishTier()
                if active { self?.clearAIAccessBlock(); self?.reflectPaidIfNotOwner() }
            }
        }
    }

    private func observeAuth() {
        updateOwner(Auth.auth().currentUser)
        authHandle = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            Task { @MainActor in self?.handleAuthChange(user) }
        }
    }

    /// Resets the cached preview only when the signed-in account actually changes
    /// (sign-out or switch) — a relaunch with the same user keeps the persisted
    /// status. Then refreshes owner state.
    private func handleAuthChange(_ user: User?) {
        let uid = user?.uid
        if uid != lastAuthUid {
            lastAuthUid = uid
            resetPreviewStatus()
        }
        updateOwner(user)
    }

    private func updateOwner(_ user: User?) {
        isOwner = OwnerAccess.isOwner(email: user?.email, uid: user?.uid)
        publishTier()
        if isOwner, previewStatus.state != .owner {
            previewStatus = PreviewStatus(state: .owner)
            persistPreviewStatus()
        }
    }

    /// Reflect an active paid subscription locally so Profile reads "You're on
    /// Spilr Pro" before the next AI call's headers confirm it. Keeps any plan /
    /// renewal detail already cached.
    /// Segmentation user property (owner > pro > free). Called wherever owner or
    /// pro status resolves, including auth changes via `updateOwner`.
    private func publishTier() {
        let tier = isOwner ? "owner" : (hasProAccess ? "pro" : "free")
        AnalyticsManager.shared.setTier(tier)
    }

    private func reflectPaidIfNotOwner() {
        guard !isOwner else { return }
        previewStatus = PreviewStatus(state: .paid, planLabel: previewStatus.planLabel, renewsAt: previewStatus.renewsAt)
        persistPreviewStatus()
    }
}
