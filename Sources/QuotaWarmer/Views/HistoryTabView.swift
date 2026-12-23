import Charts
import SwiftUI

/// Usage over time: how full each 5-hour window got, the session/weekly
/// trend, daily tokens from the local CLI logs and the busy hours — for one
/// account, or for every account at once ("All"). Quota samples are recorded
/// on every successful poll (`UsageHistoryStore`); token data comes from each
/// account's `tokenUsageSummary`, once per log folder.
struct HistoryTabView: View {
    static let allKey = "all"

    @EnvironmentObject var appState: AppState
    @AppStorage("historyRange") private var rangeRaw = HistoryRange.week.rawValue
    @AppStorage("historyProvider") private var providerKey = HistoryTabView.allKey
    @AppStorage(AppSettings.Key.planFitExperimental) private var planFitOn = false
    @State private var samplesByKey: [String: [QuotaSample]] = [:]
    @State private var loaded = false
    @State private var showImpact = false
    @State private var offset = 0
    /// The oldest stored quota reading or local-log hour, for the navigator.
    @State private var oldest: Date?

    private var range: HistoryRange { HistoryRange(rawValue: rangeRaw) ?? .week }

    /// nil = All.
    private var selectedProvider: ProviderID? {
        appState.providers.first { $0.storageKey == providerKey }
    }

    private var selectedProviders: [ProviderID] {
        selectedProvider.map { [$0] } ?? appState.providers
    }

    /// Accounts that share a log folder hold the same token data; only the
    /// first of them carries it, so "All" counts each folder once.
    private var series: [HistorySeries] {
        var seenLogs = Set<String>()
        return selectedProviders.map { tool in
            let state = appState.state(for: tool)
            let firstForLog = seenLogs.insert(state.tokenLogKey ?? tool.storageKey).inserted
            return HistorySeries(
                tool: tool,
                samples: samplesByKey[tool.storageKey] ?? [],
                tokens: firstForLog ? state.tokenUsageSummary : nil,
                tokenLogSharedWith: appState.sharedLogNames(for: tool),
                isMonitored: state.isMonitored,
                isFetchingTokens: state.isFetchingTokenUsage
            )
        }
    }

    /// Reloads when the selection, range or any selected account's latest
    /// reading changes.
    private var loadKey: String {
        let fetches = selectedProviders
            .map { appState.state(for: $0).lastSuccessfulFetch?.timeIntervalSince1970 ?? 0 }
            .map { String(Int($0)) }
            .joined(separator: ",")
        return "\(providerKey)|\(range.rawValue)|\(offset)|\(fetches)"
    }

