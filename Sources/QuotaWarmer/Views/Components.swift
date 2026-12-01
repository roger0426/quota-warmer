import AppKit
import SwiftUI

// Reusable UI primitives shared across the in-app screens. Tuned to the
// OpenUsage visual language: slim usage bars, muted status dots/badges, and
// quiet native-feeling controls with very subtle hover/press states.

/// Slim, gradient-free usage bar: a track tinted with the fill color (like
/// claude.ai's usage page) + a solid fill. The fill shows quota left or used,
/// depending on the tool's display mode. An optional `thumbFraction` draws a
/// slider-style knob marking the window's time (see `QuotaDisplay.thumbFraction`)
/// — when fill and knob disagree, quota is being spent faster than time.
struct UsageBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var fraction: Double
    var refreshing: Bool = false
    var height: CGFloat = 8
    var fill: Color = DS.C.ink
    var track: Color = DS.C.track
    var thumbFraction: Double? = nil
    /// Part of the bar (as fractions of its width) drawn in a slow yellow
    /// pulse: the unused weekly quota that is about to reset.
    var highlight: ClosedRange<Double>? = nil

    private func clamp(_ value: Double) -> CGFloat { CGFloat(min(max(value, 0), 1)) }

    var body: some View {
        // The refresh pulse is computed from the clock, not an implicit
        // repeatForever animation: that animation also caught every layout change
        // made while it ran (countdown ticks, panel resizes) and replayed it forever,
        // so the fill bobbed up and down away from the knob and the row titles.
        // Reduce Motion: no pulse; the fill stays solid while a refresh runs.
        TimelineView(.animation(paused: (!refreshing && highlight == nil) || reduceMotion)) { context in
            bar(fillOpacity: refreshing && !reduceMotion ? pulseOpacity(at: context.date) : 1,
                highlightOpacity: reduceMotion ? 0.9 : highlightOpacity(at: context.date))
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    /// 1 → 0.7 → 1 every 1.6 s.
    private func pulseOpacity(at date: Date) -> Double {
        let phase = date.timeIntervalSinceReferenceDate * .pi / 0.8
        return 0.85 + 0.15 * cos(phase)
    }

    /// Slow pulse for the unused-quota highlight: 0.35 → 1 → 0.35 every 2.4 s.
    private func highlightOpacity(at date: Date) -> Double {
        let phase = date.timeIntervalSinceReferenceDate * .pi / 1.2
        return 0.675 + 0.325 * cos(phase)
    }

    private func highlightCapsule(from: CGFloat, to: CGFloat, opacity: Double) -> some View {
        Capsule()
            .fill(DS.C.unusedYellow)
            .frame(width: max(0, to - from))
            .offset(x: from)
            .opacity(opacity)
    }

    private func bar(fillOpacity: Double, highlightOpacity: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let fillW = max(0, w * clamp(fraction))
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                // Used mode: the unused part follows the fill. Its capsule starts
                // under the fill's rounded end so both ends stay round.
                if let highlight, highlight.lowerBound > 0 {
                    highlightCapsule(from: max(0, w * clamp(highlight.lowerBound) - height),
                                     to: w * clamp(highlight.upperBound), opacity: highlightOpacity)
                }
                Capsule()
                    .fill(fill)
                    .frame(width: fillW)
                    .opacity(fillOpacity)
                // Remaining mode: the unused part is the fill itself.
                if let highlight, highlight.lowerBound <= 0 {
                    highlightCapsule(from: 0, to: w * clamp(highlight.upperBound), opacity: highlightOpacity)
                }
                if let thumbFraction {
                    let thumbW: CGFloat = 5
                    Capsule()
                        .fill(DS.C.knob)
                        .overlay(Capsule().strokeBorder(DS.C.knobStroke, lineWidth: 1))
                        .frame(width: thumbW, height: height + 5)
                        .shadow(color: .black.opacity(0.28), radius: 1.5, y: 0.5)
                        .offset(x: min(max(w * clamp(thumbFraction) - thumbW / 2, 0), w - thumbW))
                }
            }
        }
    }
}

