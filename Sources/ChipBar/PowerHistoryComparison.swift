import Foundation
import ChipBarCore

struct PowerHistoryComparison {
    static let periodLength: TimeInterval = 30

    struct Period: Equatable {
        let start: Date
        var end: Date { start.addingTimeInterval(PowerHistoryComparison.periodLength) }

        init(centeredAt date: Date, in timeline: TrendTimeWindow) {
            let proposed = date.addingTimeInterval(-PowerHistoryComparison.periodLength / 2)
            start = min(max(proposed, timeline.start),
                        timeline.end.addingTimeInterval(-PowerHistoryComparison.periodLength))
        }

        func isVisible(in timeline: TrendTimeWindow) -> Bool {
            start >= timeline.start && end <= timeline.end
        }

        func contains(_ date: Date) -> Bool {
            // Adjacent periods don't share a boundary sample.
            date >= start && date < end
        }

        func overlaps(_ other: Period) -> Bool {
            start < other.end && other.start < end
        }
    }

    struct Metrics {
        let power: Double?
        let cpuTop: [ApplicationUsageHistory.CPUReading]?

        init(period: Period, chart: PowerChartSnapshot, history: ApplicationUsageHistory) {
            let values = chart.points.compactMap { point in
                period.contains(point.date) && point.power.isFinite ? point.power : nil
            }
            power = values.count >= 2 ? values.reduce(0, +) / Double(values.count) : nil
            cpuTop = history.cpuTop(in: period)
        }
    }

    let a: Metrics?
    let b: Metrics?
    let overlaps: Bool

    init(a: Period?, b: Period?, chart: PowerChartSnapshot, history: ApplicationUsageHistory) {
        func metrics(_ period: Period?) -> Metrics? {
            guard let period, period.isVisible(in: chart.timeline) else { return nil }
            return Metrics(period: period, chart: chart, history: history)
        }
        self.a = metrics(a)
        self.b = metrics(b)
        overlaps = a.flatMap { first in b.map { first.overlaps($0) } } ?? false
    }

    var difference: Double? {
        guard !overlaps, let a = a?.power, let b = b?.power else { return nil }
        return b - a
    }

    var rankingChanges: (entered: [String], left: [String])? {
        guard !overlaps, let first = a?.cpuTop, let second = b?.cpuTop else { return nil }
        let firstIDs = Set(first.map(\.id))
        let secondIDs = Set(second.map(\.id))
        return (second.filter { !firstIDs.contains($0.id) }.map(\.name),
                first.filter { !secondIDs.contains($0.id) }.map(\.name))
    }
}
