import Foundation

/// The plan fields Claude Code caches in `.claude.json` under `oauthAccount`.
/// Read only, and only these fields: no token lives in that file (tokens are in
/// the Keychain), and email and names are never kept.
struct ClaudePlanInfo: Equatable {
    let accountUUID: String?
    /// `claude_pro` seen live; Max values are not verified, so unknown strings
    /// are shown raw and only compared for equality.
    let organizationType: String?
    let rateLimitTier: String?
    let subscriptionCreatedAt: Date?
    /// When Claude Code last refreshed this cache; plan changes appear only after.
    let fetchedAt: Date?

    /// Accounts with the same key share quota sizes, so their percentages add.
    var planKey: String? { organizationType.map { "\($0)|\(rateLimitTier ?? "")" } }

    var planLabel: String {
        let tier = rateLimitTier ?? ""
        switch organizationType {
        case "claude_pro": return "Pro"
        case "claude_max" where tier.contains("20x"): return "Max 20x"
        case "claude_max" where tier.contains("5x"): return "Max 5x"
        case "claude_max": return "Max"
        case let other?: return other
        case nil: return "?"
        }
    }

    /// The next monthly anniversary of the subscription start: the renewal day
    /// if the plan is billed monthly. Unknown for yearly billing.
    func nextMonthlyRenewal(after now: Date, calendar: Calendar = .current) -> Date? {
        guard let start = subscriptionCreatedAt else { return nil }
        var months = 1
        while let date = calendar.date(byAdding: .month, value: months, to: start) {
            if date > now { return date }
            months += 1
            if months > 1200 { return nil }
        }
        return nil
    }