    /// Any account's newest reading, so Plan fit recomputes on every poll.
    private var planFitKey: String {
        appState.providers
            .map { "\($0.storageKey)=\(Int(appState.state(for: $0).lastSuccessfulFetch?.timeIntervalSince1970 ?? 0))" }
            .joined(separator: ",")
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: DS.Page.spacing) {
                if showImpact {
                    PanelHeader(title: "Impact") { EmptyView() }
                } else {
                    rangeHeader
                }
                HistoryModeToggle(showImpact: $showImpact)
                providerPicker
                if planFitOn && !showImpact && appState.providers.contains(where: { $0.kind == .claude }) {
                    PlanFitCard(providers: appState.providers, reloadKey: planFitKey)
                }
                if showImpact {
                    ImpactView(providers: selectedProviders)
                } else {
                    HistoryContent(
                        series: series,
                        combined: selectedProvider == nil,
                        range: range,
                        end: window.end,
                        loaded: loaded
                    )
                }
            }
            .padding(.horizontal, DS.Page.side)
            .padding(.top, DS.Page.top)
            .padding(.bottom, DS.Page.bottom)
            // History shows every chart at once: the panel grows to its
            // content, and scrolls only when the screen is too short.
            .reportsPanelHeight()
        }
        .task(id: loadKey) {
            let window = self.window
            var loadedSamples: [String: [QuotaSample]] = [:]
            var first: Date?
            for tool in selectedProviders {
                let all = await UsageHistoryStore.shared.samples(for: tool, since: .distantPast)
                if let t = all.first?.t { first = min(first ?? t, t) }
                loadedSamples[tool.storageKey] = all.filter { $0.t >= window.start && $0.t <= window.end }
            }
            for entry in series {
                if let hour = entry.tokens?.hourly.first?.hour { first = min(first ?? hour, hour) }
            }
            samplesByKey = loadedSamples
            oldest = first
            loaded = true
        }
    }

    /// Rolling: the current window ends now; each step back is one window length.
    private var window: RangeWindow {
        RangeWindow.rolling(hours: Int(range.interval / 3600), offset: offset)
    }

    private var rangeHeader: some View {
        let window = self.window
        return RangeHeader(
            window: window,
            canGoBack: window.canGoBack(oldest: oldest),
            partialNote: window.isPartial(oldest: oldest)
                ? oldest.map { String(localized: "History starts \($0.formatted(.dateTime.month(.abbreviated).day().hour().minute())).") }
                : nil,
            pillLabel: range.label,
            pillHelp: String(localized: "Range: \(range.longLabel). Click to change."),
            onStep: { offset = max($0, 0) },
            onCycle: {
                rangeRaw = range.next.rawValue
                offset = 0
            }
        )
    }

    private var providerPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip(title: "All", selected: selectedProvider == nil, color: DS.C.ink) {
                    providerKey = Self.allKey
                } icon: {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 10, weight: .semibold))
                }
                ForEach(appState.providers) { tool in
                    chip(title: LocalizedStringKey(tool.shortName), selected: tool == selectedProvider, color: DS.C.history(tool.kind)) {
                        providerKey = tool.storageKey
                    } icon: {
                        Image(tool.kind.glyphAssetName)
                            .resizable()
                            .renderingMode(.template)
                            .scaledToFit()
                            .frame(width: 12, height: 12)
                    }
                }
            }
        }
    }

    private func chip<Icon: View>(
        title: LocalizedStringKey,
        selected: Bool,
        color: Color,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                icon()
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .foregroundStyle(selected ? DS.C.onInk : DS.C.textSub)
            .background(selected ? color : DS.C.surfaceHigh, in: Capsule())
            .overlay(Capsule().stroke(selected ? .clear : DS.C.border, lineWidth: 1))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A window bar in the "Peak per 5h window" chart.
private struct WindowBar: Identifiable {
    let id: String
    let account: String
    let window: QuotaWindowSummary
    /// The window's span cut to the chart's range, so an open window (whose
    /// reset is still ahead) or one that began before the range stays inside.
    let start: Date
    let end: Date
    let color: Color
}

/// A day bar in the 30-day "Peak 5h window per day" chart.
private struct DayPeakBar: Identifiable {
    let id: String
    let account: String
    let day: Date
    let peak: Double
    let color: Color
}

/// One account's data for the History charts.
struct HistorySeries: Identifiable {
    let tool: ProviderID
    let samples: [QuotaSample]
    let tokens: TokenUsageSummary?
    /// Other accounts writing to the same log folder (see `ToolState`).
    let tokenLogSharedWith: [String]
    let isMonitored: Bool
    let isFetchingTokens: Bool

    var id: String { tool.storageKey }

    var windows: [QuotaWindowSummary] {
        UsageHistory.windows(from: samples, duration: tool.windowDuration)
    }
}

enum HistoryRange: String, CaseIterable, Identifiable {
    case day, week, month

    var id: String { rawValue }

    var next: HistoryRange {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    var label: String {
        switch self {
        case .day: return String(localized: "24h")
        case .week: return String(localized: "7d")
        case .month: return String(localized: "30d")
        }
    }

    /// "last 7 days", for card titles.
    var longLabel: String {
        switch self {
        case .day: return String(localized: "last 24 hours")
        case .week: return String(localized: "last 7 days")
        case .month: return String(localized: "last 30 days")
        }
    }

    var accessibilityLabel: String { longLabel }

    var interval: TimeInterval {
        switch self {
        case .day: return 24 * 3600
        case .week: return 7 * 24 * 3600
        case .month: return 30 * 24 * 3600
        }
    }

    /// Days of local-log token bars to show.
    var dayCount: Int {
        switch self {
        case .day, .week: return 7
        case .month: return 30
        }
    }
}

/// The stat row and charts for one or more accounts. Every series is drawn
/// in its tool's History color (Claude orange, Codex blue), never by usage
/// level; on shared charts an added account is a lighter shade.
private struct HistoryContent: View {
    let series: [HistorySeries]
    let combined: Bool
    let range: HistoryRange
    /// The window's end: now, or earlier when navigated back.
    let end: Date
    let loaded: Bool

    var body: some View {
        let windowsByAccount = series.map { ($0, $0.windows) }
        let allWindows = windowsByAccount.flatMap(\.1)
        let allSamples = series.flatMap(\.samples)
        let stats = UsageHistory.stats(samples: allSamples, windows: allWindows)
        // Combined: the account closest to its weekly cap is what matters.
        let weekly = combined
            ? series.compactMap { UsageHistory.stats(samples: $0.samples, windows: []).latestWeekly }.max()
            : stats.latestWeekly
        VStack(alignment: .leading, spacing: DS.Page.spacing) {
            statRow(stats, weekly: weekly)
            dailyTokensCard
            heatmapCard
            if loaded && allSamples.isEmpty {
                emptyCard
            } else {
                usageCard
                windowCard(windowsByAccount)
            }
        }
    }

    // MARK: - Stats

    private func statRow(_ stats: UsageHistoryStats, weekly: Double?) -> some View {
        let scope = combined ? String(localized: " across all accounts") : ""
        return HStack(spacing: 8) {
            statTile("Windows", value: "\(stats.windowCount)",
                     info: "How many 5-hour quota windows were opened\(scope) in this range. A window starts with your first message (or a warm-up) and resets 5 hours later.")
            statTile("Avg peak", value: stats.averagePeak.map(percent) ?? "–",
                     info: "On average, how full each window\(scope) got before it reset. Low means quota was left unused; high means you used most of it.")
            statTile("Hit limit", value: "\(stats.limitHits)",
                     info: "Windows\(scope) that reached 95% or more used — you ran out, or nearly ran out, before the window reset.",
                     tint: stats.limitHits > 0 ? DS.C.usageRed : nil)
            statTile("Weekly", value: weekly.map(percent) ?? "–",
                     info: combined
                        ? "The highest weekly quota use among your accounts, from each one's latest reading. Weekly quotas reset once a week."
                        : "How much of your weekly quota is used, from the latest reading. It resets once a week.")
        }
    }

    private func statTile(_ title: LocalizedStringKey, value: String, info: LocalizedStringKey, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .dsSectionLabel()
                .lineLimit(1)
                .fixedSize()
            HStack(alignment: .center, spacing: 2) {
                Text(value)
                    .font(.system(size: 17, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(tint ?? DS.C.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                InfoButton(title: title, text: info)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .dsCard(radius: DS.R.md)
    }

    // MARK: - Cards

    private var emptyCard: some View {
        let anyMonitored = series.contains(where: \.isMonitored)
        return card(title: "Quota usage", info: Self.usageInfo(combined: combined)) {
            VStack(alignment: .leading, spacing: 4) {
                Text("No readings in this range yet.")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DS.C.text)
                Text(anyMonitored
                     ? "Quota Warmer+ saves a reading on every quota check; charts fill in over the next few hours."
                     : "Monitoring is Off. Switch an account to Monitor to start recording quota history.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DS.C.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
        }
    }

    /// Over 30 days the 5-hour line resets ~150 times and turns into a solid
    /// comb, so that range charts the weekly quota alone; the per-window
    /// picture lives in the peak chart below.
    private var showsSessionLine: Bool { range != .month }

    private var usageCard: some View {
        let start = end.addingTimeInterval(-range.interval)
        let trailing = HStack(spacing: 8) {
            legend
            recordingSince(start: start)
        }
        return card(title: showsSessionLine ? "Quota used" : "Weekly quota used", info: Self.usageInfo(combined: combined, session: showsSessionLine), trailing: trailing) {
            Chart {
                ForEach(series) { entry in
                    let color = lineColor(entry)
                    let weekly = UsageHistory.chartPoints(entry.samples) { $0.w.map { $0 * 100 } }
                    let bridges = UsageHistory.bridges(weekly)
                    // Faint, dotted: the weekly value across a short unmeasured
                    // stretch (usually the night), so it doesn't break apart.
                    ForEach(bridges) { bridge in
                        ForEach([bridge.from, bridge.to]) { point in
                            LineMark(
                                x: .value("Time", point.t),
                                y: .value("Weekly", point.value),
                                series: .value("Segment", "\(entry.id)-\(bridge.id)")
                            )
                            .foregroundStyle((showsSessionLine && !combined ? DS.C.textSub : color).opacity(0.4))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [1.5, 2.5]))
                        }
                    }
                    if showsSessionLine {
                        let session = UsageHistory.chartPoints(entry.samples) { $0.s.map { $0 * 100 } }
                        // A lone reading (first poll, or one between gaps) draws no line.
                        let segmentSizes = Dictionary(grouping: session, by: \.segment).mapValues(\.count)
                        let lonePoints = session.filter { segmentSizes[$0.segment] == 1 }
                        ForEach(session) { point in
                            if !combined {
                                AreaMark(
                                    x: .value("Time", point.t),
                                    y: .value("Session", point.value),
                                    series: .value("Segment", "\(entry.id)-s\(point.segment)")
                                )
                                .foregroundStyle(color.opacity(0.16))
                                .interpolationMethod(.stepEnd)
                            }
                            LineMark(
                                x: .value("Time", point.t),
                                y: .value("Session", point.value),
                                series: .value("Segment", "\(entry.id)-s\(point.segment)")
                            )
                            .foregroundStyle(color)
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                            .interpolationMethod(.stepEnd)
                        }
                        ForEach(lonePoints) { point in
                            PointMark(x: .value("Time", point.t), y: .value("Session", point.value))
                                .foregroundStyle(color)
                                .symbolSize(18)
                        }
                        ForEach(weekly) { point in
                            LineMark(
                                x: .value("Time", point.t),
                                y: .value("Weekly", point.value),
                                series: .value("Segment", "\(entry.id)-w\(point.segment)")
                            )
                            .foregroundStyle(combined ? color.opacity(0.7) : DS.C.textSub)
                            .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                        }
                    } else {
                        // Weekly only: the hero line, filled when it's alone. The
                        // fill follows bridged stretches so it doesn't strobe at gaps.
                        if !combined {
                            ForEach(UsageHistory.joiningBridges(weekly)) { point in
                                AreaMark(
                                    x: .value("Time", point.t),
                                    y: .value("Weekly", point.value),
                                    series: .value("Segment", "\(entry.id)-a\(point.segment)")
                                )
                                .foregroundStyle(color.opacity(0.14))
                            }
                        }
                        ForEach(weekly) { point in
                            LineMark(
                                x: .value("Time", point.t),
                                y: .value("Weekly", point.value),
                                series: .value("Segment", "\(entry.id)-w\(point.segment)")
                            )
                            .foregroundStyle(color)
                            .lineStyle(StrokeStyle(lineWidth: 1.6))
                        }
                    }
                }
            }
            .chartXScale(domain: timeDomain(start: start, end: end))
            .chartYScale(domain: 0...100)
            .chartPlotStyle { $0.clipped() }
            .chartYAxis { percentAxis }
            .chartXAxis { timeAxis(timeDomain(start: start, end: end)) }
            .chartHoverTip { usageTip(at: $0) }
            .frame(height: 120)
            .accessibilityLabel(Text("Quota used over \(range.longLabel)"))
            .accessibilityValue(Text(usageSummary))
        }
    }

    /// Hover readout for the usage chart: each account's latest reading at
    /// or before the pointer, skipped across gaps (app off, Mac asleep).
    private func usageTip(at date: Date) -> ChartHoverTip? {
        var rows: [ChartHoverTip.Row] = []
        var shown: Date?
        for entry in series {
            guard let sample = entry.samples.last(where: { $0.t <= date }),
                  date.timeIntervalSince(sample.t) <= 45 * 60 else { continue }
            let name = series.count > 1 ? entry.tool.shortName + " " : ""
            if showsSessionLine, let s = sample.s {
                rows.append(.init(label: name + String(localized: "5h"), value: CostFormat.percent(s), color: lineColor(entry)))
            }
            if let w = sample.w {
                rows.append(.init(label: name + String(localized: "Weekly"), value: CostFormat.percent(w),
                                  color: showsSessionLine && !combined ? DS.C.textSub : lineColor(entry)))
            }
            shown = max(shown ?? sample.t, sample.t)
        }
        guard let shown, !rows.isEmpty else { return nil }
        return ChartHoverTip(x: date, heading: ChartHoverTip.heading(at: shown), rows: rows)
    }

    /// One-line spoken summary of the usage chart: the most-used window peak in range.
    private var usageSummary: String {
        let peaks = series.flatMap(\.windows).filter { $0.resetAt >= end.addingTimeInterval(-range.interval) }
        guard let peak = peaks.map(\.peakUsed).max() else { return String(localized: "No readings in this range") }
        return String(localized: "Highest window peak \(Int((peak * 100).rounded()))%")
    }

    @ViewBuilder
    private var legend: some View {
        HStack(spacing: 8) {
            if combined {
                ForEach(series) { entry in
                    legendItem(LocalizedStringKey(entry.tool.shortName), color: lineColor(entry), dashed: false)
                }
                if showsSessionLine { legendItem("Weekly", color: DS.C.textSub, dashed: true) }
            } else if showsSessionLine {
                legendItem("5h", color: series.first.map(lineColor) ?? DS.C.textSub, dashed: false)
                legendItem("Weekly", color: DS.C.textSub, dashed: true)
            }
        }
    }

    private func legendItem(_ label: LocalizedStringKey, color: Color, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            Capsule()
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [2, 2] : []))
                .frame(width: 12, height: 1.5)
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(DS.C.textMuted).lineLimit(1)
        }
    }

    /// 24h / 7d: one bar per window across the hours it was open. 30d: a
    /// 5-hour span is ~2pt wide there, so each bar is a day instead — the
    /// fullest window that opened that day.
    private func windowCard(_ windowsByAccount: [(HistorySeries, [QuotaWindowSummary])]) -> some View {
        let start = end.addingTimeInterval(-range.interval)
        let daily = range == .month
        var visible: [WindowBar] = []
        var days: [DayPeakBar] = []
        if daily {
            for (entry, windows) in windowsByAccount {
                for peak in UsageHistory.dailyPeaks(windows, days: range.dayCount, now: end, calendar: .current) {
                    guard let value = peak.peak else { continue }
                    days.append(DayPeakBar(id: "\(entry.id)-\(peak.day.timeIntervalSince1970)", account: entry.tool.shortName,
                                           day: peak.day, peak: value, color: lineColor(entry)))
                }
            }
        } else {
            for (entry, windows) in windowsByAccount {
                for window in windows where window.resetAt >= start {
                    // A small gap on both ends keeps back-to-back windows apart.
                    let inset = window.duration * 0.06
                    let barStart = max(window.startAt.addingTimeInterval(inset), start)
                    let barEnd = min(window.resetAt.addingTimeInterval(-inset), end)
                    guard barEnd > barStart else { continue }
                    // Accounts overlap, so combined bars are see-through.
                    visible.append(WindowBar(
                        id: "\(entry.id)-\(window.resetAt.timeIntervalSince1970)",
                        account: entry.tool.shortName,
                        window: window,
                        start: barStart,
                        end: barEnd,
                        color: combined ? lineColor(entry).opacity(0.7) : lineColor(entry)
                    ))
                }
            }
        }
        let info: LocalizedStringKey
        switch (daily, combined) {
        case (true, false):
            info = "One bar per day: the fullest 5-hour window that opened that day, as the most of it used before it reset. The dashed line is the 95% limit."
        case (true, true):
            info = "One bar per day: the fullest 5-hour window that opened that day, as the most of it used before it reset. The dashed line is the 95% limit. Accounts sit side by side."
        case (false, false):
            info = "One bar per 5-hour window, spanning the hours it was open; its height is the most of the window that was used before it reset. The dashed line is the 95% limit."
        case (false, true):
            info = "One bar per 5-hour window, spanning the hours it was open; its height is the most of the window that was used before it reset. The dashed line is the 95% limit. Each account has its own color, see-through where windows overlap."
        }
        let isEmpty = daily ? days.isEmpty : visible.isEmpty
        return card(title: daily ? "Peak 5h window per day" : "Peak per 5h window", info: info, trailing: recordingSince(start: start)) {
            if isEmpty {
                Text("No opened windows in this range.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DS.C.textMuted)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                Chart {
                    limitRule
                    if daily {
                        ForEach(days) { bar in
                            BarMark(
                                x: .value("Day", bar.day, unit: .day),
                                y: .value("Peak", bar.peak * 100),
                                width: .ratio(0.8)
                            )
                            .foregroundStyle(bar.color)
                            .position(by: .value("Account", bar.account))
                            .cornerRadius(1.5)
                        }
                    } else {
                        // Spans the window's real 5 hours, so bars read as time
                        // on the same axis as the usage chart above.
                        ForEach(visible) { bar in
                            RectangleMark(
                                xStart: .value("Start", bar.start),
                                xEnd: .value("Reset", bar.end),
                                yStart: .value("Base", 0.0),
                                yEnd: .value("Peak", bar.window.peakUsed * 100)
                            )
                            .foregroundStyle(bar.color)
                            .cornerRadius(1.5)
                        }
                    }
                }
                .chartXScale(domain: timeDomain(start: start, end: end))
                .chartYScale(domain: 0...100)
                .chartPlotStyle { $0.clipped() }
                .chartYAxis { percentAxis }
                .chartXAxis { timeAxis(timeDomain(start: start, end: end)) }
                .chartHoverTip { date in
                    if daily {
                        guard let bucket = Calendar.current.hoverBucket(date, unit: .day) else { return nil }
                        let hits = days.filter { $0.day == bucket.start }
                        guard !hits.isEmpty else { return nil }
                        return ChartHoverTip(x: bucket.middle, heading: ChartHoverTip.heading(bucket, unit: .day),
                                             rows: hits.map { .init(label: $0.account, value: CostFormat.percent($0.peak), color: $0.color) })
                    }
                    let hits = visible.filter { $0.start <= date && date <= $0.end }
                    guard let first = hits.first else { return nil }
                    let span = first.window.startAt.formatted(.dateTime.hour().minute()) + "–" + first.window.resetAt.formatted(.dateTime.hour().minute())
                    return ChartHoverTip(x: date, title: first.window.startAt.formatted(.dateTime.day().month(.abbreviated)), subtitle: span,
                                         rows: hits.map { .init(label: $0.account, value: CostFormat.percent($0.window.peakUsed), color: $0.color) })
                }
                .frame(height: 104)
                .accessibilityLabel(Text(daily ? "Peak 5-hour window per day" : "Peak per 5-hour window"))
                .accessibilityValue(Text("\(daily ? days.count : visible.count) windows in range"))
            }
        }
    }

    /// The x range every time chart shares, so dates line up card to card:
    /// the last 24 hours, or whole local days for 7d / 30d.
    private func timeDomain(start: Date, end: Date) -> ClosedRange<Date> {
        range == .day ? start...end : dayDomain(end: end)
    }

    /// The 24 whole local hours the hourly token bars cover.
    private func hourDomain(end: Date) -> ClosedRange<Date> {
        let calendar = Calendar.current
        let hour = calendar.dateInterval(of: .hour, for: end)?.start ?? end
        return hour.addingTimeInterval(-23 * 3600)...hour.addingTimeInterval(3600)
    }

    /// "since Oct 4" when quota history began inside the range, so an empty
    /// left side reads as "not recorded yet", not "no usage".
    @ViewBuilder
    private func recordingSince(start: Date) -> some View {
        if let first = series.compactMap({ $0.samples.map(\.t).min() }).min(),
           first.timeIntervalSince(start) > max(range.interval * 0.1, 3600) {
            Text("since \(first.formatted(range == .day ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day()))")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(DS.C.textMuted)
                .lineLimit(1)
        }
    }

    /// Whole local days, so the first and last day bars aren't cut in half.
    private func dayDomain(end: Date) -> ClosedRange<Date> {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: end)
        let first = calendar.date(byAdding: .day, value: -(range.dayCount - 1), to: today) ?? today
        let last = calendar.date(byAdding: .day, value: 1, to: today) ?? end
        return first...last
    }

    /// The 95% line a window counts as "hit limit" at (see the stat tile).
    @ChartContentBuilder
    private var limitRule: some ChartContent {
        RuleMark(y: .value("Limit", 95))
            .foregroundStyle(DS.C.textMuted.opacity(0.8))
            .lineStyle(StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
    }

    @AxisContentBuilder
    private var percentAxis: some AxisContent {
        AxisMarks(position: .leading, values: [0, 50, 100]) { value in
            AxisGridLine().foregroundStyle(DS.C.borderSoft)
            AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%").font(.system(size: 8.5)) }
        }
    }

    /// Token bars built from local-time hours, like Busy hours: one bar per
    /// hour for 24h, per local day for 7d / 30d. Accounts stack.
    private var dailyTokensCard: some View {
        let now = end
        let calendar = Calendar.current
        let hourlyView = range == .day
        let bars: [(HistorySeries, [TokenUsageHour])] = series.map { entry in
            let hours = entry.tokens?.hourly ?? []
            let buckets = hourlyView
                ? UsageHistory.recentHours(hours, count: 24, now: now, calendar: calendar)
                : UsageHistory.dayTotals(hours, days: range.dayCount, now: now, calendar: calendar)
            return (entry, buckets)
        }
        let overall = UsageHistory.total(bars.flatMap(\.1), at: now)
        let subtitle = String(localized: "\(TokenFormat.compact(overall.tokens)) tokens") + (overall.costUSD.map { " · $\(String(format: "%.2f", $0))" } ?? "")
        let reading = series.contains(where: \.isFetchingTokens)
        let unit: Calendar.Component = hourlyView ? .hour : .day
        let tokenDomain = hourlyView ? hourDomain(end: now) : dayDomain(end: now)
        var combinedNote = combined ? String(localized: " Each account is a segment of the bar.") : ""
        let shared = series.map(\.tokenLogSharedWith)
        if combined, shared.contains(where: { !$0.isEmpty }) {
            combinedNote += String(localized: " Accounts that share a log folder are one segment, under the first of them.")
        } else if !combined, let others = shared.first, !others.isEmpty {
            let names: String = others.formatted(.list(type: .and))
            combinedNote += String(localized: " This account shares its log folder with \(names), so these tokens include theirs.")
        }
        let info: LocalizedStringKey = hourlyView
            ? "Tokens in each of the last 24 hours (your local time), from the CLI's local logs on this Mac (input, output and cache), with the estimated API-equivalent cost. Usage on other machines or the web isn't included.\(combinedNote)"
            : "Tokens per day (your local time) over the \(range.longLabel), from the CLI's local logs on this Mac (input, output and cache), with the estimated API-equivalent cost. Usage on other machines or the web isn't included.\(combinedNote)"
        return card(title: hourlyView ? "Hourly tokens" : "Daily tokens", info: info, trailing: Text(subtitle)
            .font(.system(size: 9.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(DS.C.textMuted)) {
            if overall.tokens == 0 {
                Text(reading ? "Reading local logs…" : "No local CLI usage in this range.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DS.C.textMuted)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                // Bars in the same hour/day stack, one segment per account.
                Chart {
                    ForEach(bars, id: \.0.id) { entry, buckets in
                        ForEach(buckets, id: \.hour) { bucket in
                            BarMark(
                                x: .value("Time", bucket.hour, unit: unit),
                                y: .value("Tokens", bucket.tokens)
                            )
                            .foregroundStyle(tokenColor(entry))
                        }
                    }
                }
                .accessibilityLabel(Text(hourlyView ? "Hourly tokens" : "Daily tokens"))
                .accessibilityValue(Text(subtitle))
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(DS.C.borderSoft)
                        AxisValueLabel { Text(TokenFormat.compact(value.as(Int.self) ?? 0)).font(.system(size: 8.5)) }
                    }
                }
                .chartXScale(domain: tokenDomain)
                .chartXAxis { tokenAxis(tokenDomain) }
                .chartHoverTip { date in
                    guard let bucket = calendar.hoverBucket(date, unit: unit) else { return nil }
                    let hits = bars.compactMap { entry, buckets in
                        buckets.first { $0.hour == bucket.start && $0.tokens > 0 }.map { (entry, $0) }
                    }
                    guard !hits.isEmpty else { return nil }
                    var rows: [ChartHoverTip.Row] = hits.map { entry, hit in
                        .init(label: entry.tool.shortName, value: TokenFormat.compact(hit.tokens), color: tokenColor(entry))
                    }
                    let costs = hits.map(\.1.costUSD)
                    if !costs.contains(where: { $0 == nil }) {
                        rows.append(.init(label: String(localized: "Cost"), value: CostFormat.usd(costs.compactMap { $0 }.reduce(0, +))))
                    }
                    return ChartHoverTip(x: bucket.middle, heading: ChartHoverTip.heading(bucket, unit: unit), rows: rows)
                }
                .frame(height: 96)
            }
        }
    }

    @AxisContentBuilder
    private func tokenAxis(_ domain: ClosedRange<Date>) -> some AxisContent {
        AxisMarks(values: axisDates(domain)) { _ in
            AxisValueLabel(format: axisFormat).font(.system(size: 8.5))
        }
    }

    private var heatmapCard: some View {
        // By tool, not account: two Claude accounts are both "Claude" here.
        var byKind: [ToolID: [[TokenUsageHour]]] = [:]
        // Hours after a past window's end stay out of its grid.
        for entry in series { byKind[entry.tool.kind, default: []].append((entry.tokens?.hourly ?? []).filter { $0.hour < end }) }
        let hourlyByKind = byKind.mapValues { UsageHistory.mergeHourly($0) }
        let grid = BusyHoursGrid.make(range: range, hourlyByKind: hourlyByKind, now: end, calendar: .current)
        let kinds = ToolID.allCases.filter { kind in grid.rows.contains { $0.cells.contains { ($0?.parts[kind] ?? 0) > 0 } } }
        let showsBoth = grid.rows.contains { $0.cells.contains { $0.map { BusyHoursGrid.tint(of: $0) == nil } ?? false } }
        let scope = combined
            ? String(localized: " Orange is Claude and blue is Codex; a square used by both (neither above 80% of its tokens) is purple.")
            : ""
        let info: LocalizedStringKey
        switch range {
        case .day:
            info = "Tokens in each of the last 24 hours (your local time), the newest on the right. Darker squares mean more tokens; hover a square for its total.\(scope)"
        case .week:
            info = "Each row is one of the last 7 days, today at the bottom; each column is an hour of the day, 00 to 23 (your local time). Darker squares mean more tokens; hover a square for its total.\(scope)"
        case .month:
            info = "Your usual week: rows are weekdays, columns the hours 00 to 23 (your local time), and each square adds up that weekday and hour over the last 30 days — so it shows when you tend to use the CLI. Darker squares mean more tokens; hover a square for its total.\(scope)"
        }
        return card(title: "Busy hours · \(range.label)", info: info, trailing: busyLegend(kinds: combined ? kinds : [], both: combined && showsBoth)) {
            if grid.peak == 0 {
                Text("No local CLI usage in this range.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DS.C.textMuted)
                    .frame(maxWidth: .infinity, minHeight: 40)
            } else {
                HourHeatmap(grid: grid)
            }
        }
    }

    @ViewBuilder
    private func busyLegend(kinds: [ToolID], both: Bool) -> some View {
        if !kinds.isEmpty {
            HStack(spacing: 7) {
                ForEach(kinds) { kind in swatch(LocalizedStringKey(kind.shortName), DS.C.history(kind)) }
                if both { swatch("Both", DS.C.historyBoth) }
            }
        }
    }

    private func swatch(_ label: LocalizedStringKey, _ color: Color) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(DS.C.textMuted).lineLimit(1)
        }
    }

    // MARK: - Helpers

    /// The account's tool color; on a shared chart an added account is a
    /// shade lighter so two accounts of one tool stay apart.
    private func lineColor(_ entry: HistorySeries) -> Color {
        DS.C.history(entry.tool.kind).opacity(combined && !entry.tool.isDefault ? 0.55 : 1)
    }

    private func tokenColor(_ entry: HistorySeries) -> Color {
        DS.C.history(entry.tool.kind).opacity(entry.tool.isDefault ? 0.85 : 0.5)
    }

    @AxisContentBuilder
    private func timeAxis(_ domain: ClosedRange<Date>) -> some AxisContent {
        AxisMarks(values: axisDates(domain)) { _ in
            AxisGridLine().foregroundStyle(DS.C.borderSoft)
            AxisValueLabel(format: axisFormat).font(.system(size: 8.5))
        }
    }

    private var axisFormat: Date.FormatStyle {
        switch range {
        case .day: return .dateTime.hour()
        case .week: return .dateTime.weekday(.narrow)
        case .month: return .dateTime.day().month(.abbreviated)
        }
    }

    /// Tick dates for a time axis: every 6th clock hour (24h), every day
    /// (7d) or every 7th day from the first (30d). Ticks in the last stretch
    /// of the axis are dropped — their centred label would be cut off at the
    /// card's edge ("O…").
    private func axisDates(_ domain: ClosedRange<Date>) -> [Date] {
        let calendar = Calendar.current
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        let step: (component: Calendar.Component, count: Int, margin: Double)
        switch range {
        case .day: step = (.hour, 6, 0.07)
        case .week: step = (.day, 1, 0.04)
        case .month: step = (.day, 7, 0.06)
        }
        let limit = domain.upperBound.addingTimeInterval(-span * step.margin)
        var first: Date
        if range == .day {
            // The first whole hour that's a multiple of 6.
            first = calendar.dateInterval(of: .hour, for: domain.lowerBound)?.start ?? domain.lowerBound
            if first < domain.lowerBound { first = first.addingTimeInterval(3600) }
            while calendar.component(.hour, from: first) % 6 != 0 { first = first.addingTimeInterval(3600) }
        } else {
            first = calendar.startOfDay(for: domain.lowerBound)
            if first < domain.lowerBound, let next = calendar.date(byAdding: .day, value: 1, to: first) { first = next }
        }
        var dates: [Date] = []
        var tick = first
        while tick <= limit {
            dates.append(tick)
            guard let next = calendar.date(byAdding: step.component, value: step.count, to: tick) else { break }
            tick = next
        }
        return dates
    }

    static func usageInfo(combined: Bool, session: Bool = true) -> LocalizedStringKey {
        switch (session, combined) {
        case (true, false):
            return "How much of the quota was used over time. The solid line is the 5-hour window — it drops back to 0 when the window resets; the dashed line is the weekly quota. Gaps are times Quota Warmer+ wasn't checking (Mac asleep or app closed); a faint dotted line bridges the weekly quota across gaps of up to 12 hours."
        case (true, true):
            return "How much of the quota was used over time. The solid line is the 5-hour window — it drops back to 0 when the window resets; the dashed line is the weekly quota. Gaps are times Quota Warmer+ wasn't checking (Mac asleep or app closed); a faint dotted line bridges the weekly quota across gaps of up to 12 hours. Each account has its own color."
        case (false, false):
            return "How much of the weekly quota was used over time. Over 30 days the 5-hour line resets too often to read, so see the chart below for each window's peak. Gaps are times Quota Warmer+ wasn't checking (Mac asleep or app closed); a faint dotted line bridges the weekly quota across gaps of up to 12 hours."
        case (false, true):
            return "How much of the weekly quota was used over time. Over 30 days the 5-hour line resets too often to read, so see the chart below for each window's peak. Gaps are times Quota Warmer+ wasn't checking (Mac asleep or app closed); a faint dotted line bridges the weekly quota across gaps of up to 12 hours. Each account has its own color."
        }
    }

    private func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

    private func card<Content: View>(title: LocalizedStringKey, info: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        card(title: title, info: info, trailing: EmptyView(), content: content)
    }

    private func card<Trailing: View, Content: View>(
        title: LocalizedStringKey,
        info: LocalizedStringKey,
        trailing: Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title).dsSectionLabel().lineLimit(1).fixedSize()
                Spacer(minLength: 6)
                trailing
                InfoButton(title: title, text: info)
            }
            content()
        }
        .padding(DS.Page.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
    }
}

