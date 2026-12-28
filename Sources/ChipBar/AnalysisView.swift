import Charts
import ChipBarCore
import SwiftUI
import UniformTypeIdentifiers

struct AnalysisView: View {
  @ObservedObject var monitor: Monitor
  @ObservedObject var store: AnalysisStore
  @ObservedObject private var flow = ChipBarPowerFlowModel.shared
  @State private var name = ""
  @State private var includeAppName = false
  @State private var selected: UUID?
  @State var reference: UUID? = nil
  @State private var clearing = false
  @State private var clearingMinutes = false
  @State private var resettingUSB = false
  @State private var scene = "日常"
  @State private var savedScenes: Set<String> = []
  @State private var batch: [BatchEntry] = []
  @State private var usbPort: String?
  @State private var batchURL: URL?
  @State private var imported: Date?
  @State private var align = false
  private let tabs = ["任务记录", "应用追踪", "长期趋势", "计算批次", "USB 连接", "偏好设置"]

  private let icons = [
    "timer", "app.dashed", "chart.xyaxis.line", "square.stack.3d.up", "cable.connector",
    "slider.horizontal.3",
  ]
  private let metrics = ["耗时", "芯片能量", "平均功率", "功率峰值", "CPU 峰温", "内存峰值"]
  private let units = ["s", "Wh", "W", "W", "°C", "GiB"]

  var body: some View {
    GeometryReader { geometry in
      HStack(spacing: 0) {
        sidebar(compact: geometry.size.width < 780)
        Divider()
        VStack(spacing: 0) {
          header.padding(16)
          Divider()
          ScrollView {
            VStack(alignment: .leading, spacing: 14) {
              if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
              if !store.alertText.isEmpty { Text(store.alertText).foregroundStyle(.secondary) }
              switch store.page {
              case 0: records
              case 1: tracking
              case 2: history
              case 3: batchView
              case 4: usb
              default: settings
              }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
          }.id(store.page)
        }.background(Color(nsColor: .windowBackgroundColor))
      }
    }.frame(minWidth: 680, minHeight: 475)
  }

  private func sidebar(compact: Bool) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Image(systemName: "waveform.path.ecg").font(.title2).foregroundStyle(Color.accentColor)
        if !compact { Text("性能分析").font(.headline) }
      }.padding(.horizontal, 10).frame(height: 44)
      ForEach(tabs.indices, id: \.self) { index in
        if index == 5 {
          Spacer()
          Divider()
        }
        Button {
          store.page = index
        } label: {
          HStack(spacing: 8) {
            Image(systemName: icons[index]).frame(width: 20)
            if !compact {
              Text(tabs[index])
              Spacer()
            }
          }.padding(.horizontal, 10).frame(height: 34)
            .foregroundStyle(store.page == index ? Color.white : .primary)
            .background(
              store.page == index ? Color.accentColor : .clear,
              in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(tabs[index]).accessibilityLabel(tabs[index])
          .accessibilityAddTraits(store.page == index ? .isSelected : [])
      }
    }.padding(10).frame(width: compact ? 60 : 146).background(.regularMaterial)
  }

  private var header: some View {
    HStack(spacing: 10) {
      Text(tabs.indices.contains(store.page) ? tabs[store.page] : "性能分析").font(.title2.bold())
        .fixedSize()
      Spacer()
      if let record = store.active {
        Circle().fill(.red).frame(width: 8, height: 8)
        Text(record.name).lineLimit(1)
        Text(record.start, style: .timer).monospacedDigit().fixedSize()
        Button("标记") { store.mark() }
        Button("结束记录") {
          store.finish()
          selected = nil
          store.page = 0
        }
        .tint(.red).buttonStyle(.borderedProminent)
      } else {
        let ready = monitor.connected && !monitor.paused && !monitor.sleeping
        Circle().fill(ready ? Color.green : .orange).frame(width: 7, height: 7)
        Text(ready ? "实时采样" : monitor.paused || monitor.sleeping ? "采样暂停" : "等待连接")
          .foregroundStyle(.secondary)
      }
    }
  }

