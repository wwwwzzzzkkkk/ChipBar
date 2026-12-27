import Foundation
import Combine
import ChipBarCore
import IOKit
import SystemConfiguration

struct ConnectionSpeed: Identifiable, Sendable {
    let id: String
    let displayName: String
    let portID: String?
    let disk: Bool
    let incoming: Double?
    let outgoing: Double?
}

/// One counter baseline for both USB views. Discard it across invisible periods.
@MainActor final class USBTransferModel: ObservableObject {
    @Published private(set) var rows: [ConnectionSpeed] = []
    private var task: Task<Void, Never>?
    var active: Bool { task != nil }

    func setActive(_ visible: Bool) {
        guard visible != active else { return }
        guard visible else {
            task?.cancel()
            task = nil
            rows = []
            return
        }
        task = Task { [weak self] in
            let sampler = ConnectionSpeedSampler()
            while !Task.isCancelled {
                let next = await sampler.sample()
                guard !Task.isCancelled, self != nil else { return }
                if !next.isEmpty || self?.rows.isEmpty == false { self?.rows = next }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    deinit { task?.cancel() }
}

/// Scoped to the visible port list. Each row has its own counter baseline.
actor ConnectionSpeedSampler {
    private let diskSampler = DiskActivitySampler()
    private var network = NetworkActivity()

    func sample() async -> [ConnectionSpeed] {
        let disks = await diskSampler.sampleAll(includeVolumes: true)
        let sockets = PortTopology.controllerSockets()
        let prefs = SCPreferencesCreate(nil, "ChipBar" as CFString, nil)
        let store = SCDynamicStoreCreate(nil, "ChipBar" as CFString, nil, nil)
        var displayNames: [String: String] = [:]
        if let prefs, let set = SCNetworkSetCopyCurrent(prefs),
           let services = SCNetworkSetCopyServices(set) as? [SCNetworkService] {
            for service in services {
                guard let interface = SCNetworkServiceGetInterface(service),
                      let label = SCNetworkServiceGetName(service) as String? else { continue }
                let type = SCNetworkInterfaceGetInterfaceType(interface) as String?
                if let id = SCNetworkInterfaceGetBSDName(interface) as String? {
                    let linkKey = SCDynamicStoreKeyCreateNetworkInterfaceEntity(nil, kSCDynamicStoreDomainState,
                                                                                id as CFString, kSCEntNetLink)
                    let link = store.flatMap { SCDynamicStoreCopyValue($0, linkKey) as? [String: Any] }
                    if link?[kSCPropNetLinkActive as String] as? Bool == true {
                        if type == kSCNetworkInterfaceTypeIEEE80211 as String {
                            displayNames[id] = "Wi-Fi"
                        } else if type == kSCNetworkInterfaceTypeEthernet as String {
                            let adapter = label.contains("(" + id + ")")
                            displayNames[id] = adapter ? ChipBarLocale.choose("Wired adapter", "有线网卡")
                                : ChipBarLocale.choose("Ethernet", "有线网络")
                        }
                    }
                }
                // VPN services can expose the live tunnel name only in their IP state.
                if let store, let serviceID = SCNetworkServiceGetServiceID(service) {
                    for entity in [kSCEntNetIPv4, kSCEntNetIPv6] {
                        let key = SCDynamicStoreKeyCreateNetworkServiceEntity(nil, kSCDynamicStoreDomainState,
                                                                             serviceID, entity)
                        let state = SCDynamicStoreCopyValue(store, key) as? [String: Any]
                        if let id = state?["InterfaceName"] as? String, id.hasPrefix("utun"), label != id {
                            displayNames[id] = "VPN · " + label
                        }
                    }
                }
            }
        }
        // Resolve physical paths only for visible links or a live bridge member.
        var bridgePorts: [String: String] = [:]
        let counters = NetworkMonitor.counters(allInterfaces: true) ?? [:]
        if let prefs, let bridges = SCPreferencesPathGetValue(prefs, "/VirtualNetworkInterfaces/Bridge" as CFString) as? [String: [String: Any]],
           let store {
            for (bridge, config) in bridges {
                guard counters[bridge] != nil, let members = config["Interfaces"] as? [String] else { continue }
                var active: [String: Bool] = [:]
                for member in members {
                    let key = SCDynamicStoreKeyCreateNetworkInterfaceEntity(nil, kSCDynamicStoreDomainState,
                                                                            member as CFString, kSCEntNetLink)
                    let link = SCDynamicStoreCopyValue(store, key) as? [String: Any]
                    active[member] = link?[kSCPropNetLinkActive as String] as? Bool
                }
                for member in members { displayNames.removeValue(forKey: member) }
                guard active.values.contains(true) else { continue }
                let options = config["Options"] as? [String: Any]
                displayNames[bridge] = options?["__AUTO__"] as? String == "thunderbolt-bridge"
                    ? ChipBarLocale.choose("Mac-to-Mac via Thunderbolt", "Mac 间雷雳传输")
                    : ChipBarLocale.choose("Bridged network", "桥接网络")
                bridgePorts[bridge] = Self.bridgePort(members: members, active: active) {
                    PortTopology.port(forBSDName: $0, sockets: sockets)
                }
            }
        }
        let visible = counters.filter { displayNames[$0.key] != nil }
        _ = network.update(visible, at: ProcessInfo.processInfo.systemUptime)
        var rows = disks.external.sorted().map { id in
            let volumes = disks.volumes[id, default: []].map(\.name).joined(separator: "、")
            let name = volumes.isEmpty ? disks.deviceNames[id] ?? id : volumes
            let rate = disks.rates[id]
            let title = ChipBarLocale.choose("External drive", "外接硬盘")
                + (name.isEmpty || name == id ? "" : " · " + name)
            return ConnectionSpeed(id: id, displayName: title, portID: PortTopology.port(forBSDName: id, sockets: sockets),
                                   disk: true, incoming: rate.map { $0.readMB * 1_000_000 },
                                   outgoing: rate.map { $0.writeMB * 1_000_000 })
        }
        for id in visible.keys.sorted() {
            guard let title = displayNames[id] else { continue }
            let rate = network.interfaceRates[id]
            let port = bridgePorts[id] ?? PortTopology.port(forBSDName: id, sockets: sockets)
            rows.append(ConnectionSpeed(id: id, displayName: title, portID: port,
                                        disk: false, incoming: rate?.download, outgoing: rate?.upload))
        }
        return rows
    }

    /// A bridge total belongs to one cable only when every member's state is known.
    static func bridgePort(members: [String], active: [String: Bool], resolve: (String) -> String?) -> String? {
        guard members.allSatisfy({ active[$0] != nil }) else { return nil }
        let live = members.filter { active[$0] == true }
        return live.count == 1 ? resolve(live[0]) : nil
    }
}

private enum PortTopology {
    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func onAncestor<T>(_ entry: io_registry_entry_t, find: (io_registry_entry_t) -> T?) -> T? {
        var current = entry
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }
        for _ in 0..<48 {
            if let value = find(current) { return value }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            IOObjectRelease(current)
            current = parent
        }
        return nil
    }

    private static func socket(_ entry: io_registry_entry_t) -> String? {
        guard IOObjectConformsTo(entry, "IOThunderboltPort") != 0 else { return nil }
        let value = property(entry, "Socket ID")
        let number = (value as? String).flatMap(Int.init) ?? (value as? NSNumber)?.intValue
        return USBCPowerReader.portIdentifier(number: number, controllerUUID: nil)
    }

    private static func controllerID(_ entry: io_registry_entry_t) -> UInt64? {
        guard IOObjectConformsTo(entry, "IOThunderboltController") != 0 else { return nil }
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS ? id : nil
    }

    static func controllerSockets() -> [UInt64: Set<String>] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOThunderboltPort"), &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var sockets: [UInt64: Set<String>] = [:]
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            if let port = socket(entry), let controller = onAncestor(entry, find: controllerID) {
                sockets[controller, default: []].insert(port)
            }
        }
        return sockets
    }

    static func port(forBSDName name: String, sockets: [UInt64: Set<String>]) -> String? {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        if let usb = USBCPowerReader.physicalPortName(of: entry) { return usb }
        return onAncestor(entry) { node in
            if let linkedID = property(node, "Thunderbolt Entry ID") as? NSNumber {
                let linked = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(linkedID.uint64Value))
                if linked != 0 {
                    defer { IOObjectRelease(linked) }
                    if let port = onAncestor(linked, find: socket) { return port }
                }
            }
            if let id = controllerID(node), let ports = sockets[id], ports.count == 1 { return ports.first }
            return nil
        }
    }
}