/// Rows of hour cells for the busy-hours card, shaped by the range:
/// 24h → one row of the last 24 hours; 7d → one row per real day; 30d → the
/// average week (weekday × hour totals).
struct BusyHoursGrid {
    struct Cell {
        let value: Int
        let tooltip: String
        /// Tokens per tool within `value`.
        var parts: [ToolID: Int] = [:]
    }

    /// Share at or above which a cell takes one tool's color.
    static let dominantShare = 0.8

    /// The tool a cell belongs to, or nil when no tool reaches
    /// `dominantShare` (used together) — or it has no tokens at all.
    static func tint(of cell: Cell) -> ToolID? {
        guard cell.value > 0 else { return nil }
        return cell.parts.first { Double($0.value) / Double(cell.value) >= dominantShare }?.key
    }

    /// Builds the grid from the per-tool totals and records each cell's
    /// per-tool split, with a breakdown in the tooltip when tools mix.
    static func make(range: HistoryRange, hourlyByKind: [ToolID: [TokenUsageHour]], now: Date, calendar: Calendar) -> BusyHoursGrid {
        let total = make(range: range, hourly: UsageHistory.mergeHourly(Array(hourlyByKind.values)), now: now, calendar: calendar)
        let perKind = hourlyByKind.mapValues { make(range: range, hourly: $0, now: now, calendar: calendar) }
        let rows = total.rows.enumerated().map { r, row in
            Row(label: row.label, cells: row.cells.enumerated().map { c, cell -> Cell? in
                guard var cell else { return nil }
                for (kind, grid) in perKind {
                    if let value = grid.rows[r].cells[c]?.value, value > 0 { cell.parts[kind] = value }
                }
                if cell.parts.count > 1 {
                    let split = ToolID.allCases.compactMap { kind in
                        cell.parts[kind].map { "\(kind.shortName) \(TokenFormat.compact($0))" }
                    }
                    cell = Cell(value: cell.value, tooltip: cell.tooltip + " (" + split.joined(separator: ", ") + ")", parts: cell.parts)
                }
                return cell
            })
        }
        return BusyHoursGrid(rows: rows, axis: total.axis, cellHeight: total.cellHeight, labelWidth: total.labelWidth)
    }

