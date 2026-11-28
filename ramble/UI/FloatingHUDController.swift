import AppKit
import CoreGraphics
import SwiftUI

/// Non-activating `NSPanel` that floats above other applications without stealing keyboard focus.
final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isOpaque = false
        backgroundColor = .clear
        // On macOS 26+, SwiftUI .glassEffect uses SDFLayer which draws its own native shadow;
        // enabling NSPanel.hasShadow adds a 1px WindowServer rim and stale resize ghosting.
        if #available(macOS 26.0, *) {
            hasShadow = false
        } else {
            hasShadow = true
        }
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = false
        ignoresMouseEvents = false
        animationBehavior = .none
    }
}

/// Manages presentation, positioning, and auto-hide lifecycle of the floating dictation HUD.
@MainActor
public final class FloatingHUDController {
    private static let bottomMarginAboveDock: CGFloat = 44
    private static let completedAutoHideSeconds: Double = 1.0
    private static let errorAutoHideSeconds: Double = 3.5

    static var outerPadding: CGFloat {
        if #available(macOS 26.0, *) {
            return 24
        } else {
            return 0
        }
    }

    private var panel: NonActivatingPanel?
    private var hostingView: NSHostingView<FloatingHUDView>?
    private var activeScreen: NSScreen?
    private var autoHideTask: Task<Void, Never>?

    public init() {}

    public var isVisible: Bool { panel?.isVisible ?? false }
    public var currentPanelFrame: CGRect? { panel?.frame }
    public var panelHasWindowShadow: Bool? { panel?.hasShadow }

    /// Updates the floating HUD for the given pipeline state, showing or hiding the panel as needed.
    public func update(
        state: PipelineState,
        targetBundleID: String? = nil,
        onStop: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        autoHideTask?.cancel()
        autoHideTask = nil

        if state == .idle {
            hideImmediately()
            return
        }

        let hudView = FloatingHUDView(
            state: state,
            targetBundleID: targetBundleID,
            onStopClicked: onStop,
            onCancelClicked: onCancel
        )

        let (panel, hostingView) = ensurePanel(with: hudView)
        hostingView.rootView = hudView
        hostingView.invalidateIntrinsicContentSize()

        let fittingSize = hostingView.fittingSize
        let targetSize = CGSize(
            width: max(fittingSize.width, 160),
            height: max(fittingSize.height, 44)
        )

        let screen = resolveTargetScreen()
        let frame = centeredBottomFrame(for: targetSize, on: screen)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            if panel.hasShadow {
                panel.invalidateShadow()
            }
        }

        panel.orderFrontRegardless()

        switch state {
        case .completed:
            scheduleAutoHide(afterSeconds: Self.completedAutoHideSeconds)
        case .error:
            scheduleAutoHide(afterSeconds: Self.errorAutoHideSeconds)
        case .idle, .recording, .transcribing, .refining, .inserting:
            break
        }
    }

    /// Immediately hides the HUD panel and cancels any pending auto-hide timer.
    public func hide() {
        autoHideTask?.cancel()
        autoHideTask = nil
        hideImmediately()
    }

    // MARK: - Private Helpers

    private func ensurePanel(
        with initialView: FloatingHUDView
    ) -> (NonActivatingPanel, NSHostingView<FloatingHUDView>) {
        if let panel, let hostingView {
            return (panel, hostingView)
        }

        let hostingView = NSHostingView(rootView: initialView)
        hostingView.sizingOptions = [.intrinsicContentSize]

        let initialSize = hostingView.fittingSize
        let panel = NonActivatingPanel(
            contentRect: CGRect(
                x: 0,
                y: 0,
                width: max(initialSize.width, 160),
                height: max(initialSize.height, 44)
            )
        )
        panel.contentView = hostingView

        self.panel = panel
        self.hostingView = hostingView
        return (panel, hostingView)
    }

    private func hideImmediately() {
        panel?.orderOut(nil)
        activeScreen = nil
    }

    private func scheduleAutoHide(afterSeconds seconds: Double) {
        autoHideTask?.cancel()
        autoHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.hideImmediately()
        }
    }

    private func resolveTargetScreen() -> NSScreen? {
        if let activeScreen,
           panel?.isVisible == true,
           NSScreen.screens.contains(activeScreen) {
            return activeScreen
        }

        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        activeScreen = screen
        return screen
    }

    private func centeredBottomFrame(for size: CGSize, on screen: NSScreen?) -> CGRect {
        guard let visibleFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else {
            return CGRect(origin: .zero, size: size)
        }

        let rawX = visibleFrame.midX - (size.width / 2.0)
        let rawY = visibleFrame.minY + Self.bottomMarginAboveDock - Self.outerPadding

        let maxX = max(visibleFrame.minX, visibleFrame.maxX - size.width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - size.height)

        let clampedX = min(max(rawX, visibleFrame.minX), maxX)
        let clampedY = min(max(rawY, visibleFrame.minY), maxY)

        return CGRect(x: clampedX, y: clampedY, width: size.width, height: size.height)
    }
}
