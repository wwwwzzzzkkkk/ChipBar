import SwiftUI
import ChipBarCore

extension PowerHistoryEventKind {
    var title: String {
        switch self {
        case .connected: return ChipBarLocale.choose("Plugged in", "接电")
        case .disconnected: return ChipBarLocale.choose("Unplugged", "拔电")
        case .batteryAssisted: return ChipBarLocale.choose("Battery assist", "电池补能")
        case .connectedWithBatteryAssist:
            return ChipBarLocale.choose("Plugged in · Battery assist", "接电 · 电池补能")
        }
    }

    var symbol: String {
        switch self {
        case .connected: return "powerplug.fill"
        case .disconnected: return "powerplug"
        case .batteryAssisted, .connectedWithBatteryAssist: return "battery.50percent"
        }
    }

    var tint: Color {
        switch self {
        case .connected: return .mint
        case .disconnected: return .orange
        case .batteryAssisted, .connectedWithBatteryAssist: return .purple
        }
    }
}

struct PowerHistoryDetailView: View {
    @ObservedObject var monitor: Monitor
    @Binding var selection: PowerHistorySelection?
    let close: () -> Void
    @ObservedObject private var power = ChipBarPowerFlowModel.shared
    @ObservedObject private var activity = ApplicationActivityModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var comparing = false
    @State private var editing: PeriodSlot = .a
    @State private var periods: [PeriodSlot: PowerHistoryComparison.Period] = [:]

    private struct Replay {
        let chart: PowerChartSnapshot
        let samples: [Sample]
        let events: [PowerHistoryEvent]
        let history: ApplicationUsageHistory
    }
    @State private var frozen: Replay?
    @State private var growth = false
    private var history: ApplicationUsageHistory { frozen?.history ?? activity.history }
    private func freeze() {
        guard frozen == nil else { return }
        frozen = Replay(chart:monitor.powerChart.including(power.events), samples:monitor.history,
                        events:power.events,history:activity.history)
    }

    private enum PeriodSlot: String, CaseIterable {
        case a = "A", b = "B"
        var tint: Color { self == .a ? .cyan : .purple }
    }

