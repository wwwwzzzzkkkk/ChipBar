import SwiftUI

enum USBPortPosition: String, CaseIterable {
    case frontLeft = "front-left", frontMiddle = "front-middle", frontRight = "front-right"
    case backLeft = "back-left", backMiddle = "back-middle", backRight = "back-right"
    case leftFront = "left-front", leftMiddle = "left-middle", leftBack = "left-back"
    case rightFront = "right-front", rightMiddle = "right-middle", rightBack = "right-back"

    static func decode(_ value: Any?) -> Self? {
        let text: String?
        if let bytes = value as? Data {
            text = String(data: bytes, encoding: .utf8)
        } else { text = value as? String }
        guard let text else { return nil }
        return Self(rawValue: text.trimmingCharacters(in: .controlCharacters).lowercased())
    }

    var label: String {
        switch self {
        case .frontLeft: return "前左"
        case .frontMiddle: return "前中"
        case .frontRight: return "前右"
        case .backLeft: return "后左"
        case .backMiddle: return "后中"
        case .backRight: return "后右"
        case .leftFront: return "左侧前"
        case .leftMiddle: return "左侧中"
        case .leftBack: return "左侧后"
        case .rightFront: return "右侧前"
        case .rightMiddle: return "右侧中"
        case .rightBack: return "右侧后"
        }
    }

    var face: String {
        switch self {
        case .frontLeft, .frontMiddle, .frontRight: return "正面"
        case .backLeft, .backMiddle, .backRight: return "背面"
        case .leftFront, .leftMiddle, .leftBack: return "左侧"
        case .rightFront, .rightMiddle, .rightBack: return "右侧"
        }
    }
}

struct USBPortLayout {
    let model: String
    let positions: [String: USBPortPosition]
    let template: [USBPortPosition]
    let options: [USBPortPosition]

    var visible: [USBPortPosition] {
        template.isEmpty ? options.filter { positions.values.contains($0) } : template
    }

    // Apple documents the connector count per face, not the registry numbering.
    // See docs/ANALYSIS.md for model references and mapping rules.
    init(model: String, ports: [USBCPortMeasurement], manual: [String: USBPortPosition]) {
        self.model = model
        switch model {
        case "Mac16,10", "Mac16,11", "Mac17,16", "Mac18,5":
            template = [.frontLeft, .frontRight, .backLeft, .backMiddle, .backRight]
        default: template = []
        }
        let supported = template.isEmpty ? USBPortPosition.allCases : template
        options = supported
        let custom = manual.filter { supported.contains($0.value) }
        let reserved = Set(custom.values)
        var proposed: [String: USBPortPosition] = [:]
        for port in ports {
            if let override = custom[port.id] {
                proposed[port.id] = override
            } else if let slot = port.reportedPosition, supported.contains(slot), !reserved.contains(slot) {
                proposed[port.id] = slot
            }
        }
        // Ambiguous firmware locations must not duplicate a port or its power.
        let counts = Dictionary(grouping: proposed.values, by: { $0 })
        positions = proposed.filter { counts[$0.value]?.count == 1 }
    }
}

@MainActor final class USBPortCalibration: ObservableObject {
    static let shared = USBPortCalibration(model: MacHardwareInformation.current.modelIdentifier)
    let model: String
    private let defaults: UserDefaults
    private let key: String
    @Published private(set) var manual: [String: USBPortPosition]

    init(model: String, defaults: UserDefaults = .standard) {
        self.model = model
        self.defaults = defaults
        let storageKey = "usb.locations.v1." + model
        key = storageKey
        let values = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        manual = values.compactMapValues { USBPortPosition(rawValue: $0) }
    }

    func assign(_ slot: USBPortPosition?, to port: String) {
        var updated = manual
        if let slot, updated.contains(where: { $0.key != port && $0.value == slot }) { return }
        updated[port] = slot
        defaults.set(updated.mapValues(\.rawValue), forKey: key)
        manual = updated
    }

    func reset() {
        defaults.removeObject(forKey: key)
        manual = [:]
    }
}

struct USBPortMap: View {
    let snapshot: USBCPowerSnapshot
    @ObservedObject var calibration: USBPortCalibration
    @State var editing = false
    @State private var resetting = false
    @State private var selected: String?

