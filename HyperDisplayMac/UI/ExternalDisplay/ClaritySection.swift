import SwiftUI

/// 清晰度 card: three tier cards → game hint → refresh-rate quick switch → font smoothing.
struct ClaritySection: View {
    let store: ExternalDisplayStore
    let display: ExternalDisplaySnapshot
    let isLocked: Bool

    @State private var smoothingChanged = false

    var body: some View {
        let modeLocked = isLocked || display.isMirrored

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label {
                    HDSectionLabel(text: "清晰度")
                } icon: {
                    Image(systemName: HDSymbol.clarity)
                        .font(.system(size: 10))
                        .foregroundStyle(HDTheme.textTertiary)
                }
                Spacer()
                Text(summary)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(HDTheme.textTertiary)
            }

            HStack(spacing: 8) {
                ForEach(display.tiers) { tier in
                    ClarityTierCard(tier: tier, isLocked: modeLocked) { variant in
                        store.applyClarityTier(tier.id, variant: variant, on: display.id)
                    }
                }
            }
            .opacity(modeLocked && !display.isMirrored ? 0.55 : 1)

            if display.isMirrored {
                hint("镜像模式下清晰度由主屏决定")
            } else if let note = gameHint {
                hint(note)
            }

            refreshRow(locked: modeLocked)

            smoothingRow
        }
        .hdCard()
    }

    private var summary: String {
        if let tier = display.currentTier { return "当前 · \(tier.id.title)" }
        return "当前 · \(display.current.compactTitle)\(display.current.isHiDPI ? " HiDPI" : "")"
    }

    /// Only when the native tier's real top refresh rate beats the recommended tier's.
    private var gameHint: String? {
        guard let recommended = display.tiers.first(where: \.isRecommended),
              let native = display.tiers.first(where: { $0.id == .native && $0.isAvailable }),
              let nativeHz = native.maxHz.value,
              recommended.id != .native else { return nil }
        // Unknown (not yet measured, e.g. a virtual canvas) never triggers the hint: no guessing.
        guard let recHz = recommended.maxHz.value, recHz < nativeHz else { return nil }
        return "全屏游戏建议用「原生高空间」以保持 \(nativeHz) Hz"
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(HDTheme.textTertiary)
    }

    private func refreshRow(locked: Bool) -> some View {
        HStack(spacing: 8) {
            rowLabel("刷新率", symbol: HDSymbol.refreshRate)
            if display.refreshRates.isEmpty {
                Text("\(display.current.refreshReadout)")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(HDTheme.textSecondary)
            } else {
                HStack(spacing: 4) {
                    ForEach(display.refreshRates, id: \.self) { hz in
                        let isCurrent = hz == display.current.refreshHz
                        Button {
                            guard !isCurrent else { return }
                            store.setRefreshRate(hz, on: display.id)
                        } label: {
                            Text("\(hz)")
                                .monospacedDigit()
                                .frame(minWidth: 26)
                        }
                        .buttonStyle(HDSecondaryButtonStyle(isSelected: isCurrent))
                        .accessibilityLabel("\(hz) 赫兹")
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    }
                }
                .disabled(locked)
                .opacity(locked && !display.isMirrored ? 0.55 : 1)
            }
            Spacer(minLength: 0)
        }
    }

    private var smoothingRow: some View {
        let state = store.fontSmoothing
        return HStack(spacing: 8) {
            rowLabel("字体平滑", symbol: HDSymbol.fontSmoothing)
            HDSegmentedTrack(
                items: state.offeredLevels,
                selection: state.current,
                compact: true,
                fillsWidth: false,
                help: { level in
                    level == nil ? "使用 macOS 默认的文字渲染" : "关闭笔画加粗，文字更细更锐"
                },
                onSelect: { level in
                    store.setFontSmoothing(level)
                    smoothingChanged = true
                }
            ) { level, isSelected in
                HDSegmentText(text: level.smoothingTitle, isSelected: isSelected, compact: true)
            }
            .fixedSize()
            if smoothingChanged {
                Text("新打开的 App 生效")
                    .font(.system(size: 11))
                    .foregroundStyle(HDTheme.textTertiary)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("字体平滑")
    }

    private func rowLabel(_ text: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10.5))
                .foregroundStyle(HDTheme.silverLo)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(HDTheme.textSecondary)
        }
        .frame(width: 76, alignment: .leading)
    }
}
