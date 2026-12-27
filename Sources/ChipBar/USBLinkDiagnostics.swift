import Foundation

/// No serial numbers leave the in-memory lookup. The view gets a random ID per baseline.
struct USBLinkComparison: Identifiable, Equatable {
    let id: UUID
    let portID: String
    let portLabel: String
    let name: String
    let speed: Double
    let best: Double
    var slower: Bool { speed < best }

    var rates: String {
        ChipBarLocale.choose("Now ", "当前 ") + USBCFormat.speed(speed)
            + ChipBarLocale.choose(" · Session best ", " · 本次最高 ") + USBCFormat.speed(best)
    }
}

/// A single transient speed report cannot establish a record or trigger a diagnosis.
struct USBLinkDiagnostics {
    private struct Key: Hashable {
        let identity: String
        let port: String
        let transports: Set<String>
    }

    private struct Baseline {
        let id = UUID()
        var best: Double?
        var lastSeen: Date
        var recent: Double?
    }

    private var baselines: [Key: Baseline] = [:]
    private var active: Set<Key> = []
    private(set) var continuousIDs = Set<UUID>()
    var count: Int { baselines.count }

    mutating func interrupt() { active.removeAll(); continuousIDs.removeAll() }

    mutating func update(_ snapshot: USBCPowerSnapshot, at now: Date) -> [USBLinkComparison] {
        let groups = Dictionary(grouping: snapshot.devices, by: \.deviceIdentity)
        var current = Set<Key>()
        continuousIDs.removeAll(keepingCapacity: true)
        var comparisons: [USBLinkComparison] = []
        for (identity, devices) in groups {
            guard let identity, !identity.isEmpty else { continue }
            guard devices.count == 1, let device = devices.first else {
                // A duplicated serial cannot distinguish devices, even after one disappears.
                baselines = baselines.filter { $0.key.identity != identity }
                continue
            }
            guard let port = snapshot.ports.first(where: { $0.id == device.portID }),
                  port.isConnected, !port.activeTransports.isEmpty,
                  let speed = device.linkGbps, speed.isFinite, speed > 0 else { continue }

            let key = Key(identity: identity, port: port.id, transports: port.activeTransports)
            var entry = baselines[key] ?? Baseline(lastSeen: now)
            let elapsed = now.timeIntervalSince(entry.lastSeen)
            let continuous = active.contains(key) && elapsed > 0 && elapsed <= USBPowerSession.maxGap
            if continuous { continuousIDs.insert(entry.id) }
            if continuous && entry.recent == speed {
                let best = max(entry.best ?? speed, speed)
                entry.best = best
                comparisons.append(USBLinkComparison(id: entry.id, portID: port.id, portLabel: port.label,
                    name: device.name, speed: speed, best: best))
            }
            entry.lastSeen = now
            entry.recent = speed
            baselines[key] = entry
            current.insert(key)
        }
        active = current
        if baselines.count > 128 {
            let oldest = baselines.sorted { $0.value.lastSeen < $1.value.lastSeen }
            for item in oldest.prefix(baselines.count - 128) { baselines[item.key] = nil }
        }
        return comparisons.sorted {
            if $0.slower != $1.slower { return $0.slower }
            if $0.portID != $1.portID { return $0.portID < $1.portID }
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}