  private func placeholder(_ icon: String, _ title: String, _ detail: String) -> some View {
    VStack(spacing: 9) {
      Image(systemName: icon).font(.system(size: 28)).foregroundStyle(Color.accentColor)
      Text(title).font(.headline)
      Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }.frame(maxWidth: .infinity, minHeight: 155).analysisCard()
  }

  private func tiles(_ labels: [String], _ values: [String], columns: Int) -> some View {
    LazyVGrid(
      columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: columns),
      spacing: 14
    ) {
      ForEach(labels.indices, id: \.self) { i in
        VStack(alignment: .leading, spacing: 4) {
          Text(labels[i]).font(.callout).foregroundStyle(.secondary)
          Text(values[i]).font(.system(size: 19, weight: .semibold, design: .rounded))
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
        }
      }
    }
  }

  private func val(_ n: Double?, _ unit: String) -> String {
    n.map { String(format: unit == "Wh" ? "%.3f" : "%.2f", $0) + " " + unit } ?? "—"
  }

  private var records: some View {
    Group {
      if store.active == nil {
        VStack(alignment: .leading, spacing: 10) {
          Label("新建任务", systemImage: "plus.circle").font(.headline)
          HStack {
            TextField("任务名称，例如 OpenFAST · 8 并行", text: $name).textFieldStyle(.roundedBorder)
            Button("开始记录") {
              store.start(name, includeAppName: includeAppName)
              includeAppName = false
              name = ""
            }
            .buttonStyle(.borderedProminent).disabled(
              !monitor.connected || monitor.paused || monitor.sleeping)
          }
          HStack {
            Toggle("保留分钟明细", isOn: $store.detailed)
            Toggle("仅本次保存 CPU 峰值最高的应用名", isOn: $includeAppName)
          }
          if includeAppName {
            Text("仅在本地记录中保存一个应用名及其 CPU 占用峰值，CSV 不包含应用名。")
              .font(.caption).foregroundStyle(.secondary)
          }
        }.analysisCard()
        if !monitor.connected { Text("等待实时数据，请确认 macmon 已连接并恢复采样。") }
      } else if let active = store.active {
        summary(active)
      }
      let saved = store.archive.records
      if let current = saved.first(where: { $0.id == selected }) ?? saved.first {
        Label("历史记录 · \(saved.count)", systemImage: "clock.arrow.circlepath").font(.headline)
        HStack {
          recordPicker("查看", selection: $selected, first: "最新记录")
          recordPicker("对比", selection: $reference, first: "不对比", excluding: current.id).disabled(
            saved.count < 2)
          Button("导出 CSV") { export("ChipBar.csv") { current.csv() } }
          Button {
            clearing = true
          } label: {
            Label("删除", systemImage: "trash").labelStyle(.iconOnly)
          }.help("删除所选记录")
            .alert("删除所选记录？", isPresented: $clearing) {
              Button("取消", role: .cancel) {}
              Button("删除", role: .destructive) {
                store.remove(current.id)
                selected = nil
                reference = nil
              }
            }
        }
        .onChange(of: current.id) { id in if reference == id { reference = nil } }
        let other = saved.first { $0.id == reference && $0.id != current.id }
        if let other {
          comparison(current, other)
        } else {
          summary(current)
        }
        if !current.minutes.isEmpty {
          VStack(alignment: .leading, spacing: 10) {
            Text("分钟平均功率").font(.headline)
            let canAlign = !current.marks.isEmpty && other?.marks.isEmpty == false
            if canAlign { Toggle("对齐首个标记", isOn: $align) }
            let series = [current, other].compactMap { $0 }
            Chart {
              ForEach(series) { record in
                let zero = canAlign && align ? record.marks.first ?? record.start : record.start
                ForEach(record.minutes, id: \.date) { point in
                  PointMark(
                    x: .value("分钟", point.date.timeIntervalSince(zero) / 60),
                    y: .value("W", point.mean)
                  )
                  .foregroundStyle(by: .value("任务", record.id == current.id ? "所选记录" : "对比记录"))
                }
              }
            }
            .chartXScale(domain: minuteDomain(series, aligned: canAlign && align))
            .chartXAxisLabel("相对时间 · min").chartYAxisLabel("芯片功率 · W").frame(height: 165)
            if let other, other.minutes.isEmpty { Text("对比记录未保留分钟明细").foregroundStyle(.secondary) }
          }.analysisCard()
        }
      } else if store.active == nil {
        placeholder("chart.bar.xaxis", "还没有任务记录", "开始记录后运行一次仿真或导出，结束后可查看能耗并对比任务。")
      }
      Text("仅计算有效采样区间的芯片能量。睡眠、暂停和缺测会降低覆盖率。任务记录保存在本机，直到手动删除。")
        .font(.caption).foregroundStyle(.secondary)
    }
  }

  private func minuteDomain(_ records: [WorkRecord], aligned: Bool) -> ClosedRange<Double> {
    var low = 0.0
    var high = 0.0
    for item in records {
      let zero = aligned ? item.marks.first ?? item.start : item.start
      if let first = item.minutes.first { low = min(low, first.date.timeIntervalSince(zero) / 60) }
      if let last = item.minutes.last { high = max(high, last.date.timeIntervalSince(zero) / 60) }
    }
    return low...max(high, low + 1)
  }

  private func recordPicker(
    _ label: String, selection: Binding<UUID?>, first: String, excluding: UUID? = nil
  ) -> some View {
    Picker(label, selection: selection) {
      Text(first).tag(nil as UUID?)
      ForEach(store.archive.records.filter { $0.id != excluding }) { item in
        Text(item.name + " · " + item.start.formatted()).tag(Optional(item.id))
      }
    }.lineLimit(1).frame(maxWidth: .infinity)
  }

  private func summary(_ item: WorkRecord) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(item.name).font(.headline).lineLimit(2)
      Text(
        item.start.formatted() + " – " + item.end.formatted() + "   ·   覆盖率 "
          + String(format: "%.1f%%", item.coverage * 100)
      ).foregroundStyle(.secondary)
      Text(String(format: "有效采样 %.1f 秒 · 未覆盖 %.1f 秒", item.seconds, item.uncoveredSeconds))
        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
      Divider()
      tiles(
        metrics, readings(item).enumerated().map { val($0.element, units[$0.offset]) }, columns: 3)
      if let peak = item.appPeak {
        Text("单个应用 CPU 峰值 · " + peak.name + String(format: "  %.1f%%（100%% 为一个逻辑核心）", peak.percent))
          .font(.caption).lineLimit(2)
      }
      if !item.marks.isEmpty {
        Text(
          "标记  "
            + item.marks.map { $0.formatted(date: .omitted, time: .standard) }.joined(
              separator: " · ")
        ).font(.caption)
      }
    }.analysisCard()
  }

  private func readings(_ item: WorkRecord) -> [Double?] {
    [item.duration, item.energy, item.average, item.peak, item.temperature, item.memory]
  }

  private func difference(_ value: Double, _ unit: String) -> String {
    if value == 0 { return val(0, unit) }
    let magnitude = abs(value)
    let step = unit == "Wh" ? 0.001 : 0.01
    if magnitude < step { return (value < 0 ? "↓ <" : "↑ <") + val(step, unit) }
    return (value < 0 ? "−" : "+") + val(magnitude, unit)
  }

  private func comparison(_ current: WorkRecord, _ base: WorkRecord) -> some View {
    let a = readings(current)
    let b = readings(base)
    return VStack(alignment: .leading, spacing: 9) {
      HStack {
        Text("任务对比").font(.headline)
        Spacer()
        Button("交换记录") {
          selected = base.id
          reference = current.id
        }
        Button("退出对比") { reference = nil }
      }
      Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 8) {
        GridRow {
          Text("指标").gridColumnAlignment(.leading)
          Text("所选 · " + current.name).foregroundStyle(.blue).help(current.name)
          Text("对比 · " + base.name).foregroundStyle(.orange).help(base.name)
          Text("所选 − 对比")
        }.fontWeight(.semibold).lineLimit(1)
        Divider().gridCellUnsizedAxes(.horizontal)
        ForEach(metrics.indices, id: \.self) { i in
          GridRow {
            Text(metrics[i]).foregroundStyle(.secondary)
            Text(val(a[i], units[i])).frame(maxWidth: .infinity, alignment: .trailing)
            Text(val(b[i], units[i])).frame(maxWidth: .infinity, alignment: .trailing)
            if let x = a[i], let y = b[i] {
              Text(difference(x - y, units[i])).fontWeight(.medium)
            } else {
              Text("—")
            }
          }
        }
        Divider().gridCellUnsizedAxes(.horizontal)
        GridRow {
          Text("覆盖率")
          Text(String(format: "%.1f%%", current.coverage * 100))
          Text(String(format: "%.1f%%", base.coverage * 100))
          Text("—")
        }
      }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
      Text("请确认两次任务的工作量和采样覆盖率相近。").font(.caption).foregroundStyle(.secondary)
    }.analysisCard()
  }

  private func export(_ filename: String, content: () -> String) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.commaSeparatedText]
    panel.nameFieldStringValue = filename
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try content().write(to: url, atomically: true, encoding: .utf8)
    } catch {
      store.error = error.localizedDescription
    }
  }

  @ViewBuilder private var tracking: some View {
    if let row = store.trail.last {
      if monitor.paused || monitor.sleeping { Text("采样已暂停 · 显示最后一次读数") }
      HStack {
        Text(row.name).font(.title2)
        Text(store.ended ? "已停止 · 原进程结束或身份变化" : "\(row.processCount) 个进程")
        Spacer()
        Button("取消追踪") {
          store.tracking = nil
          store.trail = []
        }
      }
      tiles(
        ["CPU", "内存", "GPU 时间", "ANE 记账"],
        [
          val(row.cpuPercent, "%"),
          ApplicationMemoryDisplay.text(
            bytes: row.physicalBytes, approximate: row.memoryIsRSSApproximation),
          val(row.gpuPercent, "%"), val(row.neuralBytes.map { Double($0) / 1e6 }, "MB"),
        ], columns: 4
      ).analysisCard()
      ForEach([false, true], id: \.self) { memory in
        VStack(alignment: .leading, spacing: 8) {
          Text(memory ? "内存 · GB" : "CPU · %").font(.headline)
          if store.trail.count < 2
            || !store.trail.contains(where: {
              memory ? $0.physicalBytes != nil : $0.cpuPercent != nil
            })
          {
            Text("等待下一个应用样本…").foregroundStyle(.secondary)
          } else {
            Chart(Array(store.trail.enumerated()), id: \.offset) { i, r in
              if let value = memory ? r.physicalBytes.map({ Double($0) / 1e9 }) : r.cpuPercent {
                LineMark(x: .value("样本", i), y: .value("读数", value)).foregroundStyle(
                  memory ? Color.mint : Color.blue)
              }
            }.frame(height: 115)
          }
        }.analysisCard()
      }
      Text("最近 120 个样本 · 横轴为采样顺序。仅在 GPU 排行开启时读取逐应用 GPU 时间。").foregroundStyle(.secondary)
    } else {
      placeholder("app.dashed", "尚未追踪应用", "在首页点击 CPU、GPU、内存或 ANE，再点击排行里的应用名称。")
    }
  }

  private var history: some View {
    Group {
      Picker("本地分钟汇总", selection: $store.retention) {
        Text("关闭并清除").tag(0)
        Text("24 小时").tag(1)
        Text("7 天").tag(7)
      }.pickerStyle(.segmented)
      let points = store.archive.minutes
      Text("芯片功率 · W    \(points.count) 个采样分钟").font(.headline)
      if points.isEmpty {
        placeholder("clock", store.retention == 0 ? "长期趋势已关闭" : "正在采集", "选择保留期后，每分钟在本机保存一次功率汇总。")
      } else {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Label("分钟均值", systemImage: "circle.fill").foregroundStyle(.blue)
            Label("分钟峰值", systemImage: "diamond.fill").foregroundStyle(.orange)
          }.font(.callout)
          Chart(points, id: \.date) { point in
            PointMark(x: .value("时间", point.date), y: .value("峰值", point.peak)).foregroundStyle(
              .orange
            ).symbol(.diamond).symbolSize(16)
            PointMark(x: .value("时间", point.date), y: .value("均值", point.mean)).foregroundStyle(
              .blue
            ).symbolSize(12)
          }.frame(height: 230)
          Text("没有采样的区间留空。").font(.caption).foregroundStyle(.secondary)
        }.analysisCard()
      }
      HStack {
        Button("导出分钟 CSV") {
          export("ChipBar-Minutes.csv") { PowerMinute.csv(points) }
        }
        Button("清除分钟汇总", role: .destructive) { clearingMinutes = true }
          .alert("清除所有长期趋势数据？", isPresented: $clearingMinutes) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { store.clearMinutes() }
          } message: {
            Text("将清除已保存及正在汇总的分钟数据。保留手动任务记录，并按当前设置继续采集。")
          }
      }.disabled(points.isEmpty)
      Text("每分钟结束时保存 · 本地记录文件 " + store.archiveSize)
      Text("缩短保留期将删除范围外的分钟汇总。手动保存的任务不受影响。").foregroundStyle(.secondary)
    }
  }

  private var batchView: some View {
    Group {
      VStack(alignment: .leading, spacing: 10) { LiveNodes() }.analysisCard().task {
        while !Task.isCancelled {
          ClusterMonitorService.shared.refreshAnalysisTasks()
          do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
      }
      Divider()
      HStack {
        Button("导入批次 JSON") {
          let p = NSOpenPanel()
          p.allowedContentTypes = [.json]
          if p.runModal() == .OK, let url = p.url { load(url) }
        }
        if let url = batchURL {
          Button("刷新") { load(url) }
          Text("清单快照 · " + (imported?.formatted() ?? ""))
          Button("移除") {
            batch = []
            batchURL = nil
          }
        }
      }
      if batch.isEmpty { placeholder("square.stack.3d.up", "暂无批次任务", "导入 JSON 清单后，可按节点查看状态和耗时。") }
      LazyVStack(alignment: .leading, spacing: 8) {
        ForEach(Set(batch.map(\.batch)).sorted(), id: \.self) { key in
          let jobs = batch.filter { $0.batch == key }
          Text(key + " · 计划 \(jobs.count) 项").font(.headline)
          HStack {
            ForEach(["success", "failed", "running", "planned", "unknown"], id: \.self) { s in
              Text(stateName(s) + " \(jobs.filter { $0.state == s }.count)")
            }
          }
          let finished = jobs.filter { $0.state == "success" }
          let durations = finished.compactMap(\.seconds).filter { $0 > 0 }.sorted()
          if durations.count >= 3 {
            let median = (durations[durations.count / 2] + durations[(durations.count - 1) / 2]) / 2
            Text("成功任务用时中位数 " + val(median, "s") + " · 样本 " + String(durations.count))
              .font(.caption).foregroundStyle(.secondary)
          }
          let nodes = Dictionary(grouping: finished, by: { $0.node ?? "未注明节点" })
          ForEach(nodes.keys.sorted(), id: \.self) { node in
            let times = (nodes[node] ?? []).compactMap(\.seconds).filter { $0 > 0 }
            if !times.isEmpty {
              Text(
                node + " · 已计时成功任务 \(times.count) 项 · 平均用时 "
                  + val(times.reduce(0, +) / Double(times.count), "s")
              )
              .font(.caption)
            }
          }
          let timing = BatchTiming(latest: jobs)
          ForEach(jobs, id: \.job) { job in
            HStack {
              Text(job.job)
              Spacer()
              Text(job.node ?? "—")
              Text("第 \(job.attempt) 次")
              Text(stateName(job.state))
              Text(val(job.seconds, "s"))
            }
            if let estimate = timing.remaining(for: job) {
              BatchTimingLabel(estimate: estimate)
            }
          }
        }
      }
      Text("只读。成功与失败采用导入清单的明确结果，进程消失或设备离线不推断为完成。").foregroundStyle(.secondary)
    }
  }
  private func stateName(_ key: String) -> String {
    ["success": "成功", "failed": "失败", "running": "运行", "planned": "待运行", "unknown": "待确认"][key]
      ?? "待确认"
  }
  private func load(_ url: URL) {
    do {
      guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 2_000_000 else {
        throw CocoaError(.fileReadTooLarge)
      }
      batch = try BatchEntry.latest(
        JSONDecoder().decode([BatchEntry].self, from: Data(contentsOf: url)))
      batchURL = url
      imported = Date()
      store.error = ""
    } catch { store.error = "读取失败，保留上次快照 · " + error.localizedDescription }
  }
  private var usb: some View {
    Group {
      USBPortMap(snapshot: flow.reading.usb, calibration: .shared)
      USBComparisonPanel(rows: store.usbComparisons, alerts: store.alerts && store.usbSpeedAlerts) {
        resettingUSB = true
      }
      .alert("重置本次运行的 USB 速率基准？", isPresented: $resettingUSB) {
        Button("取消", role: .cancel) {}
        Button("重置", role: .destructive) { store.resetUSBComparison() }
      } message: {
        Text("清除所有设备的速率基准并重新学习，保留端口事件和功率曲线。")
      }
      LiveUSBSection(snapshot: flow.reading.usb, history: flow.usbHistory, transfers: monitor.usbTransfers)
        .onAppear { monitor.analysisUSBPage = true }
        .onDisappear { monitor.analysisUSBPage = false }
      Text("端口事件 · 本次运行").font(.headline)
      USBEventList(events: store.usbLog, selection: $usbPort)
    }
  }
  private var settings: some View {
    Group {
      VStack(alignment: .leading, spacing: 12) {
        Text("菜单栏与首页布局").font(.headline)
        Picker("场景", selection: $scene) {
          ForEach(["日常", "仿真", "移动"], id: \.self) { Text($0) }
        }.pickerStyle(.segmented)
        HStack {
          Button("保存当前配置到此场景") {
            DashboardTileLayoutModel.shared.saveScene(scene, monitor: monitor)
            savedScenes.insert(scene)
          }
          Button("应用已保存的配置") { DashboardTileLayoutModel.shared.loadScene(scene, monitor: monitor) }
            .disabled(
              UserDefaults.standard.dictionary(forKey: "scene." + scene) == nil
                && !savedScenes.contains(scene))
        }
      }.analysisCard()
      VStack(alignment: .leading, spacing: 12) {
        Label("提醒", systemImage: "bell").font(.headline)
        Toggle("本次运行开启提醒", isOn: Binding(get: { store.alerts }, set: { store.enableAlerts($0) }))
        if store.alerts {
          Toggle("记录结束", isOn: $store.finishAlerts)
          Toggle("持续内存压力", isOn: $store.memoryAlerts)
          Toggle("配对设备离线", isOn: $store.offlineAlerts)
          Toggle("任务进度未更新", isOn: $store.progressAlerts)
          Toggle("USB 设备持续降速（监控页面可见时）", isOn: $store.usbSpeedAlerts)
          if store.memoryAlerts || store.offlineAlerts || store.progressAlerts || store.usbSpeedAlerts {
            Stepper("异常持续 \(Int(store.threshold)) 秒后提醒", value: $store.threshold, in: 30...900, step: 30)
            Stepper("同一异常再次提醒间隔 \(store.cooldownMinutes) 分钟",
                    value: $store.cooldownMinutes, in: 1...60)
            Toggle("异常解除时通知", isOn: $store.recoveryAlerts)
          }
        }
      }.analysisCard()
      Button("清除全部本地记录与分钟汇总", role: .destructive) { clearing = true }
        .alert("清除全部已保存记录？", isPresented: $clearing) {
          Button("取消", role: .cancel) {}
          Button("清除", role: .destructive) {
            store.clear()
            selected = nil
            reference = nil
          }
        }
    }
  }
}

