import SwiftUI

/// 排列与分辨率: quick placement + staged HiDPI field-of-view / refresh rate (explicit "应用").
struct ArrangementSection: View {
    @ObservedObject var controller: DisplayController
    @Binding var isExpanded: Bool

    static let scaleOptions: [(value: Double, title: String)] = [
        (1.0, "原生 Retina"),
        (1.15, "更多空间"),
        (1.30, "最大视野")
    ]

    var body: some View {
        HDDisclosureSection(
            title: "排列与分辨率",
            symbol: "rectangle.3.group",
            summary: summary,
            isExpanded: $isExpanded
        ) {
            ArrangementContent(controller: controller)
        }
    }

    private var summary: String {
        let edge = controller.topology.virtualEdge.map { "iPad 在\($0.title)" } ?? "未放置"
        let scale = Self.scaleOptions.first(where: { abs($0.value - controller.scaleMultiplier) < 0.001 })?.title
            ?? String(format: "%.2f×", controller.scaleMultiplier)
        return "\(edge) · \(scale) · \(controller.targetFPS) Hz"
    }
}

private struct ArrangementContent: View {
    @ObservedObject var controller: DisplayController

    /// Staged (uncommitted) geometry. nil = follow controller.
    @State private var stagedScale: Double?
    @State private var stagedFPS: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let currentScale = controller.scaleMultiplier
        let currentFPS = controller.targetFPS
        let scale = stagedScale ?? currentScale
        let fps = stagedFPS ?? currentFPS
        let isDirty = abs(scale - currentScale) > 0.001 || fps != currentFPS
        let supports120 = controller.deviceProfile.maxRefreshRate >= 120

        VStack(alignment: .leading, spacing: 16) {
            row(label: "iPad 位置") {
                EdgePlacementControl(
                    controller: controller,
                    current: controller.topology.virtualEdge,
                    showsTitles: true
                )
            }

            row(label: "视野") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(ArrangementSection.scaleOptions, id: \.value) { option in
                            Button {
                                stagedScale = option.value
                            } label: {
                                VStack(spacing: 1) {
                                    Text(option.title)
                                    Text(controller.logicalResolutionLabel(for: option.value))
                                        .font(.system(size: 10))
                                        .monospacedDigit()
                                        .foregroundStyle(HDTheme.textTertiary)
                                }
                                .padding(.vertical, 4)
                                .frame(minWidth: 92)
                            }
                            .buttonStyle(HDSecondaryButtonStyle(isSelected: abs(scale - option.value) < 0.001))
                        }
                    }
                    Text("逻辑分辨率越大，iPad 上可容纳的窗口越多，文字越小。")
                        .font(.system(size: 11))
                        .foregroundStyle(HDTheme.textTertiary)
                }
            }

            row(label: "刷新率") {
                HStack(spacing: 6) {
                    Button("120 Hz") { stagedFPS = 120 }
                        .buttonStyle(HDSecondaryButtonStyle(isSelected: fps == 120))
                        .disabled(!supports120)
                    Button("60 Hz") { stagedFPS = 60 }
                        .buttonStyle(HDSecondaryButtonStyle(isSelected: fps == 60))
                    if !supports120 {
                        Text("此 iPad 不支持 120 Hz")
                            .font(.system(size: 11))
                            .foregroundStyle(HDTheme.textTertiary)
                    }
                }
            }

            if isDirty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(HDTheme.ledAttention)
                    Text("切换需重建虚拟屏，iPad 上的窗口会暂回主屏")
                        .font(.system(size: 12))
                        .foregroundStyle(HDTheme.textSecondary)
                    Spacer(minLength: 8)
                    Button("还原") {
                        stagedScale = nil
                        stagedFPS = nil
                    }
                    .buttonStyle(HDTextButtonStyle())
                    Button("应用") {
                        controller.applyDisplayGeometry(fps: fps, scale: scale)
                        stagedScale = nil
                        stagedFPS = nil
                    }
                    .buttonStyle(HDPrimaryButtonStyle(minWidth: 72))
                    .disabled(controller.phase.isTransitioning)
                }
                .padding(10)
                .background(HDTheme.ledAttention.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(HDTheme.ledAttention.opacity(0.18), lineWidth: 1)
                )
                .transition(.opacity)
            }

            if let separate = controller.topology.spacesHaveSeparateSpaces {
                spacesInfo(separate: separate)
            }
        }
        .animation(HDMotion.standard(reduceMotion: reduceMotion), value: isDirty)
    }

    private func spacesInfo(separate: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(HDTheme.silverLo)
                Text("“显示器具有单独的空间”当前：\(separate ? "开启" : "关闭")")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HDTheme.textSecondary)
            }
            Text(separate
                 ? "开启时菜单栏与程序坞在每块屏幕上独立，窗口需要整体拖过屏幕边界才能移到 iPad。"
                 : "关闭时所有屏幕共享一个空间，窗口可以横跨 Mac 与 iPad。")
                .font(.system(size: 11))
                .foregroundStyle(HDTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("打开桌面与程序坞设置") { controller.openDesktopSpacesSettings() }
                    .buttonStyle(HDSecondaryButtonStyle())
                Button("打开显示器设置") { controller.openDisplaySettings() }
                    .buttonStyle(HDSecondaryButtonStyle())
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HDTheme.bgBase, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
