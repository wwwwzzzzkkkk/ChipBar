import Foundation
import XCTest
import Testing
@testable import ChipBarCore

final class ClusterTelemetryTests: XCTestCase {
    private let secret = Data(repeating: 0x31, count: 32)

    private func node(at date: Date = Date()) -> ClusterNodeReadout {
        ClusterNodeReadout(
            id: "node-a", name: "Mac mini", chip: "Apple M5 Pro",
            timestamp: date, cpu: 55, gpu: 16,
            memoryUsedGB: 12, memoryTotalGB: 24,
            chipWatts: 22, cpuTemperatureC: 60, fanRPM: 1450,
            tasks: [ClusterTaskReadout(
                id: "openfast-001", title: "OpenFAST case 001",
                state: "running", progress: nil)])
    }

    func testEncryptedRoundTripAndNoCommands() throws {
        let original = node()
        let framed = try ClusterSecureWire.seal(original, key: secret)
        XCTAssertGreaterThan(framed.count, 28)
        let count = framed.prefix(4).reduce(UInt32(0)) {
            ($0 << 8) | UInt32($1)
        }
        XCTAssertEqual(Int(count), framed.count - 4)
        let decoded = try ClusterSecureWire.open(
            Data(framed.dropFirst(4)), key: secret)
        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.name, original.name)
        XCTAssertEqual(decoded.chip, original.chip)
        XCTAssertEqual(decoded.cpu, original.cpu)
        XCTAssertEqual(decoded.fanRPM, 1450)
        XCTAssertEqual(decoded.tasks, original.tasks)
        XCTAssertEqual(Int(decoded.timestamp.timeIntervalSince1970),
                       Int(original.timestamp.timeIntervalSince1970))
        XCTAssertNil(decoded.tasks.first?.progress,
                     "An externally unreported progress must remain unknown")
    }

    func testFanRPMBackwardCompatibleWithLegacyNodes() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: encoder.encode(node())) as? [String: Any])
        json.removeValue(forKey: "fanRPM")
        let legacy = try JSONSerialization.data(withJSONObject: json)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let oldNode = try decoder.decode(ClusterNodeReadout.self, from: legacy)
        XCTAssertNil(oldNode.fanRPM)
        XCTAssertEqual(oldNode.cpu, 55)
        let bad = ClusterNodeReadout(
            id: "fan", name: "Mac", chip: "M1", timestamp: Date(),
            cpu: nil, gpu: nil, memoryUsedGB: nil, memoryTotalGB: nil,
            chipWatts: nil, cpuTemperatureC: nil, fanRPM: -.infinity, tasks: [])
        XCTAssertNil(bad.fanRPM)
    }

    func testWrongKeyAndTamperingFailAuthentication() throws {
        let framed = try ClusterSecureWire.seal(node(), key: secret)
        let ciphertext = Data(framed.dropFirst(4))
        XCTAssertThrowsError(try ClusterSecureWire.open(
            ciphertext, key: Data(repeating: 0x43, count: 32)))
        var tampered = ciphertext
        tampered[tampered.index(before: tampered.endIndex)] ^= 0x01
        XCTAssertThrowsError(try ClusterSecureWire.open(tampered, key: secret))
    }

    func testOldSnapshotsAreRejected() throws {
        let framed = try ClusterSecureWire.seal(
            node(at: Date().addingTimeInterval(-120)), key: secret)
        XCTAssertThrowsError(try ClusterSecureWire.open(
            Data(framed.dropFirst(4)), key: secret))
    }

    func testInvalidMeasurementsAndProgressAreNotInvented() {
        let task = ClusterTaskReadout(
            id: "case", title: "simulation", state: "running",
            progress: .infinity)
        XCTAssertNil(task.progress)
        let snapshot = ClusterNodeReadout(
            id: "id", name: "Mac", chip: "M1 Pro", timestamp: Date(),
            cpu: .nan, gpu: -4, memoryUsedGB: -1,
            memoryTotalGB: 16, chipWatts: .infinity,
            cpuTemperatureC: nil, tasks: [task])
        XCTAssertNil(snapshot.cpu)
        XCTAssertEqual(snapshot.gpu, 0)
        XCTAssertNil(snapshot.memoryUsedGB)
        XCTAssertNil(snapshot.chipWatts)
    }
}

struct ClusterBatteryTelemetryTests {
    @Test func sharesBatteryLevelAndDecodesLegacyNodes() throws {
        let now = Date()
        let node = ClusterNodeReadout(
            id: "laptop", name: "MacBook Pro", chip: "M1 Pro",
            timestamp: now, cpu: nil, gpu: nil, memoryUsedGB: nil,
            memoryTotalGB: nil, chipWatts: nil, cpuTemperatureC: nil,
            batteryPercent: 72, tasks: [])
        let key = Data(repeating: 0x31, count: 32)
        let frame = try ClusterSecureWire.seal(node, key: key)
        let decoded = try ClusterSecureWire.open(Data(frame.dropFirst(4)), key: key, now: now)
        #expect(decoded.batteryPercent == 72)

        var legacy = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(node)) as? [String: Any])
        legacy.removeValue(forKey: "batteryPercent")
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let legacyNode = try JSONDecoder().decode(ClusterNodeReadout.self, from: data)
        #expect(legacyNode.batteryPercent == nil)
    }

    @Test(arguments: [0.0, 100.0, -1.0, 101.0, Double.nan])
    func keepsChargeWithinPhysicalRange(_ percent: Double) {
        let node = ClusterNodeReadout(
            id: "laptop", name: "MacBook Pro", chip: "M1 Pro",
            timestamp: Date(), cpu: nil, gpu: nil, memoryUsedGB: nil,
            memoryTotalGB: nil, chipWatts: nil, cpuTemperatureC: nil,
            batteryPercent: percent, tasks: [])
        if (0...100).contains(percent) {
            #expect(node.batteryPercent == percent)
        } else {
            #expect(node.batteryPercent == nil)
        }
    }
}
