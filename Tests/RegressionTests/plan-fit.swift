import Foundation
import Testing
@testable import QuotaWarmerCore

struct PlanFitTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600

    private func config(uuid: String, type: String = "claude_pro", tier: String = "default_claude_ai") -> Data {
        """
        {"oauthAccount": {"accountUuid": "\(uuid)", "emailAddress": "a@example.com",
         "organizationType": "\(type)", "organizationRateLimitTier": "\(tier)",
         "subscriptionCreatedAt": "2026-07-21T03:10:17.610603Z", "profileFetchedAt": 1797600082446},
         "accessToken": "never-read"}
        """.data(using: .utf8)!
    }

    /// One 5-hour window per day for `days` days, ending at `peak` used, with
    /// the weekly reading climbing by `weeklyPerDay`.
    private func history(days: Int, peak: Double, weeklyPerDay: Double = 0.02, startHour: Double = 9) -> [QuotaSample] {
        (0..<days).reversed().flatMap { back -> [QuotaSample] in
            let open = now.addingTimeInterval(-Double(back + 1) * 86400 + startHour * hour)
            let reset = open.addingTimeInterval(5 * hour)
            let dayIndex = Double(days - 1 - back)
            let weekly = { (extra: Double) in min(1, (dayIndex.truncatingRemainder(dividingBy: 7)) * weeklyPerDay + extra) }
            return [
                QuotaSample(t: open.addingTimeInterval(10 * 60), s: peak / 4, w: weekly(weeklyPerDay / 4), r: reset),
                QuotaSample(t: open.addingTimeInterval(2 * hour), s: peak / 2, w: weekly(weeklyPerDay / 2), r: reset),
                QuotaSample(t: open.addingTimeInterval(4 * hour), s: peak, w: weekly(weeklyPerDay), r: reset),
                QuotaSample(t: reset.addingTimeInterval(10 * 60), s: 0, w: weekly(weeklyPerDay), r: nil),
            ]
        }
    }

    @Test func parsesPlanFieldsOnly() throws {
        let info = try #require(ClaudePlanInfo.parse(config(uuid: "u1")))
        #expect(info.accountUUID == "u1")
        #expect(info.planLabel == "Pro")
        #expect(info.planKey == "claude_pro|default_claude_ai")
        #expect(info.fetchedAt == Date(timeIntervalSince1970: 1_797_600_082.446))
        #expect(info.subscriptionCreatedAt != nil)
        #expect(ClaudePlanInfo.parse(Data("{}".utf8)) == nil)
        #expect(ClaudePlanInfo.parse(Data("not json".utf8)) == nil)
        let max = try #require(ClaudePlanInfo.parse(config(uuid: "u2", type: "claude_max", tier: "default_claude_max_20x")))
        #expect(max.planLabel == "Max 20x")
        let odd = try #require(ClaudePlanInfo.parse(config(uuid: "u3", type: "claude_team", tier: "x")))
        #expect(odd.planLabel == "claude_team")
    }

    @Test func configFileLocations() {
        let added = ProviderID(kind: .claude, accountID: "work", home: "/tmp/h")
        #expect(ClaudePlanInfo.configFiles(for: added).map(\.path) == ["/tmp/h/.claude.json"])
        #expect(ClaudePlanInfo.configFiles(for: .default(.claude), homeDirectory: "/Users/x").map(\.path)
                == ["/Users/x/.claude.json", "/Users/x/.claude/.claude.json"])
        #expect(ClaudePlanInfo.load(for: .default(.codex)) == nil)
    }

    @Test func monthlyRenewal() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let info = try #require(ClaudePlanInfo.parse(config(uuid: "u1")))
        let at = ISO8601DateFormatter().date(from: "2026-12-20T00:00:00Z")!
        let next = try #require(info.nextMonthlyRenewal(after: at, calendar: calendar))
        #expect(calendar.dateComponents([.month, .day], from: next) == DateComponents(month: 12, day: 21))
    }

    @Test func incrementsCountNewWindowsAndWeeklyResets() {
        let reset = now.addingTimeInterval(hour)
        let samples = [
            QuotaSample(t: now.addingTimeInterval(-3 * hour), s: 0.3, w: 0.5, r: reset),  // baseline
            QuotaSample(t: now.addingTimeInterval(-2 * hour), s: 0.5, w: 0.6, r: reset),
            QuotaSample(t: now.addingTimeInterval(-hour), s: 0.4, w: 0.1, r: reset),       // weekly reset
            QuotaSample(t: now.addingTimeInterval(2 * hour), s: 0.2, w: 0.15, r: reset.addingTimeInterval(5 * hour)),
        ]
        let inc = PlanFit.increments(samples, duration: 5 * hour)
        #expect(inc.map(\.session).map { ($0 * 100).rounded() } == [20, 0, 20])
        #expect(inc.map(\.weekly).map { ($0 * 100).rounded() } == [10, 10, 5])
    }

    @Test func lightAccountsFitInOne() throws {
        let plans = ["claude": try #require(ClaudePlanInfo.parse(config(uuid: "a"))),
                     "claude.b": try #require(ClaudePlanInfo.parse(config(uuid: "b")))]
        let b = ProviderID(kind: .claude, accountID: "b", home: "/tmp/b")
        let report = PlanFit.report(
            providers: [.default(.claude), b, .default(.codex)],
            samples: ["claude": history(days: 28, peak: 0.3),
                      "claude.b": history(days: 28, peak: 0.2, startHour: 9.5)],
            plans: plans, now: now
        )
        #expect(report.accounts.count == 2)
        #expect(report.accounts.allSatisfy { $0.isLowShort && $0.isLowLong && $0.confidence == .high })
        let merge = try #require(report.merges.first)
        #expect(merge.comparable && merge.mergedHits == 0 && merge.mergedOverflow == 0 && merge.oneIsEnough)
        // B's readings all land inside A's window, so each day is one window.
        #expect(merge.mergedWindows == 28)
    }

    @Test func overlappingHeavyUseWouldHitLimits() throws {
        let plans = ["claude": try #require(ClaudePlanInfo.parse(config(uuid: "a"))),
                     "claude.b": try #require(ClaudePlanInfo.parse(config(uuid: "b")))]
        let b = ProviderID(kind: .claude, accountID: "b", home: "/tmp/b")
        let report = PlanFit.report(
            providers: [.default(.claude), b],
            samples: ["claude": history(days: 10, peak: 0.6, weeklyPerDay: 0.1),
                      "claude.b": history(days: 10, peak: 0.6, weeklyPerDay: 0.1, startHour: 10)],
            plans: plans, now: now
        )
        let merge = try #require(report.merges.first)
        // Two 60% days make 120%: 0.2 of a window over, on each of 9 days.
        #expect(abs(merge.mergedOverflow - 1.8) < 0.01)
        // The very first reading is only a baseline, so day one stays under 95%.
        #expect(merge.mergedHits == 9)
        #expect(!merge.oneIsEnough)
        #expect(report.accounts.allSatisfy { !$0.isLowShort && $0.confidence == .medium })
    }

    @Test func mirroredHistoryCountsOnce() throws {
        let plans = ["claude": try #require(ClaudePlanInfo.parse(config(uuid: "a"))),
                     "claude.b": try #require(ClaudePlanInfo.parse(config(uuid: "b")))]
        let b = ProviderID(kind: .claude, accountID: "b", home: "/tmp/b")
        // B recorded A's readings (a minute later) for the last 5 days.
        let shared = history(days: 5, peak: 0.6)
        let copy = shared.map { QuotaSample(t: $0.t.addingTimeInterval(60), s: $0.s, w: $0.w, r: $0.r) }
        let own = history(days: 12, peak: 0.1, startHour: 20).filter { $0.t < now.addingTimeInterval(-6 * 86400) }
        let report = PlanFit.report(providers: [.default(.claude), b],
                                    samples: ["claude": shared, "claude.b": own + copy], plans: plans, now: now)
        let merge = try #require(report.merges.first)
        #expect(merge.mirroredDays == 5)
        #expect(merge.mergedHits == 0)
        #expect(PlanFit.mirroredTimes(own, of: shared).isEmpty)
    }

    @Test func sameAccountTwiceAndDifferentPlans() throws {
        let b = ProviderID(kind: .claude, accountID: "b", home: "/tmp/b")
        let c = ProviderID(kind: .claude, accountID: "c", home: "/tmp/c")
        let plans = ["claude": try #require(ClaudePlanInfo.parse(config(uuid: "a"))),
                     "claude.b": try #require(ClaudePlanInfo.parse(config(uuid: "a"))),
                     "claude.c": try #require(ClaudePlanInfo.parse(config(uuid: "c", type: "claude_max", tier: "default_claude_max_5x")))]
        let samples = ["claude": history(days: 5, peak: 0.1), "claude.b": history(days: 5, peak: 0.1),
                       "claude.c": history(days: 5, peak: 0.1)]
        let report = PlanFit.report(providers: [.default(.claude), b, c], samples: samples, plans: plans, now: now)
        #expect(report.accounts[1].duplicateOf == .default(.claude))
        #expect(!report.accounts[1].isLowShort)
        #expect(report.merges.count == 1)
        #expect(report.merges[0].comparable == false && !report.merges[0].oneIsEnough)
        #expect(report.accounts[0].confidence == .low)

        // The copy with readings stands for the account, even when listed second.
        let sparse = PlanFit.report(providers: [.default(.claude), b], samples: ["claude.b": history(days: 5, peak: 0.1)],
                                    plans: plans, now: now)
        #expect(sparse.accounts[0].duplicateOf == b && sparse.accounts[1].duplicateOf == nil)
    }

    @Test func feedbackLineHasNumbersOnly() throws {
        let report = PlanFit.report(providers: [.default(.claude)], samples: ["claude": history(days: 3, peak: 0.1)],
                                    plans: [:], now: now)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        PlanFitFeedback.append(PlanFitFeedback(t: now, useful: true, report: report), directory: dir)
        PlanFitFeedback.append(PlanFitFeedback(t: now, useful: false, report: report), directory: dir)
        let text = try String(contentsOf: dir.appendingPathComponent("plan-fit-feedback.jsonl"), encoding: .utf8)
        #expect(text.split(separator: "\n").count == 2)
        #expect(text.contains("\"days7\":3") && !text.contains("@"))
    }
}