    var body: some View {
        let chart = frozen?.chart ?? monitor.powerChart.including(power.events)
        let timeline = chart.timeline
        let events = (frozen?.events ?? power.events).filter { timeline.fraction(for: $0.date) != nil }
        let visibleSelection = selection.flatMap { timeline.fraction(for: $0.date) == nil ? nil : $0 }
        let effectiveSelection = visibleSelection ?? chart.points.last.map { .sample($0.date) }
        return VStack(alignment: .leading, spacing: 10) {
            header(selection: visibleSelection, timeline: timeline)
            HStack {
                Button("最近峰值") {
                    if let peak = chart.points.reversed().max(by: { $0.power < $1.power }) {
                        freeze()
                        comparing = false
                        selection = .sample(peak.date)
                    }
                }
                if !comparing {
                    Button(growth ? "当时最高" : "CPU 增长最多") { growth.toggle() }
                    if let date = effectiveSelection?.date {
                        Button("与此前比较") {
                            freeze()
                            periods = [.a:.init(centeredAt:date.addingTimeInterval(-45),in:timeline),
                                       .b:.init(centeredAt:date.addingTimeInterval(-15),in:timeline)]
                            comparing = true
                        }.disabled(date.timeIntervalSince(chart.points.first?.date ?? date) < 60)
                    }
                }
                Spacer()
                Button("回到实时") { frozen = nil; selection = nil; comparing = false; periods = [:]; growth = false }
            }.buttonStyle(.bordered).controlSize(.small)
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(ChipBarLocale.choose("Chip power", "芯片总功率")).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(ChipBarLocale.choose("Average \(watts(chart.average))", "均值 \(watts(chart.average))"))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                PowerTrendPlot(points: chart.points, maximum: chart.maximum, timeline: timeline,
                               accent: .primary, events: events, selection: comparing ? nil : effectiveSelection,
                               showsEventSymbols: true,
                               comparisonBands: comparing ? bands(in: timeline) : [],
                               onSelectDate: comparing ? { date in selectPeriod(at: date, in: timeline) } : nil,
                               onSelect: { if let point = $0 { freeze(); selection = point } })
                    .frame(height: 142)
                    .overlay {
                        if chart.points.isEmpty {
                            Text(ChipBarLocale.choose("Waiting for chip power samples", "等待功率采样"))
                                .font(.caption).foregroundStyle(.secondary)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .padding(12)
            .glassTile(radius: 26)

            if comparing {
                comparisonDetails(chart: chart).transition(.opacity)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    eventStrip(events)
                    inspector(selection: effectiveSelection, events: events)
                    if growth, let date = effectiveSelection?.date {
                        let changes = history.growth(ending:date)
                        VStack(alignment:.leading, spacing:6) {
                            Text("CPU 均值增长 · 截至 "+time(date)+" 的 30 秒与此前 30 秒").font(.caption.bold())
                            if changes.isEmpty { Text("可比样本不足或没有增长").foregroundStyle(.secondary) }
                            ForEach(changes) { item in
                                HStack {
                                    Text(item.name).lineLimit(1)
                                    Spacer()
                                    Text(String(format:"+%.1f 个百分点",item.percent)).monospacedDigit()
                                }
                            }
                        }.font(.caption).padding(12).glassTile(radius:20)
                    } else {
                        HistoricalApplicationUsageView(date:effectiveSelection?.date,timeline:timeline,history:history)
                    }
                }.transition(.opacity)
            }
        }
        .onAppear { if selection != nil { freeze() } }
        .onMoveCommand { direction in
            guard !comparing, let date = effectiveSelection?.date else { return }
            if direction == .left, let p = chart.points.last(where:{ $0.date < date }) {
                freeze(); selection = .sample(p.date)
            } else if direction == .right, let p = chart.points.first(where:{ $0.date > date }) {
                freeze(); selection = .sample(p.date)
            }
        }
    }

    private func header(selection: PowerHistorySelection?, timeline: TrendTimeWindow) -> some View {
        HStack(spacing: 9) {
            Button(action: close) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .glassTile(radius: 13, interactive: true)
            }
            .accessibilityLabel(ChipBarLocale.choose("Close power history", "关闭功率历史"))
            VStack(alignment: .leading, spacing: 1) {
                Text(ChipBarLocale.choose("Power history", "功率历史")).font(.headline)
                Text(frozen == nil ? ChipBarLocale.choose("Last 10 minutes", "最近 10 分钟") : "已冻结 · 回看")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                withAnimation(ChipBarMotion.optional(ChipBarMotion.selection, reduceMotion: reduceMotion)) {
                    freeze()
                    comparing.toggle()
                    if comparing, periods.isEmpty, let selection {
                        selectPeriod(at: selection.date, in: timeline)
                    }
                }
            } label: {
                Label(comparing ? ChipBarLocale.choose("Done", "完成") : ChipBarLocale.choose("Compare", "对比"),
                      systemImage: comparing ? "checkmark" : "rectangle.split.2x1")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .glassTile(radius: 14, interactive: true)
            }
            .buttonStyle(ChipBarPressStyle())
            .accessibilityLabel(comparing ? ChipBarLocale.choose("End period comparison", "结束时段对比")
                                : ChipBarLocale.choose("Compare two periods", "对比两个时段"))
        }
    }

    private func bands(in timeline: TrendTimeWindow) -> [PowerTrendPlot.ComparisonBand] {
        PeriodSlot.allCases.compactMap { slot in
            guard let period = periods[slot], period.isVisible(in: timeline) else { return nil }
            return .init(id: slot.rawValue, period: period, tint: slot.tint)
        }
    }

    private func selectPeriod(at date: Date, in timeline: TrendTimeWindow) {
        periods[editing] = .init(centeredAt: date, in: timeline)
        let other: PeriodSlot = editing == .a ? .b : .a
        if periods[other]?.isVisible(in: timeline) != true { editing = other }
    }

