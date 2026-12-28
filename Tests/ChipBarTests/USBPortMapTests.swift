import Foundation
import Testing
@testable import ChipBar

struct USBPortMapTests {
    func port(_ id: String, position: USBPortPosition?) -> USBCPortMeasurement {
        USBCPortMeasurement(id: id, label: id, number: nil, isConnected: true, protocolName: "USB-C",
            maximumGbps: nil, currentGbps: nil, voltage: nil, current: nil, watts: nil,
            reportedPosition: position)
    }

    @Test func firmwareDataMustBeAnExplicitPosition() {
        #expect(USBPortPosition.decode(Data("back-middle\0".utf8)) == .backMiddle)
        #expect(USBPortPosition.decode("back-right") == .backRight)
        #expect(USBPortPosition.decode("Port-USB-C@2") == nil)
        #expect(USBPortPosition.decode(Data([0xff, 0])) == nil)
        #expect(USBPortPosition.decode(nil) == nil)
    }

    @Test func templatesNeverInferSocketOrderFromPortIDs() {
        let ports = [port("1", position: .backMiddle), port("2", position: .backLeft),
                     port("3", position: .backRight), port("4", position: nil)]
        for model in ["Mac16,10", "Mac16,11", "Mac17,16", "Mac18,5"] {
            let layout = USBPortLayout(model: model, ports: ports, manual: [:])
            #expect(layout.visible == [.frontLeft, .frontRight, .backLeft, .backMiddle, .backRight])
            #expect(layout.positions == ["1": .backMiddle, "2": .backLeft, "3": .backRight])
        }
        let unknown = USBPortLayout(model: "other", ports: ports, manual: [:])
        #expect(unknown.visible == [.backLeft, .backMiddle, .backRight])
        #expect(USBPortLayout(model: "other", ports: [port("1", position: nil)], manual: [:]).visible.isEmpty)
    }

    @Test func collisionsRemainUnassignedUnlessResolved() {
        let ports = [port("a", position: .backRight), port("b", position: .backRight)]
        #expect(USBPortLayout(model: "other", ports: ports, manual: [:]).positions.isEmpty)
        let manual = USBPortLayout(model: "other", ports: ports, manual: ["a": .backRight])
        #expect(manual.positions == ["a": .backRight])
        let moved = USBPortLayout(model: "other", ports: ports, manual: ["b": .leftFront])
        #expect(moved.positions == ["a": .backRight, "b": .leftFront])
        let unsupported = USBPortLayout(model: "Mac17,16", ports: ports, manual: ["b": .leftFront])
        #expect(unsupported.positions.isEmpty)
    }

    @MainActor @Test func calibrationIsScopedUniqueAndResettable() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func load(_ model: String = "Mac17,16") -> USBPortCalibration {
            USBPortCalibration(model: model, defaults: defaults)
        }
        let map = load()
        map.assign(.backLeft, to: "a")
        map.assign(.backLeft, to: "b")
        #expect(load().manual == ["a": .backLeft])
        #expect(load("Mac16,11").manual.isEmpty)
        map.assign(nil, to: "a")
        #expect(load().manual.isEmpty)
        map.assign(.frontLeft, to: "b")
        map.reset()
        #expect(load().manual.isEmpty)
    }
}
