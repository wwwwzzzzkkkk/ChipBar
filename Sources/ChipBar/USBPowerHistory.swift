import SwiftUI

/// One uninterrupted observation of a physical output, never an estimate for a downstream device.
struct USBPowerSession {
    struct Point {
        let time: TimeInterval
        let watts: Double?
    }

    static let maxGap = Double(PowerSamplingCadence.seconds) * 1.5
    private(set) var points: [Point] = []
    private(set) var started: TimeInterval
    private(set) var validSeconds: TimeInterval = 0
    private(set) var joules: Double = 0
    private(set) var peak: Double?

    init(at time: TimeInterval) { started = time }

    var end: TimeInterval { points.last?.time ?? started }
    var elapsed: TimeInterval { end - started }
    var wattHours: Double? { validSeconds > 0 ? joules / 3600 : nil }
    var average: Double? { validSeconds > 0 ? joules / validSeconds : nil }

    mutating func append(_ reading: Double?, at time: TimeInterval) {
        let watts = reading.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        if let previous = points.last {
            let dt = time - previous.time
            guard dt > 0 else { return }
            if dt > Self.maxGap {
                // The port might have been reconnected during an unobserved gap.
                self = Self(at: time)
            } else if let a = previous.watts, let b = watts {
                joules += (a + b) * 0.5 * dt
                validSeconds += dt
            }
        }
        if let watts { peak = max(peak ?? watts, watts) }
        points.append(Point(time: time, watts: watts))
        // Only the graph rolls off. The energy and time cover the whole session.
        if points.count > 2400 || time - points[0].time > 3600 {
            let first = points.firstIndex { time - $0.time <= 3600 } ?? points.count
            points.removeFirst(max(first, points.count - 2400))
        }
    }
}

struct USBPowerHistory {
    private(set) var sessions: [String: USBPowerSession] = [:]

    mutating func record(_ snapshot: USBCPowerSnapshot, at time: TimeInterval) {
        let mapped = Set(snapshot.devices.compactMap(\.portID))
        var active = Set<String>()
        for port in snapshot.ports where port.isConnected || port.isSourcing || mapped.contains(port.id) {
            active.insert(port.id)
            sessions[port.id, default: USBPowerSession(at: time)].append(port.watts, at: time)
        }
        for id in sessions.keys where !active.contains(id) { sessions[id] = nil }
    }
}

struct USBPowerDisclosure: View {
    let session: USBPowerSession
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded { USBPowerTrend(session: session) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chart.xyaxis.line").foregroundStyle(.teal)
                Text(ChipBarLocale.choose("Observed", "已观测连接"))
                Text(Self.duration(session.elapsed))
                Spacer(minLength: 2)
                Text(Self.energy(session.wattHours)).fontWeight(.semibold)
            }.font(.caption).monospacedDigit()
        }
        .disclosureGroupStyle(PowerDisclosureStyle())
        .help(ChipBarLocale.choose("Since this port was first observed. Hidden or paused intervals end the session.",
                                   "从首次观测到连接开始计时。主面板和 USB 页均隐藏、暂停采样或断连时结束本次观测。"))
    }

    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }

    static func energy(_ value: Double?) -> String {
        guard let value else { return "— Wh" }
        if value > 0 && value < 0.001 { return "<0.001 Wh" }
        return String(format: "%.3f Wh", value)
    }
}

struct USBPowerTrend: View {
    let session: USBPowerSession
    @State private var window = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker(ChipBarLocale.choose("Power history", "功率曲线"), selection: $window) {
                Text(ChipBarLocale.choose("1 min", "1 分钟")).tag(60)
                Text(ChipBarLocale.choose("10 min", "10 分钟")).tag(600)
                Text(ChipBarLocale.choose("1 hour", "1 小时")).tag(3600)
            }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
            let from = session.end - Double(window)
            let points = session.points.suffix(from: session.points.firstIndex { $0.time >= from } ?? session.points.endIndex)
            if let peak = points.compactMap(\.watts).max() {
                graph(points, from: from, scale: max(0.01, peak))
            } else {
                Text(ChipBarLocale.choose("No power readings in this range", "此时段无可用功率读数"))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text(ChipBarLocale.choose("Session mean", "本次均值"))
                Text(USBCFormat.power(session.average)).fontWeight(.medium)
                Spacer()
                Text(ChipBarLocale.choose("Peak", "本次峰值"))
                Text(USBCFormat.power(session.peak)).fontWeight(.medium)
            }
            Text(ChipBarLocale.choose("Valid time ", "有效采样 ") + USBPowerDisclosure.duration(session.validSeconds)
                 + ChipBarLocale.choose(" · Gaps excluded", " · 缺测不计电量"))
                .foregroundStyle(.secondary)
        }.font(.caption).monospacedDigit()
    }

    private func graph(_ points: ArraySlice<USBPowerSession.Point>, from: TimeInterval, scale: Double) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text(USBCFormat.power(scale))
                Spacer()
                Text(ChipBarLocale.choose("Latest", "最近采样"))
            }
            Canvas { context, size in
                let width = size.width - 6, height = size.height - 6
                var grid = Path()
                for ratio: CGFloat in [0, 0.5, 1] {
                    grid.move(to: CGPoint(x: 3, y: 3 + ratio * height))
                    grid.addLine(to: CGPoint(x: width + 3, y: 3 + ratio * height))
                }
                context.stroke(grid, with: .color(.secondary.opacity(0.2)), lineWidth: 1)
                var line = Path()
                var previous: CGPoint?
                for point in points {
                    guard let watts = point.watts else { previous = nil; continue }
                    let p = CGPoint(x: 3 + width * CGFloat((point.time - from) / Double(window)),
                                    y: 3 + height * CGFloat(1 - watts / scale))
                    if previous == nil {
                        line.move(to: p)
                        context.fill(Path(ellipseIn: CGRect(x: p.x - 1.8, y: p.y - 1.8, width: 3.6, height: 3.6)),
                                     with: .color(.teal))
                    } else { line.addLine(to: p) }
                    previous = p
                }
                context.stroke(line, with: .color(.teal), lineWidth: 1.8)
            }.frame(height: 64)
            HStack {
                Text("0 W")
                Spacer()
                Text(USBCFormat.power(session.points.last?.watts))
            }
        }.foregroundStyle(.secondary)
    }
}
