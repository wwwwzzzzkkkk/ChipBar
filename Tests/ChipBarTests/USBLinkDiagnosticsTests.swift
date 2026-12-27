import Foundation
import Testing
@testable import ChipBar

struct USBLinkDiagnosticsTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(_ speed: Double?, port: String = "A", id: String? = "private-serial",
                          mode: Set<String> = ["USB3"], duplicate: Bool = false) -> USBCPowerSnapshot {
        let socket = USBCPortMeasurement(id: port, label: "USB-C 1", number: 1, isConnected: true,
            protocolName: "USB-C", maximumGbps: 80, currentGbps: 40, voltage: nil, current: nil,
            watts: nil, activeTransports: mode)
        let device = USBCDeviceLink(id: 1, name: "SSD", portID: port, linkGbps: speed, deviceIdentity: id)
        return .init(ports: [socket], devices: duplicate ? [device, device] : [device])
    }

    @Test func confirmedPeakSurvivesReconnectWithoutPromotingTransientSpikes() {
        var d = USBLinkDiagnostics()
        func feed(_ s: Double?, _ n: Double) -> [USBLinkComparison] {
            d.update(snapshot(s), at: start.addingTimeInterval(n))
        }
        #expect(feed(10, 0).isEmpty)
        #expect(feed(10, 3).first?.best == 10)
        #expect(feed(40, 6).isEmpty)
        #expect(feed(nil, 9).isEmpty)
        #expect(feed(5, 12).isEmpty)
        let row = feed(5, 15).first
        #expect(row?.best == 10 && row?.slower == true)
        #expect(feed(5, 40).isEmpty)
        #expect(feed(5, 43).first?.slower == true)
        d.interrupt()
        #expect(feed(5, 46).isEmpty)
        #expect(feed(5, 49).first?.best == 10)
    }

    @Test func unrelatedAndAmbiguousReadingsNeverTriggerDiagnosis() {
        var d = USBLinkDiagnostics()
        var n = 0.0
        func pair(_ input: USBCPowerSnapshot) -> USBLinkComparison? {
            _ = d.update(input, at: start.addingTimeInterval(n))
            defer { n += 6 }
            return d.update(input, at: start.addingTimeInterval(n + 3)).first
        }
        #expect(pair(snapshot(10))?.best == 10)
        #expect(pair(snapshot(5, mode: ["USB2"]))?.slower == false)
        #expect(pair(snapshot(5, port: "B"))?.slower == false)
        #expect(pair(snapshot(5, id: "second"))?.slower == false)
        #expect(pair(snapshot(5, id: nil)) == nil)
        #expect(pair(snapshot(5, mode: [])) == nil)
        #expect(pair(snapshot(.nan)) == nil)
        #expect(pair(snapshot(5))?.slower == true)
        #expect(pair(snapshot(5, duplicate: true)) == nil)
        #expect(pair(snapshot(5))?.slower == false)
    }

    @MainActor @Test func optInDelayRecoveryAndReset() {
        let store = AnalysisStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.alerts = true
        store.threshold = 3
        func feed(_ speed: Double?, _ time: Double) {
            store.observeUSB(snapshot(speed), at: start.addingTimeInterval(time))
        }
        feed(10, 0); feed(10, 3)
        feed(5, 6); feed(5, 9); feed(5, 12)
        #expect(store.usbComparisons.first?.slower == true)
        #expect(store.alertText.isEmpty)
        store.usbSpeedAlerts = true
        feed(5, 15)
        #expect(store.alertText.isEmpty)
        feed(5, 18)
        #expect(store.alertText.contains("连接降速"))
        #expect(!store.alertText.contains("private-serial"))
        store.alertText = ""
        feed(10, 21)
        #expect(store.alertText.isEmpty)
        feed(10, 24)
        #expect(store.alertText.contains("已恢复"))
        store.alertText = ""
        feed(5, 27); feed(5, 30); feed(5, 33)
        #expect(store.alertText.isEmpty)
        store.resetUSBComparison()
        feed(5, 36); feed(5, 39)
        #expect(store.usbComparisons.first?.best == 5)
        #expect(!store.usbLog.isEmpty)
    }

    @MainActor @Test func disappearanceDoesNotAnnounceRecovery() {
        let store = AnalysisStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.alerts = true
        store.usbSpeedAlerts = true
        store.threshold = 3
        for (index, speed) in [10.0, 10, 5, 5, 5].enumerated() {
            store.observeUSB(snapshot(speed), at: start.addingTimeInterval(Double(index * 3)))
        }
        #expect(store.alertText.contains("连接降速"))
        store.alertText = ""
        store.observeUSB(.init(), at: start.addingTimeInterval(15))
        store.observeUSB(snapshot(10), at: start.addingTimeInterval(18))
        store.observeUSB(snapshot(10), at: start.addingTimeInterval(21))
        #expect(store.alertText.isEmpty)
    }

    @Test func memoryIsBounded() {
        var d = USBLinkDiagnostics()
        for index in 0..<160 {
            _ = d.update(snapshot(5, id: String(index)), at: start.addingTimeInterval(Double(index)))
        }
        #expect(d.count == 128)
    }
}
