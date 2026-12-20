import Foundation

/// Typed access to every `UserDefaults` setting QuotaWarmer persists. Key
/// strings are part of the on-disk format (existing installs, `@AppStorage`
/// in the Settings views, the Keychain-free account cleanup in `removeAccount`)
/// and must never change; `scripts/accounts-history-regression.swift` pins them.
///
/// Self-contained on purpose: it is compiled into the regression suites
/// (`QuotaWarmerCore` in Package.swift), so it must not depend on app-only code.
///
/// `@unchecked Sendable`: the only stored property is a `UserDefaults`, which
/// is documented as thread-safe.
struct AppSettings: @unchecked Sendable {
    /// Bump when a stored value needs rewriting; `migrateIfNeeded()` runs the
    /// steps between the stored version and this one.
    static let currentSchemaVersion = 1

    static let shared = AppSettings()

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: Keys

    /// Every key string. Per-provider keys are builders taking the provider's
    /// `rawValue`/`storageKey` (identical strings: see `ProviderID`).
    enum Key {
        static let schemaVersion = "settingsSchemaVersion"

        // Polling & scheduling
        static let refreshInterval = "refreshInterval"
        static let windowDurationSecs = "windowDurationSecs"
        static let rateLimitGuard = "rateLimitGuard"
        static let globalPassive = "globalPassive"

        // Morning pre-warm
        static let morningPrewarmEnabled = "morningPrewarmEnabled"
        static let morningPrewarmHour = "morningPrewarmHour"
        static let morningPrewarmMinute = "morningPrewarmMinute"
        static let morningPrewarmWeekdaysOnly = "morningPrewarmWeekdaysOnly"
        /// Legacy (pre per-tool) day marker; still read for migration.
        static let lastMorningWarmDayLegacy = "lastMorningWarmDay"

        // Notifications & alerts
        static let notifyWarning = "notifyWarning"
        static let notifyActivated = "notifyActivated"
        static let alertSessionEnabled = "alertSessionEnabled"
        static let alertSessionFirst = "alertSessionFirst"
        static let alertSessionSecond = "alertSessionSecond"
        static let alertWeeklyEnabled = "alertWeeklyEnabled"
        static let alertWeeklyFirst = "alertWeeklyFirst"
        static let alertWeeklySecond = "alertWeeklySecond"
        static let alertPaceEnabled = "alertPaceEnabled"
        static let alertUnusedEnabled = "alertUnusedEnabled"
        static let alertUnusedDays = "alertUnusedDays"
        static let alertUnusedPercent = "alertUnusedPercent"

        // Appearance
        static let colorfulQuotaBars = "colorfulQuotaBars"
        static let usageWarningPercent = "usageWarningPercent"
        /// Menu-bar item per account: "gauge" (logo + 5-hour and weekly
        /// bars, default) or "text" (logo + percent and countdown).
        static let menuBarStyle = "menuBarStyle"
        static let appearanceMode = "appearanceMode"
        static let historyRange = "historyRange"
        static let historyProvider = "historyProvider"
        /// Time range of the usage bars in the hover detail window.
        static let detailHistoryRange = "detailHistoryRange"
        /// Selected page of the standalone Settings window.
        static let settingsWindowPane = "settingsWindowPane"
        /// Show the Use button on banked resets in the main panel (default off).
        static let showResetCreditUseButton = "showResetCreditUseButton"
        /// Experimental Plan fit card in History.
        static let planFitExperimental = "planFitExperimental"

        // Hotkey
        static let globalHotKeyEnabled = "globalHotKeyEnabled"
        static let globalHotKeyCode = "globalHotKeyCode"
        static let globalHotKeyModifiers = "globalHotKeyModifiers"

        // App lifecycle
        static let onboardingCompletedVersion = "onboardingCompletedVersion"
        static let onboardingDismissed = "onboardingDismissed"
        static let launchAtLogin = "launchAtLogin"
        static let debugLevel = "debugLevel"
        static let accounts = "accounts.v1"
        /// Tool raw values whose built-in (default) account the user removed.
        static let hiddenDefaultAccounts = "hiddenDefaultAccounts"