/// Banked, expiring rate-limit resets (Codex and Claude). When `onUse` is
/// provided (controlled by the Settings toggle), each line gets a two-step
/// confirm button ("Use" → "Sure?"). Otherwise it is display-only.
struct ResetCreditsRow: View {
    var credits: [ResetCredit]
    var now: Date
    var onUse: ((ResetCredit) async -> String?)? = nil

    @State private var armedID: String?
    @State private var busyID: String?
    @State private var errorText: String?

    private var totalCount: Int {
        credits.reduce(0) { $0 + max(1, $1.count) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Banked resets")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DS.C.text)
                Spacer(minLength: 8)
                Text("\(totalCount) available")
                    .font(DS.mono(11, weight: .semibold))
                    .foregroundStyle(DS.C.textSub)
            }
            ForEach(credits, id: \.id) { credit in
                HStack(spacing: 6) {
                    Text(verbatim: credit.count > 1 ? "\(credit.title) ×\(credit.count)" : credit.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DS.C.text)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(DS.C.surfaceHigh))
                    if let expiresAt = credit.expiresAt {
                        Text(expiresAt.formatted(.dateTime.month(.abbreviated).day()))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(DS.C.textSub)
                        Text("expires in \(quotaDurationText(max(0, Int(expiresAt.timeIntervalSince(now)))))")
                            .font(.system(size: 10))
                            .foregroundStyle(DS.C.textMuted)
                    }
                    Spacer(minLength: 4)
                    if let onUse {
                        useButton(credit, onUse: onUse)
                    }
                }
            }
            if let errorText {
                Text(errorText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(DS.C.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func useButton(_ credit: ResetCredit, onUse: @escaping (ResetCredit) async -> String?) -> some View {
        let busy = busyID == credit.id
        let armed = armedID == credit.id
        return Button {
            errorText = nil
            if armed {
                armedID = nil
                busyID = credit.id
                Task {
                    errorText = await onUse(credit)
                    busyID = nil
                }
            } else {
                armedID = credit.id
                // Disarm if the second tap never comes.
                Task {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    if armedID == credit.id { armedID = nil }
                }
            }
        } label: {
            Text(busy ? String(localized: "Using…") : armed ? String(localized: "Sure?") : String(localized: "Use"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(armed ? DS.C.red : DS.C.text)
                .frame(minWidth: 52)
                .padding(.vertical, 3)
                .background(Capsule().fill((armed ? DS.C.red : DS.C.textMuted).opacity(0.14)))
                .overlay(Capsule().stroke((armed ? DS.C.red : DS.C.border).opacity(armed ? 0.5 : 1), lineWidth: 1))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(busyID != nil)
        .help(armed ? String(localized: "Click again to use this reset now") : String(localized: "Use this banked reset (asks to confirm)"))
    }
}

@MainActor
enum ToolStatusCopy {
    /// "just now" / "3 min ago" / "2 hr ago", localized by the system.
    static func ago(_ date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 60 { return String(localized: "just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// Hover detail for an account's refresh button.
    static func refreshHint(for state: ToolState, now: Date = Date()) -> String {
        if state.isFetchingQuota { return String(localized: "Checking now…") }
        var lines: [String] = []
        if let fetched = state.lastSuccessfulFetch {
            lines.append(String(localized: "Updated \(ago(fetched, now: now))"))
        } else {
            lines.append(String(localized: "Not updated yet"))
        }
        if state.quotaBackoffActive {
            lines.append(String(localized: "Rate-limited: automatic checks are backing off"))
        }
        return lines.joined(separator: "\n")
    }

    /// Hover detail for an account's warm-up (bolt) button.
    static func warmHint(for state: ToolState, now: Date = Date()) -> String {
        if state.isWarming { return String(localized: "Warming up now…") }
        switch state.lastWarmupOutcome {
        case .none:
            if let last = state.warmupLogs.map(\.timestamp).max() {
                return String(localized: "Last warmed \(ago(last, now: now))")
            }
            return String(localized: "No warm-up since launch")
        case .pending(let sentAt):
            return String(localized: "Warmed \(ago(sentAt, now: now)), verifying…")
        case .confirmed(let at, _):
            return String(localized: "Last warmed \(ago(at, now: now)), window confirmed")
        case .unverified(let sentAt, _):
            return String(localized: "Warmed \(ago(sentAt, now: now)), not verified")
        case .failed(let at, _):
            return String(localized: "Last warm-up failed \(ago(at, now: now))")
        }
    }

    static func quotaLeftText(for state: ToolState, metric: QuotaMetric?, settling: Bool = false) -> String {
        if settling { return String(localized: "Updating...") }
        return QuotaDisplay.quotaText(
            remainingFraction: metric?.remainingFraction,
            isLive: isLive(state),
            mode: state.displayMode
        )
    }

    static func resetFallback(for state: ToolState, metric: QuotaMetric?) -> String {
        guard let metric else {
            if state.isFetchingQuota { return String(localized: "Updating...") }
            return authBlocked(state) ? String(localized: "Connect to update") : String(localized: "No live quota")
        }
        if metric.isIdleFiveHourWindow {
            // The window hasn't opened yet — its quota is full and the only reset
            // is a sliding projection. Say so plainly instead of faking a countdown,
            // and name the pre-warm it is being held for, if any.
            if let at = reservedMorningWarm(for: state) {
                return String(localized: "Not started · warms at \(shortClock(at))")
            }
            return String(localized: "Not started yet")
        }
        if authBlocked(state) {
            return state.lastSuccessfulFetch == nil
                ? String(localized: "Connect to update") : String(localized: "Reconnect to update")
        }
        switch state.freshness {
        case .fresh:
            return String(localized: "Fresh")
        case .stale, .expired:
            if let fetched = state.lastSuccessfulFetch {
                return String(localized: "Last checked \(shortClock(fetched))")
            }
            return String(localized: "Last known")
        case .unknown:
            return String(localized: "No live quota")
        }
    }

    static func providerIssue(for state: ToolState) -> String? {
        if authBlocked(state) {
            var message = authActionText(for: state)
            if let retryAt = state.authRetryScheduledAt, retryAt > Date() {
                message += " " + String(localized: "Auto-check at \(shortClock(retryAt)).")
            }
            if state.lastSuccessfulFetch != nil {
                message += " " + String(localized: "Last quota is shown for context.")
            }
            return message
        }
        if state.quotaBackoffActive, let until = state.quotaBackoffUntil {
            return String(localized: "Quota source is rate-limited. Retrying at \(shortClock(until)).")
        }
        if state.tool.kind == .claude,
           state.healthMessage.contains("quota credential needs a CLI refresh") {
            return String(localized: "Claude is signed in. Its quota will refresh when Claude runs; the last known reading is shown for context.")
        }
        if state.freshness == .expired, let fetched = state.lastSuccessfulFetch {
            return String(localized: "Live quota has not updated since \(shortClock(fetched)). Showing the last known reading.")
        }
        if state.sourceHealth == .unavailable {
            if state.lastSuccessfulFetch != nil {
                return String(localized: "Quota source is temporarily unavailable. Showing the last known reading.")
            }
            return String(localized: "Quota source is temporarily unavailable.")
        }
        return nil
    }

    static func rowStatusColor(for state: ToolState, hasMetric: Bool) -> Color? {
        guard hasMetric else { return nil }
        if isLive(state) { return nil }
        return DS.C.yellow
    }

    private static func isLive(_ state: ToolState) -> Bool {
        state.isMonitored && state.sourceHealth == .healthy && state.freshness == .fresh
    }

    private static func authBlocked(_ state: ToolState) -> Bool {
        state.sourceHealth == .authFailure || state.authStatus == .failed || state.authStatus == .missing
    }

    private static func authActionText(for state: ToolState) -> String {
        if !state.tool.isDefault {
            return String(localized: "\(state.tool.shortName) needs signing in. Use Sign in under Settings › Accounts, then Refresh.")
        }
        switch state.tool.kind {
        case .claude:
            if state.healthMessage.contains("access needs approval") {
                return String(localized: "Claude access is paused. Click Refresh to approve Keychain access.")
            }
            return String(localized: "Claude needs reconnecting. Run claude auth login in Terminal, then Refresh.")
        case .codex:
            return String(localized: "Codex needs reconnecting. Sign in again, then Refresh.")
        case .antigravity:
            return String(localized: "Antigravity needs signing in. Run agy in Terminal, then Refresh.")
        }
    }

    /// The morning pre-warm an idle window is being held for: auto-warm's last
    /// skip was "reserved for morning" and that time is still ahead.
    static func reservedMorningWarm(for state: ToolState, now: Date = Date()) -> Date? {
        guard case .reservedForMorning(let at) = state.lastAutoWarmSkip, at > now else { return nil }
        return at
    }

    static func shortClock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// One quota window block: a "Session"/"Weekly" title with a pace status dot, a
/// wide usage bar with the time-pace knob, and one or two meta lines
/// (`X% left` / `Resets in …`, plus `N% short` / `Runs out in …` when behind).
struct QuotaWindowRow: View {
    let title: String
    /// Name read by VoiceOver before the numbers, e.g. "Claude 5-hour window". Defaults to `title`.
    var accessibilityName: String? = nil
    let hasMetric: Bool
    let quotaLeft: Double
    let leftText: String
    let pace: QuotaPace.Result
    var refreshing: Bool = false
    var statusColor: Color? = nil
    /// Dense two-line layout for the overview: title + `% left` on one line,
    /// a slim bar, then reset/pace on a single meta line.
    var compact: Bool = false
    /// Remaining (bar drains) or used (bar fills). Pace/level math stays on
    /// `quotaLeft` either way.
    var displayMode: QuotaDisplayMode = .remaining
    /// A just-opened window whose number hasn't settled: keep the neutral blue.
    var settling: Bool = false
    /// iStat-style overview row: label | slim bar | value on one line, the reset
    /// and pace meta under the bar. Takes precedence over `compact`.
    var inline: Bool = false
    /// Weekly window resetting soon with much left (`UnusedQuotaRule`): the
    /// unused part of the bar pulses yellow.
    var unusedSoon: Bool = false

    var body: some View {
        Group {
            if inline { inlineBody } else if compact { compactBody } else { fullBody }
        }
        // Color is never the only signal: the row reads as one element with the
        // status in words, the percent, and the reset/pace line.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityName ?? title))
        .accessibilityValue(Text(accessibilityValue))
    }

    /// Spoken status words mirror `dotColor` / `statusColor` so the dot's meaning is in text.
    private var accessibilityStatus: String {
        guard hasMetric else { return String(localized: "no live quota") }
        if statusColor != nil { return String(localized: "not live") }
        if pace.timeLeftFraction != nil {
            return pace.isBehind ? String(localized: "behind pace") : String(localized: "on pace")
        }
        if quotaLeft >= 0.5 { return String(localized: "healthy") }
        if quotaLeft >= 0.25 { return String(localized: "running low") }
        return String(localized: "very low")
    }

    private var accessibilityValue: String {
        var parts = [accessibilityStatus, leftText, pace.resetText]
        if unusedSoon { parts.append(String(localized: "unused quota resets soon")) }
        if let shortPercent = pace.shortPercent {
            parts.append(String(localized: "\(shortPercent)% short"))
            if let runsOut = pace.runsOutText { parts.append(runsOut) }
        }
        return parts.joined(separator: ", ")
    }

    @AppStorage(QuotaDisplay.colorfulBarsKey) private var colorfulBars = true
    @AppStorage(QuotaUsageLevel.warningPercentKey) private var warningPercent = QuotaUsageLevel.defaultWarningPercent

    /// nil = plain single-color bars (Settings → Colorful Quota Bars off).
    private var level: QuotaUsageLevel? {
        QuotaDisplay.colorLevel(remainingFraction: quotaLeft, hasMetric: hasMetric,
                                settling: settling, colorful: colorfulBars,
                                warningPercent: warningPercent)
    }

    private var barColor: Color { level.map(DS.C.usage) ?? DS.C.barPlain }

    private var trackColor: Color {
        guard hasMetric, level != nil else { return DS.C.track }
        return barColor.opacity(DS.C.usageTrackOpacity)
    }

    /// Like iStat Menus, only the bar carries the usage colour; the number stays plain text.
    private var percentTextColor: Color { DS.C.text }

    private func bar(height: CGFloat) -> some View {
        UsageBar(
            fraction: QuotaDisplay.barFraction(remainingFraction: quotaLeft, hasMetric: hasMetric, mode: displayMode),
            refreshing: refreshing,
            height: height,
            fill: barColor,
            track: trackColor,
            thumbFraction: QuotaDisplay.thumbFraction(timeLeftFraction: pace.timeLeftFraction, mode: displayMode),
            highlight: unusedHighlight
        )
    }

    /// The unused part: the fill when the bar shows what is left, the empty
    /// track after the fill when it shows what is used.
    private var unusedHighlight: ClosedRange<Double>? {
        guard unusedSoon, hasMetric else { return nil }
        let fraction = min(max(QuotaDisplay.barFraction(remainingFraction: quotaLeft, hasMetric: true, mode: displayMode), 0), 1)
        return displayMode == .remaining ? 0...fraction : fraction...1
    }

    private static let inlineLabelWidth: CGFloat = 52
    private static let inlineValueWidth: CGFloat = 62
    private static let inlineGap: CGFloat = 8

    private var inlineBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Self.inlineGap) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DS.C.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: Self.inlineLabelWidth, alignment: .leading)
                bar(height: 6)
                Text(leftText)
                    .font(.system(size: 11.5, weight: .semibold))
                    // Not live: the value is muted instead of a separate status dot.
                    .foregroundStyle(statusColor != nil ? DS.C.textMuted : percentTextColor)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: Self.inlineValueWidth, alignment: .trailing)
            }
            HStack(spacing: 6) {
                Text(pace.resetText)
                    .foregroundStyle(DS.C.textMuted)
                Spacer(minLength: 6)
                if let shortPercent = pace.shortPercent {
                    Text([ String(localized: "\(shortPercent)% short"), pace.runsOutText ]
                        .compactMap { $0 }
                        .joined(separator: " · "))
                        .foregroundStyle(DS.C.textSub)
                }
            }
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .padding(.leading, Self.inlineLabelWidth + Self.inlineGap)
        }
    }

    private var compactBody: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DS.C.text)
                StatusDot(color: statusColor ?? dotColor, size: 7)
                Spacer(minLength: 6)
                Text(leftText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(percentTextColor)
                    .monospacedDigit()
            }

            bar(height: 8)

            HStack(spacing: 6) {
                Text(pace.resetText)
                    .foregroundStyle(DS.C.textMuted)
                Spacer(minLength: 6)
                if let shortPercent = pace.shortPercent {
                    Text([ String(localized: "\(shortPercent)% short"), pace.runsOutText ]
                        .compactMap { $0 }
                        .joined(separator: " · "))
                        .foregroundStyle(DS.C.textSub)
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .lineLimit(1)
        }
    }

    private var fullBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DS.C.text)
                StatusDot(color: statusColor ?? dotColor, size: 8)
            }

            bar(height: 12)

            VStack(spacing: 3) {
                metaLine(left: leftText, right: pace.resetText)
                if let shortPercent = pace.shortPercent {
                    metaLine(left: String(localized: "\(shortPercent)% short"), right: pace.runsOutText ?? "")
                }
            }
        }
    }

    private func metaLine(left: String, right: String) -> some View {
        HStack {
            Text(left)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(DS.C.textSub)
            Spacer()
            Text(right)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(DS.C.textMuted)
        }
    }

    /// Pace-based: red when spending faster than time allows, green when on/ahead
    /// of pace, gray when there's no live quota.
    private var dotColor: Color {
        guard hasMetric else { return DS.C.textMuted }
        if pace.timeLeftFraction != nil {
            return pace.isBehind ? DS.C.red : DS.C.green
        }
        if quotaLeft >= 0.5 { return DS.C.green }
        if quotaLeft >= 0.25 { return DS.C.yellow }
        return DS.C.red
    }
}

