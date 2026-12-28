import SwiftUI
import ChipBarCore

/// A device or transfer appears once. Never guess its socket from bus order.
struct USBConnections {
    let active: [USBCPortMeasurement]
    let idle: [USBCPortMeasurement]
    let devices: [String?: [USBCDeviceLink]]
    let rates: [String?: [ConnectionSpeed]]

    var unmappedDisks: [ConnectionSpeed] { rates[nil]?.filter(\.disk) ?? [] }

    init(snapshot: USBCPowerSnapshot, speeds: [ConnectionSpeed]) {
        let ids = Set(snapshot.ports.map(\.id))
        func known(_ id: String?) -> String? { id.flatMap { ids.contains($0) ? $0 : nil } }
        let devices = Dictionary(grouping: snapshot.devices) { known($0.portID) }
        let rates = Dictionary(grouping: speeds) { known($0.portID) }
        self.devices = devices
        self.rates = rates
        func inUse(_ port: USBCPortMeasurement) -> Bool {
            port.isConnected || port.isSourcing || devices[port.id] != nil || rates[port.id] != nil
        }
        active = snapshot.ports.filter(inUse)
        idle = snapshot.ports.filter { !inUse($0) }
    }
}

struct LiveUSBSection: View {
    let snapshot: USBCPowerSnapshot
    let history: USBPowerHistory
    @ObservedObject var transfers: USBTransferModel
    @ObservedObject private var calibration = USBPortCalibration.shared
    var comparisons: [USBLinkComparison] = []

    var body: some View {
        let layout = USBPortLayout(model: calibration.model, ports: snapshot.ports, manual: calibration.manual)
        USBCPowerSection(snapshot: snapshot, speeds: transfers.rows, history: history,
                         comparisons: comparisons, positions: layout.positions)
    }
}

struct USBCPowerSection: View {
    let snapshot: USBCPowerSnapshot
    let speeds: [ConnectionSpeed]
    var history = USBPowerHistory()
    var comparisons: [USBLinkComparison] = []
    var positions: [String: USBPortPosition] = [:]
    @State private var showsOtherPorts = false
    @State private var showsUnmappedDevices = false

    var body: some View {
        let links = USBConnections(snapshot: snapshot, speeds: speeds)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "cable.connector").foregroundStyle(.teal)
                Text(snapshot.partialPower ? ChipBarLocale.choose("USB-C measured", "USB-C 已测供电")
                     : ChipBarLocale.choose("USB-C output", "USB-C 对外供电")).font(.caption.weight(.semibold))
                if snapshot.partialPower {
                    Text("\(snapshot.measuredCount)/\(snapshot.ports.count)")
                        .font(.caption).foregroundStyle(.secondary)
                        .help(ChipBarLocale.choose("Measured ports / all ports", "已测端口数 / 全部端口数"))
                }
                Spacer()
                Text(USBCFormat.power(snapshot.totalWatts))
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            if snapshot.ports.isEmpty {
                Text("暂未识别到 USB-C 接口").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(links.active) { port in
                USBCPortRow(port: port, devices: links.devices[port.id] ?? [],
                            speeds: links.rates[port.id] ?? [], session: history.sessions[port.id],
                            drops: comparisons.filter { $0.portID == port.id && $0.slower },
                            position: positions[port.id])
            }
            if let devices = links.devices[nil] {
                DisclosureGroup(isExpanded: $showsUnmappedDevices) {
                    USBDeviceRows(devices: devices)
                } label: {
                    Text(ChipBarLocale.format("Unmapped USB devices (%d)", "未关联端口的 USB 设备（%d）", devices.count))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disclosureGroupStyle(PowerDisclosureStyle())
            }
            if !links.idle.isEmpty {
                DisclosureGroup(isExpanded: $showsOtherPorts) {
                    ForEach(links.idle) { port in
                        HStack {
                            Text(port.label)
                            if let slot = positions[port.id] { Text(slot.label) }
                            Text(port.protocolName).foregroundStyle(.secondary)
                            Spacer()
                            Text(USBCFormat.speed(port.maximumGbps))
                        }
                        .font(.caption2)
                    }
                } label: {
                    Text(ChipBarLocale.format("Unused ports (%d)", "空闲接口（%d）", links.idle.count))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disclosureGroupStyle(PowerDisclosureStyle())
            }
        }
        .padding(12)
        .glassTile(radius: 26)

        let other = links.unmappedDisks
        if !other.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(ChipBarLocale.choose("Unmapped drives", "未关联端口的硬盘"))
                    .font(.caption.weight(.semibold))
                ForEach(other) { link in ConnectionRateRow(link: link) }
            }
            .padding(12)
            .glassTile(radius: 26)
        }
    }
}

private struct USBCPortRow: View {
    let port: USBCPortMeasurement
    let devices: [USBCDeviceLink]
    let speeds: [ConnectionSpeed]

