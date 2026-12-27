import AppKit
import SwiftUI
import ChipBarCore
import UserNotifications

struct PowerMinute: Codable {
    let date: Date
    var sum = 0.0
    var count = 0
    var peak = 0.0
    var mean: Double { sum / Double(max(count, 1)) }
    static func csv(_ points: [Self]) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var rows = ["start_utc,chip_mean_W,chip_peak_W,samples"]
        for point in points where point.count > 0 {
            rows.append([formatter.string(from: point.date), String(point.mean),
                         String(point.peak), String(point.count)].joined(separator: ","))
        }
        return rows.joined(separator: "\r\n")
    }

    mutating func add(_ watts: Double) {
        count += 1
        sum += watts
        peak = max(peak, watts)
    }
}

struct WorkRecord: Codable, Identifiable {
    var id = UUID()
    var name: String
    var start = Date()
    var end = Date()
    var seconds = 0.0
    var joules = 0.0
    var peak: Double?
    var temperature: Double?
    var memory: Double?
    struct AppPeak: Codable {
        let name: String
        let percent: Double
    }
    var appPeak: AppPeak?
    var marks: [Date] = []
    var minutes: [PowerMinute] = []
    var duration: Double { max(0, end.timeIntervalSince(start)) }
    var uncoveredSeconds: Double { max(0, duration - seconds) }
    var coverage: Double { duration > 0 ? min(1, seconds / duration) : 0 }
    var energy: Double? { seconds > 0 ? joules / 3600 : nil }
    var average: Double? { seconds > 0 ? joules / seconds : nil }

    mutating func append(_ sample: Sample, after previous: Sample?, gap: Double, details: Bool) {
        guard sample.date >= start else { return }
        end = sample.date
        if let t = sample.cpuTemperature { temperature = max(temperature ?? t, t) }
        if let m = sample.memory?.usedGiB { memory = max(memory ?? m, m) }
        guard let w = sample.total else { return }
        peak = max(peak ?? w, w)
        if details {
            if minutes.last.map({ end.timeIntervalSince($0.date) >= 60 }) ?? true {
                minutes.append(PowerMinute(date: end))
            }
            minutes[minutes.count - 1].add(w)
        }
        guard let previous, previous.date >= start, let p = previous.total else { return }
        let dt = end.timeIntervalSince(previous.date)
        guard dt > 0, dt <= gap else { return }
        seconds += dt
        joules += dt * (p + w) / 2
    }
}

extension WorkRecord {
    func csv() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func number(_ value: Double?) -> String { value.map { String($0) } ?? "" }
        let summary = [formatter.string(from: start), formatter.string(from: end),
                       number(duration), number(seconds), number(energy), number(average),
                       number(peak), number(temperature), number(memory), number(uncoveredSeconds),
                       number(coverage), "summary", "", "", "", ""]
        var rows = [
            "start,end,elapsed_s,valid_s,chip_Wh,mean_W,peak_W,peak_C,peak_GiB,uncovered_s,coverage_ratio,row_type,time,minute_mean_W,minute_peak_W,samples",
            summary.joined(separator: ",")
        ]
        // Minute means are sample averages. Only the summary uses time integration.
        let emptySummary = Array(repeating: "", count: 11)
        for point in minutes {
            let detail = ["minute", formatter.string(from: point.date), number(point.mean),
                          number(point.peak), String(point.count)]
            rows.append((emptySummary + detail).joined(separator: ","))
        }
        for mark in marks {
            let detail = ["marker", formatter.string(from: mark), "", "", ""]
            rows.append((emptySummary + detail).joined(separator: ","))
        }
        return rows.joined(separator: "\r\n")
    }
}

struct BatchEntry: Codable {
    let batch: String
    let job: String
    let attempt: Int
    let state: String
    let node: String?
    let seconds: Double?
    var workload: String? = nil