/// Small filled status dot. Green = healthy/active, amber = warning,
/// red = paused/error.
struct StatusDot: View {
    var color: Color
    var size: CGFloat = 6

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Pill status badge: colored dot + label, white background, colored border.
struct StatusBadge: View {
    var text: LocalizedStringKey
    var color: Color

    var body: some View {
        HStack(spacing: 5) {
            StatusDot(color: color, size: 6)
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DS.C.textSub)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(DS.C.surface, in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 1))
    }
}

/// Quiet, icon-only button with a hairline border and accessible label.
struct IconButton: View {
    let systemName: String
    let help: LocalizedStringKey
    var tint: Color = DS.C.textSub
    var border: Color = DS.C.border
    var fill: Color = DS.C.surfaceHigh
    var size: CGFloat = 28
    var isDisabled: Bool = false
    /// Optional ⌘-letter that presses this button while the panel is focused.
    var shortcut: KeyEquivalent? = nil
    /// Status line(s) shown in a quick hover bubble (e.g. "Updated 3 min
    /// ago"), so the user can see it's fresh before clicking. When set, the
    /// bubble replaces the slow system tooltip.
    var hint: String? = nil
    /// The bubble sits well above the button, right-aligned with it. Controls at
    /// the top edge of the panel put it to the button's left instead, so it
    /// neither leaves the panel nor hides under the cards below.
    var hintBeside: Bool = false
    let action: () -> Void