    let session: USBPowerSession?
    let drops: [USBLinkComparison]
    let position: USBPortPosition?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(port.label).fontWeight(.semibold)
                if let position { Text(position.label).foregroundStyle(.secondary) }
                Text(port.protocolName).foregroundStyle(.secondary).lineLimit(1)
                    .minimumScaleFactor(0.8).help(port.protocolName)
                Spacer(minLength: 2)
                Text(port.watts == nil ? ChipBarLocale.choose("Power N/A", "功率未读取") : USBCFormat.power(port.watts))
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(port.watts == nil ? Color.secondary : .primary)
            }
            .font(.caption)
            HStack {
                Text(ChipBarLocale.choose("Port max", "规格上限")).foregroundStyle(.secondary)
                Text(USBCFormat.speed(port.maximumGbps))
                Spacer()
                Text(ChipBarLocale.choose("Negotiated", "协商速率")).foregroundStyle(.secondary)
                Text(USBCFormat.speed(port.currentGbps)).fontWeight(.semibold)
            }
            if let voltage = port.voltage, let current = port.current {
                HStack {
                    Text(ChipBarLocale.choose("Power output", "对外供电")).foregroundStyle(.secondary)
                    Text(String(format: "%.2f V · %.3f A", voltage, current))
                }
            }
            if !devices.isEmpty {
                Divider()
                if devices.count == 1, devices.first?.hubID == nil {
                    USBDeviceRows(devices: devices)
                } else {
                    DisclosureGroup(isExpanded: $expanded) {
                        USBDeviceRows(devices: devices)
                    } label: {
                        let hubs = devices.filter { $0.hubID != nil }.count
                        let count = devices.count - hubs
                        Label(ChipBarLocale.choose("\(count) devices · \(hubs) hubs",
                                                   "\(count) 个设备 · \(hubs) 个集线器"),
                              systemImage: "point.3.connected.trianglepath.dotted")
                            .font(.caption.weight(.medium))
                    }.disclosureGroupStyle(PowerDisclosureStyle())
                }
            }
            ForEach(drops) { row in
                VStack(alignment: .leading, spacing: 3) {
                    Label(row.name + ChipBarLocale.choose(" · Slower link", " · 连接降速"),
                          systemImage: "arrow.down.circle.fill")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.orange)
                    Text(row.rates).foregroundStyle(.secondary)
                }.help(ChipBarLocale.choose("Compared with this device on the same port and transport.",
                                            "与本次运行中同设备、同端口和同模式的稳定读数比较。"))
            }
            ForEach(speeds) { link in ConnectionRateRow(link: link) }
            if let session {
                Divider()
                USBPowerDisclosure(session: session)
            }
        }
        .font(.caption2)
        .monospacedDigit()
        .padding(11)
        .background(Color.primary.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

/// Combine repeated hub entries only within the same port and link speed.
struct USBDeviceGroup: Identifiable {
    struct Key: Hashable {
        let name: String
        let gbps: Double?
        let hub: Int?
        let parent: Int?

        var role: String {
            switch (hub, parent) {
            case let (id?, upstream?):
                return ChipBarLocale.choose("Hub #\(upstream) ↓ #\(id)", "集线器 #\(upstream) 下游 → #\(id)")
            case let (id?, nil):
                return ChipBarLocale.choose("Hub #\(id) uplink", "集线器 #\(id) 上行")
            case let (nil, id?):
                return ChipBarLocale.choose("Hub #\(id) downstream", "集线器 #\(id) 下游")
            default:
                return ChipBarLocale.choose("Link", "设备连接")
            }
        }
    }
    let id: Key
    var count = 1

    static func grouped(_ devices: [USBCDeviceLink]) -> [Self] {
        var groups: [Self] = []
        var indices: [Key: Int] = [:]
        let hubs = Set(devices.compactMap(\.hubID)).sorted()
        let numbers = Dictionary(uniqueKeysWithValues: hubs.enumerated().map { ($1, $0 + 1) })
        for device in devices {
            let key = Key(name: device.name, gbps: device.linkGbps,
                          hub: device.hubID.flatMap { numbers[$0] },
                          parent: device.parentHubID.flatMap { numbers[$0] })
            if let index = indices[key] {
                groups[index].count += 1
            } else {
                indices[key] = groups.count
                groups.append(Self(id: key))
            }
        }
        return groups
    }
}

/// Registry order is arbitrary. Visit each group once even for incomplete or cyclic input.
struct USBTreeRow: Identifiable {
    let group: USBDeviceGroup
    let depth: Int
    var id: USBDeviceGroup.Key { group.id }

    static func rows(_ devices: [USBCDeviceLink]) -> [Self] {
        let groups = USBDeviceGroup.grouped(devices)
        let children = Dictionary(grouping: groups, by: { $0.id.parent })
        var seen = Set<USBDeviceGroup.Key>()
        var result: [Self] = []
        func visit(_ root: USBDeviceGroup) {
            var pending = [(root, 0)]
            while let (group, depth) = pending.popLast() {
                guard seen.insert(group.id).inserted else { continue }
                result.append(Self(group: group, depth: depth))
                if let hub = group.id.hub {
                    for child in (children[hub] ?? []).reversed() { pending.append((child, depth + 1)) }
                }
            }
        }
        for root in children[nil] ?? [] { visit(root) }
        for group in groups where !seen.contains(group.id) { visit(group) }
        return result
    }
}

struct USBDeviceRows: View {
    let devices: [USBCDeviceLink]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(USBTreeRow.rows(devices)) { row in
                HStack(spacing: 5) {
                    if row.depth > 0 {
                        Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary)
                    }
                    if let hub = row.id.hub {
                        Text("#\(hub)").foregroundStyle(.secondary)
                    }
                    Text(row.id.name).lineLimit(1).truncationMode(.middle).help(row.id.name)
                    if row.group.count > 1 { Text("×\(row.group.count)").foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    Text(row.id.hub != nil ? ChipBarLocale.choose("Uplink", "上行")
                         : ChipBarLocale.choose("Link", "设备连接")).foregroundStyle(.secondary)
                    Text(USBCFormat.speed(row.id.gbps)).monospacedDigit().fixedSize()
                }.padding(.leading, CGFloat(min(row.depth, 4)) * 10)
                    .font(.caption).accessibilityElement(children: .combine)
                    .accessibilityHint(row.id.role)
            }
        }
    }
}

