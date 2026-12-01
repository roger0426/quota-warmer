import Foundation
@testable import QuotaWarmerCore

/// Regression suite for multi-account identity (`Models/ProviderAccount.swift`)
/// and quota history (`Models/UsageHistory.swift`, the daily/hourly token data
/// from `LocalUsageProvider`) and the `status.json` export
/// (`Models/QuotaStatus.swift`). Compiled standalone like the other regression
/// scripts (see .github/workflows/ci.yml).
struct AccountsHistoryRegression {
    nonisolated(unsafe) static var failures: [String] = []
    nonisolated(unsafe) static var checks = 0

    static func main() async {
        DebugLevel.current = .off
        // Price from the repo's catalog files, never the network or a user cache.
        for tool in ToolID.allCases.filter(\.hasModelCatalog) {
            let store = ModelCatalogStore.shared(for: tool)
            store.remoteRefreshEnabled = false
            let path = "Sources/QuotaWarmer/Resources/\(ModelCatalogStore.resourceName(for: tool)).json"
            let catalog = try? ModelCatalog.decode(Data(contentsOf: URL(fileURLWithPath: path)))
            check(catalog.map { store.adopt($0, source: "repo") } == true, "repo \(tool) catalog loads")
        }
        testAppSettings()
        testProviderIdentity()
        testAccountEnvironment()
        testKeychainServiceNames()
        testAccountValidation()
        testQuotaSample()
        testWindowGrouping()
        testSampleSpacing()
        testChartSegments()
        testHistoryStore()
        testDailyAndHourlyTokens()
        testCostRollup()
        testCostRollupStore()
        testSharedLogFolders()
        testStatusExport()
        await testEventLog()
        testImpactReport()
        testDiagnosticRotation()
        testLegacyMigration()

        if failures.isEmpty {
            print("Accounts & history regressions passed (\(checks) checks)")
        } else {
            for failure in failures { print("FAIL: \(failure)") }
            print("\(failures.count) of \(checks) accounts/history checks failed")
            exit(1)
        }
    }

    // MARK: - Settings

    /// Key strings are the on-disk format of existing installs; this pins them
    /// and every default so a refactor cannot silently rename or re-default one.
    static func testAppSettings() {
        typealias K = AppSettings.Key
        let pinned: [(String, String)] = [
            (K.schemaVersion, "settingsSchemaVersion"),
            (K.refreshInterval, "refreshInterval"), (K.windowDurationSecs, "windowDurationSecs"),
            (K.rateLimitGuard, "rateLimitGuard"), (K.globalPassive, "globalPassive"),
            (K.morningPrewarmEnabled, "morningPrewarmEnabled"), (K.morningPrewarmHour, "morningPrewarmHour"),
            (K.morningPrewarmMinute, "morningPrewarmMinute"), (K.morningPrewarmWeekdaysOnly, "morningPrewarmWeekdaysOnly"),
            (K.lastMorningWarmDayLegacy, "lastMorningWarmDay"),
            (K.notifyWarning, "notifyWarning"), (K.notifyActivated, "notifyActivated"),
            (K.alertSessionEnabled, "alertSessionEnabled"), (K.alertSessionFirst, "alertSessionFirst"),
            (K.alertSessionSecond, "alertSessionSecond"), (K.alertWeeklyEnabled, "alertWeeklyEnabled"),
            (K.alertWeeklyFirst, "alertWeeklyFirst"), (K.alertWeeklySecond, "alertWeeklySecond"),
            (K.alertPaceEnabled, "alertPaceEnabled"),
            (K.alertUnusedEnabled, "alertUnusedEnabled"), (K.alertUnusedDays, "alertUnusedDays"),
            (K.alertUnusedPercent, "alertUnusedPercent"),
            (K.colorfulQuotaBars, "colorfulQuotaBars"), (K.usageWarningPercent, "usageWarningPercent"), (K.menuBarStyle, "menuBarStyle"),
            (K.appearanceMode, "appearanceMode"),
            (K.historyRange, "historyRange"), (K.historyProvider, "historyProvider"),
            (K.settingsWindowPane, "settingsWindowPane"), (K.detailHistoryRange, "detailHistoryRange"),
            (K.globalHotKeyEnabled, "globalHotKeyEnabled"), (K.globalHotKeyCode, "globalHotKeyCode"),
            (K.globalHotKeyModifiers, "globalHotKeyModifiers"),
            (K.onboardingCompletedVersion, "onboardingCompletedVersion"), (K.onboardingDismissed, "onboardingDismissed"),
            (K.launchAtLogin, "launchAtLogin"), (K.debugLevel, "debugLevel"), (K.accounts, "accounts.v1"),
            (K.hiddenDefaultAccounts, "hiddenDefaultAccounts"),
            (K.toolMode("claude.work"), "toolMode.claude.work"),
            (K.toolActiveLegacy("codex"), "toolActive.codex"),
            (K.menuBarVisible("codex"), "menuBarVisible.codex"),
            (K.quotaDisplayMode("codex"), "quotaDisplayMode.codex"),
            (K.quotaAlertMarks("codex"), "quotaAlertMarks.codex"),
            (K.lastAutoWindowKey("claude"), "lastAutoWindowKey.claude"),
            (K.lastAutoWarmEndsAt("claude"), "lastAutoWarmEndsAt.claude"),
            (K.confirmedWarmupResetAt("claude"), "confirmedWarmupResetAt.claude"),
            (K.lastMorningWarmDay("claude"), "lastMorningWarmDay.claude"),
            (K.warmupModel("claude.work"), "warmupModel.claude.work"),
            (K.showResetCreditUseButton, "showResetCreditUseButton"),
        ]
        for (actual, expected) in pinned { expect(actual, expected, "settings key \(expected)") }

        let suite = "accounts-history-regression-settings"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = AppSettings(defaults: defaults)
        expect(settings.refreshInterval, 300, "default refresh interval")
        expect(settings.windowDuration, 5 * 3600, "default window duration")
        expect(settings.rateLimitGuard, true, "default rate-limit guard on")
        expect(settings.globalPassive, false, "default not paused")
        expect(settings.morningPrewarmEnabled, false, "default morning pre-warm off")
        expect(settings.morningHour, 6, "default morning hour")
        expect(settings.morningMinute, 0, "default morning minute")
        expect(settings.morningWeekdaysOnly, true, "default weekdays only")
        expect(settings.onboardingCompletedVersion, nil, "default onboarding version unset")
        expect(settings.onboardingDismissed, false, "default banner not dismissed")
        expect(settings.lastMorningWarmDay("claude"), nil, "default no morning day")

        defaults.set(0, forKey: "refreshInterval")
        expect(settings.refreshInterval, 300, "a stored 0 refresh interval falls back to 300")
        defaults.set(120, forKey: "refreshInterval")
        expect(settings.refreshInterval, 120, "stored refresh interval wins")
        defaults.set(-5, forKey: "windowDurationSecs")
        expect(settings.windowDuration, 5 * 3600, "non-positive window duration falls back")
        defaults.set(3600, forKey: "windowDurationSecs")
        expect(settings.windowDuration, 3600, "stored window duration wins")

        settings.globalPassive = true
        expect(defaults.bool(forKey: "globalPassive"), true, "globalPassive writes its key")
        settings.setLastMorningWarmDay("2026-1-2", for: "claude")
        expect(defaults.string(forKey: "lastMorningWarmDay.claude"), "2026-1-2", "morning day writes per-tool key")

        expect(settings.schemaVersion, 0, "fresh defaults have no schema version")
        settings.migrateIfNeeded()
        expect(settings.schemaVersion, AppSettings.currentSchemaVersion, "migration stamps the schema version")
        expect(defaults.integer(forKey: "refreshInterval"), 120, "migration leaves values untouched")
        settings = AppSettings(defaults: defaults)
        settings.migrateIfNeeded()
        expect(settings.schemaVersion, AppSettings.currentSchemaVersion, "migration is idempotent")
    }

    // MARK: - Accounts

    static func testProviderIdentity() {
        let claude = ProviderID.default(.claude)
        expect(claude.storageKey, "claude", "default account keeps the pre-multi-account key")
        expect(ProviderID.default(.codex).storageKey, "codex", "default Codex keeps its key")
        expect(claude.rawValue, "claude", "rawValue mirrors storageKey for existing defaults keys")
        check(claude.home == nil && claude.isDefault, "default account has no home override")
        expect(claude.shortName, "Claude", "default account shows the plain tool name")
        check(claude.badge == nil, "default account has no badge")

        let work = ProviderAccount(id: "work", kind: .claude, name: "Work", home: "/Users/test/.claude-work").providerID
        expect(work.storageKey, "claude.work", "added account key is namespaced")
        expect(work.shortName, "Claude · Work", "added account shows its name")
        expect(work.badge, "W", "badge is the name's initial")
        check(work != claude, "accounts of one tool are distinct")

        var renamed = work
        renamed.name = "Office"
        check(renamed == work && renamed.hashValue == work.hashValue, "renaming keeps identity (dictionary key)")
        var dict: [ProviderID: Int] = [work: 1]
        dict[renamed] = 2
        expect(dict.count, 1, "renamed account replaces, not duplicates, its entry")

        let forcedHome = ProviderID(kind: .claude, accountID: ProviderID.defaultAccountID, home: "/tmp/x")
        check(forcedHome.home == nil, "the default account can never carry a home override")

        let personalCodex = ProviderAccount(id: "work", kind: .codex, name: "Work", home: "/Users/test/.codex-work").providerID
        check(personalCodex != work, "same account id under another tool is a different account")
    }

