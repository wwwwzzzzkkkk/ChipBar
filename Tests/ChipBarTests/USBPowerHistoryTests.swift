import Testing
@testable import ChipBar

struct USBPowerHistoryTests {
    private func port(_ id: String, watts: Double?, connected: Bool = true) -> USBCPortMeasurement {
        USBCPortMeasurement(id: id, label: id, number: nil, isConnected: connected,
                            protocolName: "USB-C", maximumGbps: nil, currentGbps: nil,
                            voltage: nil, current: nil, watts: watts)
    }

    @Test func independentPortsAndReconnect() throws {
        var history = USBPowerHistory()
        let snapshot = USBCPowerSnapshot(ports: [port("a", watts: 10), port("b", watts: 0)])
        for second in stride(from: 0, through: 360, by: 3) {
            history.record(snapshot, at: Double(second))
        }
        let first = try #require(history.sessions["a"])
        #expect(first.elapsed == 360)
        #expect(first.average == 10)
        #expect(first.wattHours == 1)
        #expect(history.sessions["b"]?.wattHours == 0)
        history.record(.init(ports: [port("a", watts: 0, connected: false), port("b", watts: 0)]), at: 363)
        #expect(history.sessions["a"] == nil)
        history.record(snapshot, at: 366)
        #expect(history.sessions["a"]?.elapsed == 0)
        #expect(history.sessions["a"]?.wattHours == nil)
        #expect(history.sessions["b"]?.elapsed == 366)
        history.record(.init(), at: 369)
        #expect(history.sessions.isEmpty)
    }

    @Test func onlyAdjacentValidSamplesIntegrate() {
        var session = USBPowerSession(at: 0)
        session.append(2, at: 0)
        session.append(6, at: 3)
        session.append(99, at: 3)
        session.append(nil, at: 6)
        session.append(100, at: 9)
        session.append(-1, at: 12)
        session.append(.nan, at: 15)
        session.append(0, at: 18)
        session.append(4, at: 20)
        #expect(session.joules == 16)
        #expect(session.validSeconds == 5)
        #expect(session.average == 3.2)
        #expect(session.peak == 100)
        #expect(session.points.count == 8)
        session.append(8, at: 26)
        #expect(session.elapsed == 0)
        #expect(session.wattHours == nil)
        #expect(session.peak == 8)
    }

    @Test func chartRolloverRetainsWholeSessionTotals() {
        var session = USBPowerSession(at: 0)
        for second in stride(from: 0, through: 7200, by: 3) {
            session.append(2, at: Double(second))
        }
        #expect(session.points.count == 1201)
        #expect(session.points.first?.time == 3600)
        #expect(session.elapsed == 7200)
        #expect(session.wattHours == 4)
    }

    @Test func onlyMeasuredOrIdentifiedPortsHaveSessions() {
        var history = USBPowerHistory()
        history.record(.init(ports: [port("a", watts: nil, connected: false),
                                     port("b", watts: 2, connected: false),
                                     port("c", watts: nil, connected: false)],
                             devices: [.init(id: 1, name: "Hub", portID: "c", linkGbps: nil)]), at: 0)
        #expect(history.sessions["a"] == nil)
        #expect(history.sessions["b"]?.peak == 2)
        #expect(history.sessions["c"]?.peak == nil)
        #expect(history.sessions.count == 2)
        #expect(USBPowerDisclosure.energy(0.000004) == "<0.001 Wh")
        #expect(USBPowerDisclosure.energy(0) == "0.000 Wh")
        #expect(USBPowerDisclosure.duration(3605) == "01:00:05")
    }
}