    static func latest(_ entries: [Self]) throws -> [Self] {
        struct Key: Hashable {
            let batch: String
            let job: String
        }
        var groups: [Key: [Self]] = [:]
        for entry in entries {
            guard !entry.batch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !entry.job.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  entry.attempt >= 0,
                  ["planned","running","success","failed","unknown"].contains(entry.state),
                  (entry.seconds ?? 0).isFinite, (entry.seconds ?? 0) >= 0
            else { throw CocoaError(.fileReadCorruptFile) }
            let key = Key(batch: entry.batch, job: entry.job)
            if let attempt = groups[key]?.first?.attempt {
                if attempt > entry.attempt { continue }
                if attempt < entry.attempt { groups[key] = [] }
            }
            groups[key, default: []].append(entry)
        }
        return groups.values.map { rows in
            let first = rows[0]
            if rows.count == 1 { return first }
            let states = Set(rows.map(\.state))
            let nodes = Set(rows.compactMap(\.node))
            let workloads = Set(rows.compactMap(\.workload))
            // A manifest has no event timestamps. Never break ties by file order.
            let state: String
            if nodes.count > 1 || states.contains("unknown") || states.isSuperset(of: ["success", "failed"]) {
                state = "unknown"
            } else {
                state = ["success", "failed", "running"].first(where: states.contains) ?? "planned"
            }
            let times = Set(rows.filter { $0.state == state }.compactMap(\.seconds))
            return Self(batch: first.batch, job: first.job, attempt: first.attempt, state: state,
                        node: nodes.count == 1 ? nodes.first : nil,
                        seconds: nodes.count <= 1 && (state != "unknown" || states.count == 1) && times.count == 1 ? times.first : nil,
                        workload: workloads.count == 1 ? workloads.first : nil)
        }.sorted { ($0.batch, $0.job) < ($1.batch, $1.job) }
    }
}

/// Input is the latest attempt per job. Durations are relative to the manifest snapshot.
struct BatchTiming {
    private struct Group: Hashable {
        let batch: String
        let node: String
        let workload: String

        init?(_ job: BatchEntry) {
            guard let node = job.node, let workload = job.workload,
                  !node.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !workload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self.batch = job.batch
            self.node = node
            self.workload = workload
        }
    }

    private var samples: [Group: [Double]] = [:]

    init(latest jobs: [BatchEntry]) {
        for job in jobs where job.state == "success" {
            guard let key = Group(job), let seconds = job.seconds, seconds > 0 else { continue }
            samples[key, default: []].append(seconds)
        }
        samples = samples.mapValues { $0.sorted() }
    }

    func remaining(for job: BatchEntry) -> (range: ClosedRange<Double>, count: Int)? {
        guard job.state == "running", let elapsed = job.seconds, let key = Group(job),
              let times = samples[key] else { return nil }
        // A shorter run could no longer match the observed elapsed time.
        var low = 0, high = times.count
        while low < high {
            let middle = (low + high) / 2
            if times[middle] <= elapsed { low = middle + 1 } else { high = middle }
        }
        guard times.count - low >= 5 else { return nil }
        return ((times[low] - elapsed)...(times[times.count - 1] - elapsed), times.count - low)
    }
}

struct AnalysisArchive: Codable {
    var records: [WorkRecord] = []
    var minutes: [PowerMinute] = []
}

struct AlertTimer {
    enum Event { case warning, recovery }
    private var since: Date?
    private var lastSent: Date?
    private var warned = false

    // A changed reading must be confirmed before timing an alert or announcing a recovery.
    mutating func awaitingConfirmation() { since = nil }

    mutating func update(active: Bool, at now: Date, threshold: Double, cooldown: Double) -> Event? {
        guard active else {
            since = nil
            defer { warned = false }
            return warned ? .recovery : nil
        }
        let start = since ?? now
        since = start
        guard !warned, now.timeIntervalSince(start) >= threshold,
              now.timeIntervalSince(lastSent ?? .distantPast) >= cooldown else { return nil }
        warned = true
        lastSent = now
        return .warning
    }
}

