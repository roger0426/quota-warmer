import Foundation
import Testing
@testable import QuotaWarmerCore

struct SpacingOptimizerTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func history(_ hitAt: Int?, windows: Int = 3) -> [QuotaSample] {
        (1...windows).flatMap { day -> [QuotaSample] in
            let reset = now.addingTimeInterval(-Double(day * 86400))
            return [60, hitAt ?? 120, 280].map { minute in
                QuotaSample(t: reset.addingTimeInterval(Double(minute - 300) * 60),
                            s: minute >= (hitAt ?? 301) ? 0.95 : 0.4, w: nil, r: reset)
            }
        }
    }

    @Test func asymmetricUsage() {
        let fast = history(90)
        let slow = history(nil)
        #expect(WarmSpacingOptimizer.offsets(history: [fast, slow], now: now) == [0, 90])
        #expect(WarmSpacingOptimizer.offsets(history: [slow, fast], now: now) == [0, 210])
        #expect(WarmSpacingOptimizer.offsets(history: [slow, slow, slow], now: now) == [0, 100, 200])
        #expect(WarmSpacingOptimizer.offsets(history: [history(5), slow], now: now) == [0, 75])
    }

    @Test func insufficientEvidence() {
        let full = history(90)
        let partial = history(nil).filter { $0.r!.timeIntervalSince($0.t) > 3600 }
        let idle = QuotaSample(t: now, s: 0, w: nil, r: nil)
        let current = QuotaSample(t: now, s: 1, w: nil, r: now.addingTimeInterval(300))
        let short = history(90, windows: 2)
        let drift = short.map { QuotaSample(t: $0.t, s: $0.s, w: nil, r: $0.r?.addingTimeInterval(30)) }
        #expect(WarmSpacingOptimizer.offsets(history: [full, short + drift + [idle, current]], now: now) == nil)
        #expect(WarmSpacingOptimizer.offsets(history: [full, partial], now: now) == nil)
        #expect(WarmSpacingOptimizer.offsets(history: [full, full], now: now.addingTimeInterval(29 * 86400)) == nil)
        #expect(WarmSpacingOptimizer.offsets(history: [full], now: now) == nil)
    }
}

struct WarmGroupTests {
    private let a = ProviderID.default(.claude)
    private let b = ProviderID(kind: .claude, accountID: "work")
    private let c = ProviderID.default(.codex)

    @Test func participationAndOffsets() {
        var group = WarmGroup(members: [b.id, a.id, c.id])
        let accounts = group.active([a, c, b])
        #expect(accounts == [b, a, c])
        #expect(group.active([a, c]) == [a, c])
        #expect(group.offsets(for: accounts, duration: 18000, optimized: nil) == [0, 100, 200])
        #expect(group.offsets(for: accounts, duration: 18000, optimized: [0, 80, 190]) == [0, 80, 190])
        group.mode = .even
        #expect(group.offsets(for: [b, c], duration: 18000, optimized: [0, 90]) == [0, 150])
        group.mode = .custom
        group.minutes[c.id] = 90
        #expect(group.offsets(for: [a, c], duration: 18000, optimized: nil) == [0, 90])
        group.mode = .off
        #expect(group.active(accounts).isEmpty)
    }

    @Test func persistentAnchorAndRealWindows() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let group = WarmGroup(mode: .custom, members: [a.id, b.id], minutes: [b.id: 90])
        settings.warmGroups = [group]
        #expect(settings.warmGroups == [group])
        let start = Date(timeIntervalSince1970: 1800000000)
        func at(_ minutes: Int) -> Date { start.addingTimeInterval(Double(minutes * 60)) }
        func due(_ index: Int, _ minute: Int, lead: Date? = nil) -> Date? {
            group.deadline(index: index, offsets: [0, 90], starts: [lead, nil],
                           duration: 18000, now: at(minute), defaults: defaults)
        }
        #expect(due(1, 0) == at(90))
        #expect(due(0, 0) == nil)
        #expect(due(1, 45) == at(90))
        #expect(due(1, 90) == nil)
        #expect(due(1, 390, lead: at(300)) == nil)
        #expect(due(1, 610, lead: at(605)) == at(695))
        #expect(due(1, 701) == nil)
        let reverseWake = group.deadline(index: 0, offsets: [0, 90], starts: [nil, at(701)],
                                         duration: 18000, now: at(701), defaults: defaults)
        #expect(reverseWake == at(911))
        #expect(group.deadline(index: 0, offsets: [0, 90], starts: [nil, at(701)],
                               duration: 18000, now: at(706), defaults: defaults) == at(911))
        #expect(group.deadline(index: 0, offsets: [0, 90], starts: [nil, at(701)],
                               duration: 18000, now: at(911), defaults: defaults) == nil)
        settings.warmGroups = []
        #expect(defaults.object(forKey: group.anchorKey) == nil)
    }
}