private struct LiveNodes: View {
  @ObservedObject var service = ClusterMonitorService.shared
  var body: some View {
    ForEach([service.localNode] + service.onlinePeers) { node in
      VStack(alignment: .leading, spacing: 6) {
        Text(node.name + " · 观测到 \(node.tasks.count) 项任务").font(.headline)
        ForEach(node.tasks) { task in
          HStack {
            Text(task.title)
            Spacer()
            if let remaining = task.remainingSeconds {
              Text("预计剩余 \(Int(min(remaining,315_360_000))) 秒").foregroundStyle(.secondary)
            }
            Text(task.state)
            Text(task.progress.map { String(format: "%.1f%%", $0 * 100) } ?? "进度未知")
          }
        }
      }
    }
    Text(service.connectionStatus.title).foregroundStyle(.secondary)
  }
}

extension View {
  fileprivate func analysisCard() -> some View {
    padding(14).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.16)))
  }
}


struct BatchTimingLabel: View {
  let estimate: (range: ClosedRange<Double>, count: Int)

  var body: some View {
    let range = estimate.range
    Text(String(format: "快照时预计还需 %.1f–%.1f 秒 · 同节点同类成功样本 %d 项",
                range.lowerBound, range.upperBound, estimate.count))
      .font(.caption).foregroundStyle(.secondary)
      .help("仅参考耗时长于当前已运行时间的同类任务，范围为最短至最长剩余时间。刷新清单后更新。")
  }
}

