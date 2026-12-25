import Foundation
import Combine
import Testing
@testable import ChipBar
import ChipBarCore

@MainActor struct DashboardOpeningStateTests {
    @Test func statusPanelGrowsTowardItsFullViewportWithTheSameReversePath() {
        let viewport = CGSize(width: 378, height: 878)
        let initial = StatusPanelMotion.extent(in: viewport, progress: 0)
        let halfway = StatusPanelMotion.extent(in: viewport, progress: 0.5)
        #expect(initial.width < halfway.width)
        #expect(initial.height < halfway.height)
        #expect(StatusPanelMotion.progress(for: halfway.height, in: viewport) == 0.5)
        #expect(StatusPanelMotion.extent(in: viewport, progress: 1) == viewport)
    }

    @Test func statusPanelAnchorTracksTheStatusItemWithinItsViewport() {
        let frame = CGRect(x: 600, y: 100, width: 378, height: 878)
        #expect(StatusPanelMotion.anchorX(statusMidX: frame.midX, frame: frame) == 0.5)
        #expect(StatusPanelMotion.anchorX(statusMidX: frame.maxX + 16, frame: frame) == 0.96)
        #expect(StatusPanelMotion.anchorX(statusMidX: frame.minX - 16, frame: frame) == 0.04)
    }

    @Test func compactHomeUsesDisplaySpaceWithoutChangingSavedTileOrder() {
        #expect(DashboardLayout.usesCompactHome(
            sizeInMillimeters: CGSize(width: 301, height: 195), visibleHeight: 1150))
        #expect(DashboardLayout.usesCompactHome(
            sizeInMillimeters: CGSize(width: 285, height: 178), visibleHeight: 780))
        #expect(!DashboardLayout.usesCompactHome(
            sizeInMillimeters: CGSize(width: 326, height: 211), visibleHeight: 900))
        #expect(!DashboardLayout.usesCompactHome(
            sizeInMillimeters: CGSize(width: 349, height: 226), visibleHeight: 850))
        #expect(!DashboardLayout.usesCompactHome(
            sizeInMillimeters: CGSize(width: 598, height: 340), visibleHeight: 750))
        #expect(DashboardLayout.usesCompactHome(sizeInMillimeters: nil, visibleHeight: 940))
        #expect(!DashboardLayout.usesCompactHome(sizeInMillimeters: .zero, visibleHeight: 1100))
        #expect(DashboardLayout.viewportLimit(availableHeight: 920, compact: true) == 828)
        #expect(DashboardLayout.viewportLimit(availableHeight: 1100, compact: false) == 1100)
    }

    @Test func normalReopenResetsEveryEphemeralControl() {
        let state = DashboardState()
        state.sidePanel = .externalDisk
        state.selectedExternalVolumeID = "/Volumes/Zark"
        state.chartMetric = .cpu
        state.showSettings = true
        state.showSSDDetails = true
        state.ssdExpansion = 1
        state.showSystemDetails = true
        state.ssdDetailsHeight = 200
        state.applicationMetric = .memory

        state.resetForOpening(arguments: ["ChipBar"])

        #expect(state.sidePanel == nil)
        #expect(state.selectedExternalVolumeID == nil)
        #expect(state.chartMetric == .total)
        #expect(!state.showSettings)
        #expect(state.sidePanel != .applications)
        #expect(!state.showSSDDetails)
        #expect(state.ssdExpansion == 0)
        #expect(!state.showSystemDetails)
        #expect(state.ssdDetailsHeight == 0)
        #expect(state.applicationMetric == .cpu)
    }

    @Test func resourceTilesSwitchInPlaceAndRepeatClickCloses() {
        let state = DashboardState()
        state.sidePanel = .power
        var updates = 0
        let subscription = state.$sidePanel.dropFirst().sink { _ in updates += 1 }
        withExtendedLifetime(subscription) {
            for metric in ApplicationResource.allCases {
                state.toggleApplications(metric)
                #expect(state.applicationMetric == metric)
                #expect(state.sidePanel == .applications)
            }
            #expect(updates == 1)
            state.toggleApplications(.ane)
            #expect(state.sidePanel == nil)
        }
    }

    @Test func powerHistoryEntryTogglesAndReopeningUsesTheNewSelection() {
        let state = DashboardState()
        let event = PowerHistorySelection.event(Date(timeIntervalSince1970: 100))
        state.togglePowerHistory(event)
        #expect(state.sidePanel == .powerHistory)
        #expect(state.powerHistorySelection == event)
        state.togglePowerHistory(.sample(Date(timeIntervalSince1970: 101)))
        #expect(state.sidePanel == nil)
        state.togglePowerHistory()
        #expect(state.sidePanel == .powerHistory)
        #expect(state.powerHistorySelection == nil)
    }

    @Test func sidePanelNotificationsCarryNewValueBeforeStoredStateChanges() {
        let state = DashboardState()
        var emitted: DashboardSidePanelKind?
        var storedAtEmission: DashboardSidePanelKind?
        let observation = state.$sidePanel.dropFirst().sink { value in
            emitted = value
            storedAtEmission = state.sidePanel
        }
        withExtendedLifetime(observation) {
            state.sidePanel = .power
            #expect(emitted == .power)
            #expect(storedAtEmission == nil)
            state.sidePanel = .applications
            #expect(emitted == .applications)
            #expect(storedAtEmission == .power)
        }
    }

    @Test func sidePanelHeightsMatchThreeIndependentPages() {
        #expect(SidePanelLayout.width == 314)
        #expect(SidePanelLayout.contentWidth == SidePanelLayout.width - 2 * SidePanelLayout.padding)
        #expect(SidePanelLayout.height(for: .applications) == SidePanelLayout.applicationHeight)
        #expect(SidePanelLayout.height(for: .power) == SidePanelLayout.powerHeight)
        #expect(SidePanelLayout.height(for: .externalDisk) == SidePanelLayout.diskHeight)
        #expect(SidePanelLayout.powerHeight > SidePanelLayout.applicationHeight)
        #expect(SidePanelLayout.diskHeight > SidePanelLayout.applicationHeight)
    }

    @Test func previewFixtureBuildsChartWithoutMenuPanel() throws {
        let fixture = try Sample.decode(Data("{\"all_power\":12.5}".utf8))
        let monitor = Monitor(start: false, initialSample: fixture)
        #expect(monitor.powerChart.points.count == 1)
        #expect(monitor.powerChart.points.first?.power == 12.5)
    }

    @Test func screenshotsKeepTheirExplicitQAOverrides() {
        let state = DashboardState()
        state.resetForOpening(arguments: ["ChipBar", "--apps", "--ssd-details", "--apps-gpu"])
        #expect(state.sidePanel == .applications)
        #expect(state.showSSDDetails)
        #expect(state.ssdExpansion == 1)
        #expect(state.showSystemDetails)
        #expect(state.applicationMetric == .gpu)

        state.resetForOpening(arguments: ["ChipBar", "--system-details", "--apps-ane"])
        #expect(state.sidePanel != .applications)
        #expect(!state.showSSDDetails)
        #expect(state.showSystemDetails)
        #expect(state.applicationMetric == .ane)
    }
}