    static func parse(_ data: Data) -> ClaudePlanInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = root["oauthAccount"] as? [String: Any] else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plainISO = ISO8601DateFormatter()
        func date(_ key: String) -> Date? {
            guard let text = account[key] as? String else { return nil }
            return iso.date(from: text) ?? plainISO.date(from: text)
        }
        func string(_ key: String) -> String? {
            (account[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        let fetched = (account["profileFetchedAt"] as? NSNumber).map {
            Date(timeIntervalSince1970: $0.doubleValue / 1000)
        }
        return ClaudePlanInfo(
            accountUUID: string("accountUuid"),
            organizationType: string("organizationType"),
            rateLimitTier: string("organizationRateLimitTier") ?? string("userRateLimitTier"),
            subscriptionCreatedAt: date("subscriptionCreatedAt"),
            fetchedAt: fetched
        )
    }

    /// `~/.claude.json` for the default account; `<home>/.claude.json` for an
    /// account run with `CLAUDE_CONFIG_DIR=<home>`.
    static func configFiles(for provider: ProviderID, homeDirectory: String = NSHomeDirectory()) -> [URL] {
        if let home = provider.home {
            return [URL(fileURLWithPath: home).appendingPathComponent(".claude.json")]
        }
        let root = URL(fileURLWithPath: homeDirectory)
        return [root.appendingPathComponent(".claude.json"),
                root.appendingPathComponent(".claude/.claude.json")]
    }

    static func load(for provider: ProviderID, homeDirectory: String = NSHomeDirectory()) -> ClaudePlanInfo? {
        guard provider.kind == .claude else { return nil }
        for url in configFiles(for: provider, homeDirectory: homeDirectory) {
            if let data = try? Data(contentsOf: url), let info = parse(data) { return info }
        }
        return nil
    }
}

/// Experimental: whether the Claude accounts' quota history suggests one of
/// them is barely used, or that two same-plan accounts would fit in one.
/// Everything here is an estimate from 5-minute percentage samples.
enum PlanFit {
    /// Experimental thresholds, kept loose to show more cases for feedback.
    static let lowWeeklyPeak = 0.25
    static let shortSpan: TimeInterval = 7 * 86400
    static let longSpan: TimeInterval = 28 * 86400

    enum Confidence: String, Codable { case low, medium, high }

    struct AccountReport: Equatable, Identifiable {
        let provider: ProviderID
        let plan: ClaudePlanInfo?
        /// Days with at least one reading, out of 7 and 28.
        let daysShort: Int
        let daysLong: Int
        let weeklyPeakShort: Double?
        let weeklyPeakLong: Double?
        let hitsShort: Int
        let hitsLong: Int
        /// Another watched account signed in to the same Claude account.
        let duplicateOf: ProviderID?

        var id: String { provider.storageKey }

        var confidence: Confidence {
            daysLong >= 21 ? .high : daysLong >= 7 ? .medium : .low
        }

        /// Low use over the last 7 days: little weekly quota and no 5-hour limit.
        var isLowShort: Bool {
            duplicateOf == nil && daysShort >= 3 && hitsShort == 0
                && (weeklyPeakShort ?? 1) < PlanFit.lowWeeklyPeak
        }

        var isLowLong: Bool {
            duplicateOf == nil && daysLong >= 14 && hitsLong == 0
                && (weeklyPeakLong ?? 1) < PlanFit.lowWeeklyPeak
        }
    }

    /// Two accounts' last 28 days replayed as if they were one account.
    struct MergeReport: Equatable, Identifiable {
        let first: ProviderID
        let second: ProviderID
        /// False when the plans differ or are unknown: percentages don't add.
        let comparable: Bool
        /// Use past 100% summed over the merged windows, in full windows: what
        /// one account would not have covered.
        let mergedOverflow: Double
        let mergedWindows: Int
        let mergedHits: Int
        /// Highest combined use in any of the last four 7-day spans, as a share
        /// of one account's weekly quota. Spans don't line up with resets, so
        /// this can pass 100% even for one account.
        let mergedWeeklyPeak: Double?
        /// Days on which the second account's readings matched the first's
        /// exactly (both signed in to one Claude account); counted once.
        var mirroredDays: Int = 0

        var id: String { "\(first.storageKey)+\(second.storageKey)" }

        /// One account would plausibly have covered both.
        var oneIsEnough: Bool {
            comparable && mergedHits == 0 && (mergedWeeklyPeak ?? 1) < 0.8
        }
    }

    struct Report: Equatable {
        let accounts: [AccountReport]
        let merges: [MergeReport]
    }

    static func report(
        providers: [ProviderID],
        samples: [String: [QuotaSample]],
        plans: [String: ClaudePlanInfo],
        now: Date,
        calendar: Calendar = .current
    ) -> Report {
        let claude = providers.filter { $0.kind == .claude }
        let since = now.addingTimeInterval(-longSpan)
        let longSamples = Dictionary(uniqueKeysWithValues: claude.map { p in
            (p.storageKey, (samples[p.storageKey] ?? []).filter { $0.t > since && $0.t <= now })
        })
        // Of the accounts signed in to one Claude account, the one with the
        // most readings stands for it; the rest are marked duplicates.
        var primaryByUUID: [String: ProviderID] = [:]
        for provider in claude {
            guard let uuid = plans[provider.storageKey]?.accountUUID else { continue }
            let count = longSamples[provider.storageKey]?.count ?? 0
            if let current = primaryByUUID[uuid], (longSamples[current.storageKey]?.count ?? 0) >= count { continue }
            primaryByUUID[uuid] = provider
        }
        var accounts: [AccountReport] = []
        for provider in claude {
            let plan = plans[provider.storageKey]
            let primary = plan?.accountUUID.flatMap { primaryByUUID[$0] }
            let duplicate = primary == provider ? nil : primary
            let long = longSamples[provider.storageKey] ?? []
            let short = long.filter { $0.t > now.addingTimeInterval(-shortSpan) }
            func hits(_ s: [QuotaSample]) -> Int {
                UsageHistory.windows(from: s, duration: provider.windowDuration).filter(\.hitLimit).count
            }
            accounts.append(AccountReport(
                provider: provider, plan: plan,
                daysShort: days(short, calendar: calendar), daysLong: days(long, calendar: calendar),
                weeklyPeakShort: short.compactMap(\.w).max(), weeklyPeakLong: long.compactMap(\.w).max(),
                hitsShort: hits(short), hitsLong: hits(long),
                duplicateOf: duplicate
            ))
        }

        let distinct = accounts.filter { $0.duplicateOf == nil }
        var merges: [MergeReport] = []
        for i in distinct.indices {
            for j in distinct.indices where j > i {
                let a = distinct[i], b = distinct[j]
                let comparable = a.plan?.planKey != nil && a.plan?.planKey == b.plan?.planKey
                let incA = increments(samples[a.provider.storageKey] ?? [], duration: a.provider.windowDuration)
                let samplesA = samples[a.provider.storageKey] ?? []
                let samplesB = samples[b.provider.storageKey] ?? []
                let mirrored = mirroredTimes(samplesB, of: samplesA)
                let incB = increments(samplesB, duration: b.provider.windowDuration)
                    .filter { !mirrored.contains($0.t) }
                let merged = (incA + incB).filter { $0.t > since && $0.t <= now }.sorted { $0.t < $1.t }
                let sim = simulateSessions(merged, duration: a.provider.windowDuration)
                merges.append(MergeReport(
                    first: a.provider, second: b.provider, comparable: comparable,
                    mergedOverflow: sim.overflow,
                    mergedWindows: sim.windows, mergedHits: sim.hits,
                    mergedWeeklyPeak: weeklyPeak(merged, now: now),
                    mirroredDays: Set(mirrored.filter { $0 > since && $0 <= now }.map { calendar.startOfDay(for: $0) }).count
                ))
            }
        }
        return Report(accounts: accounts, merges: merges)
    }

    /// Times of `samples` that repeat a reading of `other` taken within
    /// `tolerance`: same 5-hour use, weekly use and reset. Two watched accounts
    /// that were once signed in to one Claude account record identical
    /// readings for that period, and their history must not be added twice.
    static func mirroredTimes(_ samples: [QuotaSample], of other: [QuotaSample], tolerance: TimeInterval = 10 * 60) -> Set<Date> {
        let sorted = other.sorted { $0.t < $1.t }
        var out = Set<Date>()
        for sample in samples {
            guard let w = sample.w, sample.r != nil || w > 0 else { continue }
            var lo = 0, hi = sorted.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if sorted[mid].t < sample.t.addingTimeInterval(-tolerance) { lo = mid + 1 } else { hi = mid }
            }
            var i = lo
            while i < sorted.count, sorted[i].t <= sample.t.addingTimeInterval(tolerance) {
                let o = sorted[i]
                let sameReset: Bool = {
                    switch (o.r, sample.r) {
                    case (nil, nil): return true
                    case let (x?, y?): return abs(x.timeIntervalSince(y)) <= 120
                    default: return false
                    }
                }()
                if o.w == w, o.s == sample.s, sameReset { out.insert(sample.t); break }
                i += 1
            }
        }
        return out
    }

    struct Increment: Equatable {
        let t: Date
        /// 5-hour and weekly used fraction added since the previous reading.
        let session: Double
        let weekly: Double
    }

    /// Usage added between consecutive readings. The first reading is only a
    /// baseline; a new window (or a weekly drop) counts its whole reading,
    /// since that use happened after the reset.
    static func increments(_ samples: [QuotaSample], duration: TimeInterval, tolerance: TimeInterval = 15 * 60) -> [Increment] {
        var out: [Increment] = []
        var prevS: Double?
        var prevR: Date?
        var prevW: Double?
        var started = false
        for sample in samples.sorted(by: { $0.t < $1.t }) {
            var ds = 0.0
            if let s = sample.s {
                if let r = sample.r {
                    if let pr = prevR, let ps = prevS, abs(r.timeIntervalSince(pr)) <= tolerance {
                        ds = max(0, s - ps)
                    } else if started {
                        ds = s
                    }
                    prevR = r
                    prevS = s
                } else {
                    prevR = nil
                    prevS = nil
                }
            }
            var dw = 0.0
            if let w = sample.w {
                if let pw = prevW {
                    dw = w >= pw - 0.005 ? max(0, w - pw) : w
                }
                prevW = w
            }
            if started, ds > 0 || dw > 0 { out.append(Increment(t: sample.t, session: ds, weekly: dw)) }
            started = true
        }
        return out
    }

    /// Replays merged 5-hour use: a window opens at the first use after the
    /// last one ended. A hit is a window whose combined use reached 95%.
    /// `overflow` sums the use past 100% in each window, in full windows.
    static func simulateSessions(_ increments: [Increment], duration: TimeInterval) -> (windows: Int, hits: Int, overflow: Double) {
        var start: Date?
        var used = 0.0
        var windows = 0
        var hits = 0
        var overflow = 0.0
        func close() {
            guard start != nil else { return }
            if used >= 0.95 { hits += 1 }
            overflow += max(0, used - 1)
        }
        for inc in increments where inc.session > 0 {
            if start == nil || inc.t >= start!.addingTimeInterval(duration) {
                close()
                start = inc.t
                used = 0
                windows += 1
            }
            used += inc.session
        }
        close()
        return (windows, hits, overflow)
    }

    /// Highest summed weekly use over the four 7-day spans ending at `now`.
    static func weeklyPeak(_ increments: [Increment], now: Date) -> Double? {
        guard !increments.isEmpty else { return nil }
        var totals = [Double](repeating: 0, count: 4)
        for inc in increments {
            let age = now.timeIntervalSince(inc.t)
            guard age >= 0 else { continue }
            let bucket = Int(age / shortSpan)
            if bucket < totals.count { totals[bucket] += inc.weekly }
        }
        return totals.max()
    }

    private static func days(_ samples: [QuotaSample], calendar: Calendar) -> Int {
        Set(samples.map { calendar.startOfDay(for: $0.t) }).count
    }
}

/// Feedback on Plan fit cards, one JSON line each, kept next to the history so
/// the experiment's thresholds can be tuned later. Holds no account identity
/// beyond the app's own account keys.
struct PlanFitFeedback: Codable, Equatable {
    let t: Date
    let useful: Bool
    let accounts: [String: [String: Double]]
    let merges: [String: [String: Double]]

