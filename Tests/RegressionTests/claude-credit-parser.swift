import Foundation
import Testing
@testable import QuotaWarmerCore

struct ClaudeCreditParserTests {
    private func read(_ body: String) throws -> [ResetCredit]? {
        let payload = try JSONSerialization.jsonObject(with: Data("{\"cedar_ember\":\(body)}".utf8))
        return QuotaProvider.claudeCreditReading(payload, now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func missingOrRestrictedDoesNotMeanZero() throws {
        #expect(QuotaProvider.claudeCreditReading([:]) == nil)
        for body in [
            #"null"#,
            #"{"eligible":false,"ineligible_reason":"surface","grants":[]}"#,
            #"{"eligible":1,"grants":[]}"#,
            #"{"eligible":true}"#,
            #"{"eligible":true,"grants":[{"resets_left":true}]}"#,
            #"{"eligible":true,"grants":[{"resets_left":-1}]}"#,
            #"{"eligible":true,"grants":[{"resets_left":1.5}]}"#,
            #"{"eligible":true,"grants":[{"resets_left":1,"paused":0}]}"#,
            #"{"eligible":true,"grants":[{"resets_left":1,"ends_at":"bad"}]}"#,
            #"{"eligible":true,"grants":[{"resets_left":2},{}]}"#
        ] {
            #expect(try read(body) == nil)
        }
    }

    @Test func validEmptyOrAvailable() throws {
        #expect(try read(#"{"eligible":true,"grants":[]}"#) == [])
        let inactive = #"{"eligible":true,"grants":[{"resets_left":0},{"resets_left":1,"paused":true},{"resets_left":1,"ends_at":"2020-01-01T00:00:00Z"}]}"#
        #expect(try read(inactive) == [])
        let active = #"{"eligible":true,"grants":[{"resets_left":1,"ends_at":null},{"resets_left":2,"paused":false,"ends_at":"2030-01-01T00:00:00.125+00:00"}]}"#
        let result = try #require(try read(active))
        #expect(result.map(\.count) == [2, 1])
        #expect(Set(result.map(\.id)).count == 2)
    }

    @Test func cliNeedsExplicitUnambiguousCount() {
        #expect(QuotaProvider.claudeCLIResetCredits("Current session: 7% used\nBanked resets: 2")?.first?.count == 2)
        #expect(QuotaProvider.claudeCLIResetCredits("  0 banked resets available  ") == [])
        for output in ["", "Current week: resets Dec 25", "Banked resets: -1", "Banked resets: 1.2",
                       "Banked resets: 2 (used)", "Banked resets: 1\n2 banked resets available",
                       "Banked resets: 1\nBanked resets: unknown"] {
            #expect(QuotaProvider.claudeCLIResetCredits(output) == nil)
        }
    }
}

struct ClaudeCreditCacheTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func independentAccountsAndRefresh() {
        var a = ClaudeCreditCache()
        var b = ClaudeCreditCache()
        let grants = [ResetCredit(id: "a", title: "Full", expiresAt: nil, count: 2)]
        #expect(a.isDue(now: now, manual: false))
        #expect(a.display(now: now) == .unavailable)
        a.record(grants, now: now)
        b.record([], now: now)
        #expect(a.display(now: now) == .available(grants))
        #expect(b.display(now: now) == .empty)
        #expect(!a.isDue(now: now.addingTimeInterval(7199), manual: false))
        #expect(a.isDue(now: now.addingTimeInterval(7200), manual: false))
        #expect(a.isDue(now: now.addingTimeInterval(30), manual: true))
        #expect(a.display(now: now.addingTimeInterval(7200)) == .stale(grants, now))
        a.record(nil, now: now.addingTimeInterval(50))
        #expect(a.display(now: now.addingTimeInterval(51)) == .stale(grants, now))
        #expect(b.display(now: now.addingTimeInterval(51)) == .empty)
        b.record(nil, now: now.addingTimeInterval(51))
        #expect(b.display(now: now.addingTimeInterval(52)) == .unavailable)
    }

    @Test func expiredCardsDoNotImplyConfirmedZero() {
        var cache = ClaudeCreditCache()
        let expiry = now.addingTimeInterval(300)
        cache.record([ResetCredit(id: "a", title: "Full", expiresAt: expiry)], now: now)
        #expect(cache.display(now: expiry) == .unavailable)
        cache.record(nil, now: expiry)
        #expect(cache.display(now: expiry) == .unavailable)
        cache.record([], now: expiry)
        #expect(cache.display(now: expiry) == .empty)
    }

    @Test func idleQuotaKeepsEvidenceSeparateFromWindowIdentity() {
        let provider = QuotaProvider()
        func snapshot(_ eligible: Bool) -> QuotaSnapshot {
            provider.claudeSnapshot(payload: ["five_hour": NSNull(), "cedar_ember": [
                "eligible": eligible, "grants": [] as [[String: Any]]
            ] as [String: Any]] as [String: Any], source: "fixture", corroboratingSource: nil, message: nil, now: now)
        }
        let empty = snapshot(true)
        let blocked = snapshot(false)
        #expect(empty.claudeCreditsConfirmed)
        #expect(!blocked.claudeCreditsConfirmed)
        #expect(empty.rawWindowKey == blocked.rawWindowKey)
        #expect(empty.fiveHour?.isIdle == true)
    }
}
