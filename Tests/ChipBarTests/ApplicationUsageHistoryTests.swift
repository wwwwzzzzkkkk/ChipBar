import Foundation
import Testing
import ChipBarCore
@testable import ChipBar

struct ApplicationUsageHistoryTests {
    private let date = Date(timeIntervalSince1970: 1_795_400_000)

    @Test func growthRequiresContinuityAndUsesPercentagePoints() {
        var history = ApplicationUsageHistory()
        var counters = ActivityAccumulator()
        var total = 0.0
        _ = counters.update(processes:processes(cpu:[0]),clients:[],time:0)
        for i in 1...12 {
            let elapsed = Double(i)*5
            total += i <= 6 ? 1 : 4
            let rows = counters.update(processes:processes(cpu:[total]),clients:[],time:elapsed)
            _ = history.record(snapshot(rows,at:elapsed),at:date.addingTimeInterval(elapsed),includesCPU:true)
        }
        #expect(history.growth(ending:date.addingTimeInterval(60)).first?.percent == 60)
        #expect(!history.growth(ending: date.addingTimeInterval(65)).isEmpty)
        #expect(history.growth(ending: date.addingTimeInterval(65.001)).isEmpty)
        #expect(history.growth(ending:date.addingTimeInterval(80)).isEmpty)
    }

    @Test(arguments: [2.0, 120.0])
    func pauseAndSleepSeparateHistorySegments(duration: Double) {
        var history = ApplicationUsageHistory()
        var counters = ActivityAccumulator()
        let rows = counters.update(processes: processes(cpu: [1]), clients: [], time: 10)
        let resume = date.addingTimeInterval(1 + duration)
        let timeline = TrendTimeWindow(endingAt: resume.addingTimeInterval(30))
        _ = history.record(snapshot(rows, at: 10), at: date, includesCPU: true)
        history.suspend(at: date.addingTimeInterval(1))
        #expect(history.nearest(to: date.addingTimeInterval(1), in: timeline) == nil)
        #expect(history.nearest(to: date, in: timeline) != nil)
        history.resume(at: resume)
        #expect(history.nearest(to: resume, in: timeline) == nil)
        let next = counters.update(processes: processes(cpu: [3]), clients: [], time: 12)
        let accepted = history.record(snapshot(next, at: 12), at: resume, includesCPU: true)
        #expect(accepted)
        #expect(history.nearest(to: resume, in: timeline)?.cpu.isEmpty == true)
        #expect(history.nearest(to: resume, in: timeline)?.memory.isEmpty == false)
        #expect(history.nearest(to: resume.addingTimeInterval(-0.5), in: timeline) == nil)
        for i in 1...2 {
            let time = 12 + Double(i * 5)
            let values = counters.update(processes: processes(cpu: [3 + Double(i)]), clients: [], time: time)
            _ = history.record(snapshot(values, at: time), at: resume.addingTimeInterval(time - 12), includesCPU: true)
        }
        #expect(history.cpuTop(in: .init(centeredAt: resume, in: timeline)) == nil)
        #expect(history.cpuTop(in: .init(centeredAt: resume.addingTimeInterval(15), in: timeline)) != nil)
    }

    @Test func resourceRankingKeepsFiveAndSkipsMissingCounters() {
        var counters = ActivityAccumulator()
        var rows = counters.update(processes: processes(cpu: [0, 0, 0, 0, 0, 0, 0]), clients: [], time: 10)
        #expect(ApplicationResource.cpu.topRows(rows).isEmpty)
        #expect(ApplicationResource.gpu.topRows(rows).isEmpty)
        #expect(ApplicationResource.memory.topRows(rows).map(\.id) == ["app-7", "app-6", "app-5", "app-4", "app-3"])
        for index in rows.indices {
            rows[index].cpuPercent = 1
            rows[index].gpuPercent = Double(index)
            rows[index].neuralBytes = index == 2 ? 2048 : 0
        }
        #expect(ApplicationResource.cpu.topRows(rows).map(\.id) == ["app-1", "app-2", "app-3", "app-4", "app-5"])
        #expect(ApplicationResource.gpu.topRows(rows).first?.id == rows.last?.id)
        #expect(ApplicationResource.memory.value(rows[2]) == Double(rows[2].physicalBytes!))
        #expect(ApplicationResource.ane.value(rows[2]) == 2048)
        #expect(ApplicationResource.ane.topRows(rows).map(\.id) == [rows[2].id])
    }