@MainActor final class AnalysisStore: ObservableObject {
    static let shared = AnalysisStore()
    @Published var page = 0
    @Published private(set) var archive = AnalysisArchive()
    @Published private(set) var active: WorkRecord?
    @Published var error = ""
    @Published var retention = UserDefaults.standard.integer(forKey: "analysisDays") {
        didSet {
            UserDefaults.standard.set(retention, forKey: "analysisDays")
            if retention == 0 { currentMinute = nil }
            prune(Date())
            save()
        }
    }
    @Published var detailed = false
    @Published var alerts = false
    @Published var alertText = ""
    @Published var threshold = 120.0
    @Published var cooldownMinutes = 5
    @Published var recoveryAlerts = true
    @Published var finishAlerts = true
    @Published var memoryAlerts = true
    @Published var offlineAlerts = true
    @Published var progressAlerts = true
    @Published var usbSpeedAlerts = false {
        didSet { if !usbSpeedAlerts { usbAlertTimers.removeAll() } }
    }
    @Published private(set) var usbComparisons: [USBLinkComparison] = []
    private var usbDiagnostics = USBLinkDiagnostics()
    private var usbAlertTimers: [UUID: AlertTimer] = [:]
    @Published var tracking: ApplicationActivityRow?
    @Published var trail: [ApplicationActivityRow] = []
    @Published var ended = false
    struct USBEvent: Identifiable {
        let id = UUID()
        let port: String
        let label: String
        let text: String
    }
    @Published private(set) var usbLog: [USBEvent] = []
    private var previous: Sample?
    private var deviceSpeeds: [String: (port: String, mode: Set<String>, speed: Double)] = [:]
    private var lastPorts: [String: Bool] = [:]
    private var timers: [String: AlertTimer] = [:]
    private var online: [String: String] = [:]
    private var progress: [String: Double] = [:]
    private var window: NSWindow?
    private let analysisDelegate = AnalysisWindowDelegate()
    private let writer = DispatchQueue(label:"ChipBar.analysis", qos:.utility)
    private let file: URL
    private var currentMinute: PowerMinute?
    var archiveSize: String {
        let bytes = (try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file)
    }
    private var readable = true

    init(file:URL? = nil) {
        self.file = file ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("ChipBar/analysis-v1.json")
        let file = self.file
        if FileManager.default.fileExists(atPath:file.path) {
            do {
                archive = try JSONDecoder().decode(AnalysisArchive.self, from: Data(contentsOf:file))
                prune(Date())
            } catch {
                readable = false
                self.error = "记录文件无法读取，已停止写入以保护原文件。"
            }
        }
    }

