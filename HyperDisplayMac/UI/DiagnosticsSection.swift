import SwiftUI
import AppKit

/// 诊断 (collapsed by default). The telemetry-observing content only exists while expanded.
struct DiagnosticsSection: View {
    @ObservedObject var controller: DisplayController
    @Binding var isExpanded: Bool

    var body: some View {
        HDDisclosureSection(
            title: "诊断",
            symbol: "waveform.path.ecg",
            summary: summary,
            isExpanded: $isExpanded
        ) {
            DiagnosticsContent(controller: controller, telemetry: controller.telemetry)
        }
    }

    /// Phase-derived only: the header must not observe TelemetryStore.
    private var summary: String {
        switch controller.phase {
        case .streaming: return "运行正常"
        case .failed: return "有错误 · 查看日志"
        case .recovering: return "恢复中"
        case .needsPermission: return "缺少权限"
        default: return "待机"
        }
    }
}

private struct DiagnosticsContent: View {
    @ObservedObject var controller: DisplayController
    let telemetry: TelemetryStore

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DiagnosticsMetrics(telemetry: telemetry)

            HStack(spacing: 12) {
                DiagnosticsChart(
                    title: "帧率 · 60s",
                    unit: "fps",
                    values: telemetry.fpsHistory,
                    floor: 0,
                    ceiling: 125,
                    format: { "\(Int($0.rounded()))" }
                )
                DiagnosticsChart(
                    title: "编码 P50 · 60s",
                    unit: "ms",
                    values: telemetry.encodeHistory,
                    floor: 0,
                    ceiling: nil,
                    format: { HDFormat.ms($0) }
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    HDSectionLabel(text: "日志")
                    Spacer()
                    Button {
                        copyDiagnostics()
                    } label: {
                        Label(copied ? "已复制" : "复制诊断信息",
                              systemImage: copied ? "checkmark.circle.fill" : "terminal")
                    }
                    .buttonStyle(HDSecondaryButtonStyle())
                }
                LogList(telemetry: telemetry)
                    .frame(height: 150)
            }
        }
    }

    private func copyDiagnostics() {
        let hello = controller.connectedHello
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        var summary: [String] = []
        summary.append("状态: \(controller.phase.shortTitle) — \(controller.headline(for: controller.phase))")
        if let hello {
            summary.append("设备: \(hello.chipLabel) (\(hello.modelIdentifier)) · \(hello.nativePixelWidth)×\(hello.nativePixelHeight) · \(hello.maxRefreshRate) Hz · 4:2:2 解码: \(hello.supportsHEVC42210 ? "是" : "否")")
        } else {
            summary.append("设备: 未连接")
        }
        summary.append("场景: \(controller.activeScene?.title ?? "自定义") · 编码 \(controller.preferredCodecMode.displayName) · \(controller.bitrateMbps) Mbps · 速度优先 \(controller.prioritizeSpeed ? "开" : "关")")
        summary.append("输出: \(controller.activeResolutionLabel) · \(controller.activeCodecLabel) · 视野 \(String(format: "%.2f", controller.scaleMultiplier))×")
        summary.append("权限: 屏幕录制 \(controller.screenRecordingGranted ? "✓" : "✗") · 辅助功能 \(controller.accessibilityGranted ? "✓" : "✗")")
        summary.append("macOS: \(os)")

        let text = telemetry.formattedDiagnostics(summary: summary.joined(separator: "\n"))
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

private struct DiagnosticsMetrics: View {
    let telemetry: TelemetryStore

    var body: some View {
        let snap = telemetry.snapshot
        HStack(spacing: 8) {
            metric("帧率", "\(Int(snap.actualFPS.rounded()))", "fps")
            metric("码率", "\(Int(snap.actualMbps.rounded()))", "Mbps")
            metric("编码 P50 / P95", "\(HDFormat.ms(snap.p50EncodeMs)) / \(HDFormat.ms(snap.p95EncodeMs))", "ms")
            metric("USB 往返", HDFormat.ms(snap.usbRttMs), "ms")
            metric("丢帧", "\(snap.droppedFrames)", "")
        }
    }

    private func metric(_ label: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(HDTheme.textTertiary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(HDFont.readoutSmall)
                    .foregroundStyle(HDTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if !unit.isEmpty {
                    Text(unit)
                        .font(HDFont.unit)
                        .foregroundStyle(HDTheme.textTertiary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HDTheme.bgBase, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct DiagnosticsChart: View {
    let title: String
    let unit: String
    let values: [Double]
    let floor: Double
    let ceiling: Double?
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(HDTheme.textTertiary)
                Spacer()
                if let last = values.last {
                    Text("\(format(last)) \(unit)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(HDTheme.textSecondary)
                }
            }
            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                var grid = Path()
                for fraction in [0.25, 0.5, 0.75] {
                    let y = size.height * fraction
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(.white.opacity(0.05)), lineWidth: 0.5)

                let line = Sparkline(values: values, floor: floor, ceiling: ceiling ?? max(1, (values.max() ?? 1) * 1.2))
                    .path(in: rect)
                context.stroke(
                    line,
                    with: .linearGradient(
                        Gradient(colors: [HDTheme.silverHi, HDTheme.silverLo]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: size.width, y: size.height)
                    ),
                    style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)
                )
            }
            .frame(height: 56)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(HDTheme.bgBase, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(values.last.map { "\(format($0)) \(unit)" } ?? "无数据")
    }
}

private struct LogList: View {
    let telemetry: TelemetryStore

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(telemetry.logs) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(entry.timestamp)
                            .foregroundStyle(HDTheme.textTertiary)
                        Text(entry.message)
                            .foregroundStyle(HDTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(HDFont.mono)
                    .textSelection(.enabled)
                    .id(entry.id)
                }
            }
            .padding(10)
        }
        .defaultScrollAnchor(.bottom)
        .background(HDTheme.bgBase, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(HDTheme.hairline, lineWidth: 1)
        )
    }
}