        // Per provider (`suffix` is `ProviderID.rawValue` == `storageKey`)
        static func toolMode(_ suffix: String) -> String { "toolMode.\(suffix)" }
        /// Pre-`ToolMode` boolean; read once to migrate older installs.
        static func toolActiveLegacy(_ suffix: String) -> String { "toolActive.\(suffix)" }
        static func menuBarVisible(_ suffix: String) -> String { "menuBarVisible.\(suffix)" }
        static func quotaDisplayMode(_ suffix: String) -> String { "quotaDisplayMode.\(suffix)" }
        static func quotaAlertMarks(_ suffix: String) -> String { "quotaAlertMarks.\(suffix)" }
        static func lastAutoWindowKey(_ suffix: String) -> String { "lastAutoWindowKey.\(suffix)" }
        static func lastAutoWarmEndsAt(_ suffix: String) -> String { "lastAutoWarmEndsAt.\(suffix)" }
        static func confirmedWarmupResetAt(_ suffix: String) -> String { "confirmedWarmupResetAt.\(suffix)" }
        static func lastMorningWarmDay(_ suffix: String) -> String { "lastMorningWarmDay.\(suffix)" }
        static func warmupModel(_ suffix: String) -> String { "warmupModel.\(suffix)" }
    }

    // MARK: Defaults

    static let defaultRefreshInterval: TimeInterval = 300
    static let defaultWindowDuration: TimeInterval = 5 * 3600
    static let defaultMorningHour = 6
    static let defaultMorningMinute = 0
    static let defaultMorningWeekdaysOnly = true
    static let defaultRateLimitGuard = true
    static let defaultShowResetCreditUseButton = false

    // MARK: Schema

    var schemaVersion: Int { defaults.object(forKey: Key.schemaVersion) as? Int ?? 0 }

    /// No-op migration hook: every stored value is still in its original
    /// shape. Future format changes add a `if version < N { … }` step here.
    func migrateIfNeeded() {
        let version = schemaVersion
        guard version < Self.currentSchemaVersion else { return }
        // v0 → v1: nothing to rewrite; the version stamp itself is the change.
        defaults.set(Self.currentSchemaVersion, forKey: Key.schemaVersion)
    }

    // MARK: Polling & scheduling

    /// Quota poll period. A stored 0 (or nothing) falls back to 5 minutes.
    var refreshInterval: TimeInterval {
        let stored = defaults.integer(forKey: Key.refreshInterval)
        return stored == 0 ? Self.defaultRefreshInterval : TimeInterval(stored)
    }

    /// Rolling quota window length; the setting exists in case the provider changes it.
    var windowDuration: TimeInterval {
        let stored = defaults.integer(forKey: Key.windowDurationSecs)
        return stored > 0 ? TimeInterval(stored) : Self.defaultWindowDuration
    }

    var rateLimitGuard: Bool {
        defaults.object(forKey: Key.rateLimitGuard) as? Bool ?? Self.defaultRateLimitGuard
    }

    /// The popover's global pause for auto-warm.
    var globalPassive: Bool {
        get { defaults.object(forKey: Key.globalPassive) as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: Key.globalPassive) }
    }

    // MARK: Morning pre-warm

    var morningPrewarmEnabled: Bool {
        get { defaults.bool(forKey: Key.morningPrewarmEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Key.morningPrewarmEnabled) }
    }

    var morningHour: Int { defaults.object(forKey: Key.morningPrewarmHour) as? Int ?? Self.defaultMorningHour }
    var morningMinute: Int { defaults.object(forKey: Key.morningPrewarmMinute) as? Int ?? Self.defaultMorningMinute }
    var morningWeekdaysOnly: Bool {
        defaults.object(forKey: Key.morningPrewarmWeekdaysOnly) as? Bool ?? Self.defaultMorningWeekdaysOnly
    }

    /// Last calendar day (`yyyy-m-d`) a scheduled warm-up succeeded for `suffix`.
    func lastMorningWarmDay(_ suffix: String) -> String? { defaults.string(forKey: Key.lastMorningWarmDay(suffix)) }
    func setLastMorningWarmDay(_ day: String, for suffix: String) {
        defaults.set(day, forKey: Key.lastMorningWarmDay(suffix))
    }
    var lastMorningWarmDayLegacy: String? { defaults.string(forKey: Key.lastMorningWarmDayLegacy) }

    // MARK: Removed default accounts

    /// Tools (`claude`, `codex`) whose built-in account is not watched.
    var hiddenDefaultAccounts: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.hiddenDefaultAccounts) ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: Key.hiddenDefaultAccounts) }
    }

    // MARK: Warm-up model

    /// The `--model` the user picked for this account's warm-ups; nil means
    /// the catalog's own order. Callers validate it before use.
    func warmupModel(_ suffix: String) -> String? {
        guard let model = defaults.string(forKey: Key.warmupModel(suffix)), !model.isEmpty else { return nil }
        return model
    }

    // MARK: Onboarding

    var onboardingCompletedVersion: Int? {
        get { defaults.object(forKey: Key.onboardingCompletedVersion) as? Int }
        nonmutating set { defaults.set(newValue, forKey: Key.onboardingCompletedVersion) }
    }

    var onboardingDismissed: Bool {
        get { defaults.bool(forKey: Key.onboardingDismissed) }
        nonmutating set { defaults.set(newValue, forKey: Key.onboardingDismissed) }
    }
}