    var body: some View {
        let layout = USBPortLayout(model: calibration.model, ports: snapshot.ports, manual: calibration.manual)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("USB-C 接口位置", systemImage: "cable.connector").font(.headline)
                Text(calibration.model).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(editing ? "完成" : "校准位置") { editing.toggle() }
                    .controlSize(.small)
            }
            if layout.visible.isEmpty {
                Text("尚无可靠的位置数据。可按实际插口手动校准。").foregroundStyle(.secondary)
            }
            ForEach(["正面", "背面", "左侧", "右侧"], id: \.self) { face in
                let slots = layout.visible.filter { $0.face == face }
                if !slots.isEmpty {
                    HStack(spacing: 8) {
                        Text(face).font(.caption).foregroundStyle(.secondary).frame(width: 32)
                        ForEach(slots, id: \.self) { slot in
                            let port = snapshot.ports.first { layout.positions[$0.id] == slot }
                            socket(slot, port: port)
                        }
                    }
                }
            }
            if let selected, let port = snapshot.ports.first(where: { $0.id == selected }),
               let slot = layout.positions[port.id] {
                let names = snapshot.devices.filter { $0.portID == selected }.map(\.name)
                let origin = calibration.manual[selected] == nil ? "系统报告" : "手动校准"
                Text([slot.label, origin, port.label, port.protocolName, USBCFormat.power(port.watts)]
                        .joined(separator: " · ")).font(.callout)
                if !names.isEmpty { Text(names.joined(separator: "、")).font(.caption).textSelection(.enabled) }
            }
            let unmapped = snapshot.ports.filter { layout.positions[$0.id] == nil }
            if !unmapped.isEmpty {
                Text("待定位 · " + unmapped.map(\.label).joined(separator: "、")).font(.caption)
            }
            if editing {
                Divider()
                Text("对照设备连接变化选择位置。手动位置优先，同一位置只能分配一次。")
                    .font(.callout).foregroundStyle(.secondary)
                if snapshot.ports.isEmpty { Text("暂未读到可校准的接口。").foregroundStyle(.secondary) }
                ForEach(snapshot.ports) { port in
                    HStack {
                        Text(port.label).fontWeight(.medium)
                        Text(port.isConnected || port.isSourcing ? "使用中" : "未检测到连接")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker(port.label, selection: Binding<USBPortPosition?>(
                            get: { calibration.manual[port.id] },
                            set: { calibration.assign($0, to: port.id) }
                        )) {
                            Text("自动 · " + (port.reportedPosition?.label ?? "未知")).tag(nil as USBPortPosition?)
                            ForEach(layout.options, id: \.self) { slot in
                                Text(slot.label).tag(Optional(slot))
                                    .disabled(calibration.manual.contains { $0.key != port.id && $0.value == slot })
                            }
                        }.labelsHidden().frame(width: 150)
                    }
                }
                Button("恢复自动定位") { resetting = true }.disabled(calibration.manual.isEmpty)
                    .alert("清除本机接口校准？", isPresented: $resetting) {
                        Button("取消", role: .cancel) {}
                        Button("恢复自动定位", role: .destructive) { calibration.reset() }
                    }
            } else if !layout.visible.isEmpty {
                Text("位置来自系统或手动校准。点击插口查看详情。未映射的插口没有对应读数。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private func socket(_ slot: USBPortPosition, port: USBCPortMeasurement?) -> some View {
        let highlighted = port != nil && port?.id == selected
        let inUse = port.map { p in
            p.isConnected || p.isSourcing || snapshot.devices.contains { $0.portID == p.id }
        } ?? false
        return Button {
            selected = highlighted ? nil : port?.id
        } label: {
            VStack(spacing: 4) {
                Capsule().strokeBorder(inUse ? Color.teal : .secondary, lineWidth: 2)
                    .frame(width: 26, height: 10)
                Text(slot.label + " · " + (port?.label ?? "未映射")).font(.caption.weight(.medium))
                if let port {
                    Text(inUse ? "使用中 · " + USBCFormat.power(port.watts) : "未检测到连接")
                        .monospacedDigit().font(.caption2).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, minHeight: 62)
                .background(highlighted ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(port == nil)
    }
}
