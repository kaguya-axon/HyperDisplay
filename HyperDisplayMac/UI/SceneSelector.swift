import SwiftUI

/// Shared scene segmented control (main window + menu bar panel).
/// Custom professional tuning (`activeScene == nil`) leaves all three segments un-highlighted.
struct SceneSelector: View {
    @ObservedObject var controller: DisplayController
    var compact: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let phase = controller.phase
        let isLocked = phase.isTransitioning
        let selected = controller.pendingScene ?? controller.activeScene

        VStack(alignment: compact ? .leading : .center, spacing: compact ? 0 : 8) {
            HDSegmentedTrack(
                items: StreamScene.allCases,
                selection: selected,
                compact: compact,
                help: { $0.subtitle },
                onSelect: choose
            ) { scene, isSelected in
                HDSegmentText(text: scene.title, isSelected: isSelected, compact: compact)
            }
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
