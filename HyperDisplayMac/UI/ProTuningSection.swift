import SwiftUI

/// 专业调校 (collapsed by default). Every control calls an explicit intent; nothing uses `.onChange`.
struct ProTuningSection: View {
    @ObservedObject var controller: DisplayController
    @Binding var isExpanded: Bool

    var body: some View {
        HDDisclosureSection(
            title: "专业调校",
            symbol: "slider.horizontal.3",
            summary: summary,
            isExpanded: $isExpanded
        ) {
            ProTuningContent(controller: controller)
        }
    }

    private var summary: String {
        guard let scene = controller.activeScene else {
            return "自定义 · \(HDFormat.codecLabel(controller.preferredCodecMode))"
        }
        return scene == .auto ? "自动" : "场景 · \(scene.title)"
    }
}

private struct ProTuningContent: View {
    @ObservedObject var controller: DisplayController

    @State private var draftBitrate: Double = 0
    @State private var isEditingBitrate = false

    private var bitrateUpperBound: Double {
        max(600, Double(controller.bitrateMbps))
    }

    var body: some View {
        let profile = controller.deviceProfile
        let locked = controller.phase.isTransitioning

        VStack(alignment: .leading, spacing: 16) {
            row(label: "编码画质") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(CodecProfileMode.allCases) { codec in
                        codecRow(codec, allowed: profile.allows(codec))
                    }
                }
            }

            row(label: "编码策略") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: Binding(
                        get: { controller.prioritizeSpeed },
                        set: { controller.userSetPrioritizeSpeed($0) }
                    )) {
                        Text("速度优先")
                            .font(.system(size: 12))
                            .foregroundStyle(HDTheme.textPrimary)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)

                    if !controller.prioritizeSpeed {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(HDTheme.ledAttention)
                            Text("关闭后编码延迟约 3×（实测约 30 ms）")
                                .font(.system(size: 11))
                                .foregroundStyle(HDTheme.textSecondary)
                        }
                    } else {
                        Text("实测编码 P50 约 9 ms，推荐常开。")
                            .font(.system(size: 11))
                            .foregroundStyle(HDTheme.textTertiary)
                    }
                }
            }

            row(label: "目标码率") {
                HStack(spacing: 12) {
                    Slider(
                        value: Binding(
                            get: { isEditingBitrate ? draftBitrate : Double(controller.bitrateMbps) },
                            set: { newValue in
                                if !isEditingBitrate {
                                    isEditingBitrate = true
                                }
                                draftBitrate = newValue
                            }
                        ),
                        in: 60...bitrateUpperBound,
                        step: 10
                    ) { editing in
                        if editing {
                            if !isEditingBitrate {
                                draftBitrate = Double(controller.bitrateMbps)
                                isEditingBitrate = true
                            }
                        } else {
                            let committed = Int(draftBitrate.rounded())
                            isEditingBitrate = false
                            if committed != controller.bitrateMbps {
                                controller.commitBitrate(committed)
                            }
                        }
                    }
                    .controlSize(.small)
                    .frame(maxWidth: 260)

                    Text("\(Int((isEditingBitrate ? draftBitrate : Double(controller.bitrateMbps)).rounded())) Mbps")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(HDTheme.textPrimary)
                        .frame(width: 72, alignment: .trailing)
                }
            }

            HStack {
                Text(controller.activeScene == nil ? "已使用自定义参数，场景选择不再高亮。" : "当前参数来自场景预设。")
                    .font(.system(size: 11))
                    .foregroundStyle(HDTheme.textTertiary)
                Spacer()
                Button {
                    controller.resetToAutomatic()
                } label: {
                    Label("恢复自动最优", systemImage: "arrow.clockwise")
                }
                .buttonStyle(HDSecondaryButtonStyle())
                .disabled(controller.activeScene == .auto)
            }
        }
        .disabled(locked)
        .opacity(locked ? 0.6 : 1)
    }

    private func codecRow(_ codec: CodecProfileMode, allowed: Bool) -> some View {
        let isSelected = controller.preferredCodecMode == codec
        return Button {
            controller.userSetCodec(codec)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? AnyShapeStyle(HDTheme.silverGradient) : AnyShapeStyle(HDTheme.textTertiary))
                Text(codec.displayName)
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? HDTheme.textPrimary : HDTheme.textSecondary)
                if !allowed {
                    Text("此 iPad 无 4:2:2 硬件解码")
                        .font(.system(size: 11))
                        .foregroundStyle(HDTheme.textTertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!allowed)
        .opacity(allowed ? 1 : 0.45)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func row<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(HDTheme.textSecondary)
                .frame(width: 64, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }
}
