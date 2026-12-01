import SwiftUI

/// Shared 15 s "keep this mode?" bar, used both embedded in the console hero and inside the
/// floating panel on the changed display. The countdown is derived from the engine-owned
/// `deadline`; the view only steps once per second (no per-frame animation on a high-refresh panel).
struct ModeConfirmBar: View {
    enum Style { case embedded, floating }

    let pending: PendingDisplayChange
    var style: Style = .embedded
    var animates: Bool = true
    let onKeep: () -> Void
    let onRevert: () -> Void

    static let trialSeconds: Double = 15

    var body: some View {
        // Ticks aligned to whole seconds before the deadline.
        let start = pending.deadline.addingTimeInterval(-(Self.trialSeconds + 5))
        TimelineView(.periodic(from: start, by: 1)) { context in
            let remaining = max(0, Int(pending.deadline.timeIntervalSince(context.date).rounded(.up)))
            content(remaining: remaining)
        }
    }

    private var title: String {
        switch pending.kind {
        case .clarity: return "保留这个清晰度吗？"
        case .refreshRate: return "保留这个刷新率吗？"
        case .optimize: return "保留这次优化吗？"
        }
    }

    private func content(remaining: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            CountdownRing(remaining: remaining, total: Int(Self.trialSeconds), animates: animates)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HDTheme.textPrimary)
                Text("\(pending.to.fullTitle)（原 \(pending.from.fullTitle)）")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(HDTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let reason = pending.fallbackReason, !reason.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: HDSymbol.info)
                            .font(.system(size: 10))
                            .foregroundStyle(HDTheme.silverLo)
                        Text(reason)
                            .font(.system(size: 11))
                            .foregroundStyle(HDTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("\(remaining) 秒后自动恢复")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(HDTheme.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button("恢复", action: onRevert)
                    .buttonStyle(HDSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .help("恢复原模式（esc）")
                Button(action: onKeep) {
                    HStack(spacing: 4) {
                        Text("保留")
                        Image(systemName: "return")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(HDTheme.textTertiary)
                    }
                }
                .buttonStyle(HDPrimaryButtonStyle(minWidth: 84))
                .keyboardShortcut(.defaultAction)
                .help("保留新模式（↩）")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: style == .floating ? 460 : nil)
        .background(
            RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous)
                .fill(HDTheme.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous)
                .strokeBorder(HDTheme.silverGradient, lineWidth: 1)
                .opacity(0.7)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title)，\(remaining) 秒后自动恢复")
    }
}

/// 22 pt ring that steps once per second (0.25 s ease), never animates per-frame.
struct CountdownRing: View {
    let remaining: Int
    let total: Int
    var animates: Bool = true

    var body: some View {
        let fraction = total > 0 ? Double(remaining) / Double(total) : 0
        ZStack {
            Circle()
                .stroke(HDTheme.hairlineStrong, lineWidth: 2)
            Circle()
                .trim(from: 0, to: min(1, max(0, fraction)))
                .stroke(HDTheme.silverHi, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(animates ? .easeOut(duration: 0.25) : nil, value: remaining)
            Text("\(remaining)")
                .font(.system(size: 9.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(HDTheme.textPrimary)
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}
