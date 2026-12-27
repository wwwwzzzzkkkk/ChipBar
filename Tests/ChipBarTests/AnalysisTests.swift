import Foundation
import Testing
import ChipBarCore
@testable import ChipBar

struct AnalysisTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func sample(_ time:Double,_ watts:Double) throws -> Sample {
        try Sample.decode(Data("{\"all_power\":\(watts)}".utf8),receivedAt:start.addingTimeInterval(time))
    }
    @Test func alertsRequireContinuousEvidenceAndRespectCooldown() {
        var timer = AlertTimer()
        func event(_ time: Double, _ active: Bool = true) -> AlertTimer.Event? {
            timer.update(active: active, at: start.addingTimeInterval(time), threshold: 30, cooldown: 120)
        }
        #expect(event(0) == nil)
        #expect(event(29, false) == nil)
        #expect(event(30) == nil)
        #expect(event(59) == nil)
        #expect(event(60) == .warning)
        #expect(event(61) == nil)
        #expect(event(62, false) == .recovery)
        #expect(event(63, false) == nil)
        #expect(event(64) == nil)
        #expect(event(179) == nil)
        #expect(event(180) == .warning)
        #expect(event(360) == nil)
    }

    @Test func minuteExportKeepsGapsAndSampleCounts() {
        var first = PowerMinute(date: start)
        first.add(10)
        first.add(30)
        var last = PowerMinute(date: start.addingTimeInterval(180))
        last.add(0)
        let csv = PowerMinute.csv([first, PowerMinute(date: start.addingTimeInterval(60)), last])
        let lines = csv.components(separatedBy: "\r\n")
        #expect(lines.count == 3)
        #expect(lines.dropFirst().first?.hasSuffix("Z,20.0,30.0,2") == true)
        #expect(lines.last?.hasSuffix("Z,0.0,0.0,1") == true)
    }

    @MainActor @Test func clearingMinutesPreservesTaskDetailsAndActiveRecording() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let old = UserDefaults.standard.object(forKey: "analysisDays")
        defer { UserDefaults.standard.set(old, forKey: "analysisDays") }
        let store = AnalysisStore(file: path)
        store.retention = 1
        let monitor = Monitor(start: false)
        store.detailed = true
        store.start("saved")
        let now = Date()
        for offset in [0.0, 61.0] {
            let point = try Sample.decode(Data(#"{"all_power":10}"#.utf8), receivedAt: now.addingTimeInterval(offset))
            store.observe(point, monitor: monitor)
        }
        store.finish()
        store.start("active")
        #expect(store.archive.minutes.count == 1)
        store.clearMinutes()
        #expect(store.active?.name == "active")
        #expect(store.retention == 1)
        store.interrupt(quit: true)
        #expect(store.archive.minutes.isEmpty)
        let restored = AnalysisStore(file: path)
        #expect(restored.archive.records.last?.minutes.count == 2)
        #expect(restored.archive.minutes.isEmpty)
    }

    @Test func energyUsesObservedTime() throws {
        var record = WorkRecord(name:"fixture",start:start)
        var previous: Sample?
        for i in 0...36 {
            let point = try sample(Double(i)*10,10)
            record.append(point,after:previous,gap:25,details:true)
            previous = point
        }
        #expect(record.energy == 1)
        #expect(record.coverage == 1)
        #expect(record.minutes.count == 7)
        record.append(try sample(720,125),after:previous,gap:25,details:true)
        #expect(record.energy == 1)
        #expect(record.coverage == 0.5)
        #expect(record.peak == 125)
        #expect(record.average == 10)
    }
    @Test func trapezoidAndPause() throws {
        var record = WorkRecord(name:"fixture",start:start)
        let a = try sample(0,10)
        record.append(a,after:nil,gap:5,details:false)
        #expect(record.energy == nil)
        record.append(try sample(2,20),after:a,gap:5,details:false)
        record.append(try sample(4,25),after:nil,gap:5,details:false)
        #expect(record.joules == 30)
        #expect(record.minutes.isEmpty)
        #expect(record.coverage == 0.5)
    }
    @Test func csvPreservesCoverageAndSeparatesMinuteMeansFromIntegratedPower() throws {
        var record = WorkRecord(name: "private task", start: start)
        var previous: Sample?
        for (time, watts) in [(0.0, 10.0), (1, 30), (4, 30), (10, 20)] {
            let point = try sample(time, watts)
            record.append(point, after: previous, gap: 5, details: true)
            previous = point
        }
        record.marks = [start.addingTimeInterval(1.125)]
        let csv = record.csv()
        let rows = csv.components(separatedBy: "\r\n").map { $0.components(separatedBy: ",") }
        try #require(rows.count == 4 && rows.allSatisfy { $0.count == 16 })
        #expect(rows[1][3] == "4.0")
        #expect(Double(rows[1][4]) == 110.0 / 3600)
        #expect(rows[1][5] == "27.5")
        #expect(rows[1][9] == "6.0")
        #expect(rows[1][10] == "0.4")
        #expect(rows[2][13] == "22.5")
        #expect(rows[3][12].hasSuffix(".125Z"))
        #expect(!csv.contains(record.name))
        let restored = try JSONDecoder().decode(WorkRecord.self, from: JSONEncoder().encode(record))
        #expect(restored.csv() == csv)
    }

    @Test func missingEnergyIsNotExportedAsZero() {
        let record = WorkRecord(name: "empty", start: start, end: start.addingTimeInterval(5))
        let fields = record.csv().components(separatedBy: "\r\n")[1].components(separatedBy: ",")
        #expect(fields[4].isEmpty)
        #expect(fields[5].isEmpty)
        #expect(fields[9] == "5.0")
    }

    @Test func deduplicateWithinBatch() throws {
        func item(_ batch:String,_ attempt:Int,_ state:String) -> BatchEntry {
            BatchEntry(batch:batch,job:"case01",attempt:attempt,state:state,node:nil,seconds:nil)
        }
        let result = try BatchEntry.latest([item("A",2,"running"),item("B",1,"unknown"),item("A",1,"failed")])
        #expect(result.map(\.state) == ["running","unknown"])
        #expect(throws: CocoaError.self) { try BatchEntry.latest([item("A",1,"offline")]) }
    }
    @Test func batchConflictsDoNotDependOnManifestOrder() throws {
        func row(_ state: String, _ node: String = "Mini", _ seconds: Double = 8) -> BatchEntry {
            BatchEntry(batch: "B", job: "A", attempt: 2, state: state, node: node, seconds: seconds)
        }
        let success = row("success")
        for conflict in [row("failed"), row("success", "Book"), row("unknown")] {
            for input in [[success, conflict, success], [conflict, success], [success, conflict]] {
                let rows = try BatchEntry.latest(input)
                #expect(rows.count == 1)
                #expect(rows.first?.state == "unknown")
                #expect(rows.first?.seconds == nil)
            }
        }
        let complete = try BatchEntry.latest([success, success, row("running", "Mini", 3), row("planned")])
        #expect(complete.first?.state == "success")
        #expect(complete.first?.seconds == 8)
        let disputed = try BatchEntry.latest([success, row("success", "Mini", 9)])
        #expect(disputed.first?.seconds == nil)
        let retry = BatchEntry(batch: "B", job: "A", attempt: 3, state: "running", node: "Book", seconds: nil)
        let latest = try BatchEntry.latest([success, row("failed"), retry, success])
        #expect(latest.first?.state == "running")
        #expect(latest.first?.node == "Book")
    }

    @Test func remainingTimeRequiresComparableCompletedJobs() throws {
        func job(_ id: String, _ time: Double, node: String = "Mini", workload: String? = "A",
                 state: String = "success") -> BatchEntry {
            BatchEntry(batch: "B", job: id, attempt: 1, state: state, node: node, seconds: time, workload: workload)
        }
        let running = job("run", 30, state: "running")
        var jobs = (1...5).map { job(String($0), Double($0 * 10 + 30)) }
        jobs += [jobs[0], job("short", 25), job("other", 100, node: "Book"),
                 job("different", 200, workload: "C"), job("failed", 500, state: "failed"), running]
        let timing = BatchTiming(latest: try BatchEntry.latest(jobs))
        let result = try #require(timing.remaining(for: running))
        #expect(result.count == 5)
        #expect(result.range == 10...50)
        #expect(timing.remaining(for: job("run", 40, state: "running")) == nil)
        #expect(timing.remaining(for: job("run", 30, workload: nil, state: "running")) == nil)
        #expect(timing.remaining(for: job("run", 30, state: "unknown")) == nil)
    }

    @Test func twoNodesAndRetries() throws {
        let manifest = """
        [{"batch":"Norway","node":"Mini","job":"A","attempt":1,"state":"failed"},
         {"batch":"Norway","node":"Book","job":"A","attempt":2,"state":"success","seconds":68},
         {"batch":"Norway","node":"Mini","job":"B","attempt":1,"state":"unknown"}]
        """
        let rows = try BatchEntry.latest(JSONDecoder().decode([BatchEntry].self,from:Data(manifest.utf8)))
        #expect(rows.count == 2)
        #expect(rows.map(\.node) == ["Book","Mini"])
        #expect(rows.map(\.state) == ["success","unknown"])
    }

    @MainActor @Test func linkComparisonNeedsStableIdentity() {
        let store = AnalysisStore(file:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        func observe(_ speed: Double, _ key: String?, _ mode: Set<String> = ["USB3"],
                     port: String = "A", connected: Bool = true) {
            let link = USBCDeviceLink(id: 1, name: "Test", portID: port, linkGbps: speed, deviceIdentity: key)
            let socket = USBCPortMeasurement(id: port, label: port, number: 1, isConnected: connected,
                protocolName: "USB-C", maximumGbps: nil, currentGbps: speed, voltage: nil,
                current: nil, watts: nil, activeTransports: mode)
            store.observeUSB(USBCPowerSnapshot(ports: [socket], devices: connected ? [link] : []))
        }
        observe(10, nil)
        observe(5, nil)
        observe(10, "first")
        observe(5, "second")
        observe(5, "first", ["USB2"])
        observe(10, "first", [])
        observe(5, "first", port: "B")
        observe(10, "first")
        #expect(store.usbLog.isEmpty)
        observe(10, "first", connected: false)
        observe(5, "first")
        #expect(store.usbLog.count == 3)
        #expect(store.usbLog.first?.text.contains("→") == true)
        #expect(store.usbLog.allSatisfy { $0.port == "A" && !$0.text.contains("first") })
    }

    @MainActor @Test func archiveRoundTrip() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:path) }
        let store = AnalysisStore(file:path)
        store.start("fixture")
        store.mark()
        store.finish()
        store.interrupt(quit:true)
        let saved = AnalysisStore(file:path)
        #expect(saved.archive.records.first?.name == "fixture")
        #expect(saved.archive.records.first?.marks.count == 1)
        saved.clear()
        saved.interrupt(quit:true)
        #expect(AnalysisStore(file:path).archive.records.isEmpty)
    }
}