    static func testAccountEnvironment() {
        let work = ProviderAccount(id: "work", kind: .claude, name: "Work", home: "/Users/test/.claude-work").providerID
        expect(work.cliEnvironment, ["CLAUDE_CONFIG_DIR": "/Users/test/.claude-work"], "Claude account exports CLAUDE_CONFIG_DIR")
        expect(work.loginCommand, "CLAUDE_CONFIG_DIR='/Users/test/.claude-work' claude auth login", "Claude login command")
        expect(WarmupRunner.environmentPrefix(for: work), "CLAUDE_CONFIG_DIR='/Users/test/.claude-work' ", "warm-up prefix")
        expect(WarmupRunner.environmentArguments(for: work), ["/usr/bin/env", "CLAUDE_CONFIG_DIR=/Users/test/.claude-work"], "warm-up environment arguments")
        expect(work.logDirectoryURL?.path, "/Users/test/.claude-work/projects", "Claude account logs live in its home")

        let codex = ProviderAccount(id: "side", kind: .codex, name: "Side", home: "/Users/test/.codex side").providerID
        expect(codex.cliEnvironment, ["CODEX_HOME": "/Users/test/.codex side"], "Codex account exports CODEX_HOME")
        expect(codex.loginCommand, "CODEX_HOME='/Users/test/.codex side' codex login", "Codex login command quotes spaces")
        expect(codex.logDirectoryURL?.path, "/Users/test/.codex side/sessions", "Codex account logs live in its home")

        let claude = ProviderID.default(.claude)
        check(claude.cliEnvironment.isEmpty, "default account exports nothing")
        expect(WarmupRunner.environmentPrefix(for: claude), "", "default warm-up command is unchanged")
        expect(WarmupRunner.environmentArguments(for: claude), [], "default account adds no environment arguments")
        expect(claude.loginCommand, "claude auth login", "default login command")
        expect(claude.logDirectoryURL, ToolID.claude.logDirectoryURL, "default logs stay in ~/.claude")

        expect(ProviderID.shellQuoted("a'b"), "'a'\\''b'", "embedded single quote is escaped")
    }

    static func testKeychainServiceNames() {
        expect(ProviderID.claudeKeychainServices(configDir: nil), ["Claude Code-credentials"], "default item name")
        let services = ProviderID.claudeKeychainServices(configDir: "/Users/test/.claude-work")
        expect(services.first, "Claude Code-credentials-03abf0ee", "Claude Code names a config dir's item by the first 8 hex of sha256")
        check(services.contains("Claude Code-credentials-03abf0ee6e606de9"), "16-hex variant is tolerated")
        check(!services.contains("Claude Code-credentials"), "an added account never reads the default item")
        let slashed = ProviderID.claudeKeychainServices(configDir: "/Users/test/.claude-work/")
        check(slashed.contains("Claude Code-credentials-03abf0ee"), "trailing slash also tries the trimmed path")
        expect(Set(services).count, services.count, "no duplicate service names")
    }

    static func testAccountValidation() {
        check(ProviderAccount.isValidHome("/Users/test/.claude-work"), "absolute path is valid")
        check(!ProviderAccount.isValidHome("~/.claude-work"), "unexpanded tilde is rejected")
        check(!ProviderAccount.isValidHome("relative/path"), "relative path is rejected")
        check(!ProviderAccount.isValidHome("/tmp/it's"), "single quote is rejected")
        check(!ProviderAccount.isValidHome("/tmp/a\nb"), "control characters are rejected")
        check(!ProviderAccount.isValidHome("/"), "root is rejected")

        check(ProviderAccount.isValidID("work-2"), "slug id is valid")
        check(!ProviderAccount.isValidID("default"), "the default id is reserved")
        check(!ProviderAccount.isValidID("a.b"), "dots would break key namespacing")
        check(!ProviderAccount.isValidID(""), "empty id is rejected")

        expect(ProviderAccount.slugified("İş Hesabı"), "is-hesabi", "Turkish names slugify to ASCII")
        expect(ProviderAccount.slugified("  Work!! Account  "), "work-account", "punctuation collapses")
        expect(ProviderAccount.slugified("!!!"), "", "nothing usable gives an empty slug")

        let home = ProviderAccount.suggestedHome(kind: .claude, name: "Work", existing: [], homeDirectory: "/Users/test")
        expect(home, "/Users/test/.claude-work", "suggested home")
        let second = ProviderAccount.suggestedHome(kind: .claude, name: "Work", existing: [home], homeDirectory: "/Users/test")
        expect(second, "/Users/test/.claude-work-2", "suggested home is unique")

        let defaults = UserDefaults(suiteName: "accounts-history-regression")!
        defaults.removePersistentDomain(forName: "accounts-history-regression")
        let accounts = [
            ProviderAccount(id: "work", kind: .claude, name: "Work", home: "/Users/test/.claude-work"),
            ProviderAccount(id: "bad.id", kind: .codex, name: "Bad", home: "/Users/test/.codex-bad"),
        ]
        ProviderAccount.save(accounts, to: defaults)
        let loaded = ProviderAccount.load(from: defaults)
        expect(loaded.map(\.id), ["work"], "invalid stored accounts are dropped on load")
        defaults.removePersistentDomain(forName: "accounts-history-regression")
    }

    // MARK: - History