struct USBEventList: View {
  let events: [AnalysisStore.USBEvent]
  @Binding var selection: String?

  var body: some View {
    let ports = Dictionary(grouping: events, by: \.port)
    let selected = selection.flatMap { ports[$0] == nil ? nil : $0 }
    VStack(alignment: .leading, spacing: 8) {
      if events.isEmpty {
        Text("暂无端口变化").foregroundStyle(.secondary)
      } else {
        Picker("最近 50 条事件", selection: Binding(get: { selected }, set: { selection = $0 })) {
          Text("全部端口").tag(nil as String?)
          ForEach(ports.keys.sorted(), id: \.self) { id in
            Text(ports[id]?.first?.label ?? id).tag(Optional(id))
          }
        }.frame(maxWidth: 320)
        ForEach(selected.flatMap { ports[$0] } ?? events) { event in
          Text(event.text).monospacedDigit()
        }
      }
    }
  }
}

struct USBComparisonPanel: View {
  let rows: [USBLinkComparison]
  let alerts: Bool
  let reset: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("连接速率诊断", systemImage: "gauge.with.dots.needle.50percent").font(.headline)
        Spacer()
        Text(alerts ? "降速提醒已开启" : "降速提醒已关闭").font(.caption).foregroundStyle(.secondary)
        Button("重置基准", action: reset).controlSize(.small)
      }
      if rows.isEmpty {
        Text("等待同一设备的两次连续读数。缺少唯一标识、端口或活动模式时不做比较。")
          .foregroundStyle(.secondary)
      }
      ForEach(rows) { row in
        HStack(spacing: 8) {
          Image(systemName: row.slower ? "arrow.down.circle.fill" : "equal.circle")
            .foregroundStyle(row.slower ? Color.orange : .secondary)
          Text(row.portLabel + " · " + row.name).lineLimit(1).truncationMode(.middle).help(row.name)
          Spacer()
          Text(row.rates).monospacedDigit().fixedSize()
        }
      }
      if rows.contains(where: \.slower) {
        Text("连接速率低于历史读数。可检查数据线或扩展坞，并尝试直连同一端口。")
          .font(.callout).foregroundStyle(.primary)
      }
      Text("只比较本次运行中同一设备、同一端口和相同传输模式的连接速率。实际读写量不参与判断。")
        .font(.caption).foregroundStyle(.secondary)
    }.analysisCard()
  }
}
