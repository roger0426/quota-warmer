import Charts
import SwiftUI

/// API-equivalent value of the local CLI logs: what the same tokens would cost
/// at API prices, split by token kind and model, plus what each weekly quota
/// period was worth. Totals are per tool, not per account: logs carry no
/// account, and accounts whose CLI writes to one folder (an Orca profile's
/// `projects` symlinked to `~/.claude/projects`) cannot be told apart, so each
/// log folder (`ToolState.tokenLogKey`) is counted once. Data is each folder's
/// stored `CostRollup`, so days whose logs the CLI already deleted stay
/// visible. Not a bill.
struct CostTabView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var cacheMonitor: CacheMonitor
    @AppStorage("costRange") private var rangeRaw = CostRange.week.rawValue
    @AppStorage("costTool") private var toolRaw = HistoryTabView.allKey
    @State private var weeklySamples: [QuotaSample] = []
    @State private var offset = 0

    private var range: CostRange { CostRange(rawValue: rangeRaw) ?? .week }

    private var kinds: [ToolID] {
        // Only tools with a priced log (Antigravity shows quota only).
        ToolID.allCases.filter { kind in kind.logDirectoryURL != nil && appState.providers.contains { $0.kind == kind } }
    }

    /// nil = All.
    private var selectedKind: ToolID? {
        kinds.first { $0.rawValue == toolRaw }
    }

    private var selectedProviders: [ProviderID] {
        appState.providers.filter { selectedKind == nil || $0.kind == selectedKind }
    }

    /// One rollup per log folder among the selected accounts.
    private var rollup: CostRollup {
        var seen = Set<String>()
        var rollups: [CostRollup] = []
        for tool in selectedProviders {
            let state = appState.state(for: tool)
            guard let stored = state.costRollup,
                  seen.insert(state.tokenLogKey ?? tool.storageKey).inserted else { continue }
            rollups.append(stored)
        }
        return CostRollup.combined(rollups)
    }

    /// Where the rewrite share of cache writes comes from: the cache monitor
    /// scans every Claude account's log folder, the same folders this tab sums
    /// for Claude, with the same prices. nil when Claude is not selected
    /// (Codex has no cache writes).
    private var rewriteSource: CacheRollup? {
        guard kinds.contains(.claude), selectedKind == nil || selectedKind == .claude else { return nil }
        return cacheMonitor.rollup
    }

    private var isLoading: Bool {
        selectedProviders.contains { appState.state(for: $0).costRollup == nil }
    }

    /// Names of accounts that share a log folder, one entry per such folder.
    private var sharedFolders: [String] {
        var seen = Set<String>()
        return selectedProviders.compactMap { tool in
            let state = appState.state(for: tool)
            let shared = appState.sharedLogNames(for: tool)
            guard !shared.isEmpty,
                  seen.insert(state.tokenLogKey ?? tool.storageKey).inserted else { return nil }
            return ([tool.shortName] + shared).formatted(.list(type: .and))
        }
    }

    /// The account whose weekly quota the tool's cost can be set against:
    /// only when the selected tool has one account and nobody else writes to
    /// its log folder.
    private var weeklyTool: ProviderID? {
        guard selectedKind != nil, selectedProviders.count == 1, let tool = selectedProviders.first,
              appState.state(for: tool).tokenLogSharedKeys.isEmpty else { return nil }
        return tool
    }

    private var weeklyLoadKey: String {
        guard let tool = weeklyTool else { return "none" }
        let fetched = appState.state(for: tool).lastSuccessfulFetch?.timeIntervalSince1970 ?? 0
        return "\(tool.storageKey)|\(Int(fetched))"
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: DS.Page.spacing) {
                rangeHeader
                toolPicker
                Text("API-equivalent value of this Mac's CLI logs · not a bill")
                    .font(.system(size: 10))
                    .foregroundStyle(DS.C.textMuted)
                ForEach(sharedFolders, id: \.self) { names in
                    Text("\(names) share one log folder; their tokens are counted once.")
                        .font(.system(size: 10))
                        .foregroundStyle(DS.C.textMuted)
                }
                CostContent(rollup: rollup, rewrites: rewriteSource, range: range, window: window, isLoading: isLoading)
                weeklySection
            }
            .padding(.horizontal, DS.Page.side)
            .padding(.top, DS.Page.top)
            .padding(.bottom, DS.Page.bottom)
            .reportsPanelHeight()
        }
        .task(id: weeklyLoadKey) {
            guard let tool = weeklyTool else {
                weeklySamples = []
                return
            }
            let since = Date().addingTimeInterval(-5 * tool.weeklyWindowDuration)
            weeklySamples = await UsageHistoryStore.shared.samples(for: tool, since: since)
        }
        .task {
            // Show the stored rollup before this launch's first scan finishes.
            for tool in appState.providers where appState.state(for: tool).costRollup == nil {
                let key = tool.tokenLogKey
                let stored = await Task.detached(priority: .utility) {
                    CostRollupStore.shared.rollup(storageKey: key)
                }.value
                let state = appState.state(for: tool)
                if state.costRollup == nil, !stored.isEmpty {
                    state.costRollup = stored
                    state.tokenLogKey = key
                }
            }
        }
    }

    @ViewBuilder
    private var weeklySection: some View {
        if let tool = weeklyTool {
            let state = appState.state(for: tool)
            if let weekly = state.weeklyMetric, let resetAt = weekly.resetAt {
                WeeklyValueCard(
                    resetAt: resetAt,
                    periods: WeeklyQuotaValue.periods(
                        rollup: state.costRollup ?? CostRollup(),
                        resetAt: resetAt,
                        duration: tool.weeklyWindowDuration,
                        samples: weeklySamples,
                        currentUsed: 1 - weekly.remainingFraction
                    )
                )
            }
        } else {
            let note: LocalizedStringKey = selectedKind == nil
                ? "Pick Claude or Codex to see what its weekly quota was worth."
                : "Weekly quota value needs a tool with one account and its own log folder; these accounts' tokens can't be told apart."
            Text(note)
                .font(.system(size: 10))
                .foregroundStyle(DS.C.textMuted)
        }
    }

    /// nil for All, which has no navigator.
    private var window: RangeWindow? {
        range.days.map { RangeWindow.calendar(days: $0, offset: offset) }
    }

    private var rangeHeader: some View {
        let rollup = self.rollup
        let oldest = rollup.sortedDayKeys.first.flatMap { CostRollup.date(fromDayKey: $0, calendar: .current) }
        let window = self.window
        return RangeHeader(
            window: window,
            fixedLabel: oldest.map { String(localized: "All time · since \($0.formatted(.dateTime.month(.abbreviated).day()))") }
                ?? String(localized: "All time"),
            canGoBack: window?.canGoBack(oldest: oldest) ?? false,
            partialNote: (window?.isPartial(oldest: oldest) ?? false)
                ? oldest.map { String(localized: "Stored data starts \($0.formatted(.dateTime.month(.abbreviated).day())).") }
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

    private var toolPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip(title: "All", selected: selectedKind == nil, color: DS.C.ink) {
                    toolRaw = HistoryTabView.allKey
                } icon: {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 10, weight: .semibold))
                }
                ForEach(kinds, id: \.self) { kind in
                    chip(title: LocalizedStringKey(kind.shortName), selected: kind == selectedKind, color: DS.C.history(kind)) {
                        toolRaw = kind.rawValue
                    } icon: {
                        Image(kind.glyphAssetName)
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

enum CostRange: String, CaseIterable, Identifiable {
    case today, week, month, all

    var id: String { rawValue }

    /// Calendar days per window; nil for All.
    var days: Int? {
        switch self {
        case .today: return 1
        case .week: return 7
        case .month: return 30
        case .all: return nil
        }
    }

    var next: CostRange {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    var label: String {
        switch self {
        case .today: return String(localized: "Today")
        case .week: return String(localized: "7D")
        case .month: return String(localized: "30D")
        case .all: return String(localized: "All")
        }
    }

    var longLabel: String {
        switch self {
        case .today: return String(localized: "today")
        case .week: return String(localized: "last 7 days")
        case .month: return String(localized: "last 30 days")
        case .all: return String(localized: "all stored days")
        }
    }
}

extension CostComponent {
    var label: LocalizedStringKey {
        switch self {
        case .cacheRead: return "Cache read"
        case .cacheWrite: return "Cache write"
        case .output: return "Output"
        case .input: return "Input"
        }
    }

    var plotName: String {
        switch self {
        case .cacheRead: return String(localized: "Cache read")
        case .cacheWrite: return String(localized: "Cache write")
        case .output: return String(localized: "Output")
        case .input: return String(localized: "Input")
        }
    }

    var color: Color {
        switch self {
        case .cacheRead: return DS.C.green
        case .cacheWrite: return DS.C.historyBoth
        case .output: return DS.C.accent(.claude)
        case .input: return DS.C.usageBlue
        }
    }
}

/// What the composition bar and the chart split cost into: the token kinds,
/// with cache writes that rebuilt a cached prefix (`CacheCell.rewriteCost`)
/// split out of cache writes when the cache monitor covers the selection.
private enum CostSegment: String, CaseIterable, Identifiable {
    case cacheRead, cacheWrite, rewrite, output, input

    var id: String { rawValue }

    static func shown(splitRewrites: Bool) -> [CostSegment] {
        splitRewrites ? allCases : allCases.filter { $0 != .rewrite }
    }

    /// `rewrite` must already be capped at `cost.cacheWrite`.
    func value(_ cost: CostSplit, rewrite: Double) -> Double {
        switch self {
        case .cacheRead: return cost.cacheRead
        case .cacheWrite: return cost.cacheWrite - rewrite
        case .rewrite: return rewrite
        case .output: return cost.output
        case .input: return cost.input
        }
    }

    private var component: CostComponent? {
        switch self {
        case .cacheRead: return .cacheRead
        case .cacheWrite: return .cacheWrite
        case .rewrite: return nil
        case .output: return .output
        case .input: return .input
        }
    }

    var label: LocalizedStringKey { component?.label ?? "Rewrite" }
    var plotName: String { component?.plotName ?? String(localized: "Rewrite") }
    var color: Color { component?.color ?? DS.C.red }

    var help: String? {
        guard self == .rewrite else { return nil }
        return String(localized: "Cache writes that rebuilt a prefix the previous request had cached: it expired, or the model or prefix changed. Claude only; the Cache tab breaks these down.")
    }
}

enum CostFormat {
    static func usd(_ value: Double) -> String {
        let digits = value >= 1000 ? 0 : 2
        return value.formatted(.currency(code: "USD").precision(.fractionLength(digits)))
    }

    static func usdWhole(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(0)))
    }

    static func percent(_ fraction: Double) -> String {
        if fraction > 0, fraction < 0.01 { return "<1%" }
        return "\(Int((fraction * 100).rounded()))%"
    }
}

// MARK: - Range content

private struct CostBar: Identifiable {
    let x: Date
    let segment: CostSegment
    let value: Double

    var id: String { "\(x.timeIntervalSince1970)-\(segment.rawValue)" }
}

private struct CostContent: View {
    let rollup: CostRollup
    /// Claude's cache rollup, for splitting rewrites out of cache writes; nil
    /// when the selection has no Claude logs.
    let rewrites: CacheRollup?
    let range: CostRange
    /// nil for All.
    let window: RangeWindow?
    let isLoading: Bool

    private var calendar: Calendar { .current }

    private var dayKeys: [String] {
        window?.dayKeys(calendar: calendar) ?? rollup.sortedDayKeys
    }

    private var isCurrent: Bool { window?.isCurrent ?? true }

    private var summary: CostPeriodSummary { rollup.summary(dayKeys: dayKeys) }

    private var segments: [CostSegment] { CostSegment.shown(splitRewrites: rewrites != nil) }

    /// Rewrite cost of one day or hour, capped at that cell's cache-write
    /// cost: the two scans read the logs separately and can disagree by a
    /// request at a boundary.
    private static func rewrite(_ cells: CacheSides?, cap: Double) -> Double {
        guard let cells else { return 0 }
        return min(cells.main.rewriteCost + cells.subagent.rewriteCost, cap)
    }

    private func dayRewrite(_ key: String, cost: CostSplit) -> Double {
        Self.rewrite(rewrites?.days[key], cap: cost.cacheWrite)
    }

    private var rewriteTotal: Double {
        zip(dayKeys, rollup.dailyCosts(dayKeys: dayKeys)).reduce(0) { $0 + dayRewrite($1.0, cost: $1.1) }
    }

    var body: some View {
        let summary = self.summary
        if summary.totalTokens == 0 {
            Text(isLoading ? "Reading local logs…" : "No local usage in this range.")
                .font(.system(size: 11))
                .foregroundStyle(DS.C.textMuted)
                .frame(maxWidth: .infinity, minHeight: 80)
                .dsCard()
        } else {
            summaryCard(summary)
            compositionCard(summary)
            chartCard
            modelCard(summary)
        }
    }

    private var title: String {
        switch range {
        case .all:
            if let first = rollup.sortedDayKeys.first.flatMap({ CostRollup.date(fromDayKey: $0, calendar: calendar) }) {
                return String(localized: "since \(first.formatted(.dateTime.month(.abbreviated).day()))")
            }
            return range.longLabel
        default:
            return isCurrent ? range.longLabel : String(localized: "this window")
        }
    }

    private func summaryCard(_ summary: CostPeriodSummary) -> some View {
        // Today: the day before the window. Longer ranges: the window's last day.
        let lastDay = window.map { $0.end.addingTimeInterval(-1) } ?? Date()
        let sideDay = range == .today ? calendar.date(byAdding: .day, value: -1, to: lastDay) ?? lastDay : lastDay
        let sideCost = rollup.summary(dayKeys: [CostRollup.dayKey(sideDay, calendar: calendar)]).cost.total
        let sideLabel: LocalizedStringKey = range == .today
            ? (isCurrent ? "Yesterday" : "Day before")
            : (isCurrent ? "Today" : "Last day")
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("API equivalent · \(title)")
                    .dsSectionLabel()
                Text(CostFormat.usd(summary.cost.total))
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(DS.C.text)
                    .monospacedDigit()
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                statRow("Tokens", TokenFormat.compact(summary.totalTokens))
                statRow("Cache hit", summary.cacheHitRate.map(CostFormat.percent) ?? "–")
                statRow(sideLabel, CostFormat.usd(sideCost))
            }
        }
        .padding(DS.Page.cardPadding)
        .dsCard()
    }

    private func statRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(DS.C.textMuted)
            Text(value)
                .font(DS.mono(11, weight: .semibold))
                .foregroundStyle(DS.C.text)
                .frame(minWidth: 52, alignment: .trailing)
        }
    }

    private func compositionCard(_ summary: CostPeriodSummary) -> some View {
        let total = summary.cost.total
        let rewrite = min(rewriteTotal, summary.cost.cacheWrite)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Cost by token type").dsSectionLabel()
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(segments) { segment in
                        let share = total > 0 ? segment.value(summary.cost, rewrite: rewrite) / total : 0
                        if share > 0 {
                            Rectangle()
                                .fill(segment.color)
                                .frame(width: max(geo.size.width * share, 2))
                        }
                    }
                }
                .frame(width: geo.size.width, alignment: .leading)
                .background(DS.C.track)
                .clipShape(Capsule())
            }
            .frame(height: 10)
            .accessibilityHidden(true)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                ForEach(segments) { segment in
                    let value = segment.value(summary.cost, rewrite: rewrite)
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(segment.color).frame(width: 8, height: 8)
                        Text(segment.label)
                            .font(.system(size: 10.5))
                            .foregroundStyle(DS.C.text)
                        if let help = segment.help { HelpMark(text: help) }
                        Spacer(minLength: 4)
                        Text(verbatim: "\(CostFormat.usd(value))  \(CostFormat.percent(total > 0 ? value / total : 0))")
                            .font(DS.mono(10.5))
                            .foregroundStyle(DS.C.text)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(DS.Page.cardPadding)
        .dsCard()
    }

    // MARK: Chart

    private var chartTitle: LocalizedStringKey {
        switch range {
        case .today: return "Hourly"
        case .week, .month: return "Daily"
        case .all: return "Weekly"
        }
    }

    private var bars: [CostBar] {
        switch range {
        case .today:
            let start = window?.start ?? calendar.startOfDay(for: Date())
            let end = window?.end ?? calendar.date(byAdding: .day, value: 1, to: start) ?? Date()
            return rollup.hourlyCosts(from: start, to: end).flatMap { hour, cost in
                split(hour, cost, rewrite: Self.rewrite(rewrites?.hours[CostRollup.hourKey(hour)], cap: cost.cacheWrite))
            }
        case .week, .month:
            return zip(dayKeys, rollup.dailyCosts(dayKeys: dayKeys)).flatMap { key, cost in
                CostRollup.date(fromDayKey: key, calendar: calendar)
                    .map { split($0, cost, rewrite: dayRewrite(key, cost: cost)) } ?? []
            }
        case .all:
            var weeks: [Date: (cost: CostSplit, rewrite: Double)] = [:]
            for (key, cost) in zip(dayKeys, rollup.dailyCosts(dayKeys: dayKeys)) {
                guard let day = CostRollup.date(fromDayKey: key, calendar: calendar),
                      let week = calendar.dateInterval(of: .weekOfYear, for: day)?.start else { continue }
                weeks[week, default: (CostSplit(), 0)].cost += cost
                weeks[week, default: (CostSplit(), 0)].rewrite += dayRewrite(key, cost: cost)
            }
            return weeks.keys.sorted().flatMap { week in
                weeks[week].map { split(week, $0.cost, rewrite: $0.rewrite) } ?? []
            }
        }
    }

    private func split(_ x: Date, _ cost: CostSplit, rewrite: Double) -> [CostBar] {
        segments.map { CostBar(x: x, segment: $0, value: $0.value(cost, rewrite: rewrite)) }
    }

    private var unit: Calendar.Component {
        switch range {
        case .today: return .hour
        case .week, .month: return .day
        case .all: return .weekOfYear
        }
    }

    private var chartCard: some View {
        let bars = self.bars
        let peak = Dictionary(grouping: bars, by: \.x).values.map { $0.reduce(0) { $0 + $1.value } }.max() ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(chartTitle).dsSectionLabel()
                Spacer()
                Text("max \(CostFormat.usd(peak))")
                    .font(.system(size: 9.5))
                    .foregroundStyle(DS.C.textMuted)
            }
            Chart(bars) { bar in
                BarMark(
                    x: .value("Time", bar.x, unit: unit),
                    y: .value("Cost", bar.value),
                    width: .ratio(0.7)
                )
                .foregroundStyle(by: .value("Kind", bar.segment.plotName))
            }
            .chartForegroundStyleScale(
                domain: segments.map(\.plotName),
                range: segments.map(\.color)
            )
            .chartLegend(.hidden)
            .chartHoverTip { date in
                guard let bucket = calendar.hoverBucket(date, unit: unit) else { return nil }
                let parts = bars.filter { $0.x == bucket.start && $0.value > 0 }
                guard !parts.isEmpty else { return nil }
                let total = parts.reduce(0) { $0 + $1.value }
                // Top segment first, as stacked; the total last.
                return ChartHoverTip(x: bucket.middle, heading: ChartHoverTip.heading(bucket, unit: unit),
                                     rows: parts.reversed().map { .init(label: $0.segment.plotName, value: CostFormat.usd($0.value), color: $0.segment.color) }
                                         + [.init(label: String(localized: "Total"), value: CostFormat.usd(total))])
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                        .foregroundStyle(DS.C.border)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: range == .week ? 7 : 5)) { _ in
                    AxisValueLabel(format: xFormat)
                        .font(.system(size: 9.5))
                        .foregroundStyle(DS.C.textMuted)
                }
            }
            .frame(height: 90)
        }
        .padding(DS.Page.cardPadding)
        .dsCard()
    }

    private var xFormat: Date.FormatStyle {
        switch range {
        case .today: return .dateTime.hour()
        case .week: return .dateTime.weekday(.abbreviated)
        case .month, .all: return .dateTime.month(.abbreviated).day()
        }
    }

    // MARK: Models

    private func modelCard(_ summary: CostPeriodSummary) -> some View {
        let priced = summary.models.filter { $0.costUSD > 0 }
        let top = priced.first?.costUSD ?? 0
        let total = summary.cost.total
        let unpriced = summary.unpricedModels
        return VStack(alignment: .leading, spacing: 7) {
            Text("By model").dsSectionLabel()
            ForEach(priced.prefix(6)) { row in
                HStack(spacing: 8) {
                    Text(row.model)
                        .font(DS.mono(10.5))
                        .foregroundStyle(DS.C.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 140, alignment: .leading)
                    GeometryReader { geo in
                        Capsule().fill(DS.C.track)
                            .overlay(alignment: .leading) {
                                Capsule().fill(DS.C.accent(.claude))
                                    .frame(width: max(geo.size.width * (top > 0 ? row.costUSD / top : 0), 2))
                            }
                    }
                    .frame(height: 6)
                    .accessibilityHidden(true)
                    Text(CostFormat.usd(row.costUSD))
                        .font(DS.mono(10.5))
                        .foregroundStyle(DS.C.text)
                        .frame(width: 64, alignment: .trailing)
                    Text(CostFormat.percent(total > 0 ? row.costUSD / total : 0))
                        .font(.system(size: 10.5))
                        .foregroundStyle(DS.C.textMuted)
                        .frame(width: 30, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
            if !unpriced.isEmpty {
                let names = unpriced.prefix(3).map(\.model).joined(separator: ", ")
                let tokens = TokenFormat.compact(unpriced.reduce(0) { $0 + $1.unpricedTokens })
                Text("⚠ Unpriced: \(tokens) tokens (\(names)) are not in the total")
                    .font(.system(size: 9.5))
                    .foregroundStyle(DS.C.costWarn)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .padding(DS.Page.cardPadding)
        .dsCard()
    }
}

// MARK: - Weekly quota value

private struct WeeklyValueCard: View {
    let resetAt: Date
    let periods: [WeeklyQuotaValue]

    var body: some View {
        let current = periods.last { $0.isCurrent }
        let peak = periods.map(\.costUSD).max() ?? 0
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Weekly quota · API equivalent").dsSectionLabel()
                Spacer()
                Text("resets \(resetAt.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
                    .font(.system(size: 10))
                    .foregroundStyle(DS.C.textMuted)
            }
            HStack(alignment: .top, spacing: 40) {
                stat("This week", current.map { CostFormat.usd($0.costUSD) } ?? "–", color: DS.C.usageBlue)
                stat("Quota used", current?.usedFraction.map(CostFormat.percent) ?? "–", color: DS.C.text)
            }
            if periods.isEmpty {
                Text("No stored usage for these weeks yet.")
                    .font(.system(size: 10))
                    .foregroundStyle(DS.C.textMuted)
            } else {
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(periods) { period in
                        VStack(spacing: 4) {
                            Text(label(period))
                                .font(DS.mono(9))
                                .foregroundStyle(DS.C.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(DS.C.usageBlue)
                                .frame(width: 40, height: max(56 * (peak > 0 ? period.costUSD / peak : 0), 2))
                            Text(period.isCurrent ? String(localized: "Now") : period.start.formatted(.dateTime.month(.abbreviated).day()))
                                .font(.system(size: 9.5, weight: period.isCurrent ? .bold : .regular))
                                .foregroundStyle(DS.C.textMuted)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            Text("This Mac's logs only · web apps and other devices not included")
                .font(.system(size: 9.5))
                .foregroundStyle(DS.C.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DS.Page.cardPadding)
        .dsCard()
    }

    private func label(_ period: WeeklyQuotaValue) -> String {
        let money = CostFormat.usdWhole(period.costUSD)
        guard let used = period.usedFraction else { return money }
        return "\(money) · \(CostFormat.percent(used))"
    }

    private func stat(_ title: LocalizedStringKey, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(DS.C.textMuted)
            Text(value)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(color)
                .monospacedDigit()
        }
    }
}
