import SwiftUI
import AppKit

/// `.menuBarExtraStyle(.window)` panel (~300pt): status, mini topology, scenes, one primary action.
struct MenuBarPanel: View {
    @ObservedObject var controller: DisplayController
    let external: ExternalDisplayStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let phase = controller.phase

        VStack(alignment: .leading, spacing: 12) {
            statusRow(phase)

            if controller.topology.virtualDisplay != nil {
                miniTopology
            }

            SceneSelector(controller: controller, compact: true)

            HStack(spacing: 8) {
                primaryAction(phase)
                Button("打开控制台…") {
                    NSApp.activate()
                    openWindow(id: "main")
                }
                .buttonStyle(HDSecondaryButtonStyle())
            }

            externalRows

            Rectangle().fill(HDTheme.hairline).frame(height: 1)

            HStack {
                Button {
                    controller.openDisplaySettings()
                } label: {
                    Label("显示器设置…", systemImage: "display.2")
                }
                .buttonStyle(HDTextButtonStyle())
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label("退出", systemImage: "power")
                }
                .buttonStyle(HDTextButtonStyle())
                .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 300)
        .background(HDTheme.bgBase.opacity(0.55))
        .preferredColorScheme(.dark)
    }

    /// Only when a physical external display is connected: one row each (max 2), then "另有 N 台 ›".
    @ViewBuilder
    private var externalRows: some View {
        let displays = external.displays
        if !displays.isEmpty {
            Rectangle().fill(HDTheme.hairline).frame(height: 1)
            VStack(spacing: 2) {
                ForEach(displays.prefix(2)) { display in
                    ExternalMenuRow(store: external, display: display) {
                        openConsole(on: display.id)
                    }
                }
                if displays.count > 2, let next = displays.dropFirst(2).first {
                    Button {
                        openConsole(on: next.id)
                    } label: {
                        HStack {
                            Text("另有 \(displays.count - 2) 台")
                            Image(systemName: HDSymbol.chevronRight)
                                .font(.system(size: 9, weight: .semibold))
                        }
                    }
                    .buttonStyle(HDTextButtonStyle())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, -8)
        }
    }

    private func openConsole(on id: ExternalDisplayID) {
        external.requestedLane = id
        NSApp.activate()
        openWindow(id: "main")
    }

    private func statusRow(_ phase: ConnectionPhase) -> some View {
        HStack(spacing: 8) {
            StatusLED(status: phase.status, breathing: phase.breathes, size: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(controller.connectedHello?.chipLabel ?? "HyperDisplay")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HDTheme.textPrimary)
                Text(phase.shortTitle)
                    .font(.system(size: 11))
                    .foregroundStyle(HDTheme.textSecondary)
            }
            Spacer()
            if phase == .streaming {
                MenuPanelFPS(telemetry: controller.telemetry)
            }
        }
    }

    private var miniTopology: some View {
        HStack(spacing: 10) {
            TopologyCanvas(
                topology: controller.topology,
                iPadName: controller.deviceProfile.marketingName,
                isLive: controller.phase == .streaming,
                compact: true
            )
            .frame(width: 110, height: 44)

            Text(controller.topology.virtualEdge.map { "iPad 在\($0.title)" } ?? "iPad 位置未知")
                .font(.system(size: 12))
                .foregroundStyle(HDTheme.textSecondary)
            Spacer()
            Button {
                let next: DisplayTopologyMonitor.RelativeEdge = controller.topology.virtualEdge == .right ? .left : .right
                controller.placeDisplay(at: next)
            } label: {
                Image(systemName: "arrow.left.arrow.right")
            }
            .buttonStyle(HDSecondaryButtonStyle())
            .help("把 iPad 换到另一侧")
            .accessibilityLabel("把 iPad 换到另一侧")
        }
        .padding(8)
        .background(HDTheme.surface1, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func primaryAction(_ phase: ConnectionPhase) -> some View {
        switch phase {
        case .streaming:
            Button("暂停投屏") { controller.pauseStreaming() }
                .buttonStyle(HDPrimaryButtonStyle(minWidth: 120))
        case .paused:
            Button("继续投屏") { controller.resumeStreaming() }
                .buttonStyle(HDPrimaryButtonStyle(minWidth: 120))
        case .failed, .recovering:
            Button("重试") { controller.userRequestReconnect() }
                .buttonStyle(HDPrimaryButtonStyle(minWidth: 120))
        case .needsPermission:
            Button("授权屏幕录制") { controller.requestScreenRecordingPermission() }
                .buttonStyle(HDPrimaryButtonStyle(minWidth: 120))
        case .waitingForCable, .waitingForiPadApp, .handshaking, .starting, .macAsleep:
            Button(phase.shortTitle) {}
                .buttonStyle(HDPrimaryButtonStyle(minWidth: 120))
                .disabled(true)
        }
    }
}

private struct MenuPanelFPS: View {
    let telemetry: TelemetryStore

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text("\(telemetry.roundedFPS)")
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(HDTheme.textPrimary)
            Text("fps")
                .font(.system(size: 10))
                .foregroundStyle(HDTheme.textTertiary)
        }
    }
}

/// Strictly state-driven menu bar icon. Streaming observes only `telemetry.roundedFPS`.
struct MenuBarStatusLabel: View {
    @ObservedObject var controller: DisplayController

    var body: some View {
        let phase = controller.phase
        switch phase {
        case .streaming:
            MenuBarFPSLabel(telemetry: controller.telemetry)
        case .needsPermission, .failed:
            Image(systemName: "display.trianglebadge.exclamationmark")
                .accessibilityLabel("HyperDisplay：\(phase.shortTitle)")
        default:
            Image(systemName: "macbook.and.ipad")
                .accessibilityLabel("HyperDisplay：\(phase.shortTitle)")
        }
    }
}

private struct MenuBarFPSLabel: View {
    let telemetry: TelemetryStore

    var body: some View {
        let fps = telemetry.roundedFPS
        HStack(spacing: 3) {
            Image(systemName: "ipad.landscape")
            if fps > 0 {
                Text("\(fps)")
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("HyperDisplay 投屏中 \(fps) 帧每秒")
    }
}
