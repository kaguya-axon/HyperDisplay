import SwiftUI

/// Shared scene segmented control (main window + menu bar panel).
/// Custom professional tuning (`activeScene == nil`) leaves all three segments un-highlighted.
struct SceneSelector: View {
    @ObservedObject var controller: DisplayController
    var compact: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionNamespace

    var body: some View {
        let phase = controller.phase
        let isLocked = phase.isTransitioning
        let selected = controller.pendingScene ?? controller.activeScene

        VStack(alignment: compact ? .leading : .center, spacing: compact ? 0 : 8) {
            HStack(spacing: 2) {
                ForEach(StreamScene.allCases) { scene in
                    segment(scene, isSelected: selected == scene)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: HDTheme.controlRadius, style: .continuous)
                    .fill(HDTheme.bgBase)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HDTheme.controlRadius, style: .continuous)
                    .strokeBorder(HDTheme.hairline, lineWidth: 1)
            )
            .disabled(isLocked)
            .opacity(isLocked ? 0.55 : 1)

            if !compact {
                Text(caption(selected: selected))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(HDTheme.textTertiary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("场景")
    }

    private func segment(_ scene: StreamScene, isSelected: Bool) -> some View {
        Button {
            choose(scene)
        } label: {
            Text(scene.title)
                .font(.system(size: compact ? 12 : 12.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? HDTheme.textPrimary : HDTheme.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: compact ? 24 : 26)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: HDTheme.controlRadius - 2, style: .continuous)
                            .fill(HDTheme.surface2)
                            .overlay(
                                RoundedRectangle(cornerRadius: HDTheme.controlRadius - 2, style: .continuous)
                                    .strokeBorder(HDTheme.hairlineStrong, lineWidth: 1)
                            )
                            .matchedGeometryEffect(id: "sceneSelection", in: selectionNamespace)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(scene.subtitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func choose(_ scene: StreamScene) {
        withAnimation(HDMotion.standard(reduceMotion: reduceMotion)) {
            controller.selectSceneDebounced(scene)
        }
    }

    private func caption(selected: StreamScene?) -> String {
        let profile = controller.deviceProfile
        guard let scene = selected else {
            let combo = "\(HDFormat.codecLabel(controller.preferredCodecMode)) · \(controller.bitrateMbps) Mbps"
            return "自定义专业参数：\(combo)"
        }
        let rec = profile.recommended(for: scene)
        let combo = "\(HDFormat.codecLabel(profile.clamp(rec.codec))) · \(rec.bitrateMbps) Mbps"
        let name = controller.connectedHello == nil ? "通用 iPad" : profile.marketingName
        switch scene {
        case .auto:
            return "为 \(name) 自动选择：\(combo)"
        case .lowLatency, .maxQuality:
            return "\(scene.title) · \(name)：\(combo)"
        }
    }
}
