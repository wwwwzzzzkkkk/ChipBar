import Foundation
import ChipBarCore
import IOKit
import SystemConfiguration

struct ConnectionSpeed: Identifiable, Sendable {
    let id: String
    let name: String
    let portID: String?
    let disk: Bool
    let incoming: Double?
    let outgoing: Double?
}

/// Scoped to the visible port list. Each row has its own counter baseline.
actor ConnectionSpeedSampler {
    private let diskSampler = DiskActivitySampler()
    private var network = NetworkActivity()

    func sample() async -> [ConnectionSpeed] {
        let disks = await diskSampler.sampleAll(includeVolumes: true)
        let counters = NetworkMonitor.counters(allInterfaces: true) ?? [:]
        _ = network.update(counters, at: ProcessInfo.processInfo.systemUptime)
        let sockets = PortTopology.controllerSockets()
        let prefs = SCPreferencesCreate(nil, "ChipBar" as CFString, nil)
        var names: [String: String] = [:]
        for interface in SCNetworkInterfaceCopyAll() as! [SCNetworkInterface] {
            if let id = SCNetworkInterfaceGetBSDName(interface) as String? {
                names[id] = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
            }
        }
        if let prefs, let set = SCNetworkSetCopyCurrent(prefs),
           let services = SCNetworkSetCopyServices(set) as? [SCNetworkService] {
            for service in services {
                if let interface = SCNetworkServiceGetInterface(service),
                   let id = SCNetworkInterfaceGetBSDName(interface) as String?,
                   let label = SCNetworkServiceGetName(service) as String? {
                    names[id] = label
                }
            }
        }
        var ports: [String: String] = [:]
        for id in counters.keys {
            ports[id] = PortTopology.port(forBSDName: id, sockets: sockets)
        }
        if let prefs, let bridges = SCPreferencesPathGetValue(prefs, "/VirtualNetworkInterfaces/Bridge" as CFString) as? [String: [String: Any]],
           let store = SCDynamicStoreCreate(nil, "ChipBar" as CFString, nil, nil) {
            for (bridge, config) in bridges {
                guard let members = config["Interfaces"] as? [String] else { continue }
                var active: [String: Bool] = [:]
                for member in members {
                    let key = SCDynamicStoreKeyCreateNetworkInterfaceEntity(nil, kSCDynamicStoreDomainState,
                                                                            member as CFString, kSCEntNetLink)
                    let link = SCDynamicStoreCopyValue(store, key) as? [String: Any]
                    active[member] = link?[kSCPropNetLinkActive as String] as? Bool
                }
                ports[bridge] = Self.bridgePort(members: members, active: active, ports: ports)
            }
        }
        var rows = disks.external.sorted().map { id in
            let volumes = disks.volumes[id, default: []].map(\.name).joined(separator: "、")
            let name = volumes.isEmpty ? disks.deviceNames[id] ?? id : volumes
            let rate = disks.rates[id]
            return ConnectionSpeed(id: id, name: name, portID: PortTopology.port(forBSDName: id, sockets: sockets),
                                   disk: true, incoming: rate.map { $0.readMB * 1_000_000 },
                                   outgoing: rate.map { $0.writeMB * 1_000_000 })
        }
        let ordered = counters.keys.sorted { lhs, rhs in
            if (names[lhs] != nil) != (names[rhs] != nil) { return names[lhs] != nil }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        for id in ordered {
            let rate = network.interfaceRates[id]
            rows.append(ConnectionSpeed(id: id, name: names[id] ?? id, portID: ports[id],
                                        disk: false, incoming: rate?.download, outgoing: rate?.upload))
        }
        return rows
    }

    /// A bridge total belongs to one cable only when every member's state is known.
    static func bridgePort(members: [String], active: [String: Bool], ports: [String: String]) -> String? {
        guard members.allSatisfy({ active[$0] != nil }) else { return nil }
        let live = members.filter { active[$0] == true }
        return live.count == 1 ? ports[live[0]] : nil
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
