import SwiftUI
import AppKit
import Observation

/// Visual Match Studio: while `store.studio` is set, floats one reference card on the built-in
/// reference display and an identical one on the target display, each hugging the pair's adjacent
/// edges so the eye can compare them side by side. Controls live only on the reference side.
/// Without a built-in reference (lid closed, Mac mini / Studio / Pro: `reference == nil`) a single
/// all-in-one panel (card + sliders) opens on the target's presentation screen, which is the
/// app's 2× canvas while a virtual-mirror HiDPI mode is active.
/// Closing never undoes: every slider release has already been committed.
@MainActor
final class StudioPanelController {
    private let store: ExternalDisplayStore
    private let excludedDisplayID: () -> CGDirectDisplayID?
    private var referencePanel: StudioPanel?
    private var targetPanel: StudioPanel?
    private var session: StudioSession?
    private var screenObserver: NSObjectProtocol?

    private static let edgeInset: CGFloat = 24

    init(store: ExternalDisplayStore, excludedDisplayID: @escaping () -> CGDirectDisplayID?) {
        self.store = store
        self.excludedDisplayID = excludedDisplayID
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        observe()
        update()
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    private func observe() {
        withObservationTracking {
            _ = store.studio
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.update()
                self?.observe()
            }
        }
    }

    private func update() {
        guard let studio = store.studio else {
            session = nil
            close()
            return
        }
        guard studio != session || referencePanel == nil else {
            layout()
            return
        }
        session = studio
        close()
        let name = store.snapshot(studio.target)?.name ?? "外接显示器"
        let target = studio.target
        referencePanel = makePanel(
            root: StudioReferenceSide(store: store, target: target, singleScreen: studio.reference == nil, onDone: { [weak self] in self?.done() }),
            acceptsKey: true
        )
        if studio.reference != nil { targetPanel = makePanel(root: StudioTargetSide(store: store, target: target, name: name), acceptsKey: false) }
        layout()
        referencePanel?.orderFrontRegardless()
        targetPanel?.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in self?.layout() }
    }

    private func done() {
        store.closeStudio()
    }

    private func close() {
        referencePanel?.orderOut(nil)
        targetPanel?.orderOut(nil)
        referencePanel = nil
        targetPanel = nil
    }

    // MARK: Placement on adjacent edges

    private func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        guard id != excludedDisplayID(),
              !(CGDisplayVendorNumber(id) == 0x1337 && CGDisplayModelNumber(id) == 0x1200)
        else { return nil }
        return ExternalDisplayInspector.screens().first { $0.0 == id }?.1
    }

    private func layout() {
        guard let session, let referencePanel else { return }
        guard let targetScreen = screen(store.presentationDisplayID(for: session.target)) else { store.closeStudio(); return }
        guard let referenceID = session.reference else {
            // Single-screen mode: right side of the target, vertically centred, so the panel sits
            // beside (not on top of) whatever the user is matching against.
            referencePanel.contentView?.layoutSubtreeIfNeeded()
            let size = referencePanel.contentView?.fittingSize ?? .zero
            let frame = targetScreen.visibleFrame
            let roomy = frame.width >= size.width * 3
            let origin = CGPoint(
                x: roomy ? frame.maxX - Self.edgeInset * 2 - size.width : frame.midX - size.width / 2,
                y: frame.midY - size.height / 2
            )
            referencePanel.setFrame(CGRect(origin: clamp(origin, size, in: frame), size: size), display: true)
            return
        }
        guard let targetPanel, let refScreen = screen(referenceID) else { return }
        referencePanel.contentView?.layoutSubtreeIfNeeded()
        targetPanel.contentView?.layoutSubtreeIfNeeded()
        let refSize = referencePanel.contentView?.fittingSize ?? .zero
        let targetSize = targetPanel.contentView?.fittingSize ?? .zero
        let ref = refScreen.visibleFrame
        let tgt = targetScreen.visibleFrame
        let inset = Self.edgeInset

        // Cocoa screen coordinates: y grows upward.
        let dx = targetScreen.frame.midX - refScreen.frame.midX
        let dy = targetScreen.frame.midY - refScreen.frame.midY
        let normX = dx / max(1, (refScreen.frame.width + targetScreen.frame.width) / 2)
        let normY = dy / max(1, (refScreen.frame.height + targetScreen.frame.height) / 2)

        let refOrigin: CGPoint
        let targetOrigin: CGPoint
        if abs(normX) >= abs(normY) {
            let targetOnRight = dx >= 0
            refOrigin = CGPoint(
                x: targetOnRight ? ref.maxX - inset - refSize.width : ref.minX + inset,
                y: ref.midY - refSize.height / 2
            )
            targetOrigin = CGPoint(
                x: targetOnRight ? tgt.minX + inset : tgt.maxX - inset - targetSize.width,
                y: tgt.midY - targetSize.height / 2
            )
        } else {
            let targetAbove = dy >= 0
            refOrigin = CGPoint(
                x: ref.midX - refSize.width / 2,
                y: targetAbove ? ref.maxY - inset - refSize.height : ref.minY + inset
            )
            targetOrigin = CGPoint(
                x: tgt.midX - targetSize.width / 2,
                y: targetAbove ? tgt.minY + inset : tgt.maxY - inset - targetSize.height
            )
        }
        referencePanel.setFrame(CGRect(origin: clamp(refOrigin, refSize, in: ref), size: refSize), display: true)
        targetPanel.setFrame(CGRect(origin: clamp(targetOrigin, targetSize, in: tgt), size: targetSize), display: true)
    }

    private func clamp(_ origin: CGPoint, _ size: CGSize, in frame: CGRect) -> CGPoint {
        CGPoint(
            x: min(max(origin.x, frame.minX), frame.maxX - size.width).rounded(),
            y: min(max(origin.y, frame.minY), frame.maxY - size.height).rounded()
        )
    }

    private func makePanel<Root: View>(root: Root, acceptsKey: Bool) -> StudioPanel {
        let panel = StudioPanel(
            contentRect: CGRect(origin: .zero, size: ReferenceCardView.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.acceptsKey = acceptsKey
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = !acceptsKey
        let hosting = NSHostingView(rootView: root.preferredColorScheme(.dark).tint(HDTheme.silverHi))
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        return panel
    }
}

private final class StudioPanel: NSPanel {
    var acceptsKey = false
    override var canBecomeKey: Bool { acceptsKey }
    override var canBecomeMain: Bool { false }
}

// MARK: - Panel contents

private struct StudioChrome<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .background(HDTheme.bgBase, in: RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous)
                    .strokeBorder(HDTheme.hairlineStrong, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous))
    }
}

private struct StudioReferenceSide: View {
    let store: ExternalDisplayStore
    let target: ExternalDisplayID
    let singleScreen: Bool
    let onDone: () -> Void

    var body: some View {
        StudioChrome {
            VStack(spacing: 0) {
                ReferenceCardView(
                    title: singleScreen ? "标准参考" : "内建参考屏",
                    subtitle: singleScreen ? "Display P3 · D65" : "校色基准"
                )
                Rectangle().fill(HDTheme.hairline).frame(height: 1)
                StudioControlsView(store: store, target: target, singleScreen: singleScreen, onDone: onDone)
                    .padding(12)
                    .frame(width: ReferenceCardView.size.width)
            }
        }
    }
}

private struct StudioTargetSide: View {
    let store: ExternalDisplayStore
    let target: ExternalDisplayID
    let name: String

    var body: some View {
        StudioChrome {
            ReferenceCardView(title: name, subtitle: subtitle)
        }
    }

    private var subtitle: String {
        guard let color = store.snapshot(target)?.color else { return "" }
        if color.isComparingOriginal { return "原色" }
        if color.adjustment != .neutral { return "自定义" }
        if color.isFactory { return "出厂" }
        return color.preset?.title ?? ""
    }
}
