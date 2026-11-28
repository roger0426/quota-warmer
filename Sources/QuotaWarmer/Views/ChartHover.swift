import SwiftUI
import Charts

/// What a chart shows for the hovered x: a guide line at `x` and a small
/// tooltip with a title and one row per value.
struct ChartHoverTip {
    struct Row: Identifiable {
        let label: String
        let value: String
        var color: Color? = nil
        var id: String { label }
    }

    /// Where the guide line goes (a bar's center, or the hovered time).
    let x: Date
    /// Centered heading: the date, then the time on a second line.
    let title: String
    var subtitle: String? = nil
    let rows: [Row]
}

extension ChartHoverTip {
    /// Heading for a bar's bucket, like iStat Menus: "26 Nov" over "01:00"
    /// for an hour, "Thu 26 Nov" for a day, "Week of 24 Nov" for a week.
    static func heading(_ bucket: DateInterval, unit: Calendar.Component) -> (title: String, subtitle: String?) {
        let day = bucket.start.formatted(.dateTime.day().month(.abbreviated))
        switch unit {
        case .hour:
            return (day, bucket.start.formatted(.dateTime.hour().minute()))
        case .weekOfYear:
            return (String(localized: "Week of \(day)"), nil)
        default:
            return (bucket.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)), nil)
        }
    }

    /// Heading for an exact moment on a line chart.
    static func heading(at date: Date) -> (title: String, subtitle: String?) {
        (date.formatted(.dateTime.day().month(.abbreviated)), date.formatted(.dateTime.hour().minute()))
    }

    init(x: Date, heading: (title: String, subtitle: String?), rows: [Row]) {
        self.init(x: x, title: heading.title, subtitle: heading.subtitle, rows: rows)
    }
}

extension View {
    /// Shows a guide line and a value tooltip while the pointer is over the
    /// chart's plot. `make` gets the hovered date and returns nil where there
    /// is nothing to show (an empty bucket, a gap in the line).
    func chartHoverTip(_ make: @escaping (Date) -> ChartHoverTip?) -> some View {
        chartOverlay { proxy in ChartHoverLayer(proxy: proxy, make: make) }
    }
}

extension Calendar {
    /// The bucket (hour, day, week) a hovered date falls in; bars with a
    /// `unit` are drawn across this interval.
    func hoverBucket(_ date: Date, unit: Calendar.Component) -> DateInterval? {
        dateInterval(of: unit, for: date)
    }
}

extension DateInterval {
    var middle: Date { start.addingTimeInterval(duration / 2) }
}

private struct ChartHoverLayer: View {
    let proxy: ChartProxy
    let make: (Date) -> ChartHoverTip?
    @State private var hovered: Date?

    var body: some View {
        GeometryReader { geo in
            let plot = proxy.plotFrame.map { geo[$0] } ?? .zero
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard plot.contains(location) else { hovered = nil; return }
                            hovered = proxy.value(atX: location.x - plot.minX, as: Date.self)
                        case .ended:
                            hovered = nil
                        }
                    }
                if let hovered, let tip = make(hovered), let px = proxy.position(forX: tip.x) {
                    let x = plot.minX + px
                    Rectangle()
                        .fill(DS.C.text.opacity(0.75))
                        .frame(width: 1.5, height: plot.height)
                        .offset(x: x - 0.75, y: plot.minY)
                        .allowsHitTesting(false)
                    // Beside the line, flipped to the left in the right half.
                    let flip = x > plot.midX
                    bubble(tip)
                        .alignmentGuide(.leading) { d in flip ? d.width - (x - 6) : -(x + 6) }
                        .alignmentGuide(.top) { _ in -plot.minY }
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// iStat Menus–style: black, centered date/time, dot + label + value rows.
    private func bubble(_ tip: ChartHoverTip) -> some View {
        VStack(spacing: 5) {
            VStack(spacing: 1) {
                Text(tip.title)
                if let subtitle = tip.subtitle { Text(subtitle).monospacedDigit() }
            }
            .font(.system(size: 10.5, weight: .medium))
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                ForEach(tip.rows) { row in
                    GridRow {
                        HStack(spacing: 4) {
                            if let color = row.color {
                                Circle().fill(color).frame(width: 7, height: 7)
                            }
                            Text(row.label)
                        }
                        Text(row.value)
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                    }
                }
            }
            .font(.system(size: 10.5))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: DS.R.md).fill(Color.black.opacity(0.92)))
        .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
        .fixedSize()
    }
}
