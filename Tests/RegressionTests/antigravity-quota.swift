import Foundation
import Testing
@testable import QuotaWarmerCore

/// `agy -p /usage --output-format json` (agy 1.5.11) → the Antigravity
/// snapshot: only the "Gemini Models" group, idle detection, warm-up argv.
@Suite struct AntigravityQuotaTests {
    static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    static func output(fiveHour: (Double, String), weekly: (Double, String)) -> String {
        """
        {"conversation_id":"","status":"SUCCESS","response":"…","usage":{"input_tokens":0,"output_tokens":0},"command":{"name":"usage","data":{"description":"…","groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":\(weekly.0),"reset_time":"\(weekly.1)"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":\(fiveHour.0),"reset_time":"\(fiveHour.1)"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":0.1,"reset_time":"1970-01-01T00:00:00Z"},{"id":"3p-5h","window":"5h","remaining_fraction":0.2,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}
        """
    }

    @Test func idleWindowsSlideWithNow() throws {
        // Measured 2026-11-27: before any use both resets are now + window.
        let now = Self.iso.date(from: "2026-11-27T05:55:54Z")!
        let snapshot = try QuotaProvider.antigravitySnapshot(
            output: Self.output(fiveHour: (1, "2026-11-27T10:55:54Z"), weekly: (1, "2026-12-04T05:55:54Z")),
            now: now
        )
        #expect(snapshot.tool == .antigravity)
        #expect(snapshot.fiveHour?.isIdle == true)
        #expect(snapshot.weekly?.isIdle == true)
        #expect(snapshot.fiveHour?.remainingPercent == 1)
        #expect(snapshot.rawWindowKey.hasSuffix("|idle"))
    }

    @Test func startedWindowsAreLiveAndReadGeminiOnly() throws {
        // After one warm-up (07:28:17Z), queried 10 s later.
        let now = Self.iso.date(from: "2026-11-27T07:28:27Z")!
        let snapshot = try QuotaProvider.antigravitySnapshot(
            output: "warning: something\n" + Self.output(
                fiveHour: (0.9899333119392395, "2026-11-27T12:28:17Z"),
                weekly: (0.9948716759681702, "2026-12-04T07:28:17Z")
            ),
            now: now
        )
        let fiveHour = try #require(snapshot.fiveHour)
        let weekly = try #require(snapshot.weekly)
        #expect(!fiveHour.isIdle)
        #expect(!weekly.isIdle)
        #expect(abs(fiveHour.usedPercent - 0.0100666880607605) < 1e-9)
        #expect(fiveHour.resetAt == Self.iso.date(from: "2026-11-27T12:28:17Z"))
        #expect(weekly.name == "Weekly")
        #expect(snapshot.extras.isEmpty)
        #expect(snapshot.rawWindowKey.contains("2026-11-27T12:28:17Z"))
    }

    @Test func fullButStartedWindowIsNotIdle() throws {
        // 100% left but the reset is fixed well inside the window: started.
        let now = Self.iso.date(from: "2026-11-27T09:00:00Z")!
        let snapshot = try QuotaProvider.antigravitySnapshot(
            output: Self.output(fiveHour: (1, "2026-11-27T12:28:17Z"), weekly: (1, "2026-12-04T07:28:17Z")),
            now: now
        )
        #expect(snapshot.fiveHour?.isIdle == false)
    }

    @Test func missingGeminiGroupIsMalformed() {
        let output = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Claude and GPT models","buckets":[]}]}}}"#
        #expect(throws: QuotaProviderError.self) {
            try QuotaProvider.antigravitySnapshot(output: output)
        }
        #expect(throws: QuotaProviderError.self) {
            try QuotaProvider.antigravitySnapshot(output: "Gemini Models\tWeekly Limit Remaining\t100%")
        }
    }

    @Test func warmupCommandAndResultParsing() {
        let args = ToolID.antigravity.warmupArguments(model: "gemini-3.8-flash-low")
        #expect(args.first == "agy")
        #expect(args.contains("--sandbox"))
        #expect(args.contains("--disable-slash-commands"))
        #expect(args.suffix(2) == ["-p", "Reply with one word."])
        #expect(ToolID.antigravity.legacyWarmupArguments(model: "x") == nil)
        #expect(ToolID.antigravity.logDirectoryURL == nil)
        #expect(!ToolID.antigravity.supportsExtraAccounts)

        let success = #"{"conversation_id":"5c86","status":"SUCCESS","response":"ok\n","duration_seconds":3.57,"num_turns":1,"usage":{"input_tokens":10841,"output_tokens":1,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":10842}}"#
        #expect(WarmupRunner.warmupTokens(in: success) == 10842)
        #expect(WarmupRunner.displayOutput(success) == "ok\n")

        let invalid = #"{"conversation_id":"","status":"ERROR","response":"","error":"invalid model selection (--model \"nope\" --effort \"\"): model nope is not recognized as a known model or custom model in settings","usage":{"input_tokens":0,"output_tokens":0}}"#
        #expect(WarmupRunner.isInvalidModelFailure(invalid))
        #expect(WarmupRunner.failureDetail(invalid).contains("not recognized as a known model"))
    }
}