    @State private var hovering = false
    @State private var showHint = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(
                    fill.opacity(hovering && !isDisabled ? 0.6 : 1.0),
                    in: RoundedRectangle(cornerRadius: DS.R.md, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.R.md, style: .continuous)
                        .stroke(border, lineWidth: 1)
                )
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(isDisabled)
        .modifier(OptionalKeyboardShortcut(key: shortcut))
        .onHover { inside in
            hovering = inside
            guard hint != nil else { return }
            if inside {
                // Short delay so sweeping the cursor across doesn't flash it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    if hovering { showHint = true }
                }
            } else {
                showHint = false
            }
        }
        .overlay(alignment: hintBeside ? .trailing : .topTrailing) {
            if showHint, let hint {
                HoverHintBubble(text: hint)
                    .fixedSize()
                    .alignmentGuide(.top) { $0[.bottom] + 10 }
                    .alignmentGuide(.trailing) { hintBeside ? $0[.trailing] + size + 6 : $0[.trailing] }
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: showHint)
        .help(hint == nil ? help : "")
        .accessibilityLabel(Text(help))
        .accessibilityHint(hint.map { Text($0) } ?? Text(""))
    }
}

/// Small raised bubble used for instant hover details (iStat Menus style).
/// Callers that place it over later siblings must raise their own `zIndex`.
struct HoverHintBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(DS.C.text)
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(DS.C.hintFill, in: RoundedRectangle(cornerRadius: DS.R.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.R.md, style: .continuous).stroke(DS.C.hintBorder, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
    }
}

