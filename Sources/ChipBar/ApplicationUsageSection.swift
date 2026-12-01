import SwiftUI
import ChipBarCore

enum ApplicationResource: String, CaseIterable, Identifiable {
    case cpu = "CPU", gpu = "GPU", memory = "内存", ane = "ANE"
    var id: String { rawValue }
}

struct ApplicationUsageSection: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var state: DashboardState
    var showsDisclosure = true
    @StateObject private var activity = ApplicationActivityModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appAction: AppAction?

    private enum AppAction {
        case options(ExitMenu)
        case confirmation(ExitMenu, force: Bool)
        case result(String)
    }

    private struct ExitMenu {
        let rowID: String
        let appPath: String
        let target: ApplicationExitTarget
        let snapshot: ActivitySnapshot
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            rankingCard
            if let appAction {
                actionCard(appAction)
                    .transition(reduceMotion ? .opacity : .offset(y: -4).combined(with: .opacity))
            }
        }
        .onChange(of: state.applicationMetric) { _ in dismissActions() }
        .onChange(of: monitor.paused || monitor.sleeping) { suspended in
            if suspended { dismissActions() }
        }
        .task(id: "\(monitor.paused)-\(monitor.sleeping)-\(monitor.interval)-\(state.applicationMetric == .gpu)") {
            guard !monitor.paused, !monitor.sleeping else { return }
            await activity.watch(interval: monitor.interval,
                                 includeGPU: state.applicationMetric == .gpu)
        }
    }

    private var activeMenu: ExitMenu? {
        switch appAction {
        case .options(let menu), .confirmation(let menu, _): return menu
        default: return nil
        }
    }

    private var rankingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsDisclosure {
                if #available(macOS 14.0, *) {
                    disclosureButton.focusEffectDisabled()
                } else {
                    disclosureButton
                }
            }
            ApplicationMetricSelector(selection: $state.applicationMetric)
            ZStack(alignment: .topLeading) {
                ranking(for: state.applicationMetric)
                    .id(state.applicationMetric)
                    .transition(reduceMotion ? .opacity :
                        .asymmetric(insertion: .opacity.combined(with: .offset(y: -8)),
                                    removal: .opacity))
            }
            .frame(height: 84 + (showsDisclosure ? 56 * state.applicationsExpansion : 0), alignment: .topLeading)
            .clipped()
            .animation(ChipBarMotion.optional(SidePanelNavigationMotion.animation(opening: true),
                                              reduceMotion: reduceMotion), value: state.applicationMetric)
            .help(explanation)
            .accessibilityHint(explanation)
            if !monitor.paused, !monitor.sleeping, let snapshot = activeMenu?.snapshot ?? activity.snapshot,
               state.applicationMetric != .gpu || snapshot.gpuSampled {
                let date = Date().addingTimeInterval(snapshot.sampledAt - ProcessInfo.processInfo.systemUptime)
                let caption = activeMenu == nil ? ChipBarLocale.choose("Updated", "更新于")
                    : ChipBarLocale.choose("Selected sample", "选中时的读数")
                Text(caption + " " + date.formatted(.dateTime.hour().minute().second()))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(10)
        .glassTile(radius: 20)
    }

    private var disclosureButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : ChipBarMotion.disclosure) {
                state.toggleApplications()
            }
        } label: {
            HStack {
                Text("应用占用").font(.subheadline.weight(.medium))
                Spacer()
                Text(state.showApplications ? "收起" : "更多").font(.caption)
                Image(systemName: "chevron.down").font(.caption2)
                    .rotationEffect(.degrees(180 * state.applicationsExpansion))
            }.contentShape(Rectangle())
        }.buttonStyle(ChipBarPressStyle())
            .accessibilityLabel(state.showApplications ? "收起为前三名应用" : "查看前五名应用及指标说明")
    }

    @ViewBuilder private func ranking(for metric: ApplicationResource) -> some View {
        if monitor.paused || monitor.sleeping {
            message("应用占用采样已暂停", symbol: "pause.circle")
        } else if let snapshot = activeMenu?.snapshot ?? activity.snapshot, metric != .gpu || snapshot.gpuSampled {
            let rows = rankedRows(snapshot, metric: metric)
            if !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        HStack(spacing: 7) {
                            Text("\(index + 1)").monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 15)
                                .accessibilityHidden(true)
                            applicationIcon(row, snapshot: snapshot)
                            Text(row.name).lineLimit(1).truncationMode(.middle)
                                .help("\(row.name) · 合并 \(row.processCount) 个进程；只统计可读取的计数器")
                            Spacer(minLength: 5)
                            Text(formatted(row, metric: metric))
                                .monospacedDigit()
                                .fontWeight(.semibold)
                                .fixedSize()
                                .foregroundStyle(.primary)
                        }
                        .font(.caption)
                        .padding(.horizontal, 4)
                        .frame(height: 28)
                        .background {
                            if activeMenu?.rowID == row.id {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.13))
                            }
                        }
                        .opacity(index < 3 ? 1 : state.applicationsExpansion)
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(!state.showApplications && index >= 3)
                    }
                }
            } else {
                message(emptyMessage(snapshot, metric: metric), symbol: "chart.bar.xaxis")
            }
        } else {
            message("正在读取应用占用…", symbol: "clock")
        }
    }

    @ViewBuilder private func applicationIcon(_ row: ApplicationActivityRow, snapshot: ActivitySnapshot) -> some View {
        if let path = row.appPath {
            let icon = Image(nsImage: ApplicationIconCache.icon(for: path))
                .resizable().interpolation(.high)
                .frame(width: 17, height: 17)
            if let target = ApplicationExitTarget.running(at: path, named: row.name) {
                let selected = activeMenu?.rowID == row.id
                Button {
                    if selected {
                        dismissActions()
                    } else {
                        withAnimation(actionAnimation(opening: true)) {
                            appAction = .options(ExitMenu(rowID: row.id, appPath: path, target: target, snapshot: snapshot))
                        }
                    }
                } label: {
                    icon.frame(width: 24, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ChipBarPressStyle())
                .accessibilityLabel(ChipBarLocale.choose("Actions for \(row.name)", "\(row.name) 的操作"))
                .help(ChipBarLocale.choose("Show quit options", "显示退出选项"))
                .accessibilityAddTraits(selected ? .isSelected : [])
            } else {
                icon.frame(width: 24).accessibilityHidden(true)
            }
        } else {
            Image(systemName: "app").foregroundStyle(.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
        }
    }

    private func actionAnimation(opening: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : SidePanelNavigationMotion.animation(opening: opening)
    }

    private func dismissActions() {
        withAnimation(actionAnimation(opening: false)) { appAction = nil }
    }

    @ViewBuilder private func actionCard(_ action: AppAction) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let menu = activeMenu {
                HStack(spacing: 7) {
                    Image(nsImage: ApplicationIconCache.icon(for: menu.appPath))
                        .resizable().interpolation(.high)
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    Text(menu.target.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(menu.target.name)
                    Spacer(minLength: 4)
                    if case .options = action {
                        Button(action: dismissActions) {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .frame(width: 24, height: 24)
                                .background(.quaternary, in: Circle())
                        }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel(ChipBarLocale.choose("Close app actions", "关闭应用操作"))
                    }
                }
            }
            switch action {
            case .options(let menu):
                HStack(spacing: 8) {
                    actionRow(ChipBarLocale.choose("Quit…", "退出…"), icon: "xmark.circle",
                              menu: menu, force: false)
                    actionRow(ChipBarLocale.choose("Force Quit…", "强制退出…"), icon: "exclamationmark.circle",
                              menu: menu, force: true)
                }
            case .confirmation(let menu, let force):
                exitConfirmation(menu, force: force)
            case .result(let message):
                Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
                Button(ChipBarLocale.choose("Done", "完成"), action: dismissActions)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassTile(radius: 16)
    }

    private func actionRow(_ title: String, icon: String, menu: ExitMenu, force: Bool) -> some View {
        Button(role: force ? .destructive : nil) {
            withAnimation(actionAnimation(opening: true)) {
                appAction = .confirmation(menu, force: force)
            }
        } label: {
            Label(title, systemImage: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(force ? Color.red : Color.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(ChipBarPressStyle())
    }

    private func exitConfirmation(_ menu: ExitMenu, force: Bool) -> some View {
        let action = force ? ChipBarLocale.choose("Force Quit", "强制退出")
            : ChipBarLocale.choose("Quit", "退出")
        return VStack(alignment: .leading, spacing: 8) {
            Text(force ? ChipBarLocale.choose("Unsaved work in this app may be lost.",
                                                     "此应用中未保存的内容可能丢失。")
                 : ChipBarLocale.choose("The app can ask you to save before quitting.",
                                        "应用可以在退出前提示你保存。"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button(ChipBarLocale.choose("Cancel", "取消"), role: .cancel, action: dismissActions)
                    .keyboardShortcut(.cancelAction)
                Button(action, role: force ? .destructive : nil) {
                    appAction = .result(menu.target.requestExit(force: force))
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private func rankedRows(_ snapshot: ActivitySnapshot, metric: ApplicationResource) -> [ApplicationActivityRow] {
        Array(snapshot.rows.filter {
            (value($0, metric: metric) ?? -1) > (metric == .ane || metric == .memory ? 0 : -1)
        }
            .sorted {
                let lhs = value($0, metric: metric) ?? 0, rhs = value($1, metric: metric) ?? 0
                return lhs == rhs ? $0.id < $1.id : lhs > rhs
            }.prefix(showsDisclosure ? 5 : 3))
    }

    private func value(_ row: ApplicationActivityRow, metric: ApplicationResource) -> Double? {
        switch metric {
        case .cpu: return row.cpuPercent
        case .gpu: return row.gpuPercent
        case .memory: return ApplicationMemoryDisplay.validatedBytes(row.physicalBytes).map(Double.init)
        case .ane: return row.neuralBytes.map(Double.init)
        }
    }

    private func formatted(_ row: ApplicationActivityRow, metric: ApplicationResource) -> String {
        guard let number = value(row, metric: metric) else { return "—" }
        switch metric {
        case .cpu, .gpu: return String(format: "%.1f%%", number)
        case .memory:
            return ApplicationMemoryDisplay.text(bytes: row.physicalBytes,
                                                  approximate: row.memoryIsRSSApproximation)
        case .ane:
            if number >= 1_000_000_000 { return String(format: "%.2f GB", number / 1_000_000_000) }
            if number >= 1_000_000 { return String(format: "%.1f MB", number / 1_000_000) }
            return String(format: "%.1f KB", number / 1_000)
        }
    }

    private func emptyMessage(_ snapshot: ActivitySnapshot, metric: ApplicationResource) -> String {
        switch metric {
        case .cpu: return snapshot.readableCPUCount > 0 ? "正在建立 CPU 采样基线…" : "当前无法读取进程 CPU 计数器"
        case .gpu: return snapshot.gpuClientCount > 0 ? "正在建立 GPU 采样基线…" : "当前驱动未提供应用 GPU 时间"
        case .memory: return snapshot.readableMemoryCount > 0 ? "当前未观察到非零应用内存读数" : "当前无法读取应用内存"
        case .ane: return snapshot.neuralSupported ? "当前未观察到已记账的 ANE 内存" : "当前环境未提供应用 ANE 内存"
        }
    }

    private var explanation: String {
        switch state.applicationMetric {
        case .cpu: return "100% 表示占满一个逻辑核心，多核应用可超过100%。同一应用内的辅助进程合并统计。"
        case .gpu: return "驱动 GPU 时间 / 采样间隔，可超过100%；不等同于整机 GPU 利用率的分摊。共享服务单独显示。"
        case .memory: return "优先统计进程物理足迹（Physical Footprint）；系统无法提供时使用 RSS 驻留内存近似值（≈），并合并可读取的应用辅助进程。RSS 与活动监视器的内存不完全一致。"
        case .ane: return "此处为 ANE 记账内存，不是计算利用率。系统未提供逐应用 ANE 计算百分比；没有记账不代表未使用 ANE。"
        }
    }

    private func message(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .multilineTextAlignment(.center)
    }
}
