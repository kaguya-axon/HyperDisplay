import SwiftUI

/// One clarity tier (186 × 104): title + recommended/current badge, logical size with optional
/// ‹ › variants, HiDPI/standard plate and a three-state Hz confidence readout.
struct ClarityTierCard: View {
    let tier: ClarityTier
    let isLocked: Bool
    let onSelect: (CGSize?) -> Void

    @State private var isHovering = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: HDTheme.controlRadius + 2, style: .continuous)
    }

    var body: some View {
        let enabled = tier.isAvailable && !isLocked

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(tier.id.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HDTheme.textPrimary)
                Spacer(minLength: 4)
                if tier.isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(HDTheme.silverGradient)
                        .accessibilityLabel("当前")
                } else if tier.isRecommended {
                    Text("推荐")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(HDTheme.textPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .overlay(Capsule().strokeBorder(HDTheme.silverGradient, lineWidth: 1).opacity(0.8))
                }
            }

            sizeRow(enabled: enabled)

            HStack(spacing: 6) {
                plate
                if tier.isHiDPI, let note = tier.path.badgeNote {
                    Text(note)
                        .font(.system(size: 10))
                        .foregroundStyle(HDTheme.textTertiary)
                        .lineLimit(1)
                }
                if tier.isHiDPI && tier.path == .virtualMirror {
                    Image(systemName: HDSymbol.info)
                        .font(.system(size: 9))
                        .foregroundStyle(HDTheme.textTertiary)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            .help(pathHelp)

            hzRow
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .background(shape.fill(tier.isCurrent ? HDTheme.surface2 : (isHovering && enabled ? HDTheme.surface2.opacity(0.6) : HDTheme.surface1)))
        .overlay {
            if tier.isCurrent {
                shape.strokeBorder(HDTheme.silverGradient, lineWidth: 1).opacity(0.8)
            } else {
                shape.strokeBorder(HDTheme.hairline, lineWidth: 1)
            }
        }
        .contentShape(shape)
        .opacity(tier.isAvailable ? 1 : 0.45)
        .onHover { isHovering = $0 }
        .onTapGesture {
            guard enabled, !tier.isCurrent else { return }
            onSelect(nil)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(tier.isCurrent ? .isSelected : [])
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAction {
            guard enabled, !tier.isCurrent else { return }
            onSelect(nil)
        }
    }

    @ViewBuilder
    private func sizeRow(enabled: Bool) -> some View {
        let variants = tier.variants
        let index = variants.firstIndex(of: tier.logicalSize)
        HStack(spacing: 4) {
            if variants.count > 1, let index {
                variantButton(symbol: HDSymbol.chevronLeft, target: index > 0 ? variants[index - 1] : nil, enabled: enabled)
            }
            Text(tier.isAvailable ? HDSize.text(tier.logicalSize) : "—")
                .font(HDFont.readoutSmall)
                .foregroundStyle(HDTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .layoutPriority(1)
            if variants.count > 1, let index {
                variantButton(
                    symbol: HDSymbol.chevronRight,
                    target: index < variants.count - 1 ? variants[index + 1] : nil,
                    enabled: enabled
                )
            }
        }
    }

    private func variantButton(symbol: String, target: CGSize?, enabled: Bool) -> some View {
        Button {
            if let target { onSelect(target) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(HDTheme.textSecondary)
                .frame(width: 14, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(target == nil || !enabled)
        .opacity(target == nil ? 0.3 : 1)
        .help(target.map { "切换到 \(HDSize.text($0))" } ?? "")
        .accessibilityLabel(target.map { "切换到 \(HDSize.text($0))" } ?? "没有更多尺寸")
    }

    private var plate: some View {
        Text(tier.isHiDPI ? "HiDPI" : "标准")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tier.isHiDPI ? HDTheme.textPrimary : HDTheme.textTertiary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .overlay {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(
                        tier.isHiDPI ? AnyShapeStyle(HDTheme.silverGradient) : AnyShapeStyle(HDTheme.hairlineStrong),
                        lineWidth: 1
                    )
            }
    }

    @ViewBuilder
    private var hzRow: some View {
        if !tier.isAvailable {
            Text(tier.unavailableReason ?? "此显示器不支持")
                .font(.system(size: 11))
                .foregroundStyle(HDTheme.textTertiary)
                .lineLimit(1)
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text(tier.maxHz.readout)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(HDTheme.textSecondary)
                Spacer(minLength: 4)
                Text(tier.maxHz.confidence)
                    .font(.system(size: 10))
                    .foregroundStyle(HDTheme.textTertiary)
            }
            .help(tier.maxHz.confidenceHelp)
        }
    }

    private var pathHelp: String {
        tier.isHiDPI ? tier.path.help : HiDPIPath.standard.help
    }

    private var accessibilityLabel: String {
        var parts = [tier.id.title]
        if tier.isAvailable {
            parts.append(HDSize.text(tier.logicalSize))
            parts.append(tier.isHiDPI ? (tier.path.badgeNote.map { "HiDPI \($0)" } ?? "HiDPI") : "标准")
            parts.append("\(tier.maxHz.readout) \(tier.maxHz.confidence)")
        } else {
            parts.append(tier.unavailableReason ?? "不可用")
        }
        if tier.isRecommended { parts.append("推荐") }
        return parts.joined(separator: "，")
    }
}
