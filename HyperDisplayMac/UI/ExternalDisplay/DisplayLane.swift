import SwiftUI

/// Which display the console manages. External lanes are keyed by display UUID so they survive
/// re-plugging (the CGDirectDisplayID may change).
enum DisplayLane: Hashable {
    case iPad
    case external(String)

    /// `@SceneStorage` encoding: "" = iPad, otherwise the external display UUID.
    init(storage: String) {
        self = storage.isEmpty ? .iPad : .external(storage)
    }

    var storage: String {
        switch self {
        case .iPad: return ""
        case .external(let uuid): return uuid
        }
    }

    var externalUUID: String? {
        if case .external(let uuid) = self { return uuid }
        return nil
    }
}

/// Stage header switcher. Only rendered when at least one physical external display exists;
/// equivalent to clicking a tile on the stage (keyboard / VoiceOver entry).
struct DisplayLaneSwitcher: View {
    let displays: [ExternalDisplaySnapshot]
    let selection: DisplayLane
    let onSelect: (DisplayLane) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let maxInlineExternal = 2

    var body: some View {
        // Up to three segments; with more than two external displays the third becomes a menu.
        let fitsInline = displays.count <= Self.maxInlineExternal
        let inline = fitsInline ? displays : Array(displays.prefix(1))
        let overflow = fitsInline ? [] : Array(displays.dropFirst(1))
        let items: [DisplayLane] = [.iPad] + inline.map { .external($0.id.uuid) }
        let selected: DisplayLane? = items.contains(selection) ? selection : nil

        HStack(spacing: 4) {
            HDSegmentedTrack(
                items: items,
                selection: selected,
                compact: true,
                fillsWidth: false,
                help: { help(for: $0) },
                onSelect: choose
            ) { lane, isSelected in
                segmentLabel(lane, isSelected: isSelected)
            }

            if !overflow.isEmpty {
                Menu {
                    ForEach(overflow) { display in
                        Button(display.name) { choose(.external(display.id.uuid)) }
                    }
                } label: {
                    Text("外接")
                        .font(.system(size: 12, weight: overflowSelected(overflow) ? .semibold : .regular))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .foregroundStyle(overflowSelected(overflow) ? HDTheme.textPrimary : HDTheme.textSecondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("选择要管理的显示器")
    }

    private func overflowSelected(_ overflow: [ExternalDisplaySnapshot]) -> Bool {
        overflow.contains { selection == .external($0.id.uuid) }
    }

    private func choose(_ lane: DisplayLane) {
        withAnimation(HDMotion.standard(reduceMotion: reduceMotion)) {
            onSelect(lane)
        }
    }

    private func display(for lane: DisplayLane) -> ExternalDisplaySnapshot? {
        guard let uuid = lane.externalUUID else { return nil }
        return displays.first { $0.id.uuid == uuid }
    }

    private func help(for lane: DisplayLane) -> String? {
        guard let display = display(for: lane) else { return "iPad 副屏 · 投屏与场景" }
        return display.name
    }

    @ViewBuilder
    private func segmentLabel(_ lane: DisplayLane, isSelected: Bool) -> some View {
        let display = display(for: lane)
        HStack(spacing: 5) {
            Image(systemName: display == nil ? HDSymbol.iPad : HDSymbol.externalDisplay)
                .font(.system(size: 10.5, weight: .light))
            Text(display.map { Self.truncated($0.name) } ?? "iPad 副屏")
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
            if let dot = display?.laneDot, dot != HDTheme.ledLive {
                Circle().fill(dot).frame(width: 5, height: 5)
                    .accessibilityLabel("有可优化项")
            }
        }
        .foregroundStyle(isSelected ? HDTheme.textPrimary : HDTheme.textSecondary)
    }

    static func truncated(_ name: String, limit: Int = 14) -> String {
        name.count > limit ? String(name.prefix(limit - 1)) + "…" : name
    }
}
