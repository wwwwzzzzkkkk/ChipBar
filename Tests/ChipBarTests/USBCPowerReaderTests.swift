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
}