    struct Row {
        let label: String
        /// nil = an hour that hasn't happened yet.
        let cells: [Cell?]
    }

    let rows: [Row]
    /// Column index → hour label under the grid.
    let axis: [(column: Int, label: String)]
    let cellHeight: CGFloat
    let labelWidth: CGFloat

    var peak: Int { rows.flatMap(\.cells).compactMap { $0?.value }.max() ?? 0 }

    static func make(range: HistoryRange, hourly: [TokenUsageHour], now: Date, calendar: Calendar) -> BusyHoursGrid {
        // Columns are the 24 hours of the day; label every third one.
        let hourAxis = stride(from: 0, to: 24, by: 3).map { (column: $0, label: String(format: "%02d", $0)) }
        switch range {
        case .day:
            let hours = UsageHistory.recentHours(hourly, count: 24, now: now, calendar: calendar)
            let cells: [Cell?] = hours.map {
                Cell(value: $0.tokens, tooltip: String(localized: "\(hourText($0.hour, calendar)) · \(TokenFormat.compact($0.tokens)) tokens"))
            }
            // Label every column whose clock hour is a multiple of 6.
            let axis = hours.enumerated().compactMap { index, entry -> (column: Int, label: String)? in
                let hour = calendar.component(.hour, from: entry.hour)
                return hour % 3 == 0 ? (column: index, label: String(format: "%02d", hour)) : nil
            }
            return BusyHoursGrid(rows: [Row(label: "", cells: cells)], axis: axis, cellHeight: 22, labelWidth: 0)

        case .week:
            // A date on every row, so it reads as the last 7 days, not a
            // weekday pattern (that's the 30d view).
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("EEE d")
            let full = DateFormatter()
            full.setLocalizedDateFormatFromTemplate("EEE d MMM")
            let rows = UsageHistory.dayRows(hourly, days: 7, now: now, calendar: calendar).map { row in
                let isToday = calendar.isDate(row.day, inSameDayAs: now)
                let cells: [Cell?] = row.cells.enumerated().map { hour, value in
                    value.map { Cell(value: $0, tooltip: String(localized: "\(full.string(from: row.day)) \(hour):00 · \(TokenFormat.compact($0)) tokens")) }
                }
                return Row(label: isToday ? String(localized: "Today") : formatter.string(from: row.day), cells: cells)
            }
            return BusyHoursGrid(rows: rows, axis: hourAxis, cellHeight: 9, labelWidth: 38)

        case .month:
            let since = calendar.date(byAdding: .day, value: -30, to: now) ?? now
            let totals = UsageHistory.hourOfWeek(hourly, since: since, calendar: calendar)
            let symbols = calendar.shortWeekdaySymbols
            // Calendar weekday numbers (Sunday = 1), Monday first.
            let rows = [2, 3, 4, 5, 6, 7, 1].map { weekday in
                let name = symbols[weekday - 1]
                let cells: [Cell?] = (0..<24).map { hour in
                    let value = totals[(weekday - 1) * 24 + hour]
                    return Cell(value: value, tooltip: String(localized: "\(name) \(hour):00 · \(TokenFormat.compact(value)) tokens over 30 days"))
                }
                return Row(label: name, cells: cells)
            }
            return BusyHoursGrid(rows: rows, axis: hourAxis, cellHeight: 9, labelWidth: 28)
        }
    }