    func show(_ monitor: Monitor, page: Int = 0) {
        self.page = page
        if window == nil {
            let win = NSWindow(contentRect: NSRect(x:0,y:0,width:920,height:640),
                               styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
            win.title = "ChipBar · 性能分析"
            win.isReleasedWhenClosed = false
            analysisDelegate.monitor = monitor
            win.delegate = analysisDelegate
            win.contentView = NSHostingView(rootView: AnalysisView(monitor:monitor, store:self))
            win.contentMinSize = NSSize(width:680,height:475)
            win.center()
            window = win
        }
        if window?.contentView == nil {
            window?.contentView = NSHostingView(rootView: AnalysisView(monitor:monitor, store:self))
        }
        NSApp.activate(ignoringOtherApps:true)
        window?.makeKeyAndOrderFront(nil)
        monitor.analysisWindowVisible = window?.occlusionState.contains(.visible) == true
    }

    private var appRecordingStart: TimeInterval?
    private var needsAppBaseline = true

    func start(_ name: String, includeAppName: Bool = false) {
        guard active == nil, readable else { return }
        previous = nil
        appRecordingStart = includeAppName ? ProcessInfo.processInfo.systemUptime : nil
        needsAppBaseline = true
        active = WorkRecord(name:name.isEmpty ? Date().formatted() : String(name.prefix(80)))
    }
    func mark() { active?.marks.append(Date()) }
    func finish(at date: Date = Date()) {
        guard var record = active else { return }
        record.end = max(record.end,date)
        archive.records.insert(record, at:0)
        active = nil
        appRecordingStart = nil
        previous = nil
        save()
        if finishAlerts { notify("记录结束 · " + record.name) }
    }
    func interrupt(quit: Bool) {
        interruptUSBComparison()
        needsAppBaseline = true
        previous = nil
        timers.removeAll()
        progress.removeAll()
        if quit {
            commitMinute()
            finish()
            if !archive.minutes.isEmpty { save() }
            writer.sync {}
        }
    }
    func observe(_ sample: Sample, monitor:Monitor) {
        if active != nil {
            active?.append(sample,after:previous,gap:Double(monitor.interval)*0.0025,details:detailed)
            previous = sample
        }
        if retention > 0, let w = sample.total {
            let now = sample.date
            if currentMinute.map({ now.timeIntervalSince($0.date) >= 60 || now < $0.date }) ?? true {
                commitMinute()
                prune(now)
                if !archive.minutes.isEmpty { save() }
                currentMinute = PowerMinute(date:now)
            }
            currentMinute?.add(w)
        }
        if alerts {
            if progressAlerts { ClusterMonitorService.shared.refreshAnalysisTasks() }
            checkAlerts(monitor, now: sample.date)
        }
    }
    private func commitMinute() {
        if let currentMinute, retention > 0 { archive.minutes.append(currentMinute) }
        currentMinute = nil
    }
    func clearMinutes() {
        guard readable else { return }
        currentMinute = nil
        archive.minutes.removeAll()
        save()
    }

    func clear() {
        guard readable else { return }
        currentMinute = nil
        archive = AnalysisArchive()
        save()
    }
    func remove(_ id: UUID) {
        archive.records.removeAll { $0.id == id }
        save()
    }
    private func prune(_ now: Date) {
        let limit = Double(retention)*86400
        archive.minutes.removeAll { retention == 0 || now.timeIntervalSince($0.date) >= limit || $0.date > now }
    }
    private func save() {
        guard readable else { return }
        let copy = archive, url = file
        writer.async {
            do {
                try FileManager.default.createDirectory(at:url.deletingLastPathComponent(), withIntermediateDirectories:true)
                try JSONEncoder().encode(copy).write(to:url,options:.atomic)
            } catch {
                Task { @MainActor in self.error = "保存失败 · " + error.localizedDescription }
            }
        }
    }

    func track(_ row:ApplicationActivityRow) {
        tracking = row
        trail = [row]
        ended = false
    }
    func observeApps(_ snapshot: ActivitySnapshot) {
        if let start = appRecordingStart, snapshot.sampledAt >= start {
            // The first counter delta can include time before recording or a pause.
            if !needsAppBaseline {
                var best = active?.appPeak
                for row in snapshot.rows where row.appPath != nil {
                    guard let cpu = row.cpuPercent, cpu.isFinite, cpu > (best?.percent ?? 0) else { continue }
                    best = WorkRecord.AppPeak(name: String(row.name.prefix(100)), percent: cpu)
                }
                if let best, best.percent > (active?.appPeak?.percent ?? 0) { active?.appPeak = best }
            }
            needsAppBaseline = false
        }
        guard let tracking, !ended else { return }
        guard let row = snapshot.rows.first(where: { $0.id == tracking.id }),
              row.oldestPID == tracking.oldestPID, row.oldestBirth == tracking.oldestBirth else {
            ended = true
            return
        }
        trail.append(row)
        if trail.count > 120 { trail.removeFirst() }
    }

    func interruptUSBComparison() {
        usbDiagnostics.interrupt()
        usbAlertTimers.removeAll()
        if !usbComparisons.isEmpty { usbComparisons = [] }
    }

    func resetUSBComparison() {
        interruptUSBComparison()
        usbDiagnostics = USBLinkDiagnostics()
        deviceSpeeds.removeAll()
    }

    func observeUSB(_ usb:USBCPowerSnapshot, at now: Date = Date()) {
        let timestamp = now.formatted(date: .omitted, time: .standard)
        func log(_ port: USBCPortMeasurement, _ message: String) {
            let text = timestamp + "  " + port.label + " · " + message
            usbLog.insert(USBEvent(port: port.id, label: port.label, text: text), at: 0)
            if usbLog.count > 50 { usbLog.removeLast() }
        }
        for port in usb.ports {
            if let old = lastPorts[port.id], old != port.isConnected {
                log(port, port.isConnected ? "已连接" : "已断开")
            }
            lastPorts[port.id] = port.isConnected
        }
        let devices = Dictionary(grouping: usb.devices, by: \.deviceIdentity)
        for (identity, group) in devices {
            guard let identity else { continue }
            guard group.count == 1, let device = group.first,
                  let port = usb.ports.first(where: { $0.id == device.portID && $0.isConnected }),
                  !port.activeTransports.isEmpty,
                  let speed = device.linkGbps, speed.isFinite, speed > 0 else {
                deviceSpeeds[identity] = nil
                continue
            }
            if let old = deviceSpeeds[identity], old.port == port.id,
               old.mode == port.activeTransports, old.speed != speed {
                log(port, device.name + " · 设备连接 " + USBCFormat.speed(old.speed) + " → " + USBCFormat.speed(speed))
            }
            deviceSpeeds[identity] = (port.id, port.activeTransports, speed)
        }
        // Keep the event log's last-seen cache bounded independently of the diagnostic baselines.
        if deviceSpeeds.count > 128 {
            deviceSpeeds = deviceSpeeds.filter { devices[$0.key] != nil }
        }
        let rows = usbDiagnostics.update(usb, at: now)
        if rows != usbComparisons { usbComparisons = rows }
        guard alerts && usbSpeedAlerts else { return }
        let observed = Set(rows.map(\.id))
        usbAlertTimers = usbAlertTimers.filter { usbDiagnostics.continuousIDs.contains($0.key) }
        for id in usbAlertTimers.keys where !observed.contains(id) {
            usbAlertTimers[id]?.awaitingConfirmation()
        }
        for row in rows {
            let event = usbAlertTimers[row.id, default: AlertTimer()].update(
                active: row.slower, at: now, threshold: threshold, cooldown: Double(cooldownMinutes * 60))
            if event == .warning {
                notify(row.portLabel + " · " + row.name + " 连接降速 · " + row.rates)
            }
            if event == .recovery && recoveryAlerts {
                notify(row.portLabel + " · " + row.name + " 连接速率已恢复")
            }
        }
    }

    func enableAlerts(_ enabled:Bool) {
        usbAlertTimers.removeAll()
        alerts = enabled
        alertText = ""
        progress.removeAll()
        online.removeAll()
        timers.removeAll()
        if enabled, Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]) { granted,_ in
                if !granted { Task { @MainActor in self.alertText = "通知未授权，仅在应用内显示" } }
            }
        }
    }
    private func notify(_ text:String) {
        guard alerts else { return }
        alertText = text
        guard self === AnalysisStore.shared, Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "ChipBar"
        content.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil),withCompletionHandler:nil)
    }
    private func checkAlerts(_ monitor: Monitor, now:Date) {
        var observed = Set<String>()
        func check(_ key: String, _ label: String, active: Bool) {
            observed.insert(key)
            let event = timers[key, default: AlertTimer()].update(
                active: active, at: now, threshold: threshold, cooldown: Double(cooldownMinutes * 60))
            if event == .warning { notify(label) }
            if event == .recovery && recoveryAlerts { notify("提醒解除 · " + label) }
        }
        if memoryAlerts, monitor.memoryPressure != .unknown {
            check("memory", "持续内存压力", active: monitor.memoryPressure != .normal)
        }
        let service = ClusterMonitorService.shared
        let peers = service.onlinePeers
        if offlineAlerts && service.enabled {
            let paired = service.pairedIDs
            online = online.filter { paired.contains($0.key) }
            for peer in peers { online[peer.id] = peer.name }
            let connected = Set(peers.map(\.id))
            for (id, name) in online {
                check("peer/" + id, name + " · 配对设备离线", active: !connected.contains(id))
            }
        } else { online.removeAll() }
        var current: [String: Double] = [:]
        if progressAlerts {
            for node in [service.localNode] + peers {
                for task in node.tasks {
                    guard let value = task.progress else { continue }
                    let key = "task/" + node.id + "/" + task.id
                    current[key] = value
                    let label = node.name + " · " + task.title + " 进度未更新"
                    if let old = progress[key], value < old {
                        timers[key] = nil
                    } else if let old = progress[key], value > old {
                        check(key, label, active: false)
                    }
                    if value < 1 { check(key, label, active: true) }
                }
            }
        }
        progress = current
        // Missing telemetry, removed pairings and disabled checks are not recoveries.
        timers = timers.filter { observed.contains($0.key) }
    }
}

@MainActor private final class AnalysisWindowDelegate: NSObject, NSWindowDelegate {
    weak var monitor: Monitor?
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        monitor?.analysisWindowVisible = window.occlusionState.contains(.visible)
    }

    func windowWillClose(_ notification: Notification) {
        monitor?.analysisWindowVisible = false
        monitor?.analysisUSBPage = false
        // Release the Charts hierarchy and its subscriptions when hidden.
        (notification.object as? NSWindow)?.contentView = nil
    }
}