    @Test func ranksApplicationsByEachMetricAndKeepsHistoricalSamples() throws {
        var counters = ActivityAccumulator()
        let baseline = processes(cpu: [0, 0, 0, 0, 0])
        _ = counters.update(processes: baseline, clients: [], time: 10)
        let earlier = counters.update(processes: processes(cpu: [2, 4, 1, 3, 7]), clients: [], time: 15)
        let later = counters.update(processes: processes(cpu: [8, 4, 2, 3, 14]), clients: [], time: 20)
        let laterDate = date.addingTimeInterval(5)
        let window = TrendTimeWindow(endingAt: laterDate)
        var history = ApplicationUsageHistory()
        let recordedEarlier = history.record(snapshot(earlier, at: 15), at: date, includesCPU: true)
        let recordedLater = history.record(snapshot(later, at: 20), at: laterDate, includesCPU: true)
        #expect(recordedEarlier)
        #expect(recordedLater)
        let first = try #require(history.nearest(to: date.addingTimeInterval(1), in: window))
        let second = try #require(history.nearest(to: laterDate, in: window))
        #expect(first.date == date)
        #expect(first.cpu.map(\.name) == ["App 2", "App 4", "App 1"])
        #expect(first.cpu.first?.cpuPercent == 80)
        #expect(first.memory.map(\.name) == ["App 4", "App 3", "App 2"])
        #expect(second.cpu.first?.name == "App 1")
        #expect(second.cpu.first?.cpuPercent == 120)
        #expect(history.nearest(to: date.addingTimeInterval(-8), in: window) == nil)
    }

    @Test func skipsExtraSamplesAndDropsOldFramesWithoutFillingGaps() throws {
        var counters = ActivityAccumulator()
        let rows = counters.update(processes: processes(cpu: [0, 0, 0, 0, 0]), clients: [], time: 10)
        var history = ApplicationUsageHistory()
        let started = history.record(snapshot(rows, at: 10), at: date, includesCPU: false)
        let extra = history.record(snapshot(rows, at: 12), at: date.addingTimeInterval(2), includesCPU: true)
        #expect(started)
        #expect(!extra)
        let end = date.addingTimeInterval(601)
        let resumed = history.record(snapshot(rows, at: 611), at: end, includesCPU: false)
        #expect(resumed)
        #expect(history.nearest(to: date, in: .init(endingAt: date)) == nil)
        let afterGap = try #require(history.nearest(to: end, in: .init(endingAt: end)))
        #expect(afterGap.cpu.isEmpty)
        #expect(afterGap.memory.count == 3)
    }

    @MainActor @Test func trackingSurvivesReorderingAndSeparatesRelaunches() throws {
        let store = AnalysisStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var counters = ActivityAccumulator()
        let rows = counters.update(processes: processes(cpu: [0, 0]), clients: [], time: 10)
        let selected = try #require(rows.first)
        store.track(selected)
        store.observeApps(snapshot(Array(rows.reversed()), at: 15))
        #expect(store.trail.map(\.id) == [selected.id, selected.id])
        #expect(!store.ended)

        var reused = selected
        reused.oldestBirth += 1
        store.observeApps(snapshot([reused], at: 20))
        #expect(store.ended)
        #expect(store.trail.count == 2)
        store.track(reused)
        #expect(!store.ended)
        #expect(store.trail.map(\.oldestBirth) == [reused.oldestBirth])

        var replacement = reused
        replacement.oldestPID += 10
        store.observeApps(snapshot([replacement], at: 25))
        #expect(store.ended)
        store.track(replacement)
        store.observeApps(snapshot([], at: 30))
        store.observeApps(snapshot([replacement], at: 35))
        #expect(store.ended)
        #expect(store.trail.count == 1)
    }

    @MainActor @Test func taskApplicationNameIsPrivateAndOptInPerRecording() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = AnalysisStore(file: path)
        var counters = ActivityAccumulator()
        var rows = counters.update(processes: processes(cpu: [0, 0]), clients: [], time: 10)
        let now = ProcessInfo.processInfo.systemUptime + 1
        func frame(_ seconds: Double, _ percent: Double) -> ActivitySnapshot {
            rows[0].cpuPercent = percent
            rows[1].cpuPercent = 20
            return snapshot(rows, at: now + seconds)
        }
        store.start("named", includeAppName: true)
        store.observeApps(frame(0, 500))
        #expect(store.active?.appPeak == nil)
        store.observeApps(frame(5, 150))
        store.interrupt(quit: false)
        store.observeApps(frame(10, 700))
        store.observeApps(frame(15, 80))
        store.finish()
        store.start("default")
        store.observeApps(frame(20, 200))
        store.observeApps(frame(25, 300))
        store.interrupt(quit: true)
        let records = AnalysisStore(file: path).archive.records
        try #require(records.count == 2)
        #expect(records[0].appPeak == nil)
        #expect(records[1].appPeak?.name == rows[0].name)
        #expect(records[1].appPeak?.percent == 150)
        #expect(!records[1].csv().contains(rows[0].name))
    }

    private func processes(cpu: [Double]) -> [ActivityProcess] {
        cpu.enumerated().map { offset, seconds in
            let index = offset + 1
            return ActivityProcess(pid: Int32(index), birth: 1, group: "app-\(index)", name: "App \(index)",
                                   appPath: index == 5 ? nil : "/Applications/App \(index).app",
                                   cpuSeconds: seconds, physicalBytes: UInt64(index) * 1_000_000)
        }
    }

    private func snapshot(_ rows: [ApplicationActivityRow], at uptime: TimeInterval) -> ActivitySnapshot {
        ActivitySnapshot(sampledAt: uptime, rows: rows, processCount: rows.count, readableCPUCount: rows.count,
                         readableMemoryCount: rows.count, approximateMemoryCount: 0, gpuClientCount: 0,
                         gpuSampled: false, neuralSupported: false)
    }
}
