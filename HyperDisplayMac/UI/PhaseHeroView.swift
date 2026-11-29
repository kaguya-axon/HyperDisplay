import SwiftUI

// MARK: - ConnectionPhase presentation (single truth table shared by window, menu panel, menu icon)

extension ConnectionPhase {
    var status: HDStatus {
        switch self {
        case .streaming: return .live
        case .waitingForCable, .waitingForiPadApp, .handshaking, .starting, .paused: return .standby
        case .needsPermission, .macAsleep, .recovering: return .attention
        case .failed: return .fault
        }
    }

    /// Only searching / negotiating / recovering states breathe; streaming stays perfectly still.
    var breathes: Bool {
        switch self {
        case .waitingForCable, .waitingForiPadApp, .handshaking, .starting, .recovering: return true
        default: return false
        }
    }

    /// Pipeline is mid-transition: scene / tuning controls are locked to avoid reconfigure storms.
    var isTransitioning: Bool {
        switch self {
        case .handshaking, .starting, .recovering: return true
        default: return false
        }
    }

    var isAlert: Bool {
        switch self {
        case .needsPermission, .failed: return true
        default: return false
        }
    }

    var shortTitle: String {
        switch self {
        case .needsPermission: return "需要授权"
        case .waitingForCable: return "等待连线"
        case .waitingForiPadApp: return "等待 iPad"
        case .handshaking: return "握手中"
        case .starting: return "正在启动"
        case .streaming: return "投屏中"
        case .paused: return "已暂停"
        case .macAsleep: return "Mac 已休眠"
        case .recovering: return "正在恢复"
        case .failed: return "连接失败"
        }
    }
}

extension DisplayController {
    /// "2420 × 1668 · 120 Hz" from the active pipeline label.
    var streamGeometryText: String {
        activeResolutionLabel
            .replacingOccurrences(of: " @ ", with: " · ")
            .replacingOccurrences(of: "Hz", with: " Hz")
    }

    func headline(for phase: ConnectionPhase) -> String {
        switch phase {
        case .needsPermission:
            return "需要“屏幕录制”权限才能投屏"
        case .waitingForCable:
            return "用 USB-C 数据线连接 iPad Pro"
        case .waitingForiPadApp:
            return "已检测到设备 · 在 iPad 上打开 HyperDisplay"
        case .handshaking:
            return "正在与 iPad 握手…"
        case .starting:
            return "正在与 \(deviceProfile.marketingName) 建立 \(targetFPS) Hz 输出…"
        case .streaming:
            return "投屏中 · \(streamGeometryText)"
        case .paused:
            return "已暂停 · iPad 保持连接"
        case .macAsleep:
            return "Mac 屏幕已休眠，唤醒后自动恢复"
        case .recovering:
            return "正在恢复画面…"
        case .failed(let reason):
            return reason
        }
    }

    func detail(for phase: ConnectionPhase) -> String? {
        switch phase {
        case .needsPermission:
            return "在“系统设置 › 隐私与安全性 › 屏幕录制”中允许 HyperDisplay。"
        case .waitingForCable:
            return "建议使用 USB 3.2 / USB4 / 雷雳线，避免 USB 2.0 充电线。"
        case .waitingForiPadApp:
            return "打开后会自动连接，无需其他操作。"
        case .streaming, .starting, .paused:
            guard let hello = connectedHello else { return nil }
            return "\(hello.chipLabel) · \(HDFormat.codecLabel(preferredCodecMode)) · \(bitrateMbps) Mbps"
        case .macAsleep:
            return "iPad 会保留最后一帧画面。"
        case .recovering:
            return "正在原地恢复，iPad 上的窗口不会移动。"
        case .failed:
            return "可重试，或在诊断中查看详细日志。"
        case .handshaking:
            return nil
        }
    }
}

// MARK: - Phase Hero