    private static func hourText(_ date: Date, _ calendar: Calendar) -> String {
        "\(calendar.component(.hour, from: date)):00"
    }
}

private struct HourHeatmap: View {
    let grid: BusyHoursGrid

    private func color(for cell: BusyHoursGrid.Cell) -> Color {
        BusyHoursGrid.tint(of: cell).map { DS.C.history($0) } ?? DS.C.historyBoth
    }

    var body: some View {
        let peak = grid.peak
        VStack(alignment: .leading, spacing: 2) {
            // Hours above the grid, like column headers.
            axis
            ForEach(Array(grid.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 2) {
                    if grid.labelWidth > 0 {
                        Text(row.label)
                            .font(.system(size: 8, weight: .medium))
                            .foregroundStyle(DS.C.textMuted)
                            .lineLimit(1)
                            .frame(width: grid.labelWidth, alignment: .leading)
                    }
                    ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
                        if let cell {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(cell.value == 0 ? DS.C.track : color(for: cell).opacity(0.18 + 0.82 * intensity(cell.value, peak: peak)))
                                .frame(height: grid.cellHeight)
                                .help(cell.tooltip)
                        } else {
                            // Not yet: an outline keeps the row's 24-hour shape.
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .stroke(DS.C.borderSoft, lineWidth: 1)
                                .frame(height: grid.cellHeight)
                        }
                    }
                }
            }
        }
        // The cells are color-only; the tooltip detail stays visual, and the
        // spoken summary gives the peak so the grid is not silent.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Busy hours heatmap"))
        .accessibilityValue(Text("Peak \(TokenFormat.compact(peak)) tokens"))
    }

    /// Hour labels centred over their columns (24 equal columns, 2pt gaps).
    private var axis: some View {
        HStack(spacing: 2) {
            if grid.labelWidth > 0 { Spacer().frame(width: grid.labelWidth) }
            GeometryReader { geo in
                let pitch = (geo.size.width + 2) / 24
                ForEach(grid.axis, id: \.column) { mark in
                    Text(mark.label)
                        .font(.system(size: 8))
                        .monospacedDigit()
                        .foregroundStyle(DS.C.textMuted)
                        .fixedSize()
                        .frame(width: pitch - 2)
                        .offset(x: CGFloat(mark.column) * pitch)
                }
            }
            .frame(height: 10)
        }
    }

    /// Square-root scale so a few very heavy hours don't wash out the rest.
    private func intensity(_ value: Int, peak: Int) -> Double {
        guard peak > 0 else { return 0 }
        return (Double(value) / Double(peak)).squareRoot()
    }
}