extension AppSettings {
    var warmGroups: [WarmGroup] {
        get {
            guard let data = defaults.data(forKey: "warmGroups.v1") else { return [] }
            return (try? JSONDecoder().decode([WarmGroup].self, from: data)) ?? []
        }
        nonmutating set {
            let old = warmGroups
            for group in old where !newValue.contains(group) {
                defaults.removeObject(forKey: group.anchorKey)
            }
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "warmGroups.v1")
        }
    }
}

/// Ordered by the user's selection, independent of account names and display order.
struct WarmGroup: Identifiable, Codable, Equatable {
    enum Mode: String, Codable { case off, even, optimize, custom }
    var id = UUID()
    var mode = Mode.optimize
    var members: [String] = []
    var minutes: [String: Int] = [:]
    var anchorKey: String { "warmGroup.anchor." + id.uuidString }

    /// Group membership uses existing accounts. Adding another CLI home is
    /// a separate capability, so single-account tools participate too.
    static func ungrouped(_ providers: [ProviderID], groups: [WarmGroup]) -> [ProviderID] {
        let assigned = Set(groups.flatMap(\.members))
        return providers.filter { !assigned.contains($0.storageKey) }
    }

    enum CreationBlock { case noAccounts, emptyGroup }

    static func creationBlock(available: [ProviderID], groups: [WarmGroup]) -> CreationBlock? {
        if available.isEmpty { return .noAccounts }
        if groups.contains(where: { $0.members.isEmpty }) { return .emptyGroup }
        return nil
    }

    func active(_ providers: [ProviderID]) -> [ProviderID] {
        guard mode != .off else { return [] }
        return members.compactMap { key in
            providers.first { $0.storageKey == key }
        }
    }

    func offsets(for accounts: [ProviderID], duration: TimeInterval, optimized: [Int]?) -> [Int] {
        guard !accounts.isEmpty else { return [] }
        let length = max(1, Int(duration / 60))
        if mode == .optimize, let optimized, optimized.count == accounts.count, length == 300 {
            return optimized
        }
        return accounts.indices.map { i in
            let even = length * i / accounts.count
            guard mode == .custom, i > 0 else { return even }
            return min(length - 1, max(0, minutes[accounts[i].storageKey] ?? even))
        }
    }

    static func optimize(_ accounts: [ProviderID], now: Date) async -> [Int]? {
        guard accounts.count >= 2, accounts.first?.windowDuration == 18000 else { return nil }
        var history = [[QuotaSample]]()
        for account in accounts {
            history.append(await UsageHistoryStore.shared.samples(for: account, since: now.addingTimeInterval(-WarmSpacingOptimizer.lookback)))
        }
        return WarmSpacingOptimizer.offsets(history: history, now: now)
    }

    /// If manual use opened the window during a delay, even a low-usage
    /// snapshot within the normal ten-minute grace must not trigger a command.
    static func activeWindowSkip(snapshot: QuotaSnapshot?, now: Date) -> AutoWarmSkipReason? {
        guard let snapshot, snapshot.showsActiveWindow(now: now), let metric = snapshot.fiveHour else { return nil }
        return .windowInUse(remaining: metric.remainingFraction)
    }

    /// A group's first idle observation starts one cycle even if the second
    /// account polls first. Live starts override that estimate. Never add an
    /// offset to this account's own reset, or its window drifts each cycle.
    func deadline(index: Int, offsets: [Int], starts: [Date?], duration: TimeInterval,
                  now: Date, defaults: UserDefaults) -> Date? {
        guard offsets.count > 1, offsets.indices.contains(index), starts.count == offsets.count else { return nil }
        let saved = defaults.object(forKey: anchorKey) as? Date
        let anchor: Date
        if let first = starts[0], first <= now, first.addingTimeInterval(duration) > now {
            anchor = first
        } else if let saved, saved <= now, saved.addingTimeInterval(duration) > now {
            anchor = saved
        } else {
            anchor = now
        }
        if anchor != saved { defaults.set(anchor, forKey: anchorKey) }
        var target = anchor.addingTimeInterval(Double(offsets[index]) * 60)
        for i in offsets.indices where offsets[i] != offsets[index] {
            if let start = starts[i], start <= now, start.addingTimeInterval(duration) > now {
                let gap = Double(offsets[index] - offsets[i]) * 60
                if gap > 0 {
                    target = max(target, start.addingTimeInterval(gap))
                } else {
                    // Two overdue checks can resume in reverse order on wake.
                    // Preserve the circular gap from the one that started first.
                    target = max(target, start.addingTimeInterval(duration + gap))
                }
            }
        }
        return target > now ? target : nil
    }
}
