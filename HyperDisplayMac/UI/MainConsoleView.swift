import SwiftUI

/// Top-level console: topology stage → phase hero → scenes → live telemetry → three collapsible groups.
/// This view never reads `controller.telemetry`; only `TelemetryStrip` / expanded diagnostics do.
/// With a physical external display connected, the stage selects a lane: the iPad lane renders the
/// content above unchanged; an external lane renders `ExternalDisplayPane` and nothing iPad-specific
/// (no telemetry strip, no diagnostics), so it causes zero telemetry redraws.
struct MainConsoleView: View {
    @ObservedObject var controller: DisplayController
    let external: ExternalDisplayStore

    /// "" = iPad lane, otherwise the remembered external display UUID.
    @SceneStorage("hd.displayLane") private var laneStorage = ""

    @State private var arrangementExpanded = false
    @State private var tuningExpanded = false
    @State private var diagnosticsExpanded = false
    @State private var contentHeight: CGFloat = 620
    @State private var hostScreen = HostWindowScreenReader.Info()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 640

    var body: some View {
        let phase = controller.phase
        let isOnVirtualDisplay = hostScreen.displayID != 0 && hostScreen.displayID == controller.activeVirtualDisplayID

        let lane = resolvedLane

        ScrollView(.vertical) {
            VStack(spacing: 12) {
                header

                TopologyStageView(controller: controller, external: external, lane: lane) { next in
                    select(next, animated: !isOnVirtualDisplay)
                }

                switch lane {
                case .iPad:
                    Group {
                        PhaseHeroView(controller: controller) {
                            withAnimation(HDMotion.standard(reduceMotion: reduceMotion)) {
                                diagnosticsExpanded = true
                            }
                        }
                        .padding(.vertical, 6)

                        VStack(spacing: 8) {
                            HStack {
                                HDSectionLabel(text: "场景")
                                Spacer()
                            }
                            SceneSelector(controller: controller)
                        }
                        .hdCard()

                        if phase == .streaming {
                            TelemetryStrip(telemetry: controller.telemetry, isOnVirtualDisplay: isOnVirtualDisplay)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        VStack(spacing: 8) {
                            ArrangementSection(controller: controller, isExpanded: $arrangementExpanded)
                            ProTuningSection(controller: controller, isExpanded: $tuningExpanded)
                            DiagnosticsSection(controller: controller, isExpanded: $diagnosticsExpanded)
                        }
                    }
                    .transition(Self.laneTransition)
                case .external(let uuid):
                    if let display = external.displays.first(where: { $0.id.uuid == uuid }) {
                        ExternalDisplayPane(store: external, display: display, animates: !isOnVirtualDisplay)
                            .transition(Self.laneTransition)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 30)
            .padding(.bottom, 18)
            .animation(isOnVirtualDisplay ? nil : HDMotion.standard(reduceMotion: reduceMotion), value: phase == .streaming)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                contentHeight = newHeight
            }
        }
        .scrollIndicators(.automatic)
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: Self.width, height: windowHeight)
        .background(HDTheme.bgBase.ignoresSafeArea())
        .background(HostWindowScreenReader { info in
            hostScreen = info
        })
        .preferredColorScheme(.dark)
        .tint(HDTheme.silverHi)
        .onAppear(perform: consumeRequestedLane)
        .onChange(of: external.requestedLane) { _, _ in consumeRequestedLane() }
        .onChange(of: external.displays.map(\.id.uuid)) { _, uuids in
            // The remembered display was unplugged: fall back to the iPad lane (no auto-jump back later).
            if !laneStorage.isEmpty, !uuids.contains(laneStorage) {
                laneStorage = ""
            }
        }
    }

    private static let laneTransition = AnyTransition.opacity.combined(with: .offset(y: 8))

    /// Stored lane, falling back to iPad when that external display is not connected.
    private var resolvedLane: DisplayLane {
        let stored = DisplayLane(storage: laneStorage)
        guard let uuid = stored.externalUUID else { return .iPad }
        return external.displays.contains(where: { $0.id.uuid == uuid }) ? stored : .iPad
    }

    private func select(_ lane: DisplayLane, animated: Bool) {
        guard lane.storage != laneStorage else { return }
        withAnimation(animated ? HDMotion.standard(reduceMotion: reduceMotion) : nil) {
            laneStorage = lane.storage
        }
    }

    /// One-shot jump requested by the menu bar row.
    private func consumeRequestedLane() {
        guard let requested = external.requestedLane else { return }
        external.requestedLane = nil
        if external.displays.contains(where: { $0.id.uuid == requested.uuid }) {
            let onVirtual = hostScreen.displayID != 0 && hostScreen.displayID == controller.activeVirtualDisplayID
            select(.external(requested.uuid), animated: !onVirtual)
        }
    }

    /// Compact adaptive height: hug the content (first screen fits without scrolling), grow when a
    /// section expands, but never exceed the hosting screen's visible frame.
    private var windowHeight: CGFloat {
        let screenLimit = hostScreen.visibleHeight > 0 ? hostScreen.visibleHeight - 40 : 900
        return max(420, min(contentHeight, screenLimit))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "macbook.and.ipad")
                .font(.system(size: 15, weight: .light))
                .foregroundStyle(HDTheme.silverGradient)
            Text("HyperDisplay")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(HDTheme.textPrimary)
            Spacer()
            if let hello = controller.connectedHello {
                Text(hello.chipLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HDTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(HDTheme.surface1, in: Capsule())
                    .overlay(Capsule().strokeBorder(HDTheme.hairline, lineWidth: 1))
            }
        }
        .padding(.horizontal, 4)
    }
}
