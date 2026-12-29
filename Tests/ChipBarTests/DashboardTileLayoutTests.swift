import Foundation
import Testing
@testable import ChipBar

struct DashboardTileLayoutTests {
    @Test func readableLayoutPreservesClassicPreferences() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["gpu", "cpu"], forKey: DashboardTileLayoutModel.orderKey)
        defaults.set(["cluster"], forKey: DashboardTileLayoutModel.hiddenKey)
        let model = DashboardTileLayoutModel(defaults: defaults)
        let classic = model.arrangement
        #expect(!model.readable)
        model.setReadable(true)
        #expect(Array(model.visible.prefix(5)) == [.powerTrend, .cpu, .gpu, .memory, .ane])
        #expect(!model.visible.contains(.cluster))
        for tile in [DashboardTile.cpu, .gpu, .memory, .ane] {
            #expect(tile.span(readable: true) == 3)
        }
        model.setVisible(.storage, false)
        let restored = DashboardTileLayoutModel(defaults: defaults)
        #expect(restored.readable && !restored.visible.contains(.storage))
        restored.setReadable(false)
        #expect(restored.arrangement == classic)
        restored.setReadable(true)
        #expect(restored.arrangement == model.arrangement)
    }

    @Test func defaultLayoutUsesFullWidthForCluster() {
        let arrangement = DashboardTileArrangement()
        #expect(arrangement.visible == DashboardTile.allCases)
        #expect(DashboardTile.powerTrend.columns == 6)
        #expect(DashboardTile.cpu.columns == 2)
        #expect(DashboardTile.gpu.columns == 2)
        #expect(DashboardTile.memory.columns == 2)
        #expect(DashboardTile.cpuCores.columns == 6)
        #expect(DashboardTile.fan.columns == 3)
        #expect(DashboardTile.ane.columns == 3)
        #expect(DashboardTile.storage.columns == 6)
        #expect(DashboardTile.powerSupply.columns == 6)
        #expect(DashboardTile(rawValue: "applications") == nil)
        #expect(DashboardTile.cluster.columns == 6)
    }

    @Test func corruptOrOldPreferencesCannotLoseModulesOrDuplicateTiles() {
        let arrangement = DashboardTileArrangement(
            savedOrder: ["gpu", "applications", "gpu", "usbOutput", "unknown", "cpu"],
            savedHidden: ["ane", "applications", "ane", "unknown"])
        #expect(arrangement.order.count == DashboardTile.allCases.count)
        #expect(Set(arrangement.order).count == DashboardTile.allCases.count)
        #expect(arrangement.order.prefix(2) == [.gpu, .cpu])
        #expect(arrangement.hidden == [.ane])
    }

    @Test func draggingReordersAndNeighboringTilesFillOpenSlots() {
        var arrangement = DashboardTileArrangement()
        arrangement.move(.memory, before: .cpu)
        #expect(arrangement.visible[1] == .memory)
        #expect(arrangement.visible[2] == .cpu)
        #expect(arrangement.visible[3] == .gpu)
        arrangement.move(.powerTrend, before: .powerSupply)
        #expect(arrangement.visible.last == .cluster)
        #expect(arrangement.visible[arrangement.visible.count - 2] == .powerSupply)
        #expect(arrangement.visible[arrangement.visible.count - 3] == .powerTrend)
    }

    @Test func lastDropSlotMovesTileToExactEnd() {
        var arrangement = DashboardTileArrangement()
        arrangement.moveToEnd(.powerTrend)
        #expect(arrangement.visible.last == .powerTrend)
        #expect(arrangement.visible.first == .cpu)
        #expect(Set(arrangement.visible).count == DashboardTile.allCases.count)
    }

    @Test func longPressLiftAndLandingReturnToIdleState() {
        let suite = "chipbar.tile.motion.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DashboardTileLayoutModel(defaults: defaults)
        let initialHeightRevision = model.layoutRevision
        model.select(.cpu, reduceMotion: true)
        #expect(model.editing)
        #expect(model.highlighted == .cpu)
        #expect(model.layoutRevision == initialHeightRevision)
        // Selecting a tile must not refit the AppKit glass panel.
        model.beginDrag(.cpu, at: CGPoint(x: 40, y: 40), reduceMotion: true)
        #expect(model.dragging == .cpu)
        #expect(model.layoutRevision == initialHeightRevision)
        model.move(.cpu, before: .gpu)
        model.finishDrop(reduceMotion: true)
        #expect(model.dragging == nil)
        #expect(model.highlighted == nil)
        #expect(!model.editing)
        // Exiting edit mode must NOT cancel the landing animation.
        #expect(model.settling == .cpu)
        #expect(model.layoutRevision == initialHeightRevision + 1)
    }

    @Test func editModePressMovesWithCursorAndReflowsOnlyOnTargetChange() {
        let suite = "chipbar.tile.pointer.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DashboardTileLayoutModel(defaults: defaults)
        model.tileFrames = [
            .cpu: CGRect(x: 0, y: 0, width: 100, height: 90),
            .gpu: CGRect(x: 110, y: 0, width: 100, height: 90)
        ]
        let revision = model.layoutRevision
        model.editing = true
        #expect(model.layoutRevision == revision)
        model.trackPress(.cpu, point: CGPoint(x: 50, y: 45), reduceMotion: true)
        #expect(model.dragging == .cpu)
        #expect(model.pointer.location == CGPoint(x: 50, y: 45))
        model.trackPress(.cpu, point: CGPoint(x: 180, y: 45), reduceMotion: true)
        #expect(model.pointer.location == CGPoint(x: 180, y: 45))
        #expect(model.arrangement.visible[1] == .gpu)
        #expect(model.arrangement.visible[2] == .cpu)
        #expect(model.layoutRevision == revision)
        model.endPress(.cpu, reduceMotion: true)
        #expect(model.dragging == nil)
        #expect(model.pointer.draggedTile == nil)
        #expect(!model.editing)
        #expect(model.settling == .cpu)
        #expect(model.layoutRevision == revision + 1)
        let reloaded = DashboardTileLayoutModel(defaults: defaults)
        #expect(reloaded.visible[1] == .gpu)
        #expect(reloaded.visible[2] == .cpu)
    }

    @Test func shortPressDoesNotAccidentallyStartTheTileEditor() {
        let suite = "chipbar.tile.click.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DashboardTileLayoutModel(defaults: defaults)
        model.trackPress(.cpu, point: CGPoint(x: 30, y: 30), reduceMotion: true)
        model.endPress(.cpu, reduceMotion: true)
        #expect(!model.editing)
        #expect(model.dragging == nil)
    }

    @Test func visibilityCanBeChangedWithoutDestroyingSavedPosition() {
        var arrangement = DashboardTileArrangement()
        arrangement.move(.ane, before: .cpu)
        arrangement.setVisible(.ane, false)
        #expect(!arrangement.visible.contains(.ane))
        arrangement.setVisible(.ane, true)
        #expect(arrangement.visible[1] == .ane)
    }

    @MainActor @Test func scenesRestoreMenuAppearanceAndPreserveLegacyPreferences() throws {
        let suite = "chipbar.scenes.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let keys = ["menuMetric", "menuPixelBackgroundEnabled", "menuPixelOpacity"]
        let previous = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { UserDefaults.standard.set(value, forKey: key) }
            defaults.removePersistentDomain(forName: suite)
        }
        let monitor = Monitor(start: false, ssdDefaults: defaults)
        let layout = DashboardTileLayoutModel(defaults: defaults)
        monitor.menuMetric = .cpu
        monitor.menuPixelBackgroundEnabled = false
        monitor.menuPixelOpacity = 0.25
        layout.saveScene("日常", monitor: monitor)
        monitor.menuMetric = .gpu
        monitor.menuPixelBackgroundEnabled = true
        monitor.menuPixelOpacity = 0.75
        layout.move(.fan, before: .powerTrend)
        layout.setVisible(.storage, false)
        layout.saveScene("仿真", monitor: monitor)
        let restored = DashboardTileLayoutModel(defaults: defaults)
        restored.loadScene("日常", monitor: monitor)
        #expect(monitor.menuMetric == .cpu)
        #expect(!monitor.menuPixelBackgroundEnabled)
        #expect(monitor.menuPixelOpacity == 0.25)
        #expect(restored.visible.contains(.storage))
        restored.loadScene("仿真", monitor: monitor)
        #expect(monitor.menuMetric == .gpu)
        #expect(monitor.menuPixelBackgroundEnabled)
        #expect(monitor.menuPixelOpacity == 0.75)
        #expect(restored.visible.first == .fan)
        #expect(!restored.visible.contains(.storage))
        var legacy = try #require(defaults.dictionary(forKey: "scene.日常"))
        legacy.removeValue(forKey: "metric")
        legacy.removeValue(forKey: "pixelBackground")
        legacy["pixelOpacity"] = 2.0
        defaults.set(legacy, forKey: "scene.移动")
        restored.loadScene("移动", monitor: monitor)
        #expect(restored.visible.contains(.storage))
        #expect(monitor.menuMetric == .gpu)
        #expect(monitor.menuPixelBackgroundEnabled)
        #expect(monitor.menuPixelOpacity == 0.75)
    }

    @Test func layoutPersistsAndResetsInDedicatedDefaults() throws {
        let suite = "chipbar.tiles.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = DashboardTileLayoutModel(defaults: defaults)
        first.move(.fan, before: .powerTrend)
        first.setVisible(.storage, false)

        let second = DashboardTileLayoutModel(defaults: defaults)
        #expect(second.visible.first == .fan)
        #expect(!second.visible.contains(.storage))
        second.reset()

        let reset = DashboardTileLayoutModel(defaults: defaults)
        #expect(reset.visible == DashboardTile.allCases)
    }
}
