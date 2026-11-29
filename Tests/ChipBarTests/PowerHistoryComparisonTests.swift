import Foundation
import Testing
import ChipBarCore
@testable import ChipBar

struct PowerHistoryComparisonTests {
    private let epoch = Date(timeIntervalSince1970: 1_795_400_000)

    @Test func comparesWindowMeansAndRanksBeyondTheInstantaneousTopThree() {
        let chart = chart([(10, 10), (20, 14), (30, 18), (60, 20), (70, 24), (80, 28), (120, 99)])
        let a = period(20, chart)
        let b = period(70, chart)
        var history = ApplicationUsageHistory()
        var accumulator = ActivityAccumulator()
        var totals: [Double] = [0, 0, 0, 0, 0]
        _ = cpuRows(totals, at: 0, accumulator: &accumulator)
        for (time, increments) in [(10, [10, 9, 8, 7, 0]), (20, [10, 9, 0, 7, 8]),
                                   (50, [0, 0, 0, 0, 0]),
                                   (60, [10, 9, 0, 2, 8]), (70, [10, 9, 0, 2, 8])] {
            totals = zip(totals, increments).map { $0 + Double($1) }
            let rows = cpuRows(totals, at: Double(time), accumulator: &accumulator)
            _ = history.record(snapshot(rows, at: Double(time)), at: date(Double(time)), includesCPU: true)
        }
        let result = PowerHistoryComparison(a: a, b: b, chart: chart, history: history)
        #expect(result.a?.power == 14)
        #expect(result.b?.power == 24)
        #expect(result.difference == 10)
        #expect(result.a?.cpuTop?.map(\.name) == ["App 0", "App 1", "App 3"])
        #expect(result.rankingChanges?.entered == ["App 4"])
        #expect(result.rankingChanges?.left == ["App 3"])
        let reversed = PowerHistoryComparison(a: b, b: a, chart: chart, history: history)
        #expect(reversed.difference == -10)
        #expect(reversed.rankingChanges?.entered == ["App 3"])
    }

    @Test func keepsAdjacentWindowsIndependentAndRejectsInsufficientOrOverlappingData() {
        let chart = chart([(30, 10), (50, 20), (60, 30), (120, 5)])
        let a = period(45, chart)
        let b = period(75, chart)
        #expect(a.end == b.start)
        #expect(!a.contains(b.start) && b.contains(b.start))
        let result = PowerHistoryComparison(a: a, b: b, chart: chart, history: .init())
        #expect(result.a?.power == 15)
        #expect(result.b?.power == nil)
        #expect(result.difference == nil)
        #expect(result.rankingChanges == nil)
        let overlap = PowerHistoryComparison(a: a, b: period(46, chart), chart: chart, history: .init())
        #expect(overlap.overlaps && overlap.difference == nil)
    }

    @Test func shiftsSelectionsAtEdgesAndExpiresTheWholePeriod() {
        let chart = chart([(120, 8)])
        let first = period(-600, chart)
        let last = period(120, chart)
        #expect(first.start == chart.timeline.start)
        #expect(last.end == chart.timeline.end)
        #expect(last.end.timeIntervalSince(last.start) == 30)
        let next = self.chart([(121, 8)])
        #expect(PowerHistoryComparison(a: first, b: last, chart: next, history: .init()).a == nil)
    }

    private func date(_ offset: Double) -> Date { epoch.addingTimeInterval(offset) }

    private func chart(_ readings: [(Double, Double)]) -> PowerChartSnapshot {
        let points = readings.map { PowerTrendPlot.Point(date: date($0.0), power: $0.1, segment: 0) }
        return .init(points: points, maximum: 100, average: nil, timeline: .init(endingAt: points.last!.date))
    }

    private func period(_ offset: Double, _ chart: PowerChartSnapshot) -> PowerHistoryComparison.Period {
        .init(centeredAt: date(offset), in: chart.timeline)
    }

    private func cpuRows(_ totals: [Double], at time: Double,
                         accumulator: inout ActivityAccumulator) -> [ApplicationActivityRow] {
        let processes = totals.enumerated().map { index, total in
            ActivityProcess(pid: Int32(index + 1), birth: 1, group: "app-\(index)", name: "App \(index)",
                            appPath: "/Applications/App \(index).app", cpuSeconds: total)
        }
        return accumulator.update(processes: processes, clients: [], time: time)
    }

    private func snapshot(_ rows: [ApplicationActivityRow], at time: Double) -> ActivitySnapshot {
        .init(sampledAt: time, rows: rows, processCount: rows.count, readableCPUCount: rows.count,
              readableMemoryCount: 0, approximateMemoryCount: 0, gpuClientCount: 0,
              gpuSampled: false, neuralSupported: false)
    }
}
