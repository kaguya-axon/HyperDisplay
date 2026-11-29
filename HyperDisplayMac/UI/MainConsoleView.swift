import SwiftUI

/// Top-level console: topology stage → phase hero → scenes → live telemetry → three collapsible groups.
/// This view never reads `controller.telemetry`; only `TelemetryStrip` / expanded diagnostics do.
struct MainConsoleView: View {
    @ObservedObject var controller: DisplayController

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

        ScrollView(.vertical) {
            VStack(spacing: 12) {
                header

                TopologyStageView(controller: controller)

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
