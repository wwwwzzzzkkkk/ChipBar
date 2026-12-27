import Testing
@testable import ChipBar

struct USBCPowerReaderTests {
    private func port(_ id: String, watts: Double?) -> USBCPortMeasurement {
        USBCPortMeasurement(
            id: id, label: id, number: nil,
            isConnected: true, protocolName: "USB 3.x",
            maximumGbps: 10, currentGbps: nil,
            voltage: nil, current: nil, watts: watts
        )
    }

    @Test func normalizedUUIDRejectsMissingOrMalformedIdentifiers() {
        #expect(USBCPowerReader.normalisedUUID(nil) == nil)
        #expect(USBCPowerReader.normalisedUUID("invalid") == nil)
        #expect(USBCPowerReader.normalisedUUID("B918D52A-F329-3551-66A6-2B5FDC393D64")
            == "b918d52af329355166a62b5fdc393d64")
    }

    @Test func physicalPortIdentityUsesRegistryLocationRatherThanSharedEntryName() {
        // The registry entry name is "Port-USB-C" for every socket;
        // the @N location and/or HPM UUID disambiguate connectors.
        #expect(USBCPowerReader.portIdentifier(number: 1, controllerUUID: nil)
            == "Port-USB-C@1")
        #expect(USBCPowerReader.portIdentifier(number: 3, controllerUUID: nil)
            == "Port-USB-C@3")
        #expect(USBCPowerReader.portIdentifier(number: 10, controllerUUID: nil)
            == "Port-USB-C@a")
        #expect(USBCPowerReader.portIdentifier(number: nil, controllerUUID: "abc123")
            == "Port-USB-C-abc123")
        #expect(USBCPowerReader.portIdentifier(number: nil, controllerUUID: nil) == nil)
    }

    @Test func outputSumExcludesUnavailableMeasurements() {
        let sample = USBCPowerSnapshot(ports: [
            port("a", watts: 6.24), port("b", watts: 3.07),
            port("unknown", watts: nil)
        ])
        #expect(abs((sample.totalWatts ?? 0) - 9.31) < 0.001)
        #expect(sample.sourcingPorts.map(\.id) == ["a", "b"])
        #expect(USBCPowerSnapshot(ports: [port("a", watts: nil)]).totalWatts == nil)
        #expect(USBCPowerSnapshot(ports: [port("a", watts: 0)]).totalWatts == 0)
    }

    @Test func deviceRatesStayOnTheirOwnLinksAndUnmappedTransfersRemainVisible() {
        let snapshot = USBCPowerSnapshot(ports: [port("a", watts: 2.5)], devices: [
            USBCDeviceLink(id: 1, name: "Hub", portID: "a", linkGbps: 10),
            USBCDeviceLink(id: 2, name: "Mouse", portID: "a", linkGbps: 0.012),
            USBCDeviceLink(id: 3, name: "Other", portID: "gone", linkGbps: nil)
        ])
        let rates = [
            ConnectionSpeed(id: "disk1", displayName: "SSD", portID: "a", disk: true, incoming: 1200, outgoing: 0),
            ConnectionSpeed(id: "en0", displayName: "Wi-Fi", portID: nil, disk: false, incoming: 0, outgoing: 0)
        ]
        let links = USBConnections(snapshot: snapshot, speeds: rates)
        #expect(links.devices["a"]?.compactMap(\.linkGbps) == [10, 0.012])
        #expect(links.active.first?.currentGbps == nil)
        #expect(links.devices[nil]?.map(\.id) == [3])
        #expect(links.rates["a"]?.map(\.id) == ["disk1"])
        #expect(links.rates[nil]?.map(\.id) == ["en0"])
    }

    @Test func hubLinksRespectDirectParentAndKeepIndependentRates() {
        let devices: [USBCDeviceLink] = [
            .init(id: 1, name: "Hub", portID: "a", linkGbps: 5, hubID: 100),
            .init(id: 2, name: "Hub", portID: "a", linkGbps: 5, hubID: 200, parentHubID: 100),
            .init(id: 3, name: "Drive", portID: "a", linkGbps: 10, parentHubID: 100),
            .init(id: 4, name: "Drive", portID: "a", linkGbps: 10, parentHubID: 200),
            .init(id: 5, name: "Hub", portID: "a", linkGbps: nil, parentHubID: 999)
        ]
        let keys = USBDeviceGroup.grouped(devices).map(\.id)
        #expect(keys.map(\.hub) == [1, 2, nil, nil, nil])
        #expect(keys.map(\.parent) == [nil, 1, 1, 2, nil])
        #expect(keys.map(\.gbps) == [5, 5, 10, 10, nil])
    }

    @Test func sameNameWithDifferentLinkRatesRemainsDistinct() {
        let devices = [10.0, 0.48, 10.0].enumerated().map { index, speed in
            USBCDeviceLink(id: index, name: "Hub", portID: "a", linkGbps: speed)
        }
        let groups = USBDeviceGroup.grouped(devices)
        #expect(groups.map(\.count) == [2, 1])
        #expect(groups.map(\.id.gbps) == [10, 0.48])
    }

    @Test func linkLabelsKeepCapabilitySeparateFromAchievedRate() {
        #expect(USBCFormat.speed(nil) == ChipBarLocale.choose("Unavailable", "未提供"))
        #expect(USBCFormat.speed(0.0015) == "1.5 Mb/s")
        #expect(USBCFormat.speed(0.48) == "480 Mb/s")
        #expect(USBCFormat.speed(40) == "40 Gb/s")
        #expect(USBCFormat.watts(nil, precision: 2) == "—")
    }

    @Test func measuredOutputsIncludeZeroButNeverAssumeMissingIsZero() {
        let snapshot = USBCPowerSnapshot(ports: [port("a", watts: 0), port("b", watts: nil)])
        #expect(snapshot.partialPower)
        #expect(snapshot.measuredCount == 1)
        #expect(!USBCPowerSnapshot(ports: [port("a", watts: nil)]).partialPower)
        #expect(!USBCPowerSnapshot(ports: [port("a", watts: 0)]).partialPower)
        #expect(USBCFormat.power(nil) != USBCFormat.power(0))
        #expect(USBCFormat.power(0) == "0.00 W")
    }

    @Test func deviceTreeOrdersChildrenAndResistsBrokenParentLinks() {
        let rows = USBTreeRow.rows([
            .init(id: 1, name: "Audio", portID: "a", linkGbps: 0.012, parentHubID: 2),
            .init(id: 2, name: "Nested", portID: "a", linkGbps: 0.48, hubID: 2, parentHubID: 1),
            .init(id: 3, name: "Root", portID: "a", linkGbps: 10, hubID: 1),
            .init(id: 4, name: "Loop", portID: "a", linkGbps: nil, hubID: 3, parentHubID: 3)
        ])
        #expect(rows.map(\.id.name) == ["Root", "Nested", "Audio", "Loop"])
        #expect(rows.map(\.depth) == [0, 1, 2, 0])
        #expect(rows.map(\.id.gbps) == [10, 0.48, 0.012, nil])
    }

    @Test func onlyUnmappedDrivesAppearOutsidePortCards() {
        let items = [
            ConnectionSpeed(id: "en0", displayName: "Wi-Fi", portID: nil, disk: false, incoming: nil, outgoing: nil),
            ConnectionSpeed(id: "disk2", displayName: "SSD", portID: nil, disk: true, incoming: nil, outgoing: nil)
        ]
        #expect(USBConnections(snapshot: .init(), speeds: items).unmappedDisks.map(\.id) == ["disk2"])
    }

    @MainActor @Test func transferSamplingFollowsBothConsumersAndPause() {
        let monitor = Monitor(start: false)
        monitor.analysisWindowVisible = true
        monitor.analysisUSBPage = true
        #expect(monitor.usbTransfers.active)
        monitor.needsPowerUSBDevices = true
        monitor.setDashboardVisible(true)
        monitor.analysisWindowVisible = false
        #expect(monitor.usbTransfers.active)
        monitor.togglePause()
        #expect(!monitor.usbTransfers.active)
        monitor.togglePause()
        #expect(monitor.usbTransfers.active)
        monitor.needsPowerUSBDevices = false
        #expect(!monitor.usbTransfers.active)
        monitor.stop(forQuit: true)
    }
}