/// Applies ⌘<key> only when one is given.
struct OptionalKeyboardShortcut: ViewModifier {
    let key: KeyEquivalent?

    func body(content: Content) -> some View {
        if let key {
            content.keyboardShortcut(key, modifiers: .command)
        } else {
            content
        }
    }
}

/// Very subtle press feedback (no bounce, no color flash).
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.62 : 1.0)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

/// Page title row shared by every tab: optional provider glyph + bold title on
/// the left, controls on the right, fixed height so tabs line up exactly.
struct PanelHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var glyph: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            if let glyph {
                Image(glyph)
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                    .foregroundStyle(DS.C.text)
            }
            Text(title)
                .font(.system(size: DS.Page.titleSize, weight: .bold))
                .foregroundStyle(DS.C.text)
                .lineLimit(1)
            Spacer(minLength: 8)
            trailing()
        }
        .frame(height: DS.Page.headerHeight)
    }
}

// MARK: - iStat Menus–style primitives

// iStat Menus–style primitives: the vibrant translucent panel backdrop and the
// small uppercase section title.

/// The panel's backdrop: the same translucent material macOS menus and
/// iStat Menus dropdowns use. Always `.active`, because the panel is a
/// non-activating window and would otherwise render the flat inactive look.
struct VibrancyBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    /// The material is an AppKit view, so it rounds its own corners rather
    /// than relying on the SwiftUI clip shape around it.
    var cornerRadius: CGFloat = DS.R.xl

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = true
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}

/// Small uppercase section heading with an optional glyph, iStat-style.
struct StatSectionTitle: View {
    let title: String
    var glyph: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let glyph {
                Image(glyph)
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 13, height: 13)
                    .foregroundStyle(DS.C.text)
            }
            Text(verbatim: title)
                .font(.system(size: 11, weight: .bold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(DS.C.textSub)
        }
    }
}