enum TokenFormat {
    static func compact(_ tokens: Int) -> String {
        let value = Double(tokens)
        switch value {
        case 1_000_000_000...: return String(format: "%.1fB", value / 1_000_000_000)
        case 1_000_000...: return String(format: "%.1fM", value / 1_000_000)
        case 1_000...: return String(format: "%.0fK", value / 1_000)
        default: return "\(tokens)"
        }
    }
}

/// ⓘ that explains a stat: opens on hover, and a click pins it open (click
/// again or move away to close). A popover rather than `.help`, whose tooltip
/// is slow and unreliable in this non-activating panel.
struct InfoButton: View {
    let title: LocalizedStringKey
    let text: LocalizedStringKey

    @State private var hovering = false
    @State private var pinned = false

    var body: some View {
        Button(action: { pinned.toggle() }) {
            Image(systemName: "info.circle")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(hovering || pinned ? DS.C.textSub : DS.C.textMuted)
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .popover(isPresented: Binding(
            get: { hovering || pinned },
            set: { if !$0 { hovering = false; pinned = false } }
        ), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DS.C.text)
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(DS.C.textSub)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(width: 220, alignment: .leading)
        }
        .accessibilityLabel(Text("About \(Text(title))"))
        .accessibilityHint(Text(text))
    }
}