    init(t: Date, useful: Bool, report: PlanFit.Report) {
        self.t = t
        self.useful = useful
        var accounts: [String: [String: Double]] = [:]
        for a in report.accounts {
            var row: [String: Double] = [
                "days7": Double(a.daysShort), "days28": Double(a.daysLong),
                "hits7": Double(a.hitsShort), "hits28": Double(a.hitsLong),
                "low7": a.isLowShort ? 1 : 0, "low28": a.isLowLong ? 1 : 0,
                "duplicate": a.duplicateOf == nil ? 0 : 1,
            ]
            row["weekly7"] = a.weeklyPeakShort
            row["weekly28"] = a.weeklyPeakLong
            accounts[a.provider.storageKey] = row
        }
        var merges: [String: [String: Double]] = [:]
        for m in report.merges {
            var row: [String: Double] = [
                "comparable": m.comparable ? 1 : 0, "overflow": m.mergedOverflow, "mirroredDays": Double(m.mirroredDays),
                "mergedWindows": Double(m.mergedWindows), "mergedHits": Double(m.mergedHits),
                "oneIsEnough": m.oneIsEnough ? 1 : 0,
            ]
            row["mergedWeekly"] = m.mergedWeeklyPeak
            merges[m.id] = row
        }
        self.accounts = accounts
        self.merges = merges
    }

    static func append(_ feedback: PlanFitFeedback, directory: URL = AppIdentity.supportDirectory) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        guard var line = try? encoder.encode(feedback) else { return }
        line.append(0x0A)
        let url = directory.appendingPathComponent("plan-fit-feedback.jsonl")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url, options: .atomic)
        }
    }
}
