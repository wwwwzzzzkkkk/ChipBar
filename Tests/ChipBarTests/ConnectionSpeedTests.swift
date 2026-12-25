import Testing
@testable import ChipBar

struct ConnectionSpeedTests {
    @Test func bridgeTotalRequiresOneKnownActiveMember() {
        let members = ["en2", "en7"]
        let ports = ["en2": "Port-USB-C@1", "en7": "Port-USB-C@2"]
        #expect(ConnectionSpeedSampler.bridgePort(members: members, active: ["en2": false, "en7": true], resolve: { ports[$0] }) == "Port-USB-C@2")
        for states in [["en2": true], ["en2": false, "en7": false], ["en2": true, "en7": true]] {
            #expect(ConnectionSpeedSampler.bridgePort(members: members, active: states, resolve: { ports[$0] }) == nil)
        }
    }
}
