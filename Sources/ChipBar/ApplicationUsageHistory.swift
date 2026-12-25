import Foundation
import ChipBarCore

/// Keep the visible rankings for the same rolling window as the power chart.
struct ApplicationUsageHistory {
    static let interval: TimeInterval = 5
    private let matchTolerance: TimeInterval = 5
    private let maximumFrames = Int(TrendTimeWindow.duration / interval) + 1

    struct CPUReading: Identifiable {
        let id: String
        let name: String
        let percent: Double
    }

    struct Frame {
        let date: Date
        let cpu: [ApplicationActivityRow]
        let memory: [ApplicationActivityRow]
        fileprivate let cpuReadings: [CPUReading]
    }

    private var frames: [Frame] = []
    private var lastUptime: TimeInterval?

    mutating func record(_ snapshot: ActivitySnapshot, at date: Date, includesCPU: Bool) -> Bool {
        if let lastUptime, snapshot.sampledAt - lastUptime < Self.interval - 0.05 { return false }
        lastUptime = snapshot.sampledAt
        let apps = snapshot.rows.filter { $0.appPath != nil }
        let cpuReadings = includesCPU ? apps.compactMap { row -> CPUReading? in
            guard let percent = row.cpuPercent, percent.isFinite, percent >= 0 else { return nil }
            return CPUReading(id: row.id, name: row.name, percent: percent)
        } : []
        frames.removeAll { $0.date > date || date.timeIntervalSince($0.date) > TrendTimeWindow.duration }
        frames.append(Frame(date: date,
                            cpu: includesCPU ? Self.topApps(apps, by: \.cpuPercent) : [],
                            memory: Self.topApps(apps) {
                                ApplicationMemoryDisplay.validatedBytes($0.physicalBytes).map { Double($0) }
                            },
                            cpuReadings: cpuReadings))
        if frames.count > maximumFrames {
            frames.removeFirst(frames.count - maximumFrames)
        }
        return true
    }

    func nearest(to date: Date, in timeline: TrendTimeWindow) -> Frame? {
        guard timeline.fraction(for: date) != nil else { return nil }
        let matching = frames.filter {
            $0.date >= timeline.start && abs(date.timeIntervalSince($0.date)) <= matchTolerance
        }
        return matching.min {
            abs(date.timeIntervalSince($0.date)) < abs(date.timeIntervalSince($1.date))
        }
    }

    func cpuTop(in period: PowerHistoryComparison.Period) -> [CPUReading]? {
        let usable = frames.filter { period.contains($0.date) && !$0.cpuReadings.isEmpty }
        guard usable.count >= 2 else { return nil }
        let byApp = Dictionary(grouping: usable.flatMap(\.cpuReadings), by: \.id)
        let ranked = byApp.values.compactMap { readings -> CPUReading? in
            guard let last = readings.last else { return nil }
            let mean = readings.reduce(0) { $0 + $1.percent } / Double(readings.count)
            return mean > 0 ? CPUReading(id: last.id, name: last.name, percent: mean) : nil
        }.sorted {
            $0.percent == $1.percent ? $0.id < $1.id : $0.percent > $1.percent
        }
        return Array(ranked.prefix(3))
    }

    private static func topApps(_ apps: [ApplicationActivityRow],
                                by value: (ApplicationActivityRow) -> Double?) -> [ApplicationActivityRow] {
        let measured = apps.compactMap { row -> (row: ApplicationActivityRow, value: Double)? in
            guard let number = value(row), number.isFinite, number > 0 else { return nil }
            return (row, number)
        }
        return measured.sorted {
            $0.value == $1.value ? $0.row.id < $1.row.id : $0.value > $1.value
        }.prefix(3).map(\.row)
    }
}
