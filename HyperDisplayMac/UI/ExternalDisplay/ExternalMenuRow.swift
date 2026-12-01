import SwiftUI

/// One menu-bar row per external display (only when one is connected). The whole row opens the
/// console on that display's lane; during a 15 s trial it shows the countdown and a 保留 shortcut.
struct ExternalMenuRow: View {
    let store: ExternalDisplayStore
    let display: ExternalDisplaySnapshot
    let onOpen: () -> Void

    @State private var isHovering = false

    var body: some View {
        let pending = store.pendingChange.flatMap { $0.displayID.uuid == display.id.uuid ? $0 : nil }

        HStack(spacing: 8) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    Image(systemName: HDSymbol.externalDisplay)
                        .font(.system(size: 12, weight: .light))
                        .foregroundStyle(HDTheme.silverLo)
                        .frame(width: 16)
                    Text(display.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HDTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 6)
                    if let pending {
                        TimelineView(.periodic(from: pending.deadline.addingTimeInterval(-20), by: 1)) { context in
                            let remaining = max(0, Int(pending.deadline.timeIntervalSince(context.date).rounded(.up)))
                            Text("待确认 \(remaining)s")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(HDTheme.ledAttention)
                        }
                    } else {
                        Text("\(display.current.compactTitle.replacingOccurrences(of: " ", with: "")) · \(display.current.refreshReadout)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(HDTheme.textTertiary)
                            .lineLimit(1)
                        if let dot = display.laneDot {
                            Circle().fill(dot).frame(width: 5, height: 5)
                        }
                        Image(systemName: HDSymbol.chevronRight)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(HDTheme.textTertiary)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovering ? HDTheme.surface1 : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .help("在控制台中管理 \(display.name) 的清晰度与色彩")
            .accessibilityLabel("\(display.name)，\(display.current.fullTitle)")

            if pending != nil {
                Button("保留") { store.confirmPendingChange() }
                    .buttonStyle(HDSecondaryButtonStyle(isSelected: true))
            }
        }
    }
}
