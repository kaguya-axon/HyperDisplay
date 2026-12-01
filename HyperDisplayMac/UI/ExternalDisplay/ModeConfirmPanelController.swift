import SwiftUI
import AppKit
import Observation

/// Hosts `ModeConfirmBar` in a borderless, non-activating panel centered near the bottom of the
/// display being changed. Bound to the same `store.pendingChange` as the console's embedded bar;
/// the engine owns the timer, so closing windows or menus never affects the rollback.
@MainActor
final class ModeConfirmPanelController {
    private let store: ExternalDisplayStore
    private let excludedDisplayID: () -> CGDirectDisplayID?
    private let model = ModeConfirmPanelModel()
    private var panel: ConfirmPanel?
    private var screenObserver: NSObjectProtocol?
    private var keyMonitor: Any?
    private var lastPending: PendingDisplayChange?
    private var activeDisplayID: ExternalDisplayID?
    private var dismissTask: Task<Void, Never>?

    private static let bottomInset: CGFloat = 72
    /// Transparent margin around the bar so the SwiftUI shadow is not clipped.
    static let shadowMargin: CGFloat = 24

    init(store: ExternalDisplayStore, excludedDisplayID: @escaping () -> CGDirectDisplayID?) {
        self.store = store
        self.excludedDisplayID = excludedDisplayID
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
        observe()
        update()
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    private func observe() {
        withObservationTracking {
            _ = store.pendingChange
            _ = store.displays
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.update()
                self?.observe()
            }
        }
    }

    private func update() {
        let pending = store.pendingChange
        if let pending {
            dismissTask?.cancel()
            dismissTask = nil
            lastPending = pending
            activeDisplayID = pending.displayID
            model.pending = pending
            model.result = nil
            installKeyMonitor()
            show(on: pending.displayID)
        } else if let previous = lastPending {
            lastPending = nil
            removeKeyMonitor()
            finish(previous)
        } else {
            reposition()
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.model.pending != nil else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods.isEmpty else { return event }
            switch event.keyCode {
            case 36, 76: // Return / Keypad Enter
                self.store.confirmPendingChange()
                return nil
            case 53: // Escape
                self.store.revertPendingChange()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    /// After keep / revert / timeout: a reverted trial lingers 1.5 s with the restored mode.
    private func finish(_ previous: PendingDisplayChange) {
        model.pending = nil
        let current = store.displays.first { $0.id.uuid == previous.displayID.uuid }?.current
        let kept = current.map { $0.matchesTrial(previous.to) } ?? false
        guard !kept, panel?.isVisible == true else {
            hide()
            return
        }
        activeDisplayID = previous.displayID
        model.result = "已恢复为 \(HDSize.text(previous.from.logicalSize)) · \(previous.from.refreshReadout)"
        reposition()
        DispatchQueue.main.async { [weak self] in self?.reposition() }
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func targetScreen(for id: ExternalDisplayID) -> NSScreen? {
        let excluded = excludedDisplayID()
        guard id.cgID != excluded,
              !(CGDisplayVendorNumber(id.cgID) == 0x1337 && CGDisplayModelNumber(id.cgID) == 0x1200)
        else { return nil }
        return ExternalDisplayInspector.screens().first { $0.0 == store.presentationDisplayID(for: id) && $0.0 != excluded }?.1
    }

    private func show(on id: ExternalDisplayID) {
        guard let screen = targetScreen(for: id) else {
            // A newly activated virtual-mirror canvas may register in NSScreen.screens one tick
            // later; keep pending state & keyMonitor intact so didChangeScreenParameters shows it.
            panel?.orderOut(nil)
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        place(panel, on: screen)
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        DispatchQueue.main.async { [weak self] in self?.reposition() }
        // Also covers a new trial arriving while the previous result was fading out.
        if panel.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                panel.animator().alphaValue = 1
            }
        }
    }

    private func reposition() {
        if let pending = model.pending, panel?.isVisible != true {
            show(on: pending.displayID)
            return
        }
        guard let panel, panel.isVisible else { return }
        let id = model.pending?.displayID ?? lastPending?.displayID ?? activeDisplayID
        guard let id, let screen = targetScreen(for: id) else { return }
        place(panel, on: screen)
    }

    private func place(_ panel: NSPanel, on screen: NSScreen) {
        guard let hosting = panel.contentView else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let visible = screen.visibleFrame
        let origin = CGPoint(
            x: (visible.midX - size.width / 2).rounded(),
            y: (visible.minY + Self.bottomInset - Self.shadowMargin).rounded()
        )
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    private func hide() {
        dismissTask?.cancel()
        dismissTask = nil
        removeKeyMonitor()
        activeDisplayID = nil
        model.result = nil
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                if self.model.pending == nil { panel.orderOut(nil) }
            }
        }
    }

    private func makePanel() -> ConfirmPanel {
        let panel = ConfirmPanel(
            contentRect: CGRect(x: 0, y: 0, width: 460, height: 96),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        let root = ModeConfirmFloatingView(model: model, store: store)
            .preferredColorScheme(.dark)
            .tint(HDTheme.silverHi)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        return panel
    }
}

/// Borderless panels refuse key status by default; allow it so ↩ / esc work once clicked,
/// without activating the app (non-activating style + becomesKeyOnlyIfNeeded).
private final class ConfirmPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor @Observable
final class ModeConfirmPanelModel {
    var pending: PendingDisplayChange?
    var result: String?
}

private struct ModeConfirmFloatingView: View {
    let model: ModeConfirmPanelModel
    let store: ExternalDisplayStore

    var body: some View {
        Group {
            if let pending = model.pending {
                ModeConfirmBar(
                    pending: pending,
                    style: .floating,
                    onKeep: { store.confirmPendingChange() },
                    onRevert: { store.revertPendingChange() }
                )
            } else if let result = model.result {
                HStack(spacing: 8) {
                    Image(systemName: HDSymbol.reset)
                        .font(.system(size: 11))
                        .foregroundStyle(HDTheme.silverLo)
                    Text(result)
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(HDTheme.textPrimary)
                }
                .padding(.horizontal, 16)
                .frame(width: 460, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous)
                        .fill(HDTheme.surface1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous)
                        .strokeBorder(HDTheme.hairlineStrong, lineWidth: 1)
                )
            }
        }
        .padding(ModeConfirmPanelController.shadowMargin)
        .shadow(color: .black.opacity(0.5), radius: 24, y: 6)
    }
}