    private func comparisonDetails(chart: PowerChartSnapshot) -> some View {
        let a = periods[.a]
        let b = periods[.b]
        let aVisible = a?.isVisible(in: chart.timeline) == true
        let bVisible = b?.isVisible(in: chart.timeline) == true
        let results = PowerHistoryComparison(a: a, b: b, chart: chart, history: history)
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(ChipBarLocale.choose("Average chip power", "平均芯片功率"))
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(ChipBarLocale.choose("30 s per period", "每段 30 秒"))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                periodButton(.a, period: a, power: results.a?.power, timeline: chart.timeline)
                periodButton(.b, period: b, power: results.b?.power, timeline: chart.timeline)
                metric("B − A", signedWatts(results.difference))
                    .padding(.leading, 4)
                    .frame(maxWidth: 75)
            }
            Text(comparisonHint(a: a, b: b, aVisible: aVisible, bVisible: bVisible,
                                overlaps: results.overlaps, hasDifference: results.difference != nil))
                .font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            Text(ChipBarLocale.choose("CPU top 3 changes", "CPU 占用前三变化"))
                .font(.caption.weight(.semibold))
            if let changes = results.rankingChanges {
                if changes.entered.isEmpty, changes.left.isEmpty {
                    comparisonFootnote(ChipBarLocale.choose("Same apps in both periods", "两个时段的前三应用相同"))
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        rankingChanges(ChipBarLocale.choose("Entered top 3", "进入前三"), names: changes.entered,
                                       icon: "arrow.up.right", tint: .mint)
                        rankingChanges(ChipBarLocale.choose("Left top 3", "离开前三"), names: changes.left,
                                       icon: "arrow.down.right", tint: .orange)
                    }
                }
            } else {
                comparisonFootnote(aVisible && bVisible && !results.overlaps
                    ? ChipBarLocale.choose("Not enough app samples for both periods", "两个时段的应用采样不足")
                    : ChipBarLocale.choose("Choose two separate periods to compare rankings", "选择两个独立时段后显示排名变化"))
            }
        }
        .padding(12)
        .glassTile(radius: 26)
    }

    private func periodButton(_ slot: PeriodSlot, period: PowerHistoryComparison.Period?, power: Double?,
                              timeline: TrendTimeWindow) -> some View {
        let range = period.map { "\(time($0.start))–\(time($0.end))" } ?? ChipBarLocale.choose("Select", "待选择")
        return Button { editing = slot } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(slot.rawValue).font(.caption.weight(.bold)).foregroundStyle(slot.tint)
                Text(range).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Text(watts(power)).font(.system(size: 17, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(7)
            .background(editing == slot ? slot.tint.opacity(0.12) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(ChipBarPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(editing == slot ? .isSelected : [])
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: shiftPeriod(slot, by: 30, in: timeline)
            case .decrement: shiftPeriod(slot, by: -30, in: timeline)
            @unknown default: break
            }
        }
        .onMoveCommand { direction in
            if direction == .left { shiftPeriod(slot, by: -30, in: timeline) }
            if direction == .right { shiftPeriod(slot, by: 30, in: timeline) }
        }
    }

    private func shiftPeriod(_ slot: PeriodSlot, by seconds: TimeInterval, in timeline: TrendTimeWindow) {
        let half = PowerHistoryComparison.periodLength / 2
        let anchor = periods[slot]?.start.addingTimeInterval(half) ?? timeline.midpoint
        periods[slot] = .init(centeredAt: anchor.addingTimeInterval(seconds), in: timeline)
        editing = slot
    }

    private func comparisonHint(a: PowerHistoryComparison.Period?, b: PowerHistoryComparison.Period?,
                                aVisible: Bool, bVisible: Bool, overlaps: Bool, hasDifference: Bool) -> String {
        if (a != nil && !aVisible) || (b != nil && !bVisible) {
            return ChipBarLocale.choose("A period moved out of the visible history. Select it again.", "有时段已滚出 10 分钟历史，请重新选取")
        }
        if overlaps { return ChipBarLocale.choose("The periods overlap. Choose another location.", "两个时段有重叠，请移开其中一段") }
        if a == nil || b == nil {
            return ChipBarLocale.choose("Click the chart to place period \(editing.rawValue)", "在图上点击以选取时段 \(editing.rawValue)")
        }
        if !hasDifference {
            return ChipBarLocale.choose("Not enough power samples for both periods", "两个时段的功率采样不足")
        }
        return ChipBarLocale.choose("Select A or B to move that period", "点选 A 或 B，可在图上移动对应时段")
    }

    private func comparisonFootnote(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func rankingChanges(_ title: String, names: [String], icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon).foregroundStyle(tint)
            if names.isEmpty { Text("—").foregroundStyle(.secondary) }
            ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                Text(name).lineLimit(1).truncationMode(.middle).help(name)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func signedWatts(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return abs(value) < 0.05 ? "0.0 W" : String(format: "%+.1f W", value)
    }

    private func eventStrip(_ events: [PowerHistoryEvent]) -> some View {
        ViewThatFits(in: .horizontal) {
            eventButtons(events)
            ScrollView(.horizontal) { eventButtons(events) }
                .scrollIndicators(.hidden)
        }
        .frame(height: 30, alignment: .leading)
    }

    @ViewBuilder private func eventButtons(_ events: [PowerHistoryEvent]) -> some View {
        if events.isEmpty {
            Label(ChipBarLocale.choose("No power source changes in this window", "这 10 分钟没有电源切换"),
                  systemImage: "powerplug")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 5)
        } else {
            HStack(spacing: 6) {
                ForEach(events.reversed()) { event in
                    let selected = selection == .event(event.date)
                    Button {
                        freeze()
                        selection = .event(event.date)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: event.kind.symbol).foregroundStyle(event.kind.tint)
                            Text(event.kind.title)
                            Text(time(event.date)).foregroundStyle(.secondary)
                        }
                        .font(.caption.monospacedDigit())
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(selected ? event.kind.tint.opacity(0.19) : Color.primary.opacity(0.07),
                                    in: Capsule())
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.fixedSize(horizontal: true, vertical: false)
        }
    }

    private func inspector(selection: PowerHistorySelection?, events: [PowerHistoryEvent]) -> some View {
        let event = events.first { selection == .event($0.date) }
        let sample = event?.chipSample ?? (frozen?.samples ?? monitor.history).first { selection == .sample($0.date) }
        let title = event?.kind.title ?? ChipBarLocale.choose("Chip sample", "芯片采样")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: event?.kind.symbol ?? "waveform.path")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(event?.kind.tint ?? .primary)
                Spacer()
                if let percent = event?.reading.batteryPercent {
                    Text(String(format: "%.0f%%", percent))
                        .foregroundStyle(.secondary)
                }
                Text(selection.map { time($0.date) } ?? "—")
                    .foregroundStyle(.secondary)
            }.font(.caption.monospacedDigit())
            HStack(spacing: 6) {
                metric(ChipBarLocale.choose("Chip", "芯片"), watts(sample?.total))
                if let event {
                    let estimated = event.reading.systemWatts != nil && event.reading.diagnostics.systemSource != "PSTR"
                    metric(estimated ? ChipBarLocale.choose("Internal (est.)", "内部功率（估算）")
                           : ChipBarLocale.choose("Internal", "内部功率"), watts(event.reading.systemWatts))
                    metric(ChipBarLocale.choose("Adapter", "适配器"), watts(event.reading.adapterWatts))
                    metric(batteryLabel(event.reading.batteryWatts), watts(event.reading.batteryWatts.map(abs)))
                } else {
                    metric("CPU", watts(sample?.cpu))
                    metric("GPU", watts(sample?.gpu))
                    metric("ANE", watts(sample?.ane))
                }
            }
            if event == nil, let sample {
                let cpu = sample.cpuUtilization.map { String(format:"CPU %.0f%%",$0) } ?? "CPU —"
                let temp = sample.cpuTemperature.map { String(format:"%.1f°C",$0) } ?? "—"
                let mem = sample.memory.map { String(format:"内存 %.1f GiB",$0.usedGiB) } ?? "内存 —"
                Text([cpu,temp,mem].joined(separator:"   ·   ")).font(.caption2).foregroundStyle(.secondary)
            }
            if let event, let sample, time(sample.date) != time(event.date) {
                Text(ChipBarLocale.choose("Chip sampled at \(time(sample.date))",
                                           "芯片采样于 \(time(sample.date))"))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(minHeight: 96, alignment: .topLeading)
        .glassTile(radius: 26)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
            .locale(Locale(identifier: "en_GB")))
    }

    private func watts(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f W", value)
    }

    private func batteryLabel(_ value: Double?) -> String {
        if let value, value > 0 { return ChipBarLocale.choose("Battery in", "充入电池") }
        if let value, value < 0 { return ChipBarLocale.choose("Battery out", "电池输出") }
        return ChipBarLocale.choose("Battery net", "电池净功率")
    }
}
