import SwiftUI
import Charts
import ChipBarCore
import UniformTypeIdentifiers

struct AnalysisView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var store: AnalysisStore
    @ObservedObject private var flow = ChipBarPowerFlowModel.shared
    @State private var name = ""
    @State private var selected: UUID?
    @State private var reference: UUID?
    @State private var clearing = false
    @State private var scene = "日常"
    @State private var savedScenes: Set<String> = []
    @State private var batch: [BatchEntry] = []
    @State private var batchURL: URL?
    @State private var imported: Date?
    @State private var align = false
    private let tabs = ["任务记录","应用追踪","长期趋势","计算批次","USB 连接","偏好设置"]

    var body: some View {
        VStack(spacing:14) {
            HStack {
                Label("性能分析",systemImage:"waveform.path.ecg").font(.title2.bold())
                Spacer()
                if let record = store.active {
                    Text(record.name).lineLimit(1)
                    Text(record.start,style:.timer).monospacedDigit()
                    Button("标记") { store.mark() }
                    Button("结束记录") { store.finish(); selected = nil; store.page = 0 }
                        .tint(.red).buttonStyle(.borderedProminent)
                }
            }
            Picker("",selection:$store.page) {
                ForEach(tabs.indices,id:\.self) { Text(tabs[$0]).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
            if !store.alertText.isEmpty { Text(store.alertText).foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    switch store.page {
                    case 0: records
                    case 1: tracking
                    case 2: history
                    case 3: batchView
                    case 4: usb
                    default: settings
                    }
                }.padding(3).frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding(20).frame(minWidth:680,minHeight:475)
    }

    private func val(_ n:Double?,_ unit:String) -> String {
        n.map { String(format:"%.2f",$0) + " " + unit } ?? "—"
    }

    private var records: some View {
        Group {
            if store.active == nil {
                HStack {
                    TextField("任务名称，例如 OpenFAST · 8 并行", text:$name)
                    Toggle("保留分钟明细",isOn:$store.detailed)
                    Button("开始记录") { store.start(name); name = "" }
                        .buttonStyle(.borderedProminent).disabled(!monitor.connected)
                }
                if !monitor.connected { Text("等待实时数据，请确认 macmon 已连接并恢复采样。") }
            } else if let active = store.active {
                summary(active)
            }
            let saved = store.archive.records
            if let current = saved.first(where: { $0.id == selected }) ?? saved.first {
                Divider()
                HStack {
                    recordPicker("查看",selection:$selected,first:"最新记录")
                    recordPicker("对比",selection:$reference,first:"不对比")
                    Button("导出 CSV") { export(current) }
                    Button("删除") { clearing = true }
                        .alert("删除所选记录？",isPresented:$clearing) {
                            Button("取消",role:.cancel) {}
                            Button("删除",role:.destructive) { store.remove(current.id); selected = nil; reference = nil }
                        }
                }
                summary(current)
                let other = saved.first { $0.id == reference && $0.id != current.id }
                if let other {
                    summary(other)
                    if let a = current.energy, let b = other.energy {
                        Text("上方记录减去下方记录    "+val(current.duration-other.duration,"s")+"    "+val(a-b,"Wh")+"    ·    请核对工作量和覆盖率")
                    }
                }
                if !current.minutes.isEmpty {
                    let canAlign = !current.marks.isEmpty && other?.marks.isEmpty == false
                    if canAlign { Toggle("对齐首个标记",isOn:$align) }
                    Chart {
                        ForEach([current,other].compactMap { $0 }) { record in
                            let zero = canAlign && align ? record.marks.first ?? record.start : record.start
                            ForEach(record.minutes,id:\.date) { point in
                                PointMark(x:.value("分钟",point.date.timeIntervalSince(zero)/60),y:.value("W",point.mean))
                                    .foregroundStyle(by:.value("任务",record.id == current.id ? "所选记录" : "对比记录"))
                            }
                        }
                    }.chartXAxisLabel("相对时间 · min").chartYAxisLabel("芯片功率 · W").frame(height:155)
                }
            } else if store.active == nil {
                Text("记录一次仿真或导出，结束后可对比两次任务的耗时和芯片能量。")
            }
            Text("仅计算有效采样区间的芯片能量。睡眠、暂停和缺测会降低覆盖率。任务记录保存在本机，直到手动删除。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func recordPicker(_ label:String, selection:Binding<UUID?>, first:String) -> some View {
        Picker(label,selection:selection) {
            Text(first).tag(nil as UUID?)
            ForEach(store.archive.records) { item in
                Text(item.name+" · "+item.start.formatted()).tag(Optional(item.id))
            }
        }
    }

    private func summary(_ item:WorkRecord) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text(item.name).font(.headline).lineLimit(2)
            Text(item.start.formatted()+" – "+item.end.formatted()+"   ·   覆盖率 "+String(format:"%.1f%%",item.coverage*100)).foregroundStyle(.secondary)
            HStack {
                ForEach(Array(["耗时","芯片能量","平均功率","功率峰值","CPU 峰温","内存峰值"].enumerated()),id:\.offset) { i,label in
                    let values = [val(item.duration,"s"),val(item.energy,"Wh"),val(item.average,"W"),val(item.peak,"W"),val(item.temperature,"°C"),val(item.memory,"GiB")]
                    VStack(alignment:.leading) {
                        Text(label).font(.caption).foregroundStyle(.secondary)
                        Text(values[i]).monospacedDigit().fontWeight(.medium)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            }
            if !item.marks.isEmpty { Text("标记  "+item.marks.map { $0.formatted(date:.omitted,time:.standard) }.joined(separator:" · ")).font(.caption) }
        }.padding(14).background(.regularMaterial,in:RoundedRectangle(cornerRadius:16))
    }

    private func export(_ item:WorkRecord) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "ChipBar.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let fmt = ISO8601DateFormatter()
        let numbers:[Double?] = [item.duration,item.seconds,item.energy,item.average,item.peak,item.temperature,item.memory]
        var lines = ["start,end,elapsed_s,valid_s,chip_Wh,mean_W,peak_W,peak_C,peak_GiB",
                     ([fmt.string(from:item.start),fmt.string(from:item.end)] + numbers.map { $0.map { String($0) } ?? "" }).joined(separator:",")]
        lines.append("time,mean_W,peak_W,samples")
        for p in item.minutes { lines.append("\(fmt.string(from:p.date)),\(p.mean),\(p.peak),\(p.count)") }
        for m in item.marks { lines.append(fmt.string(from:m)+",marker") }
        do { try lines.joined(separator:"\n").write(to:url,atomically:true,encoding:.utf8) }
        catch { store.error = error.localizedDescription }
    }

    @ViewBuilder private var tracking: some View {
        if let row = store.trail.last {
            if monitor.paused || monitor.sleeping { Text("采样已暂停 · 显示最后一次读数") }
            HStack {
                Text(row.name).font(.title2)
                Text(store.ended ? "已停止 · 原进程结束或身份变化" : "\(row.processCount) 个进程")
                Spacer()
                Button("取消追踪") { store.tracking = nil; store.trail = [] }
            }
            Text("CPU  "+val(row.cpuPercent,"%")+"    内存  "+ApplicationMemoryDisplay.text(bytes:row.physicalBytes,approximate:row.memoryIsRSSApproximation))
            Text("GPU 时间  "+val(row.gpuPercent,"%")+"    ANE 记账  "+val(row.neuralBytes.map { Double($0)/1e6 },"MB"))
            ForEach([false,true],id:\.self) { memory in
                Text(memory ? "内存 · GB" : "CPU · %").font(.headline)
                if store.trail.count < 2 || (!memory && !store.trail.contains(where: { $0.cpuPercent != nil })) {
                    Text("等待下一个应用样本…").foregroundStyle(.secondary)
                } else {
                Chart(Array(store.trail.enumerated()),id:\.offset) { i,r in
                    if let value = memory ? r.physicalBytes.map({ Double($0)/1e9 }) : r.cpuPercent {
                        LineMark(x:.value("样本",i),y:.value("读数",value)).foregroundStyle(memory ? Color.mint : Color.blue)
                    }
                }.frame(height:115)
                }
            }
            Text("最近 120 个样本 · 横轴为采样顺序。仅在 GPU 排行开启时读取逐应用 GPU 时间。").foregroundStyle(.secondary)
        } else { Text("从首页打开资源排行，点击应用名称即可持续追踪。") }
    }

    private var history: some View {
        Group {
            Picker("本地分钟汇总",selection:$store.retention) {
                Text("关闭并清除").tag(0)
                Text("24 小时").tag(1)
                Text("7 天").tag(7)
            }.pickerStyle(.segmented)
            let points = store.archive.minutes
            Text("芯片功率 · W    \(points.count) 个采样分钟").font(.headline)
            if points.isEmpty {
                Label(store.retention == 0 ? "选择保留期后开始采集，仅在本机保存。" : "正在采集首个分钟汇总…",systemImage:"clock")
                    .foregroundStyle(.secondary)
            } else {
                Chart(points,id:\.date) { point in
                    PointMark(x:.value("时间",point.date),y:.value("峰值",point.peak)).foregroundStyle(.orange).symbolSize(10)
                    PointMark(x:.value("时间",point.date),y:.value("均值",point.mean)).foregroundStyle(.blue).symbolSize(12)
                }.frame(height:230)
                Text("蓝色为样本均值，橙色为峰值。没有采样的区间留空。")
            }
            Text("每分钟结束时保存 · 本地记录文件 "+store.archiveSize)
            Text("缩短保留期将删除范围外的分钟汇总。手动保存的任务不受影响。").foregroundStyle(.secondary)
        }
    }

    private var batchView: some View {
        Group {
            LiveNodes().task {
                while !Task.isCancelled {
                    ClusterMonitorService.shared.refreshAnalysisTasks()
                    do { try await Task.sleep(for:.seconds(10)) } catch { return }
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
                    Text("清单快照 · "+(imported?.formatted() ?? ""))
                    Button("移除") { batch = []; batchURL = nil }
                }
            }
            LazyVStack(alignment:.leading, spacing:8) {
            ForEach(Set(batch.map(\.batch)).sorted(),id:\.self) { key in
                let jobs = batch.filter { $0.batch == key }
                Text(key+" · 计划 \(jobs.count) 项").font(.headline)
                HStack {
                    ForEach(["success","failed","running","planned","unknown"],id:\.self) { s in
                        Text(stateName(s)+" \(jobs.filter { $0.state == s }.count)")
                    }
                }
                let finished = jobs.filter { $0.state == "success" }
                let durations = finished.compactMap(\.seconds).filter { $0 > 0 }.sorted()
                if durations.count >= 3 {
                    let median = (durations[durations.count/2]+durations[(durations.count-1)/2])/2
                    Text("成功任务用时中位数 "+val(median,"s")+" · 样本 "+String(durations.count))
                        .font(.caption).foregroundStyle(.secondary)
                }
                let nodes = Dictionary(grouping:finished,by:{ $0.node ?? "未注明节点" })
                ForEach(nodes.keys.sorted(),id:\.self) { node in
                    let times = (nodes[node] ?? []).compactMap(\.seconds).filter { $0 > 0 }
                    if !times.isEmpty {
                        Text(node+" · 已计时成功任务 \(times.count) 项 · 平均用时 "+val(times.reduce(0,+)/Double(times.count),"s"))
                            .font(.caption)
                    }
                }
                ForEach(jobs,id:\.job) { job in
                    HStack {
                        Text(job.job)
                        Spacer()
                        Text(job.node ?? "—")
                        Text("第 \(job.attempt) 次")
                        Text(stateName(job.state))
                        Text(val(job.seconds,"s"))
                    }
                }
            }
            }
            Text("只读。成功与失败采用导入清单的明确结果，进程消失或设备离线不推断为完成。").foregroundStyle(.secondary)
        }
    }
    private func stateName(_ key:String) -> String {
        ["success":"成功","failed":"失败","running":"运行","planned":"待运行","unknown":"待确认"][key] ?? "待确认"
    }
    private func load(_ url:URL) {
        do {
            guard (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? .max) <= 2_000_000 else { throw CocoaError(.fileReadTooLarge) }
            batch = try BatchEntry.latest(JSONDecoder().decode([BatchEntry].self,from:Data(contentsOf:url)))
            batchURL = url
            imported = Date()
            store.error = ""
        } catch { store.error = "读取失败，保留上次快照 · "+error.localizedDescription }
    }
    private var usb: some View {
        Group {
            Text("端口事件 · 本次运行").font(.headline)
            Text("本页与电源侧栏可读取连接速率。端口变化可能来自更换设备，仅对可识别的设备比较重连速率。")
                .foregroundStyle(.secondary)
            USBCPowerSection(snapshot:flow.reading.usb,speeds:[])
                .onAppear { monitor.analysisUSB = true }
                .onDisappear { monitor.analysisUSB = false }
            if store.usbLog.isEmpty { Text("暂无变化").foregroundStyle(.secondary) }
            ForEach(Array(store.usbLog.enumerated()),id:\.offset) { _,event in Text(event) }
        }
    }
    private var settings: some View {
        Group {
            Text("菜单栏与首页布局").font(.headline)
            Picker("场景",selection:$scene) {
                ForEach(["日常","仿真","移动"],id:\.self) { Text($0) }
            }.pickerStyle(.segmented)
            HStack {
                Button("保存当前配置到此场景") { DashboardTileLayoutModel.shared.saveScene(scene, monitor:monitor); savedScenes.insert(scene) }
                Button("应用已保存的配置") { DashboardTileLayoutModel.shared.loadScene(scene, monitor:monitor) }
                    .disabled(UserDefaults.standard.dictionary(forKey:"scene."+scene) == nil && !savedScenes.contains(scene))
            }
            Divider()
            Toggle("本次运行提醒 · 记录结束、持续内存压力、配对设备离线、任务进度未更新",isOn:Binding(get:{store.alerts},set:{store.enableAlerts($0)}))
            Stepper("持续阈值 \(Int(store.threshold)) 秒 · 同类提醒间隔 5 分钟",value:$store.threshold,in:30...900,step:30)
            Divider()
            Button("清除全部本地记录与分钟汇总",role:.destructive) { clearing = true }
                .alert("清除全部已保存记录？",isPresented:$clearing) {
                    Button("取消",role:.cancel) {}
                    Button("清除",role:.destructive) { store.clear(); selected = nil; reference = nil }
                }
        }
    }
}

private struct LiveNodes: View {
    @ObservedObject var service = ClusterMonitorService.shared
    var body: some View {
        ForEach([service.localNode]+service.onlinePeers) { node in
            VStack(alignment:.leading,spacing:6) {
                Text(node.name+" · 观测到 \(node.tasks.count) 项任务").font(.headline)
                ForEach(node.tasks) { task in
                    HStack {
                        Text(task.title)
                        Spacer()
                        if let remaining = task.remainingSeconds {
                            Text("预计剩余 \(Int(min(remaining,315360000))) 秒").foregroundStyle(.secondary)
                        }
                        Text(task.state)
                        Text(task.progress.map { String(format:"%.1f%%",$0*100) } ?? "进度未知")
                    }
                }
            }
        }
        Text(service.connectionStatus.title).foregroundStyle(.secondary)
    }
}