struct PhaseHeroView: View {
    @ObservedObject var controller: DisplayController
    /// Expands & reveals the diagnostics section ("查看诊断").
    var onShowDiagnostics: () -> Void

    @State private var showRebuild = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let phase = controller.phase

        VStack(spacing: 14) {
            VStack(spacing: 6) {
                HStack(spacing: 9) {
                    StatusLED(status: phase.status, breathing: phase.breathes, size: 8)
                    Text(controller.headline(for: phase))
                        .font(HDFont.hero)
                        .monospacedDigit()
                        .foregroundStyle(HDTheme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .accessibilityElement(children: .combine)

                if let detail = controller.detail(for: phase) {
                    Text(detail)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(HDTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .animation(HDMotion.standard(reduceMotion: reduceMotion), value: phase)

            actionRow(for: phase)
                .frame(minHeight: 30)

            if controller.screenRecordingGranted && !controller.accessibilityGranted {
                accessibilityHint
            }

            if let notice = controller.codecFallbackNotice {
                noticeBar(notice)
            }
        }
        .task(id: recoveryKey(phase)) {
            showRebuild = false
            guard case .recovering(let since) = phase else { return }
            let remaining = 6.0 - Date().timeIntervalSince(since)
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled else { return }
            withAnimation(HDMotion.standard(reduceMotion: reduceMotion)) {
                showRebuild = true
            }
        }
    }

    private func recoveryKey(_ phase: ConnectionPhase) -> Date? {
        if case .recovering(let since) = phase { return since }
        return nil
    }

    @ViewBuilder
    private func actionRow(for phase: ConnectionPhase) -> some View {
        switch phase {
        case .needsPermission:
            VStack(spacing: 8) {
                Button("授权屏幕录制") { controller.requestScreenRecordingPermission() }
                    .buttonStyle(HDPrimaryButtonStyle())
                Button("已授权仍无效？重新启动 HyperDisplay") { controller.relaunchApp() }
                    .buttonStyle(HDTextButtonStyle())
            }
        case .handshaking, .starting:
            Button {} label: {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("正在建立连接")
                }
            }
            .buttonStyle(HDPrimaryButtonStyle())
            .disabled(true)
        case .streaming:
            Button("暂停投屏") { controller.pauseStreaming() }
                .buttonStyle(HDPrimaryButtonStyle())
        case .paused:
            Button("继续投屏") { controller.resumeStreaming() }
                .buttonStyle(HDPrimaryButtonStyle())
        case .recovering:
            if showRebuild {
                Button("立即重建") { controller.applySettingsAndRestartStream() }
                    .buttonStyle(HDPrimaryButtonStyle())
                    .transition(.opacity)
            } else {
                Color.clear.frame(height: 30)
            }
        case .failed:
            HStack(spacing: 14) {
                Button("重试") { controller.userRequestReconnect() }
                    .buttonStyle(HDPrimaryButtonStyle(minWidth: 120))
                Button("查看诊断") { onShowDiagnostics() }
                    .buttonStyle(HDTextButtonStyle())
            }
        case .waitingForCable, .waitingForiPadApp, .macAsleep:
            Color.clear.frame(height: 0)
        }
    }

    private var accessibilityHint: some View {
        HStack(spacing: 8) {
            Circle().fill(HDTheme.ledAttention).frame(width: 5, height: 5)
            Text("触控回传需要“辅助功能”权限")
                .font(.system(size: 12))
                .foregroundStyle(HDTheme.textSecondary)
            Button("授权") { controller.requestAccessibilityPermission() }
                .buttonStyle(HDTextButtonStyle(tint: HDTheme.ledAttention))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(HDTheme.ledAttention.opacity(0.06), in: Capsule())
        .overlay(Capsule().strokeBorder(HDTheme.ledAttention.opacity(0.18), lineWidth: 1))
    }

    private func noticeBar(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(HDTheme.ledAttention.opacity(0.9))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(HDTheme.textSecondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(HDTheme.surface2, in: Capsule())
    }
}