private struct ConnectionRateRow: View {
    let link: ConnectionSpeed

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(link.displayName).fixedSize()
                Spacer(minLength: 6)
                rates.fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(link.displayName).lineLimit(1).truncationMode(.middle)
                rates
            }
        }
        .font(.caption2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rates: some View {
        HStack(spacing: 10) {
            Text(ChipBarLocale.choose(link.disk ? "Read" : "Rx", link.disk ? "读取" : "接收") + " " + NetworkRate.text(link.incoming))
            Text(ChipBarLocale.choose(link.disk ? "Write" : "Tx", link.disk ? "写入" : "发送") + " " + NetworkRate.text(link.outgoing))
        }
        .monospacedDigit().foregroundStyle(.secondary)
    }
}

private struct PowerDisclosureChevron: View {
    let expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "chevron.down")
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(expanded ? -180 : 0))
            .animation(reduceMotion ? nil : SidePanelNavigationMotion.animation(opening: expanded), value: expanded)
            .accessibilityHidden(true)
    }
}

struct PowerDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : SidePanelNavigationMotion.animation(opening: !configuration.isExpanded)) {
                    configuration.isExpanded.toggle()
                }
            } label: {
                HStack {
                    configuration.label
                    Spacer()
                    PowerDisclosureChevron(expanded: configuration.isExpanded)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded
                ? ChipBarLocale.choose("Expanded", "已展开") : ChipBarLocale.choose("Collapsed", "已收起"))
            PowerDisclosureDetails(expanded: configuration.isExpanded) {
                configuration.content.padding(.top, 5)
            }
        }
    }
}

private struct PowerDisclosureDetails<Content: View>: View {
    let expanded: Bool
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        USBDisclosureLayout(progress: expanded ? 1 : 0) {
            // A disclosure may contain no chart while collapsed, or multiple idle ports.
            VStack(alignment: .leading, spacing: 5) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clipped()
        .opacity(expanded ? 1 : 0)
        .allowsHitTesting(expanded)
        .accessibilityHidden(!expanded)
        .animation(reduceMotion ? nil : SidePanelNavigationMotion.animation(opening: expanded),
                   value: expanded)
    }
}

/// Reveal detail from its top edge and report the visible height to the side panel.
private struct USBDisclosureLayout: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * min(max(progress, 0), 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

enum USBCFormat {
    static func power(_ watts: Double?) -> String {
        guard let watts, watts.isFinite, watts >= 0 else { return ChipBarLocale.choose("Unavailable", "未读取") }
        return Self.watts(watts, precision: 2) + " W"
    }

    static func watts(_ watts: Double?, precision: Int) -> String {
        guard let watts, watts.isFinite, watts >= 0 else { return "—" }
        return String(format: "%.*f", precision, watts)
    }

    static func speed(_ gbps: Double?) -> String {
        guard let gbps, gbps.isFinite, gbps > 0 else { return ChipBarLocale.choose("Unavailable", "未提供") }
        let value = gbps < 1 ? gbps * 1000 : gbps
        let unit = gbps < 1 ? "Mb/s" : "Gb/s"
        return String(format: "%g %@", value, unit)
    }
}
