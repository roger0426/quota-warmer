import SwiftUI

/// Experimental History card: whether a Claude account is barely used, and
/// whether two same-plan accounts would have fit in one over the last 28 days.
/// Recomputed whenever History reloads, so it shows many cases for feedback.
struct PlanFitCard: View {
    /// Every watched account; only Claude ones are analysed.
    let providers: [ProviderID]
    /// Changes when any account has a new reading.
    let reloadKey: String

    @State private var report: PlanFit.Report?
    @State private var feedbackSaved = false

    init(providers: [ProviderID], reloadKey: String, report: PlanFit.Report? = nil) {
        self.providers = providers
        self.reloadKey = reloadKey
        _report = State(initialValue: report)
    }

    private var claude: [ProviderID] { providers.filter { $0.kind == .claude } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Plan fit").dsSectionLabel().lineLimit(1).fixedSize()
                Text("Experimental")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(DS.C.yellow)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .overlay(Capsule().stroke(DS.C.yellow.opacity(0.6), lineWidth: 0.5))
                Spacer(minLength: 6)
                InfoButton(title: "Plan fit", text: "An estimate from the last 7 and 28 days of quota readings. An account is marked Low use when its weekly use stayed under 25% and it never hit a 5-hour limit. Two accounts on the same plan are replayed as one account to count how often its 5-hour window would have run out. Plans come from Claude Code's own cache (.claude.json); accounts signed in to the same Claude account are counted once.")
            }
            if let report {
                if report.accounts.isEmpty {
                    Text("No Claude accounts to compare.")
                        .font(.system(size: 11)).foregroundStyle(DS.C.textMuted)
                } else {
                    ForEach(report.accounts) { accountRow($0) }
                    ForEach(report.merges) { mergeRow($0) }
                    feedbackRow(report)
                }
            } else {
                Text("Reading history…").font(.system(size: 11)).foregroundStyle(DS.C.textMuted)
            }
        }
        .padding(DS.Page.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .task(id: reloadKey) { await load() }
    }

    private func load() async {
        let now = Date()
        let providers = claude
        var samples: [String: [QuotaSample]] = [:]
        for provider in providers {
            samples[provider.storageKey] = await UsageHistoryStore.shared.samples(
                for: provider, since: now.addingTimeInterval(-PlanFit.longSpan))
        }
        let plans = await Task.detached {
            Dictionary(uniqueKeysWithValues: providers.compactMap { p in
                ClaudePlanInfo.load(for: p).map { (p.storageKey, $0) }
            })
        }.value
        let next = PlanFit.report(providers: providers, samples: samples, plans: plans, now: now)
        if next != report { feedbackSaved = false }
        report = next
    }

    // MARK: - Rows

    private func accountRow(_ a: PlanFit.AccountReport) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(verbatim: a.provider.shortName)
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.C.text)
                Text(verbatim: a.plan?.planLabel ?? "?")
                    .font(.system(size: 10.5)).foregroundStyle(DS.C.textMuted)
                Spacer(minLength: 4)
                if a.duplicateOf == nil && (a.isLowShort || a.isLowLong) {
                    tag("Low use", color: DS.C.yellow)
                }
                if a.duplicateOf == nil {
                    tag(confidenceLabel(a.confidence), color: DS.C.textMuted)
                }
            }
            if let dup = a.duplicateOf {
                Text("Same Claude account as \(dup.shortName); counted once.")
                    .font(.system(size: 10.5)).foregroundStyle(DS.C.textMuted)
            } else {
                Text("Weekly peak \(percent(a.weeklyPeakShort)) (7d) · \(percent(a.weeklyPeakLong)) (28d)")
                    .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(DS.C.textSub)
                Text("5h limit hits \(a.hitsShort) (7d) · \(a.hitsLong) (28d) · data on \(a.daysLong) of 28 days")
                    .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(DS.C.textMuted)
                if let renewal = a.plan?.nextMonthlyRenewal(after: Date()) {
                    Text("Renews around \(renewal.formatted(.dateTime.month(.abbreviated).day())) if billed monthly")
                        .font(.system(size: 10.5)).foregroundStyle(DS.C.textMuted)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func mergeRow(_ m: PlanFit.MergeReport) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("If \(m.first.shortName) and \(m.second.shortName) were one account")
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(DS.C.text)
            if m.comparable {
                Text("Last 28 days: \(m.mergedHits) of \(m.mergedWindows) windows would hit the 5h limit, overflowing by about \(windowsText(m.mergedOverflow)) full windows · busiest 7 days \(percent(m.mergedWeeklyPeak)) of one weekly quota")
                    .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(DS.C.textSub)
                    .fixedSize(horizontal: false, vertical: true)
                if m.mirroredDays > 0 {
                    Text("Readings on \(m.mirroredDays) days were identical in both accounts (one Claude account signed in twice); counted once.")
                        .font(.system(size: 10.5)).foregroundStyle(DS.C.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(m.oneIsEnough
                     ? LocalizedStringKey("One account would likely have been enough.")
                     : LocalizedStringKey("One account would not have been enough."))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(m.oneIsEnough ? DS.C.yellow : DS.C.textMuted)
            } else {
                Text("Different or unknown plans: their percentages can't be added.")
                    .font(.system(size: 10.5)).foregroundStyle(DS.C.textMuted)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.R.md).fill(DS.C.surfaceHigh))
    }

    private func feedbackRow(_ report: PlanFit.Report) -> some View {
        HStack(spacing: 8) {
            if feedbackSaved {
                Text("Feedback saved with these numbers.")
                    .font(.system(size: 10.5)).foregroundStyle(DS.C.textMuted)
            } else {
                Text("Is this right?").font(.system(size: 10.5)).foregroundStyle(DS.C.textMuted)
                Spacer(minLength: 4)
                feedbackButton("Useful", systemImage: "hand.thumbsup", useful: true, report: report)
                feedbackButton("Not right", systemImage: "hand.thumbsdown", useful: false, report: report)
            }
        }
        .padding(.top, 2)
    }

    private func feedbackButton(_ title: LocalizedStringKey, systemImage: String, useful: Bool, report: PlanFit.Report) -> some View {
        Button {
            let entry = PlanFitFeedback(t: Date(), useful: useful, report: report)
            Task.detached { PlanFitFeedback.append(entry) }
            feedbackSaved = true
        } label: {
            Label(title, systemImage: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(DS.C.text)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(DS.C.surfaceHigh))
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func tag(_ text: LocalizedStringKey, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .overlay(Capsule().stroke(color.opacity(0.5), lineWidth: 0.5))
    }

    private func confidenceLabel(_ c: PlanFit.Confidence) -> LocalizedStringKey {
        switch c {
        case .low: return "Low confidence"
        case .medium: return "Medium confidence"
        case .high: return "High confidence"
        }
    }

    private func windowsText(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    private func percent(_ value: Double?) -> String {
        value.map { "\(Int(($0 * 100).rounded()))%" } ?? "–"
    }
}