    static func snapshot(
        at fetchedAt: Date,
        sessionUsed: Double?,
        weeklyUsed: Double?,
        resetAt: Date?,
        idle: Bool = false
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: .claude,
            fetchedAt: fetchedAt,
            primarySource: "test",
            corroboratingSource: nil,
            fiveHour: sessionUsed.map {
                QuotaMetric(name: "5h", usedPercent: $0, remainingPercent: nil, resetAt: resetAt, detail: nil, isIdle: idle)
            },
            weekly: weeklyUsed.map {
                QuotaMetric(name: "weekly", usedPercent: $0, remainingPercent: nil, resetAt: nil, detail: nil)
            },
            extras: [],
            rawWindowKey: "k",
            message: nil
        )
    }

    static func testQuotaSample() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let active = QuotaSample(snapshot: snapshot(at: now, sessionUsed: 0.4234, weeklyUsed: 0.1, resetAt: now.addingTimeInterval(3600)))
        expect(active?.s, 0.423, "session used is stored as a rounded fraction")
        expect(active?.w, 0.1, "weekly used is stored")
        expect(active?.r, now.addingTimeInterval(3600), "an open window keeps its reset")

        let idle = QuotaSample(snapshot: snapshot(at: now, sessionUsed: 0, weeklyUsed: 0.2, resetAt: now.addingTimeInterval(5 * 3600), idle: true))
        check(idle?.r == nil, "an idle window's sliding projection is not stored as a reset")
        expect(idle?.s, 0, "an idle window reads 0% used")

        check(QuotaSample(snapshot: snapshot(at: now, sessionUsed: nil, weeklyUsed: nil, resetAt: nil)) == nil,
              "a snapshot with no windows is not recorded")

        // Relaunch with an expired Claude token: the newest sample is the only
        // reading, and it must still tell whether its window ended.
        let restored = active?.lastKnownSnapshot(tool: .claude)
        expect(restored?.fiveHour?.remainingFraction, 0.577, "last known: session remaining is restored")
        expect(restored?.weekly?.usedPercent, 0.1, "last known: weekly used is restored")
        expect(restored?.fetchedAt, now, "last known: keeps the sample's time, so it is never fresh")
        check(restored?.freshness(now: now.addingTimeInterval(3600)) == .expired, "last known: an old sample reads expired")
        check(restored?.lastKnownWindowEnded(now: now.addingTimeInterval(1800)) == false, "last known: a future reset is a running window")
        check(restored?.lastKnownWindowEnded(now: now.addingTimeInterval(3600)) == true, "last known: a passed reset is an ended window")
        let restoredIdle = idle?.lastKnownSnapshot(tool: .claude)
        check(restoredIdle?.fiveHour?.isIdle == true, "last known: a sample without a reset was idle")
        check(restoredIdle?.lastKnownWindowEnded(now: now) == true, "last known: an idle reading has no running window")
        let weeklyOnly = QuotaSample(t: now, s: nil, w: 0.3, r: nil).lastKnownSnapshot(tool: .claude)
        check(weeklyOnly?.fiveHour == nil, "last known: an unsettled rollover sample restores no 5h window")
        check(weeklyOnly?.lastKnownWindowEnded(now: now) == false, "last known: no 5h window never counts as ended")
        check(QuotaSample(t: now, s: nil, w: nil, r: nil).lastKnownSnapshot(tool: .claude) == nil, "last known: an empty sample restores nothing")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let sample = QuotaSample(t: now, s: 0.5, w: nil, r: nil)
        let roundTrip = (try? encoder.encode(sample)).flatMap { try? decoder.decode(QuotaSample.self, from: $0) }
        expect(roundTrip, sample, "samples round-trip through JSON")
    }

    static func testWindowGrouping() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let duration: TimeInterval = 5 * 3600
        let firstReset = base.addingTimeInterval(duration)
        let secondReset = firstReset.addingTimeInterval(duration + 1800)
        var samples: [QuotaSample] = []
        // Window 1, with a reset that drifts by seconds between polls (Codex).
        samples.append(QuotaSample(t: base.addingTimeInterval(60), s: 0.1, w: 0.01, r: firstReset))
        samples.append(QuotaSample(t: base.addingTimeInterval(3600), s: 0.6, w: 0.02, r: firstReset.addingTimeInterval(7)))
        samples.append(QuotaSample(t: base.addingTimeInterval(7200), s: 0.5, w: 0.02, r: firstReset.addingTimeInterval(-4)))
        // Idle gap: no reset.
        samples.append(QuotaSample(t: firstReset.addingTimeInterval(600), s: 0, w: 0.02, r: nil))
        // Stale reading after its own reset belongs to no window.
        samples.append(QuotaSample(t: firstReset.addingTimeInterval(120), s: 0.99, w: 0.02, r: firstReset))
        // Window 2 hits the limit.
        samples.append(QuotaSample(t: secondReset.addingTimeInterval(-duration + 60), s: 0.3, w: 0.05, r: secondReset))
        samples.append(QuotaSample(t: secondReset.addingTimeInterval(-60), s: 0.97, w: 0.09, r: secondReset))

        let windows = UsageHistory.windows(from: samples.shuffled(), duration: duration)
        expect(windows.count, 2, "drifting resets collapse into one window; idle and post-reset readings are ignored")
        expect(windows.first?.peakUsed, 0.6, "a window's peak is its highest reading")
        expect(windows.first?.samples, 3, "all three drifting readings count")
        expect(windows.first?.startAt, firstReset.addingTimeInterval(-duration), "window start = reset - duration")
        check(windows.last?.hitLimit == true, "97% used counts as hitting the limit")
        check(windows.first?.hitLimit == false, "60% used is not a limit hit")

        let stats = UsageHistory.stats(samples: samples, windows: windows)
        expect(stats.windowCount, 2, "stats count windows")
        expect(stats.limitHits, 1, "stats count limit hits")
        check(abs((stats.averagePeak ?? 0) - 0.785) < 0.0001, "average peak")
        expect(stats.latestWeekly, 0.09, "latest weekly comes from the newest sample")

        let empty = UsageHistory.stats(samples: [], windows: [])
        check(empty.averagePeak == nil && empty.latestWeekly == nil, "no data gives no averages")

        // Reset window bands (hover Usage chart): 5h bands alternate parity and omit idle gaps.
        let chartNow = secondReset.addingTimeInterval(2 * 3600) // 2h into an open 3rd window
        let thirdReset = secondReset.addingTimeInterval(duration)
        let bands5h = UsageHistory.fiveHourBands(
            from: samples,
            duration: duration,
            span: 24 * 3600,
            now: chartNow,
            currentResetAt: thirdReset
        )
        expect(bands5h.count, 3, "fiveHourBands keeps both sampled windows plus current active window")
        expect(bands5h.map(\.parity), [0, 1, 0], "fiveHourBands alternates parity")
        check(bands5h[0].showsResetBoundary && bands5h[1].showsResetBoundary && !bands5h[2].showsResetBoundary,
              "showsResetBoundary is true only for resets at or before now")
        check(bands5h[0].endFraction < bands5h[1].startFraction, "idle gap between windows stays unshaded")

        // Weekly bands step back by 7 days from the upcoming weekly reset.
        let weekDur: TimeInterval = 7 * 86400
        let nextWeekly = chartNow.addingTimeInterval(2 * 86400)
        let bands14d = UsageHistory.weeklyBands(currentResetAt: nextWeekly, duration: weekDur, span: 14 * 86400, now: chartNow)
        expect(bands14d.count, 3, "14d range spanning two past resets plus current week yields 3 bands")
        expect(bands14d.map(\.parity), [0, 1, 0], "weeklyBands alternates parity")
        check(bands14d[0].showsResetBoundary && bands14d[1].showsResetBoundary && !bands14d[2].showsResetBoundary,
              "weeklyBands marks only resets inside the visible past")
        check(UsageHistory.weeklyBands(currentResetAt: nil, duration: weekDur, span: 14 * 86400, now: chartNow).isEmpty,
              "weeklyBands returns empty when weekly reset is unknown")
    }

    static func testSampleSpacing() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = t0.addingTimeInterval(3600)
        let first = QuotaSample(t: t0, s: 0.2, w: nil, r: reset)
        check(UsageHistory.shouldRecord(first, after: nil), "the first sample is always kept")
        check(!UsageHistory.shouldRecord(QuotaSample(t: t0.addingTimeInterval(20), s: 0.21, w: nil, r: reset), after: first),
              "a burst re-poll of the same window is dropped")
        check(UsageHistory.shouldRecord(QuotaSample(t: t0.addingTimeInterval(61), s: 0.21, w: nil, r: reset), after: first),
              "a regular poll is kept")
        check(UsageHistory.shouldRecord(QuotaSample(t: t0.addingTimeInterval(20), s: 0, w: nil, r: reset.addingTimeInterval(5 * 3600)), after: first),
              "a burst reading that opens a new window is kept")
        let idle = QuotaSample(t: t0, s: 0, w: nil, r: nil)
        check(UsageHistory.shouldRecord(QuotaSample(t: t0.addingTimeInterval(20), s: 0.01, w: nil, r: reset), after: idle),
              "the claim right after an idle reading is kept")
    }

    static func testChartSegments() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = [
            QuotaSample(t: t0, s: 0.1, w: 0.5, r: nil),
            QuotaSample(t: t0.addingTimeInterval(300), s: nil, w: 0.5, r: nil),
            QuotaSample(t: t0.addingTimeInterval(600), s: 0.2, w: 0.5, r: nil),
            QuotaSample(t: t0.addingTimeInterval(4 * 3600), s: 0.3, w: 0.6, r: nil),
        ]
        let session = UsageHistory.chartPoints(samples.reversed()) { $0.s }
        expect(session.map(\.value), [0.1, 0.2, 0.3], "nil values are skipped, order is by time")
        expect(session.map(\.segment), [0, 0, 1], "a gap longer than 45 min starts a new segment")
        expect(Set(session.map(\.id)).count, session.count, "point ids are unique")

        let h: TimeInterval = 3600
        let weekly = UsageHistory.chartPoints([
            QuotaSample(t: t0, s: nil, w: 0.2, r: nil),
            QuotaSample(t: t0.addingTimeInterval(8 * h), s: nil, w: 0.3, r: nil),    // overnight gap
            QuotaSample(t: t0.addingTimeInterval(30 * h), s: nil, w: 0.4, r: nil),   // too long to bridge
            QuotaSample(t: t0.addingTimeInterval(32 * h), s: nil, w: 0.05, r: nil),  // reset inside the gap
        ]) { $0.w }
        let bridges = UsageHistory.bridges(weekly)
        expect(bridges.map(\.from.value), [0.2], "only a short, non-dropping gap is bridged")
        expect(bridges.map(\.to.value), [0.3], "the bridge ends at the next segment's first point")
        expect(UsageHistory.joiningBridges(weekly).map(\.segment), [0, 0, 1, 2], "a bridged gap shares one fill; the rest stay apart")
    }

    static func testHistoryStore() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qw-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let old = QuotaSample(t: now.addingTimeInterval(-UsageHistory.retention - 3600), s: 0.1, w: nil, r: nil)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var seed = Data()
        seed.append(try! encoder.encode(old)); seed.append(0x0A)
        seed.append(Data("not json\n".utf8))
        try? seed.write(to: dir.appendingPathComponent("claude.jsonl"))

        let store = UsageHistoryStore(directory: dir)
        store.record(QuotaSample(t: now.addingTimeInterval(-600), s: 0.2, w: 0.1, r: nil), storageKey: "claude")
        store.record(QuotaSample(t: now.addingTimeInterval(-590), s: 0.25, w: 0.1, r: nil), storageKey: "claude")
        store.record(QuotaSample(t: now.addingTimeInterval(-300), s: 0.3, w: 0.1, r: nil), storageKey: "claude")
        store.record(QuotaSample(t: now.addingTimeInterval(-300), s: 0.9, w: 0.1, r: nil), storageKey: "claude.work")

        let samples = syncSamples(store, key: "claude", since: .distantPast)
        expect(samples.map(\.s), [0.2, 0.3], "expired and corrupt lines are pruned; bursts are dropped")
        let work = syncSamples(store, key: "claude.work", since: .distantPast)
        expect(work.map(\.s), [0.9], "accounts have separate files")

        let reopened = UsageHistoryStore(directory: dir)
        expect(syncSamples(reopened, key: "claude", since: .distantPast).map(\.s), [0.2, 0.3], "samples persist across launches")
        expect(syncSamples(reopened, key: "claude", since: now.addingTimeInterval(-400)).map(\.s), [0.3], "range filter")

        let text = (try? String(contentsOf: dir.appendingPathComponent("claude.jsonl"), encoding: .utf8)) ?? ""
        expect(text.split(separator: "\n").count, 2, "the pruned file was rewritten without stale lines")
    }

    static func syncSamples(_ store: UsageHistoryStore, key: String, since: Date) -> [QuotaSample] {
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: [QuotaSample] = []
        Task.detached {
            result = await store.samples(storageKey: key, since: since)
            semaphore.signal()
        }
        semaphore.wait()
        return result
    }

    static func testDailyAndHourlyTokens() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let provider = LocalUsageProvider(calendar: utc)
        provider.hourCalendar = utc
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("qw-daily-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("p")
        try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let lines = [
            // Monday 2026-06-15 10:xx UTC, twice in one hour.
            #"{"timestamp":"2026-06-15T10:05:00Z","message":{"id":"a","model":"claude-haiku-4-5-20251001","usage":{"input_tokens":100,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}"#,
            #"{"timestamp":"2026-06-15T10:55:00Z","message":{"id":"b","model":"claude-haiku-4-5-20251001","usage":{"input_tokens":50,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}"#,
            // Saturday 2026-06-13 23:xx UTC.
            #"{"timestamp":"2026-06-13T23:30:00Z","message":{"id":"c","model":"claude-haiku-4-5-20251001","usage":{"input_tokens":7,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}"#,
        ]
        try? (lines.joined(separator: "\n") + "\n").write(to: project.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)

        let now = ISO8601DateFormatter().date(from: "2026-06-15T12:00:00Z")!
        let summary = provider.usage(for: .claude, baseURL: root, now: now)
        expect(summary.hourly.reduce(0) { $0 + $1.tokens }, summary.last30Days.totalTokens, "hours add up to the 30-day total")
        check(summary.hourly.allSatisfy { ($0.costUSD ?? 0) > 0 }, "priced hours carry a cost")
        check(abs(summary.hourly.compactMap(\.costUSD).reduce(0, +) - (summary.last30Days.costUSD ?? -1)) < 0.000001,
              "hourly costs add up to the 30-day cost")
        let monday10 = utc.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 10))!
        let saturday23 = utc.date(from: DateComponents(year: 2026, month: 6, day: 13, hour: 23))!
        expect(summary.hourly.map(\.hour), [saturday23, monday10], "tokens are bucketed per clock hour, oldest first, empty hours omitted")
        expect(summary.hourly.map(\.tokens), [7, 150], "per-hour token totals")

        let week = UsageHistory.hourOfWeek(summary.hourly, since: .distantPast, calendar: utc)
        expect(week.count, 168, "a full week of hours")
        expect(week[(2 - 1) * 24 + 10], 150, "Monday 10:00 cell")
        expect(week[(7 - 1) * 24 + 23], 7, "Saturday 23:00 cell")
        expect(UsageHistory.hourOfWeek(summary.hourly, since: monday10, calendar: utc).reduce(0, +), 150,
               "the 30-day view drops hours before its start")

        let rows = UsageHistory.dayRows(summary.hourly, days: 7, now: now, calendar: utc)
        expect(rows.count, 7, "7d shows seven real days")
        expect(rows.last?.day, utc.startOfDay(for: now), "today is the last row")
        expect(rows.last?.cells[10], 150, "today's 10:00")
        check(rows.last?.cells[12] == 0 && rows.last?.cells[13] == nil, "the current hour counts, later hours are not yet")
        expect(rows[rows.count - 3].cells[23], 7, "Saturday is two rows above today")
        check(rows.first?.cells.allSatisfy { $0 == 0 } == true, "a past day has all 24 hours")

        let recent = UsageHistory.recentHours(summary.hourly, count: 24, now: now, calendar: utc)
        expect(recent.count, 24, "24h shows 24 hours")
        expect(recent.last?.hour, utc.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12)), "the newest hour is now")
        expect(recent.first?.hour, utc.date(from: DateComponents(year: 2026, month: 6, day: 14, hour: 13)), "the oldest is 23 hours back")
        expect(recent.map(\.tokens).reduce(0, +), 150, "the 24h strip only holds the last 24 hours")

        let fiveHours: TimeInterval = 5 * 3600
        let peakWindows = [
            QuotaWindowSummary(resetAt: utc.startOfDay(for: now).addingTimeInterval(-86400 + 9 * 3600), duration: fiveHours, peakUsed: 0.4, samples: 3),
            QuotaWindowSummary(resetAt: utc.startOfDay(for: now).addingTimeInterval(-86400 + 20 * 3600), duration: fiveHours, peakUsed: 0.9, samples: 3),
            // Opens 22:00 the day before yesterday, resets after midnight: counts for the day it opened.
            QuotaWindowSummary(resetAt: utc.startOfDay(for: now).addingTimeInterval(-86400 + 3 * 3600), duration: fiveHours, peakUsed: 0.2, samples: 2),
        ]
        let peaks = UsageHistory.dailyPeaks(peakWindows, days: 3, now: now, calendar: utc)
        expect(peaks.map(\.day), (0..<3).reversed().map { utc.date(byAdding: .day, value: -$0, to: utc.startOfDay(for: now))! }, "3 local days, today last")
        expect(peaks.map(\.peak), [0.2, 0.9, nil], "each day keeps its fullest window, by the day it opened")
        expect(peaks.map(\.windows), [1, 2, 0], "and counts the windows that opened")

        let merged = UsageHistory.mergeHourly([summary.hourly, [TokenUsageHour(hour: monday10, tokens: 5)]])
        expect(merged.map(\.tokens), [7, 155], "accounts add up per hour in All")

        let days = UsageHistory.dayTotals(summary.hourly, days: 7, now: now, calendar: utc)
        expect(days.count, 7, "7 local days")
        expect(days.last?.hour, utc.startOfDay(for: now), "today is the last day")
        expect(days.map(\.tokens), [0, 0, 0, 0, 7, 0, 150], "each hour lands on its local day")
        check(days.first?.costUSD == 0, "an empty day costs nothing")

        // In UTC+3 the Saturday 23:30 UTC record is Sunday 02:00 local.
        var istanbul = utc
        istanbul.timeZone = TimeZone(secondsFromGMT: 3 * 3600)!
        let localProvider = LocalUsageProvider(calendar: utc)
        localProvider.hourCalendar = istanbul
        let local = localProvider.usage(for: .claude, baseURL: root, now: now)
        let localDays = UsageHistory.dayTotals(local.hourly, days: 7, now: now, calendar: istanbul)
        expect(localDays.map(\.tokens), [0, 0, 0, 0, 0, 7, 150], "days follow local time, not UTC")

        let unpriced = UsageHistory.mergeHourly([[TokenUsageHour(hour: monday10, tokens: 5, costUSD: nil)], summary.hourly])
        check(unpriced.last?.costUSD == nil, "an unpriced share makes the hour's cost unknown")
        check(UsageHistory.total(unpriced, at: now).costUSD == nil, "and the range total unknown")
        check(UsageHistory.total([TokenUsageHour(hour: monday10, tokens: 0, costUSD: nil)], at: now).costUSD == 0,
              "an empty unpriced bucket doesn't poison the total")

        let missing = LocalUsageProvider(calendar: utc).usage(for: .claude, baseURL: root.appendingPathComponent("nope"), now: now)
        check(missing.hourly.isEmpty, "and no hourly usage")
    }

    // MARK: - Cost rollup

    static func testCostRollup() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("qw-cost-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("p")
        try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let lines = [
            // Haiku 4.5: input 1, cache write 5m 1.25 / 1h 2, cache read 0.1, output 5 ($/MTok).
            #"{"timestamp":"2026-06-15T10:05:00Z","message":{"id":"a","model":"claude-haiku-4-5-20251001","usage":{"input_tokens":1000000,"cache_creation":{"ephemeral_5m_input_tokens":1000000,"ephemeral_1h_input_tokens":1000000},"cache_creation_input_tokens":2000000,"cache_read_input_tokens":10000000,"output_tokens":1000000}}}"#,
            #"{"timestamp":"2026-06-14T09:00:00Z","message":{"id":"b","model":"claude-nova-1","usage":{"input_tokens":500,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}"#,
        ]
        try? (lines.joined(separator: "\n") + "\n").write(to: project.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
        let provider = LocalUsageProvider(calendar: utc)
        provider.hourCalendar = utc
        let now = ISO8601DateFormatter().date(from: "2026-06-15T12:00:00Z")!
        let summary = provider.usage(for: .claude, baseURL: root, now: now)
        guard let rollup = summary.costRollup else { return check(false, "a scan carries its cost rollup") }

        let haiku = rollup.days["2026-06-15"]?["claude-haiku-4-5-20251001"]
        expect(haiku?.tokens, TokenSplit(input: 1_000_000, output: 1_000_000, cacheWrite: 2_000_000, cacheRead: 10_000_000), "tokens per kind")
        check(abs((haiku?.cost.input ?? 0) - 1) < 1e-9, "input priced at the input rate")
        check(abs((haiku?.cost.cacheWrite ?? 0) - 3.25) < 1e-9, "cache writes priced per TTL (1.25 + 2)")
        check(abs((haiku?.cost.cacheRead ?? 0) - 1) < 1e-9, "cache reads at the read rate")
        check(abs((haiku?.cost.output ?? 0) - 5) < 1e-9, "output at the output rate")
        check(abs((haiku?.cost.total ?? 0) - (summary.today.costUSD ?? -1)) < 1e-9, "kinds add up to the day's cost")
        expect(rollup.days["2026-06-14"]?["claude-nova-1"]?.unpricedTokens, 500, "an unpriced model keeps its tokens apart")
        expect(rollup.days["2026-06-14"]?["claude-nova-1"]?.cost.total, 0, "and adds no cost")
        expect(rollup.hours.count, 2, "one cell per hour with usage")

        let week = rollup.summary(dayKeys: CostRollup.dayKeys(endingAt: now, count: 7, calendar: utc))
        expect(week.models.first?.model, "claude-haiku-4-5-20251001", "priciest model first")
        expect(week.unpricedModels.map(\.model), ["claude-nova-1"], "unpriced models listed")
        expect(week.unpricedTokens, 500, "unpriced tokens counted once")
        check(abs((week.cacheHitRate ?? 0) - 10_000_000.0 / 13_000_500.0) < 1e-9, "cache hit = reads / (input + writes + reads)")
        expect(CostRollup.dayKeys(endingAt: now, count: 3, calendar: utc), ["2026-06-13", "2026-06-14", "2026-06-15"], "day keys oldest first")
        expect(CostRollup.date(fromDayKey: "2026-06-14", calendar: utc), utc.date(from: DateComponents(year: 2026, month: 6, day: 14)), "day keys parse back")

        // Codex: input includes the cached part; missing model = unlabeled.
        let codexRoot = root.appendingPathComponent("codex")
        try? FileManager.default.createDirectory(at: codexRoot, withIntermediateDirectories: true)
        let codexLine = #"{"timestamp":"2026-06-15T10:00:00Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":300,"total_tokens":1300}}}}"#
        try? (codexLine + "\n").write(to: codexRoot.appendingPathComponent("rollout.jsonl"), atomically: true, encoding: .utf8)
        let codexProvider = LocalUsageProvider(calendar: utc)
        codexProvider.hourCalendar = utc
        let codex = codexProvider.usage(for: .codex, baseURL: codexRoot, now: now)
        let codexCell = codex.costRollup?.days["2026-06-15"]?[CostRollup.unlabeledModel]
        expect(codexCell?.tokens, TokenSplit(input: 800, output: 300, cacheWrite: 0, cacheRead: 200), "Codex cached input is a cache read")
        check(abs((codexCell?.cost.total ?? 0) - (codex.today.costUSD ?? -1)) < 1e-12, "Codex kinds add up to its cost")

        // Explicit record costs win, split by the catalog's shares.
        let explicitRecord = LocalUsageProvider.UsageRecord(
            date: now, model: "x", inputTokens: 100, cacheCreationFiveMinuteTokens: 0, cacheCreationOneHourTokens: 0,
            cacheReadTokens: 0, cachedInputTokens: 0, outputTokens: 300, totalTokens: 400, explicitCostUSD: 2
        )
        let explicit = LocalUsageProvider.costRollup([explicitRecord], tool: .claude, calendar: utc) { _ in nil }
        let explicitCell = explicit.days["2026-06-15"]?["x"]
        check(abs((explicitCell?.cost.output ?? 0) - 1.5) < 1e-9, "an explicit cost without a price splits by tokens")
        expect(explicitCell?.unpricedTokens, 0, "and counts as priced")

        // Merge: stored days survive deleted logs; a partial re-scan never shrinks a cell.
        var stored = CostRollup()
        let hour = utc.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 9))!
        stored.add(dayKey: "2026-06-01", hourStart: hour, model: "m", tokens: TokenSplit(input: 100), cost: CostSplit(input: 1))
        stored.add(dayKey: "2026-06-14", hourStart: hour.addingTimeInterval(13 * 86400), model: "m", tokens: TokenSplit(input: 100), cost: CostSplit(input: 1))
        var fresh = CostRollup()
        fresh.add(dayKey: "2026-06-14", hourStart: hour.addingTimeInterval(13 * 86400), model: "m", tokens: TokenSplit(input: 40), cost: CostSplit(input: 0.4))
        fresh.add(dayKey: "2026-06-15", hourStart: hour.addingTimeInterval(14 * 86400), model: "m", tokens: TokenSplit(input: 10), cost: CostSplit(input: 0.1))
        stored.merge(fresh, now: now)
        expect(stored.days["2026-06-01"]?["m"]?.tokens.input, 100, "a day whose logs are gone stays")
        expect(stored.days["2026-06-14"]?["m"]?.tokens.input, 100, "a re-scan with fewer tokens doesn't overwrite")
        expect(stored.days["2026-06-15"]?["m"]?.tokens.input, 10, "new days are added")
        var grown = CostRollup()
        grown.add(dayKey: "2026-06-15", hourStart: hour.addingTimeInterval(14 * 86400), model: "m", tokens: TokenSplit(input: 30), cost: CostSplit(input: 0.3))
        stored.merge(grown, now: now)
        expect(stored.days["2026-06-15"]?["m"]?.tokens.input, 30, "a grown day replaces the stored one")
        stored.merge(CostRollup(), now: now.addingTimeInterval(CostRollup.hourRetention - 2 * 86400))
        expect(stored.hours.count, 2, "hours older than the retention are dropped")
        expect(stored.days.count, 3, "days are kept")

        let both = CostRollup.combined([stored, stored])
        expect(both.days["2026-06-01"]?["m"]?.tokens.input, 200, "All adds accounts up")

        // Weekly quota periods.
        var weekly = CostRollup()
        let reset = utc.date(from: DateComponents(year: 2026, month: 6, day: 17, hour: 15))!
        let weekSpan: TimeInterval = 7 * 86400
        for (offset, dollars) in [(-1.0, 4.0), (-8.0, 2.0)] {
            let at = reset.addingTimeInterval(offset * 86400)
            weekly.add(dayKey: CostRollup.dayKey(at, calendar: utc), hourStart: at, model: "m", tokens: TokenSplit(input: 1), cost: CostSplit(input: dollars))
        }
        let samples = [
            QuotaSample(t: reset.addingTimeInterval(-weekSpan - 60), s: nil, w: 0.9, r: nil),       // old week, last reading
            QuotaSample(t: reset.addingTimeInterval(-weekSpan + 60), s: nil, w: 0.9, r: nil),       // stale right after reset
            QuotaSample(t: reset.addingTimeInterval(-weekSpan + 3600), s: nil, w: 0.1, r: nil),
        ]
        let periods = WeeklyQuotaValue.periods(rollup: weekly, resetAt: reset, duration: weekSpan, samples: samples, currentUsed: 0.3)
        expect(periods.count, 2, "weeks before the first stored hour are left out")
        expect(periods.map(\.costUSD), [2, 4], "each week sums its hours, oldest first")
        expect(periods.map(\.usedFraction), [0.9, 0.3], "past weeks use their peak reading, the current one the live value")
        check(periods.last?.isCurrent == true, "the last period is the current one")
    }

    static func testCostRollupStore() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qw-cost-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var fresh = CostRollup()
        fresh.add(dayKey: "2026-06-15", hourStart: Date(), model: "m", tokens: TokenSplit(input: 5), cost: CostSplit(input: 0.5))
        _ = CostRollupStore(directory: dir).merge(fresh, storageKey: "claude.work")
        let reloaded = CostRollupStore(directory: dir).rollup(storageKey: "claude.work")
        expect(reloaded.days, fresh.days, "the rollup survives a relaunch")
        let file = dir.appendingPathComponent("claude.work.json")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        check(!text.contains("/"), "only counts, costs and model names are stored")

        try? Data("not json".utf8).write(to: file)
        let broken = CostRollupStore(directory: dir).rollup(storageKey: "claude.work")
        check(broken.isEmpty, "an unreadable file loads as empty")
        check(FileManager.default.fileExists(atPath: file.path + ".unreadable"), "and is kept aside, not overwritten")
    }

    /// Orca gives each Claude account its own home but symlinks `projects`
    /// to `~/.claude/projects`: the scan must follow that symlink, and the
    /// accounts must count as one log folder, not twice.
    static func testSharedLogFolders() {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("qw-shared-logs-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let real = base.appendingPathComponent("dot-claude/projects")
        try? fm.createDirectory(at: real.appendingPathComponent("p"), withIntermediateDirectories: true)
        let lines = [
            #"{"timestamp":"2026-06-15T10:05:00Z","message":{"id":"a","model":"claude-haiku-4-5-20251001","usage":{"input_tokens":100,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}"#,
            // 76 days before "now": outside the 30-day scan, inside the backfill.
            #"{"timestamp":"2026-03-31T10:05:00Z","message":{"id":"old","model":"claude-haiku-4-5-20251001","usage":{"input_tokens":40,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}"#,
        ]
        try? (lines.joined(separator: "\n") + "\n").write(to: real.appendingPathComponent("p/s.jsonl"), atomically: true, encoding: .utf8)
        var homes: [URL] = []
        for name in ["work", "home"] {
            let home = base.appendingPathComponent("profiles/\(name)")
            try? fm.createDirectory(at: home, withIntermediateDirectories: true)
            try? fm.createSymbolicLink(at: home.appendingPathComponent("projects"), withDestinationURL: real)
            homes.append(home)
        }
        let own = base.appendingPathComponent("profiles/own")
        try? fm.createDirectory(at: own.appendingPathComponent("projects"), withIntermediateDirectories: true)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = ISO8601DateFormatter().date(from: "2026-06-15T12:00:00Z")!
        let link = homes[0].appendingPathComponent("projects")
        let provider = LocalUsageProvider(calendar: utc)
        provider.hourCalendar = utc
        expect(provider.usage(for: .claude, baseURL: link, now: now).today.totalTokens, 100,
               "a log folder that is a symlink is scanned")
        let backfill = LocalUsageProvider(calendar: utc)
        backfill.hourCalendar = utc
        let all = backfill.costRollup(for: .claude, baseURL: link, since: .distantPast)
        expect(all.sortedDayKeys, ["2026-03-31", "2026-06-15"], "the backfill reads logs older than 30 days")

        let work = ProviderID(kind: .claude, accountID: "work", home: homes[0].path, name: "work")
        let home = ProviderID(kind: .claude, accountID: "home", home: homes[1].path, name: "home")
        let ownAccount = ProviderID(kind: .claude, accountID: "own", home: own.path, name: "own")
        expect(work.tokenLogKey, home.tokenLogKey, "accounts whose logs land in one folder share a key")
        check(work.tokenLogKey != ownAccount.tokenLogKey, "an account with its own folder has its own key")
        check(work.tokenLogKey.hasPrefix("claude-") && !work.tokenLogKey.contains("/"), "the key names a file, not a path")
        let codex = ProviderID(kind: .codex, accountID: "work", home: homes[0].path, name: "work")
        check(codex.tokenLogKey != work.tokenLogKey, "tools never share a key")
        let groups = TokenLogGroup.groups([work, ownAccount, home])
        expect(groups.map { $0.members.map(\.accountID) }, [["work", "home"], ["own"]], "groups keep the accounts' order")

        // Per-account files from before are merged into the folder's file once.
        let dir = base.appendingPathComponent("cost")
        let store = CostRollupStore(directory: dir)
        var legacy = CostRollup()
        legacy.add(dayKey: "2026-06-01", hourStart: now, model: "m", tokens: TokenSplit(input: 5), cost: CostSplit(input: 0.5))
        _ = store.merge(legacy, storageKey: "claude.work")
        _ = store.merge(legacy, storageKey: "claude.home")
        store.adoptLegacy(["claude.work", "claude.home"], into: work.tokenLogKey)
        let adopted = CostRollupStore(directory: dir).rollup(storageKey: work.tokenLogKey)
        expect(adopted.days, legacy.days, "two accounts' copies of one folder's cost count once")
        check(!fm.fileExists(atPath: dir.appendingPathComponent("claude.work.json").path)
              && !fm.fileExists(atPath: dir.appendingPathComponent("claude.home.json").path),
              "the per-account files are removed once merged")
        check(adopted.backfilledAt == nil, "merging old files is not a backfill")
        _ = store.merge(all, storageKey: work.tokenLogKey, backfill: true, now: now)
        let backfilled = CostRollupStore(directory: dir).rollup(storageKey: work.tokenLogKey)
        expect(backfilled.backfilledAt, now.timeIntervalSince1970, "the backfill is recorded and survives a relaunch")
        expect(backfilled.sortedDayKeys, ["2026-03-31", "2026-06-01", "2026-06-15"], "backfilled days join the stored ones")
    }

    // MARK: - Status export

    static func testStatusExport() {
        let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15T08:00:00Z
        let work = ProviderID(kind: .claude, accountID: "work", home: "/tmp/.claude-work", name: "Work")
        let file = QuotaStatusExport.make([
            QuotaStatusExport.Entry(
                provider: .default(.claude), mode: .autoWarm, displayMode: .remaining, pinned: true,
                snapshot: snapshot(at: now.addingTimeInterval(-60), sessionUsed: 0.42, weeklyUsed: 0.105,
                                   resetAt: now.addingTimeInterval(2 * 3600 + 13 * 60))
            ),
            QuotaStatusExport.Entry(provider: work, mode: .monitor, displayMode: .used, pinned: false, snapshot: nil),
            QuotaStatusExport.Entry(
                provider: .default(.codex), mode: .off, displayMode: .remaining, pinned: false,
                snapshot: snapshot(at: now.addingTimeInterval(-10 * 60), sessionUsed: 0, weeklyUsed: nil,
                                   resetAt: now.addingTimeInterval(5 * 3600), idle: true)
            ),
        ], now: now)

        let expected = """
        {
          "generatedAt" : "2027-01-15T08:00:00Z",
          "providers" : [
            {
              "account" : "default",
              "displayMode" : "remaining",
              "fetchedAt" : "2027-01-15T07:59:00Z",
              "freshness" : "fresh",
              "id" : "claude",
              "mode" : "autoWarm",
              "name" : "Claude",
              "pinned" : true,
              "session" : {
                "idle" : false,
                "remainingPercent" : 58,
                "resetAt" : "2027-01-15T10:13:00Z",
                "settling" : false,
                "usedPercent" : 42
              },
              "tool" : "claude",
              "weekly" : {
                "idle" : false,
                "remainingPercent" : 89,
                "settling" : false,
                "usedPercent" : 11
              }
            },
            {
              "account" : "work",
              "displayMode" : "used",
              "freshness" : "unknown",
              "id" : "claude.work",
              "mode" : "monitor",
              "name" : "Claude · Work",
              "pinned" : false,
              "tool" : "claude"
            },
            {
              "account" : "default",
              "displayMode" : "remaining",
              "fetchedAt" : "2027-01-15T07:50:00Z",
              "freshness" : "stale",
              "id" : "codex",
              "mode" : "off",
              "name" : "Codex",
              "pinned" : false,
              "session" : {
                "idle" : true,
                "remainingPercent" : 100,
                "resetAt" : "2027-01-15T13:00:00Z",
                "settling" : false,
                "usedPercent" : 0
              },
              "tool" : "codex"
            }
          ],
          "schemaVersion" : 1,
          "warningPercent" : 80
        }

        """
        let data = try? QuotaStatusExport.encode(file)
        expect(data.flatMap { String(data: $0, encoding: .utf8) }, expected, "status.json encodes the documented schema")
        expect(data.flatMap { try? QuotaStatusExport.decode($0) }, file, "status.json round-trips")

        let settling = QuotaStatusExport.provider(QuotaStatusExport.Entry(
            provider: .default(.claude), mode: .monitor, displayMode: .remaining, pinned: true,
            snapshot: snapshot(at: now, sessionUsed: 0.9, weeklyUsed: nil, resetAt: now.addingTimeInterval(5 * 3600 - 60))
        ), now: now)
        expect(settling.session?.settling, true, "a just-rolled-over reading is marked settling")
        expect(settling.session?.usedPercent, 90, "and still carries the reported percent")
    }

    // MARK: - Event log

    static func testEventLog() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let acct = ProviderID(kind: .claude, accountID: "work")
        let event = HistoryEvent(
            timestamp: now, tool: acct, kind: .resetDetected, title: "Window claim confirmed", detail: "d",
            outcome: .confirmed, windowKey: "k1", windowResetAt: now.addingTimeInterval(3600), model: "m"
        )
        let line = try? JSONEncoder().encode(event)
        let back = line.flatMap { try? JSONDecoder().decode(HistoryEvent.self, from: $0) }
        expect(back?.id, event.id, "event keeps its stable id")
        expect(back?.tool?.storageKey, "claude.work", "event provider round-trips by storageKey")
        expect(back?.outcome, .confirmed, "event outcome round-trips")
        expect(back?.windowKey, "k1", "event window key round-trips")
        expect(back?.windowResetAt, now.addingTimeInterval(3600), "event reset time round-trips")
        expect(back?.model, "m", "event model round-trips")
        let plain = HistoryEvent(timestamp: now, tool: nil, kind: .updateCheck, title: "t", detail: "d")
        let plainBack = (try? JSONEncoder().encode(plain)).flatMap { try? JSONDecoder().decode(HistoryEvent.self, from: $0) }
        check(plainBack != nil && plainBack?.tool == nil && plainBack?.outcome == nil, "unstructured event round-trips with nil fields")
        expect(ProviderID.fromStorageKey("codex")?.isDefault, true, "default storage key parses")
        check(ProviderID.fromStorageKey("bogus.x") == nil, "unknown tool key is rejected")

        // Retention and cap.
        let old = HistoryEvent(timestamp: now.addingTimeInterval(-91 * 86400), tool: nil, kind: .quotaFetch, title: "old", detail: "")
        let recent = HistoryEvent(timestamp: now.addingTimeInterval(-89 * 86400), tool: nil, kind: .quotaFetch, title: "recent", detail: "")
        expect(EventLogStore.prune([recent, old], now: now).map(\.title), ["recent"], "events older than 90 days are pruned")
        let many = (0..<12).map { HistoryEvent(timestamp: now.addingTimeInterval(Double($0)), tool: nil, kind: .quotaFetch, title: "e\($0)", detail: "") }
        let capped = EventLogStore.prune(many.reversed(), now: now, maxLines: 5)
        expect(capped.map(\.title), ["e7", "e8", "e9", "e10", "e11"], "cap keeps the newest lines, oldest-first")

        // Corrupt-line tolerance and file round-trip.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qw-eventlog-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = EventLogStore(directory: dir)
        let good = String(data: line ?? Data(), encoding: .utf8) ?? ""
        let oldLine = String(data: (try? JSONEncoder().encode(old)) ?? Data(), encoding: .utf8) ?? ""
        try? "\(good)\nnot json\n{\"id\":\"x\"}\n\(oldLine)\n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        let loaded = await store.loadAndPrune(now: now)
        expect(loaded.count, 1, "corrupt and expired lines are skipped on load")
        let rewritten = (try? String(contentsOf: store.fileURL, encoding: .utf8)) ?? ""
        expect(rewritten.split(separator: "\n").count, 1, "the file is rewritten without the bad lines")

        let other = HistoryEvent(timestamp: now, tool: .default(.codex), kind: .quotaFetch, title: "o", detail: "")
        store.append(other)
        await store.flush()
        expect(await store.loadAndPrune(now: now).count, 2, "appended events persist")
        store.removeAll(for: acct)
        await store.flush()
        expect(await store.loadAndPrune(now: now).map(\.title), ["o"], "removing an account drops only its events")
        expect(await store.recent(limit: 1).count, 1, "recent honours its limit")

        let filter = EventFilter(providerKey: "claude.work", group: .warmups)
        check(filter.matches(event) && !filter.matches(other), "filter matches provider and kind group")
    }

    static func testDiagnosticRotation() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qw-diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for round in 1...4 {
            try? "gen\(round)".write(to: dir.appendingPathComponent("diagnostics.log"), atomically: true, encoding: .utf8)
            DiagnosticLogger.rotate(in: dir, maxFiles: 3)
        }
        // After rotation the live file is gone; the three newest generations are .1, .2 only (live is rewritten later).
        let names = DiagnosticLogger.logFiles(in: dir, maxFiles: 3).map(\.lastPathComponent)
        expect(names, ["diagnostics.1.log", "diagnostics.2.log"], "rotation keeps a bounded set of files")
        expect(try? String(contentsOf: dir.appendingPathComponent("diagnostics.1.log"), encoding: .utf8), "gen4", "newest rotated file is .1")
        expect(DiagnosticLogger.redacted("Authorization: Bearer abcdefghijklmnop1234").contains("abcdefghij"), false, "redaction strips bearer tokens")
    }

    // MARK: - Impact report

    static func testImpactReport() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)   // on the hour
        let day: TimeInterval = 86_400
        let hour: TimeInterval = 3_600
        let claude = ProviderID.default(.claude)
        let fake = ModelCatalog.Model(id: "m", name: nil, aliases: nil, match: nil,
                                      input: 1, cacheWrite5m: 0, cacheWrite1h: 0, cacheRead: 0, output: 5)
        let price: (ToolID, String?) -> ModelCatalog.Model? = { _, model in model == "haiku" ? fake : nil }

        func sent(_ t: Date, _ source: WarmupSource?, model: String = "haiku") -> HistoryEvent {
            HistoryEvent(timestamp: t, tool: claude, kind: source == .manual ? .manualWarmup : .autoWarmup,
                         title: "sent", detail: "", outcome: .sent, model: model, source: source)
        }
        func confirmed(_ t: Date, key: String, start: Date, source: WarmupSource? = nil) -> HistoryEvent {
            HistoryEvent(timestamp: t, tool: claude, kind: .resetDetected, title: "confirmed", detail: "",
                         outcome: .confirmed, windowKey: key, windowResetAt: start.addingTimeInterval(5 * hour),
                         source: source)
        }
        func outcome(_ t: Date, _ o: EventOutcome) -> HistoryEvent {
            HistoryEvent(timestamp: t, tool: claude, kind: .pollingError, title: "x", detail: "", outcome: o)
        }

        let a = now - 3 * day, b = now - 2 * day, c = now - day, d = now - 10 * day, e = now - 5 * day
        var events: [HistoryEvent] = []
        // A: auto, user starts working 2h in (a noise-sized warm-up bucket precedes it).
        events += [sent(a + 60, .auto), confirmed(a + 120, key: "kA", start: a + 60)]
        // B: morning claim, never used. The confirmation carries no source: traced via its warm-up.
        events += [sent(b + 60, .morning), confirmed(b + 120, key: "kB", start: b + 60)]
        // C: manual claim, used immediately.
        events += [sent(c + 60, .manual), confirmed(c + 120, key: "kC", start: c + 60)]
        // E: first reported missed, then healed into a confirmation, plus a duplicate receipt.
        events += [sent(e + 60, .auto), outcome(e + 100, .missed), confirmed(e + 200, key: "kE", start: e + 60),
                   confirmed(e + 260, key: "kE", start: e + 60)]
        // D: only in the 30d range.
        events += [sent(d + 60, .auto), confirmed(d + 120, key: "kD", start: d + 60)]
        // F: a genuine miss with an unpriced model, and a failed command.
        events += [sent(now - 4 * hour, .auto, model: "mystery"), outcome(now - 4 * hour + 200, .missed),
                   outcome(now - 6 * hour, .failed)]
        // Skips are not warm-ups.
        events.append(HistoryEvent(timestamp: now - hour, tool: claude, kind: .autoWarmup, title: "skip", detail: "",
                                   outcome: .skipped, source: .auto))

        let hourly = [
            TokenUsageHour(hour: a, tokens: 5_000),                 // the warm-up itself
            TokenUsageHour(hour: a + 2 * hour, tokens: 1_000),      // first real use
            TokenUsageHour(hour: c, tokens: 500_000),               // immediate use
        ]
        let samples: [QuotaSample] = [
            QuotaSample(t: now - 3 * day, s: 0.5, w: 0.97, r: now - 3 * day + hour),
            QuotaSample(t: now - 3 * day + 600, s: 0.9, w: 0.97, r: now - 3 * day + hour),
            QuotaSample(t: now - 2 * day, s: 0.5, w: 0.4, r: now - 2 * day + hour),
            QuotaSample(t: now - 12 * day, s: 0.2, w: 0.4, r: now - 12 * day + hour),
        ]
        let input = ImpactInput(provider: claude, events: events, samples: samples, hourly: hourly, windowDuration: 5 * hour)

        let week = ImpactReport.make(inputs: [input], range: .week, now: now, calendar: cal, price: price)
        expect(week.claims.claimed, 4, "7d: four distinct windows claimed (duplicate receipt counted once)")
        expect(week.claims.auto, 2, "7d: auto claims include the one traced through its warm-up")
        expect(week.claims.morning, 1, "7d: morning claim traced from its warm-up")
        expect(week.claims.manual, 1, "7d: manual claim")
        expect(week.claims.missed, 1, "7d: a miss later healed is not a miss")
        expect(week.claims.failed, 1, "7d: failed command counted")
        check(abs((week.claims.successRate ?? 0) - 4.0 / 6.0) < 0.0001, "7d: success rate = claimed / resolved")
        expect(week.headStart.measuredWindows, 2, "7d: head start measured for the two windows with usage")
        expect(week.headStart.unusedWindows, 2, "7d: claimed-but-unused windows (B, E) are reported, not averaged")
        expect(week.headStart.total, 2 * hour - 60, "7d: head start = window start to first real use; warm-up bucket ignored")
        check(abs((week.headStart.average ?? 0) - (2 * hour - 60) / 2) < 0.001, "7d: average head start")
        expect(week.cost.warmups, 5, "7d: skips are not warm-ups")
        expect(week.cost.pricedWarmups, 4, "7d: unpriced model not counted as priced")
        check(abs(week.cost.usd - 4 * 0.0155) < 1e-9, "7d: estimated cost = tokens x catalog price")
        expect(week.cost.displayText, "$0.06+", "7d: partial cost shows a floor")
        expect(week.utilization.windows, 2, "7d: windows observed")
        expect(week.utilization.highUseWindows, 1, "7d: one window reached 80%")
        expect(week.buckets.count, 7, "7d chart has one bucket per day")
        expect(week.buckets.reduce(0) { $0 + $1.total }, 4, "7d chart buckets sum to claimed")
        expect(week.isEmpty, false, "report with claims is not empty")

        let month = ImpactReport.make(inputs: [input], range: .month, now: now, calendar: cal, price: price)
        expect(month.claims.claimed, 5, "30d includes the older claim")
        expect(month.utilization.windows, 3, "30d windows")
        expect(month.utilization.weeks >= 2, true, "30d weeks observed")
        expect(month.utilization.weeksAtLimit, 1, "one week hit the weekly limit")
        expect(month.buckets.count, 30, "30d chart has one bucket per day")

        let all = ImpactReport.make(inputs: [input], range: .all, now: now, calendar: cal, price: price)
        expect(all.claims.claimed, 5, "all-time claims")

        // A window that starts before the first bucket and ends before usage: nothing measured.
        let late = ImpactInput(
            provider: claude,
            events: [sent(d + 60, .auto), confirmed(d + 120, key: "kD", start: d + 60)],
            samples: [], hourly: [TokenUsageHour(hour: d + 8 * hour, tokens: 9_000)], windowDuration: 5 * hour)
        let lateReport = ImpactReport.make(inputs: [late], range: .all, now: now, calendar: cal, price: price)
        expect(lateReport.headStart.measuredWindows, 0, "usage after the window ended is not a head start")
        check(lateReport.headStart.average == nil, "no average without measured windows")
        let started = d + 60
        expect(ImpactReport.firstUsage(in: [TokenUsageHour(hour: d, tokens: 100_000)],
                                       from: started, to: started + 5 * hour, warmupAt: started, calendar: cal),
               started, "usage in the hour the window opened counts from the window start (zero head start)")

        // Unpriced model never reads as $0.00.
        let unpriced = ImpactReport.make(
            inputs: [ImpactInput(provider: claude, events: [sent(a, .auto, model: "mystery")], samples: [], hourly: [], windowDuration: 5 * hour)],
            range: .week, now: now, calendar: cal, price: price)
        expect(unpriced.cost.displayText, "unpriced", "unpriced model is labelled, not $0.00")
        expect(week.cost.warmups > 0 && ImpactCost().displayText == "–", true, "no warm-ups shows a dash")

        // Another account's events are not mixed in.
        let other = ImpactInput(provider: ProviderID(kind: .claude, accountID: "work"), events: events, samples: [], hourly: [], windowDuration: 5 * hour)
        expect(ImpactReport.make(inputs: [other], range: .all, now: now, calendar: cal, price: price).claims.attempts, 0,
               "events of other accounts are ignored")

        // Empty / sparse data.
        let none = ImpactReport.make(inputs: [], range: .month, now: now, calendar: cal, price: price)
        check(none.isEmpty && none.claims.successRate == nil && none.utilization.highUseShare == nil, "no data is empty, with no rates")
        let bare = ImpactReport.make(inputs: [ImpactInput(provider: claude, events: [], samples: [], hourly: [], windowDuration: 5 * hour)],
                                     range: .all, now: now, calendar: cal, price: price)
        check(bare.isEmpty && bare.buckets.isEmpty, "empty account is empty")

        // Event lines.
        let oldLine = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","t":1799990000,"provider":"claude","kind":"autoWarmup","title":"Auto warmup sent","detail":"Command completed","outcome":"sent"}"#
        let old = try? JSONDecoder().decode(HistoryEvent.self, from: Data(oldLine.utf8))
        check(old != nil && old?.source == nil && old?.outcome == .sent, "event lines written before `source` still decode")
        let weird = oldLine.dropLast() + #","source":"from-the-future"}"#
        check((try? JSONDecoder().decode(HistoryEvent.self, from: Data(weird.utf8))) != nil, "an unknown source value does not drop the event")
        let roundTrip = (try? JSONEncoder().encode(sent(now, .morning))).flatMap { try? JSONDecoder().decode(HistoryEvent.self, from: $0) }
        expect(roundTrip?.source, .morning, "source round-trips")
        expect(WarmupSource(mode: "scheduled-catchup"), .morning, "catch-up warm-up is a morning warm-up")
        expect(WarmupSource(mode: "auto"), .auto, "auto mode")
        expect(WarmupSource(mode: "manual"), .manual, "manual mode")
    }

    // MARK: - Harness

    // MARK: - Fork identity and migration from upstream

    static func testLegacyMigration() {
        expect(AppIdentity.bundleID, "io.github.roger0426.quotawarmer", "fork bundle id")
        expect(AppIdentity.legacyBundleID, "com.quotawarmer.app", "upstream bundle id")
        expect(AppIdentity.supportDirectory.lastPathComponent, "io.github.roger0426.quotawarmer", "support folder name")
        expect(AppIdentity.logsDirectory.lastPathComponent, "io.github.roger0426.quotawarmer", "logs folder name")
        expect(QuotaStatusExport.defaultURL.deletingLastPathComponent().lastPathComponent,
               "io.github.roger0426.quotawarmer", "status.json lives in the fork folder")

        let suite = "accounts-history-regression-migration"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy: [String: Any] = ["refreshInterval": 120, "toolMode.claude": "autoWarm", "NSWindow Frame x": "1 2 3 4"]

        expect(LegacyDataMigration.copySettings(from: nil, into: defaults, currentKeys: []), 0, "no upstream settings")
        expect(LegacyDataMigration.copySettings(from: legacy, into: defaults, currentKeys: ["refreshInterval"]), 0,
               "fork settings already present: nothing copied")
        expect(LegacyDataMigration.copySettings(from: legacy, into: defaults, currentKeys: ["NSStatusItem Visible"]), 2,
               "only system keys present: app keys copied, system keys skipped")
        expect(defaults.integer(forKey: "refreshInterval"), 120, "copied value")
        expect(defaults.object(forKey: "NSWindow Frame x") == nil, true, "system key not copied")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("qw-migration-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent("QuotaWarmer", isDirectory: true)
        let new = root.appendingPathComponent("io.github.roger0426.quotawarmer", isDirectory: true)
        expect(LegacyDataMigration.copyFolder(from: old, to: new), false, "no upstream folder")
        try? fm.createDirectory(at: old.appendingPathComponent("history"), withIntermediateDirectories: true)
        try? Data("{}\n".utf8).write(to: old.appendingPathComponent("events.jsonl"))
        expect(LegacyDataMigration.copyFolder(from: old, to: new), true, "upstream folder copied")
        check(fm.fileExists(atPath: new.appendingPathComponent("events.jsonl").path), "events.jsonl copied")
        check(fm.fileExists(atPath: old.appendingPathComponent("events.jsonl").path), "upstream folder left in place")
        expect(LegacyDataMigration.copyFolder(from: old, to: new), false, "second run does nothing")
    }

    static func check(_ condition: Bool, _ message: String) {
        checks += 1
        if !condition { failures.append(message) }
    }

    static func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
        checks += 1
        if actual != expected { failures.append("\(message): expected \(expected), got \(actual)") }
    }
}
