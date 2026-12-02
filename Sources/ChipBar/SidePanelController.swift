import AppKit
import SwiftUI
import Combine
import QuartzCore

@MainActor private final class ChipBarSideWindow: NSPanel {
    var escape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { escape?() }
}

/// Keep the previous document visible while it fades inside the same glass
/// viewport. Interactions, including keyboard focus, belong to the new page.
@MainActor private final class OutgoingSidePanelPage: NSClipView {
    var fadeStartOpacity: CGFloat = 0
    var fadeStartOffset: CGFloat = 0
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityChildren() -> [Any]? { [] }
}

/// A second, independent native glass window. Resource and SMC samplers mount
/// only while it is visible; the main menu retains its size and cached layout.
@MainActor final class ChipBarSidePanelController {
    private let panel = ChipBarSideWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: false)
    private let viewport = NSView(frame: .zero)
    private let scrollView = NSScrollView()
    private var host = NSHostingView<AnyView>(rootView: AnyView(EmptyView()))
    private var outgoingPages: [OutgoingSidePanelPage] = []
    private var pageCleanupTask: Task<Void, Never>?
    private var pageResizeTask: Task<Void, Never>?
    private let state: DashboardState
    private let monitor: Monitor
    private let onClose: () -> Void
    private var transition = UUID()
    private var relocationTask: Task<Void, Never>?
    private var closeMotionTask: Task<Void, Never>?
    private var navigationDeadline: TimeInterval = 0
    private var openedOnRight = true
    private var parentGeometrySubscription: AnyCancellable?
    private var lastParentHorizontalFrame: CGRect?
    private var lastVisibleFrame: CGRect?
    private let pageMotionKey = "chipbar.sidecar.page-motion"
    private let revealMask = CALayer()
    private let revealKey = "chipbar.sidecar.reveal"
    private var revealCleanupTask: Task<Void, Never>?
    private var revealStart: RevealPresentation?
    private var revealOriginOnScreen: CGFloat?
    private var contentFitTask: Task<Void, Never>?
    private var measuredContentHeight: CGFloat = 0
    private var resetClusterScrollOnFit = false
    // User interactions pin the native window; only its document grows.
    private var clusterViewportPinned = false
    private var clusterDisclosureAnimationDeadline: TimeInterval = 0
    private var contentAnchoredTop: CGFloat?
    private var powerScrollSubscription: AnyCancellable?
    private var powerViewportTracksScroll = false
    private var clusterLayoutSubscription: AnyCancellable?
    private var clusterTaskSubscription: AnyCancellable?
    private var externalTaskSubscription: AnyCancellable?
    private var taskDisclosureSubscription: AnyCancellable?

    var isKeyWindow: Bool { panel.isKeyWindow }
    var isVisible: Bool { panel.isVisible }
    private var openedKind: DashboardSidePanelKind?
    private weak var parentWindow: NSWindow?
    func owns(_ other: NSWindow?) -> Bool { other === panel }

    init(monitor: Monitor, state: DashboardState, delegate: NSWindowDelegate,
         onClose: @escaping () -> Void) {
        self.state = state
        self.monitor = monitor
        self.onClose = onClose
        scrollView.hasVerticalScroller = false
        scrollView.scrollerStyle = .overlay
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = .automatic
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.focusRingType = .none
        scrollView.contentView.drawsBackground = false
        scrollView.contentView.focusRingType = .none
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.layer?.masksToBounds = true
        // NSHostingView exposes a mutable isFlipped property, not an
        // overridable one. Pin the document origin at the top edge.
        host.isFlipped = true
        scrollView.documentView = host
        host.setFrameSize(NSSize(width: SidePanelLayout.width,
                                 height: SidePanelLayout.applicationHeight))
        scrollView.autoresizingMask = [.width, .height]
        viewport.addSubview(scrollView)
        let material = PanelMaterialView(contentView: viewport)
        panel.contentView = material
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        panel.title = "ChipBar 侧边卡片"
        panel.delegate = delegate
        panel.escape = onClose
        let cluster = ClusterMonitorService.shared
        clusterLayoutSubscription = Publishers.CombineLatest4(
            cluster.$nearby.map(\.count),
            cluster.$peers.map { $0.map { "\($0.id):\($0.tasks.count):\($0.tasks.filter { $0.progress != nil }.count)" }.joined(separator: ";") },
            cluster.$pairingCandidate.map { $0 == nil ? 0 : 1 },
            cluster.$enabled
        )
        .map { values in "\(values.0):\(values.1):\(values.2):\(values.3)" }
        .removeDuplicates()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.scheduleClusterFit() }
        clusterTaskSubscription = cluster.$observedOpenFASTTasks
            .map { "\($0.count):\($0.filter { $0.progress != nil }.count)" }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleClusterFit() }
        externalTaskSubscription = cluster.$externalTasks
            .map { "\($0.count):\($0.filter { $0.progress != nil }.count)" }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleClusterFit() }
        taskDisclosureSubscription = cluster.$taskLayoutVersion
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // Pin the NSPanel when its SwiftUI rows are manually expanded.
                self.clusterViewportPinned = true
                self.clusterDisclosureAnimationDeadline =
                    ProcessInfo.processInfo.systemUptime
                    + SidePanelLayout.clusterDisclosureAnimationDuration + 0.02
                self.scheduleClusterFit()
            }
        let center = NotificationCenter.default
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        powerScrollSubscription = center.publisher(for: NSView.boundsDidChangeNotification, object: clip)
            .map { ($0.object as? NSClipView)?.bounds.origin.y }
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self, self.openedKind?.usesTopAnchoredViewport == true,
                      self.powerViewportTracksScroll else { return }
                self.scheduleContentFit()
            }
        // Re-evaluate only horizontal geometry and display bounds, not every
        // telemetry-driven change of the dashboard's intrinsic height.
        parentGeometrySubscription = Publishers.Merge4(
            center.publisher(for: NSWindow.didMoveNotification),
            center.publisher(for: NSWindow.didResizeNotification),
            center.publisher(for: NSWindow.didChangeScreenNotification),
            center.publisher(for: NSApplication.didChangeScreenParametersNotification)
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] note in
            guard let self, let parent = self.parentWindow,
                  note.name == NSApplication.didChangeScreenParametersNotification
                    || (note.object as? NSWindow) === parent,
                  self.panel.isVisible, let kind = self.state.sidePanel,
                  let visible = (parent.screen ?? NSScreen.main)?.visibleFrame else { return }
            let horizontal = CGRect(x: parent.frame.minX, y: 0,
                                    width: parent.frame.width, height: 1)
            guard self.lastParentHorizontalFrame != horizontal
                    || self.lastVisibleFrame != visible else { return }
            self.show(kind, beside: parent)
        }
        // The hosted view is mounted on demand to avoid reading processes or SMC on startup.
    }

    func show(_ kind: DashboardSidePanelKind, beside parent: NSWindow) {
        if !panel.isVisible || openedKind != kind {
            revealOriginOnScreen = state.sidePanelSourceY(for: kind, in: parent)
        }
        present(kind, beside: parent, unfolding: false)
    }

    private func present(_ kind: DashboardSidePanelKind, beside parent: NSWindow,
                         unfolding: Bool) {
        guard let screen = parent.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let width = SidePanelLayout.width(for: kind)
        lastParentHorizontalFrame = CGRect(x: parent.frame.minX, y: 0,
                                           width: parent.frame.width, height: 1)
        lastVisibleFrame = visible
        let currentSide = panel.isVisible && SidePanelPlacement.isLegal(
            panel.frame, beside: parent.frame, visible: visible)
            ? SidePanelPlacement.side(of: panel.frame, beside: parent.frame) : nil
        guard let hint = SidePanelPlacement.choose(parent: parent.frame, visible: visible,
            preferredWidth: width, preferredHeight: SidePanelLayout.height(for: kind),
            stayingOn: currentSide) else {
            // Do not cover Home when neither side has a usable viewport.
            hide(animated: false)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.state.sidePanel == kind else { return }
                self.onClose()
            }
            return
        }
        let priorKind = openedKind
        let wasVisible = panel.isVisible
        let isSwitch = wasVisible && priorKind != nil && priorKind != kind
        let wasRelocating = relocationTask != nil
        relocationTask?.cancel()
        relocationTask = nil
        closeMotionTask?.cancel()
        closeMotionTask = nil
        pageResizeTask?.cancel()
        pageResizeTask = nil
        let interrupted = revealPresentation()

        let needsRelocation = wasVisible && SidePanelPlacement.requiresRelocation(
            from: panel.frame, to: hint, parent: parent.frame, visible: visible)
        let preservingMotion = wasVisible && priorKind == kind && !needsRelocation && !wasRelocating
            && navigationDeadline > ProcessInfo.processInfo.systemUptime
        if !preservingMotion {
            scrollView.contentView.layer?.removeAnimation(forKey: pageMotionKey)
        }

        // The compositor reveals the glass and content together. Only commit
        // a new window frame once, while hidden for a cross-side transfer.
        var expandAtDestination = unfolding
        if needsRelocation {
            let oldFrame = panel.frame
            let departureVisible = panel.screen?.visibleFrame ?? visible
            let safeBounds = departureVisible.insetBy(dx: SidePanelPlacement.edgeInset,
                                                      dy: SidePanelPlacement.edgeInset)
            if !unfolding, safeBounds.contains(oldFrame), !oldFrame.intersects(parent.frame) {
                let oldSide: SidePanelPlacement.Side = openedOnRight ? .right : .left
                transition = UUID()
                let token = transition
                contentFitTask?.cancel()
                contentFitTask = nil
                let duration = animateReveal(from: interrupted, opening: false, side: oldSide)
                navigationDeadline = ProcessInfo.processInfo.systemUptime + duration
                relocationTask = Task { @MainActor [weak self, weak parent] in
                    do { try await Task.sleep(for: .seconds(duration)) }
                    catch { return }
                    guard let self, let parent, self.transition == token,
                          !Task.isCancelled else { return }
                    self.relocationTask = nil
                    self.panel.orderOut(nil)
                    self.clearOutgoingPages()
                    self.clearReveal()
                    self.present(kind, beside: parent, unfolding: true)
                }
                return
            }
            // A display change or older invalid position can already
            // intersect Home. Remove it immediately rather than animating
            // an invalid frame; animate only its arrival on the legal side.
            panel.orderOut(nil)
            clearOutgoingPages()
            clearReveal()
            expandAtDestination = true
        }
        let switchingInPlace = isSwitch && panel.isVisible
        // Discovery is activated before the first intrinsic measurement.
        if kind == .cluster {
            ClusterMonitorService.shared.setPanelVisible(true)
        } else if priorKind == .cluster {
            ClusterMonitorService.shared.setPanelVisible(false)
        }
        transition = UUID()
        let token = transition
        if !preservingMotion { navigationDeadline = 0 }
        clusterViewportPinned = false
        clusterDisclosureAnimationDeadline = 0
        contentFitTask?.cancel()
        contentFitTask = nil
        measuredContentHeight = 0
        resetClusterScrollOnFit = kind == .cluster
        contentAnchoredTop = nil
        powerViewportTracksScroll = false
        openedKind = kind
        scrollView.verticalScrollElasticity = kind == .cluster ? .none : .automatic
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = hint.needsHorizontalScroll
        parentWindow = parent

        panel.appearance = parent.appearance
        host.appearance = parent.appearance
        panel.contentView?.appearance = parent.appearance
        let isCluster = kind == .cluster

        // Render the actual page and resolve the @Published selection race
        // while the native glass window is still hidden. Replacing a loading
        // shell after a delay would cause a second visible composition pass.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let crossfading = switchingInPlace && !wasRelocating
        let previousPage = crossfading && interrupted.opacity > 0.015 ? keepOutgoingPage(on: hint.side) : nil
        host.setFrameSize(NSSize(width: width, height: SidePanelLayout.height(for: kind)))
        host.rootView = AnyView(DashboardSidePanelView(
            monitor: monitor, state: state, close: onClose,
            kindOverride: kind,
            onContentHeightChange: { [weak self] height in
                guard let self, self.transition == token, kind.fitsContentHeight else { return }
                self.scheduleContentFit(measuredHeight: height)
            }
        ))
        let desiredHeight: CGFloat
        if kind.fitsContentHeight {
            // Fit the document before the first visible frame.
            host.layoutSubtreeIfNeeded()
            let fitted = ceil(host.fittingSize.height)
            desiredHeight = fitted.isFinite && fitted > 0
                ? min(10_000, fitted) : SidePanelLayout.height(for: kind)
            measuredContentHeight = desiredHeight
        } else {
            desiredHeight = SidePanelLayout.height(for: kind)
        }
        let requestedTop = switchingInPlace ? panel.frame.maxY : parent.frame.maxY
        let preferredHeight: CGFloat
        switch kind {
        case .cluster:
            preferredHeight = ClusterSidecarSizing.windowHeight(content: desiredHeight, available: visible.height)
        case .applications, .power, .powerHistory:
            preferredHeight = SidePanelPlacement.powerViewportHeight(
                content: desiredHeight, anchoredTop: requestedTop, visible: visible)
        default:
            preferredHeight = desiredHeight
        }
        guard let placement = SidePanelPlacement.choose(
            parent: parent.frame, visible: visible, preferredWidth: width,
            preferredHeight: preferredHeight, top: requestedTop, stayingOn: currentSide) else { return }
        let target = placement.frame
        let height = target.height
        let documentSize = NSSize(width: width, height: max(desiredHeight, height))
        if host.frame.size != documentSize { host.setFrameSize(documentSize) }
        scrollView.hasVerticalScroller = desiredHeight > height + 2
        scrollView.hasHorizontalScroller = placement.needsHorizontalScroll
        host.layoutSubtreeIfNeeded()

        let openRight = placement.side == .right
        openedOnRight = openRight
        if kind.fitsContentHeight { contentAnchoredTop = target.maxY }

        let arriving = !wasVisible || expandAtDestination
        let resuming = !arriving && (priorKind == nil || wasRelocating || interrupted.fraction < 1)
        let needsFrameCommit = SidePanelNavigationMotion.needsFrameCommit(from: panel.frame, to: target)
        let animatedResize = crossfading && needsFrameCommit
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var initialFrame = target
        if arriving, let sourceY = revealOriginOnScreen,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // A short sidecar may dock entirely above its tile. Move the opening
            // window just far enough for its mask to reach that screen coordinate.
            let seed = SidePanelNavigationMotion.revealShape(at: 0, in: target.size,
                                                             originY: sourceY - target.minY)
            let lowest = visible.minY + SidePanelPlacement.edgeInset
            let highest = visible.maxY - SidePanelPlacement.edgeInset - target.height
            initialFrame.origin.y = max(lowest, min(highest, sourceY - seed.centerY))
        }
        if !animatedResize && SidePanelNavigationMotion.needsFrameCommit(from: panel.frame, to: initialFrame) {
            panel.setFrame(initialFrame, display: false)
        }
        panel.alphaValue = 1
        scrollClusterToTop()
        if isCluster { resetClusterScrollOnFit = false }
        var revealDuration: TimeInterval = 0
        if arriving || resuming {
            panel.contentView?.layoutSubtreeIfNeeded()
            revealDuration = animateReveal(from: arriving ? .closed : interrupted,
                                           opening: true, side: placement.side,
                                           animateContent: !crossfading)
        }
        if arriving, initialFrame != target {
            resizeForPageTransition(to: target, after: 0, duration: max(0.001, revealDuration))
        }
        if crossfading {
            let pageDuration = animatePageFromSeam(placement.side, previousPage: previousPage,
                                                   from: interrupted)
            if animatedResize {
                // Keep the outline's viewport fixed until its reveal ends.
                resizeForPageTransition(to: target, after: revealDuration)
            }
            navigationDeadline = ProcessInfo.processInfo.systemUptime
                + (animatedResize ? revealDuration + pageDuration : max(revealDuration, pageDuration))
        } else if revealDuration > 0 {
            navigationDeadline = ProcessInfo.processInfo.systemUptime + revealDuration
        }
        // Pointer navigation can leave Home key, so its Liquid Glass stays
        // active. Keyboard navigation still needs focus in the destination.
        let eventType = NSApp.currentEvent?.type
        if parent.isKeyWindow && eventType != .keyDown && eventType != .keyUp {
            panel.orderFront(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        if kind.usesTopAnchoredViewport { scheduleContentFit() }
    }

    private struct RevealPresentation {
        let fraction: CGFloat
        let opacity: CGFloat
        var contentOffset: CGFloat? = nil
        var shape: SidePanelNavigationMotion.RevealShape? = nil
        static let closed = Self(fraction: 0, opacity: 0)
    }

    /// Read the compositor's current width before reversing, including when
    /// a second click lands before the first rendered frame.
    private func revealPresentation() -> RevealPresentation {
        guard panel.isVisible else { return .closed }
        let content = scrollView.contentView.layer
        let renderedContent = content?.presentation()
        let material = panel.contentView?.layer
        let fallbackOpacity: Float = content?.animation(forKey: pageMotionKey) != nil ? 0 : (content?.opacity ?? 1)
        let opacity = CGFloat(renderedContent?.opacity ?? fallbackOpacity)
            * CGFloat((material?.presentation() ?? material)?.opacity ?? 1)
        let offset = renderedContent?.transform.m41
        guard material?.mask === revealMask else {
            return RevealPresentation(fraction: 1, opacity: opacity, contentOffset: offset)
        }
        guard let renderedMask = revealMask.presentation() else {
            return revealStart ?? RevealPresentation(fraction: 1, opacity: opacity)
        }
        let width = max(1, panel.contentView?.bounds.width ?? 0)
        return RevealPresentation(fraction: min(1, max(0, renderedMask.bounds.width / width)),
                                  opacity: opacity, contentOffset: offset,
                                  shape: .init(size: renderedMask.bounds.size, centerY: renderedMask.position.y))
    }

    private func revealTiming(opening: Bool) -> CAMediaTimingFunction {
        let (x1, y1, x2, y2) = SidePanelNavigationMotion.timing(opening: opening)
        return CAMediaTimingFunction(controlPoints: Float(x1), Float(y1), Float(x2), Float(y2))
    }

    private func clearReveal() {
        revealCleanupTask?.cancel()
        revealCleanupTask = nil
        revealStart = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        revealMask.removeAnimation(forKey: revealKey)
        panel.contentView?.layer?.mask = nil
        panel.contentView?.layer?.removeAnimation(forKey: revealKey)
        panel.contentView?.layer?.opacity = 1
        scrollView.contentView.layer?.removeAnimation(forKey: revealKey)
        scrollView.contentView.layer?.opacity = 1
        panel.ignoresMouseEvents = false
        CATransaction.commit()
    }

    private func animateReveal(from start: RevealPresentation, opening: Bool,
                               side: SidePanelPlacement.Side, animateContent: Bool = true) -> TimeInterval {
        clearReveal()
        guard let view = panel.contentView, let material = view.layer,
              let content = scrollView.contentView.layer,
              view.bounds.width > 0, view.bounds.height > 0 else { return 0 }
        let target: CGFloat = opening ? 1 : 0
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let size = view.bounds.size
        let seam = SidePanelNavigationMotion.seamAnchor(on: side)
        let originY = revealOriginOnScreen.map { $0 - panel.frame.minY }
        let initial = start.shape.map {
            let extent = CGSize(width: min($0.size.width, size.width), height: min($0.size.height, size.height))
            return SidePanelNavigationMotion.RevealShape(size: extent,
                centerY: min(size.height - extent.height / 2, max(extent.height / 2, $0.centerY)))
        } ?? SidePanelNavigationMotion.revealShape(at: start.fraction, in: size, originY: originY)
        let initialFraction = initial.size.width / size.width
        let final = SidePanelNavigationMotion.revealShape(at: target, in: size, originY: originY)
        let duration = reduceMotion ? 0.15 : SidePanelNavigationMotion.revealDuration(from: initialFraction, to: target)
        let easing = revealTiming(opening: opening)
        revealStart = start

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if reduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = start.opacity
            fade.toValue = target
            fade.duration = duration
            fade.timingFunction = easing
            material.opacity = Float(target)
            material.add(fade, forKey: revealKey)
        } else {
            // The rounded outline grows in both dimensions from the seam.
            // Group silhouette and content curves against the same easing.
            revealMask.backgroundColor = NSColor.black.cgColor
            revealMask.cornerRadius = material.cornerRadius
            revealMask.cornerCurve = .continuous
            revealMask.anchorPoint = CGPoint(x: seam, y: 0.5)
            revealMask.position = CGPoint(x: size.width * seam, y: final.centerY)
            revealMask.bounds = CGRect(origin: .zero, size: final.size)
            material.mask = revealMask

            let extent = CABasicAnimation(keyPath: "bounds.size")
            extent.fromValue = NSValue(size: initial.size)
            extent.toValue = NSValue(size: final.size)
            let center = CABasicAnimation(keyPath: "position.y")
            center.fromValue = initial.centerY
            center.toValue = final.centerY
            revealMask.add(revealGroup([extent, center], duration: duration, easing: easing), forKey: revealKey)

            if animateContent {
                let opacity = CAKeyframeAnimation(keyPath: "opacity")
                let slide = CAKeyframeAnimation(keyPath: "transform.translation.x")
                let initialOpacity = SidePanelNavigationMotion.revealContentOpacity(at: initialFraction)
                let initialOffset = SidePanelNavigationMotion.revealContentOffset(at: initialFraction, side: side)
                let progress = (0...16).map { CGFloat($0) / 16 }
                func fraction(at step: CGFloat) -> CGFloat { initialFraction + (target - initialFraction) * step }
                opacity.values = progress.map { step in
                    let desired = SidePanelNavigationMotion.revealContentOpacity(at: fraction(at: step))
                    return min(1, max(0, desired + (start.opacity - initialOpacity) * (1 - step)))
                }
                slide.values = progress.map { step in
                    let desired = SidePanelNavigationMotion.revealContentOffset(at: fraction(at: step), side: side)
                    return desired + ((start.contentOffset ?? initialOffset) - initialOffset) * (1 - step)
                }
                content.opacity = Float(target)
                content.add(revealGroup([opacity, slide], duration: duration, easing: easing), forKey: revealKey)
            }
        }
        panel.ignoresMouseEvents = true

        if opening {
            revealCleanupTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(duration)) }
                catch { return }
                self?.clearReveal()
            }
        }
        return duration
    }

    private func revealGroup(_ animations: [CAPropertyAnimation], duration: TimeInterval,
                             easing: CAMediaTimingFunction) -> CAAnimationGroup {
        for animation in animations { animation.duration = duration }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.timingFunction = easing
        return group
    }

    private func keepOutgoingPage(on side: SidePanelPlacement.Side) -> OutgoingSidePanelPage {
        let clip = scrollView.contentView
        let outgoing = OutgoingSidePanelPage(frame: clip.convert(clip.bounds, to: viewport))
        outgoing.drawsBackground = false
        outgoing.wantsLayer = true
        outgoing.layer?.masksToBounds = true
        outgoing.autoresizingMask = side == .left ? [.minXMargin, .minYMargin] : [.minYMargin]
        let oldHost = host
        let oldOffset = clip.bounds.origin
        host = NSHostingView(rootView: AnyView(EmptyView()))
        host.appearance = oldHost.appearance
        host.isFlipped = true
        scrollView.documentView = host
        outgoing.documentView = oldHost
        outgoing.scroll(to: oldOffset)
        viewport.addSubview(outgoing, positioned: .above, relativeTo: scrollView)
        outgoingPages.append(outgoing)
        return outgoing
    }

    private func clearOutgoingPages() {
        pageCleanupTask?.cancel()
        pageCleanupTask = nil
        for page in outgoingPages { page.removeFromSuperview() }
        outgoingPages.removeAll()
    }

    private func resizeForPageTransition(to target: CGRect, after delay: TimeInterval,
                                         duration: TimeInterval = SidePanelNavigationMotion.pageDuration) {
        let start = panel.frame
        pageResizeTask = Task { @MainActor [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
            }
            let startedAt = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                guard let self else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
                let progress = min(1, elapsed / duration)
                let frame = SidePanelNavigationMotion.interpolatedFrame(from: start, to: target, progress: progress)
                self.panel.setFrame(frame, display: false)
                if progress == 1 {
                    self.pageResizeTask = nil
                    return
                }
                do { try await Task.sleep(for: .milliseconds(12)) }
                catch { return }
            }
        }
    }

    private func animatePageFromSeam(_ side: SidePanelPlacement.Side,
                                     previousPage: OutgoingSidePanelPage?,
                                     from previous: RevealPresentation) -> TimeInterval {
        guard let content = scrollView.contentView.layer else {
            clearOutgoingPages()
            return 0
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration = reduceMotion ? 0.15 : SidePanelNavigationMotion.pageDuration
        let easing = CAMediaTimingFunction(name: .easeInEaseOut)
        let shift = SidePanelNavigationMotion.edgeOffset(on: side)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1
        var incoming: [CAPropertyAnimation] = [fade]
        if !reduceMotion {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = shift
            slide.toValue = 0
            incoming.append(slide)
            if let source = revealOriginOnScreen {
                // Once docked, move the incoming page gently toward its final
                // position without collapsing the glass window between taps.
                let drift = CABasicAnimation(keyPath: "transform.translation.y")
                let towardTile = min(12, max(-12, (source - panel.frame.midY) * 0.08))
                drift.fromValue = scrollView.contentView.isFlipped ? -towardTile : towardTile
                drift.toValue = 0
                incoming.append(drift)
            }
        }
        content.add(revealGroup(incoming, duration: duration, easing: easing), forKey: pageMotionKey)
        pageCleanupTask?.cancel()
        // Restart each visible fade from its current presentation. If we
        // let older pages finish on their original clock, a second tap
        // leaves a brightness dip before the newest page has arrived.
        for page in outgoingPages {
            let rendered = page.layer?.presentation()
            page.fadeStartOpacity = page === previousPage ? previous.opacity
                : (rendered.map { CGFloat($0.opacity) } ?? page.fadeStartOpacity)
            page.fadeStartOffset = page === previousPage ? (previous.contentOffset ?? 0)
                : (rendered?.transform.m41 ?? page.fadeStartOffset)
        }
        let retained = outgoingPages.filter { $0.fadeStartOpacity > 0.015 }
            .sorted { $0.fadeStartOpacity > $1.fadeStartOpacity }.prefix(4)
        outgoingPages.removeAll { page in
            guard !retained.contains(where: { $0 === page }) else { return false }
            page.removeFromSuperview()
            return true
        }
        for page in outgoingPages {
            guard let layer = page.layer else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = page.fadeStartOpacity
            fade.toValue = 0
            let offset = page.fadeStartOffset
            layer.setAffineTransform(CGAffineTransform(translationX: offset, y: 0))
            layer.opacity = 0
            var departing: [CAPropertyAnimation] = [fade]
            if !reduceMotion {
                let slide = CABasicAnimation(keyPath: "transform.translation.x")
                slide.fromValue = offset
                slide.toValue = offset + shift * 0.5
                departing.append(slide)
            }
            layer.add(revealGroup(departing, duration: duration, easing: easing), forKey: pageMotionKey)
        }
        pageCleanupTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(duration)) }
            catch { return }
            self?.clearOutgoingPages()
        }
        return duration
    }

    private func scheduleClusterFit() {
        guard openedKind == .cluster else { return }
        scheduleContentFit()
    }

    /// The hosted document reports its natural height independently of the viewport.
    private func scheduleContentFit(measuredHeight: CGFloat? = nil) {
        if let measuredHeight, measuredHeight.isFinite, measuredHeight > 0 {
            measuredContentHeight = min(10_000, measuredHeight)
        }
        guard let kind = openedKind, kind.fitsContentHeight, panel.isVisible else { return }
        // Top-anchored pages follow SwiftUI's measurement; Cluster still fits
        // after its task disclosures settle. Native navigation takes priority.
        contentFitTask?.cancel()
        let token = transition
        let remaining = max(clusterDisclosureAnimationDeadline, navigationDeadline)
            - ProcessInfo.processInfo.systemUptime
        let delayMilliseconds = remaining > 0
            ? max(16, Int((remaining * 1000).rounded(.up)) + 16) : (kind.usesTopAnchoredViewport ? 0 : 75)
        contentFitTask = Task { @MainActor [weak self] in
            if delayMilliseconds > 0 {
                do { try await Task.sleep(for: .milliseconds(delayMilliseconds)) }
                catch { return }
            }
            guard !Task.isCancelled, let self, self.transition == token,
                  self.openedKind == kind, self.panel.isVisible,
                  let visible = (self.parentWindow?.screen ?? self.panel.screen)?.visibleFrame else {
                return
            }
            // The geometry driver owns the panel until the page transition
            // ends. A layout preference must never race its final frame.
            if self.relocationTask != nil {
                self.scheduleContentFit()
                return
            }
            let width = SidePanelLayout.width(for: kind)
            let measured = self.measuredContentHeight
            let natural = measured > 0 ? measured : self.host.fittingSize.height
            let content = natural.isFinite && natural > 0
                ? min(10_000, ceil(natural)) : SidePanelLayout.height(for: kind)
            let old = self.panel.frame
            let clip = self.scrollView.contentView
            let previousScrollY = clip.bounds.origin.y
            let previousScrollX = clip.bounds.origin.x
            let isCluster = kind == .cluster
            let top = ClusterSidecarSizing.stableTop(
                openedAt: self.contentAnchoredTop ?? old.maxY,
                visibleMaxY: visible.maxY)
            let available = isCluster
                ? ClusterSidecarSizing.windowHeight(content: content, available: visible.height)
                : SidePanelPlacement.powerViewportHeight(content: content, anchoredTop: top, visible: visible)
            // Shrink from the bottom even when a disclosure is clicked after
            // scrolling down. Let the viewport grow again as the user scrolls up.
            let remainingContent = max(1, content - max(0, previousScrollY))
            self.powerViewportTracksScroll = !isCluster && remainingContent < available
            let proposed = self.powerViewportTracksScroll ? remainingContent : available
            let resizeWindow = isCluster
                ? ClusterSidecarSizing.shouldResizeWindow(
                    from: old.height, to: proposed, available: visible.height,
                    userDisclosurePinned: self.clusterViewportPinned)
                : abs(old.height - proposed) >= 0.5
            let height = resizeWindow ? proposed : old.height
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            // Keep the full document available when its viewport is capped
            // by the screen or pinned by a Cluster task disclosure.
            let size = NSSize(width: width, height: max(content, height))
            if self.host.frame.size != size { self.host.setFrameSize(size) }
            let needsScroll = content > height + 2
            if self.scrollView.hasVerticalScroller != needsScroll {
                self.scrollView.hasVerticalScroller = needsScroll
            }
            if resizeWindow {
                let y = ClusterSidecarSizing.bottomY(
                    anchoredTop: top, height: height, visibleMinY: visible.minY)
                let frame = NSRect(x: old.minX, y: y, width: old.width, height: height)
                self.panel.setFrame(frame, display: false)
            }
            self.scrollView.layoutSubtreeIfNeeded()
            if self.resetClusterScrollOnFit {
                self.scrollClusterToTop()
                self.resetClusterScrollOnFit = false
            } else {
                // NSScrollView can relocate the clip origin when its document
                // height changes. Restore the user's position, clamped only
                // when collapsing makes the prior offset impossible.
                let offset = ClusterSidecarSizing.preservedScrollOffset(
                    previousScrollY, documentHeight: self.host.frame.height,
                    viewportHeight: clip.bounds.height, isFlipped: self.host.isFlipped)
                let horizontal = min(max(0, previousScrollX),
                                     max(0, self.host.frame.width - clip.bounds.width))
                if abs(clip.bounds.origin.y - offset) > 0.5
                    || abs(clip.bounds.origin.x - horizontal) > 0.5 {
                    clip.scroll(to: NSPoint(x: horizontal, y: offset))
                    self.scrollView.reflectScrolledClipView(clip)
                }
            }
            self.contentFitTask = nil
        }
    }

    /// AppKit scroll coordinates are not always top-origin: flipped
    /// NSHostingViews use 0, nonflipped document views use max offset.
    /// Scroll only during initial presentation, never during disclosure
    /// or live telemetry updates.
    private func scrollClusterToTop() {
        let clip = scrollView.contentView
        let topY = ClusterSidecarSizing.topScrollOffset(
            documentHeight: host.frame.height,
            viewportHeight: clip.bounds.height,
            isFlipped: host.isFlipped)
        clip.scroll(to: NSPoint(x: 0, y: topY))
        scrollView.reflectScrolledClipView(clip)
    }

    func hide(animated: Bool = true) {
        if openedKind == .cluster {
            ClusterMonitorService.shared.setPanelVisible(false)
        }
        transition = UUID()
        let token = transition
        openedKind = nil
        relocationTask?.cancel()
        relocationTask = nil
        closeMotionTask?.cancel()
        closeMotionTask = nil
        pageResizeTask?.cancel()
        pageResizeTask = nil
        contentFitTask?.cancel()
        contentFitTask = nil
        measuredContentHeight = 0
        resetClusterScrollOnFit = false
        clusterViewportPinned = false
        clusterDisclosureAnimationDeadline = 0
        navigationDeadline = 0
        contentAnchoredTop = nil
        let interrupted = revealPresentation()
        scrollView.contentView.layer?.removeAnimation(forKey: pageMotionKey)
        guard animated, panel.isVisible else {
            panel.orderOut(nil)
            clearOutgoingPages()
            clearReveal()
            host.rootView = AnyView(EmptyView())
            return
        }
        let duration = animateReveal(from: interrupted, opening: false,
                                     side: openedOnRight ? .right : .left)
        closeMotionTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(duration)) }
            catch { return }
            guard let self, self.transition == token, !Task.isCancelled else { return }
            self.panel.orderOut(nil)
            self.clearOutgoingPages()
            self.clearReveal()
            self.scrollView.contentView.layer?.removeAnimation(forKey: self.pageMotionKey)
            self.host.rootView = AnyView(EmptyView())
            self.closeMotionTask = nil
        }
    }
}
