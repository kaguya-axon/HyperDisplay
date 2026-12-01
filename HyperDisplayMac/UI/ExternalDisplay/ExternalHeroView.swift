import SwiftUI

/// External display hero: one LED, plain-language headline + detail, up to two chips and a single
/// primary action (or the embedded 15 s confirm bar while a trial is pending on this display).
struct ExternalHeroView: View {
    let store: ExternalDisplayStore
    let display: ExternalDisplaySnapshot
    var animates: Bool = true

    @State private var transientResult: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pending = store.pendingChange
        let pendingHere = pending?.displayID.uuid == display.id.uuid

        VStack(spacing: 14) {
            VStack(spacing: 6) {
                HStack(spacing: 9) {
                    StatusLED(status: display.heroStatus, size: 8)
                    Text("\(display.name) · \(display.current.compactTitle) · \(display.current.refreshHz) Hz")
                        .font(HDFont.hero)
                        .monospacedDigit()
                        .foregroundStyle(HDTheme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .accessibilityElement(children: .combine)

                detailLine
            }
            .frame(maxWidth: .infinity)

            chips

            Group {
                if let pending, pendingHere {
                    ModeConfirmBar(
                        pending: pending,
                        animates: animates,
                        onKeep: { store.confirmPendingChange() },
                        onRevert: { store.revertPendingChange() }
                    )
                    .transition(.opacity)
                } else {
                    actionArea(otherPending: pending != nil)
                        .transition(.opacity)
                }
            }
            .frame(minHeight: 30)
        }
        .animation(animates ? HDMotion.standard(reduceMotion: reduceMotion) : nil, value: pendingHere)
        .onChange(of: pending) { old, new in
            guard let old, new == nil, old.displayID.uuid == display.id.uuid else { return }
            noteTrialFinished(old)
        }
        .task(id: transientResult) {
            guard transientResult != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            transientResult = nil
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detailLine: some View {
        if let error = display.lastError {
            Text(error)
                .font(.system(size: 12))
                .foregroundStyle(HDTheme.ledFault.opacity(0.9))
                .multilineTextAlignment(.center)
        } else if display.isMirrored {
            Text("当前为镜像模式，清晰度由主屏决定")
                .font(.system(size: 12))
                .foregroundStyle(HDTheme.textSecondary)
        } else {
            let details = display.sortedDiagnoses.compactMap(\.detail).prefix(2)
            if !details.isEmpty {
                Text(details.joined(separator: "；"))
                    .font(.system(size: 12))
                    .foregroundStyle(HDTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var chips: some View {
        let top = Array(display.sortedDiagnoses.prefix(2))
        if let transientResult {
            HDChip(text: transientResult, symbol: HDSymbol.reset, tone: .info)
                .transition(.opacity)
        } else if !top.isEmpty {
            HStack(spacing: 8) {
                ForEach(Array(top.enumerated()), id: \.offset) { _, diagnosis in
                    HDChip(text: diagnosis.chipText, symbol: diagnosis.chipSymbol, tone: diagnosis.level.chipTone)
                }
            }
        }
    }

    // MARK: Primary action state machine

    @ViewBuilder
    private func actionArea(otherPending: Bool) -> some View {
        let fixable = display.diagnoses.contains(where: \.isFixedByOptimize)
        let blocked = otherPending || store.hasPendingConfiguration

        if store.hasPendingConfiguration && store.pendingChange == nil {
            // A rollback failed and is parked by the engine: offer an explicit retry.
            VStack(spacing: 6) {
                Button {
                    store.revertPendingChange()
                } label: {
                    Label("重试恢复原模式", systemImage: HDSymbol.reset)
                }
                .buttonStyle(HDPrimaryButtonStyle())
                caption("上次恢复未完成，显示器重新可用后会自动再试")
            }
        } else if fixable && !display.isMirrored {
            VStack(spacing: 6) {
                Button {
                    optimize()
                } label: {
                    Label(display.lastError == nil ? "一键优化" : "重试优化", systemImage: HDSymbol.optimize)
                }
                .buttonStyle(HDPrimaryButtonStyle())
                .disabled(blocked)
                caption(optimizeCaption)
            }
        } else if display.diagnoses.contains(where: { if case .limitedSignal = $0 { return true } else { return false } }) {
            VStack(spacing: 6) {
                Button {
                    store.openDisplaySettings()
                } label: {
                    Label("打开显示器设置", systemImage: HDSymbol.openSettings)
                }
                .buttonStyle(HDPrimaryButtonStyle())
                caption("在显示器菜单把「黑电平」设为「高」，或换用支持 DP 的 USB-C 线")
            }
        } else if display.current.isHiDPI && display.isCalibrated {
            HStack(spacing: 6) {
                Image(systemName: HDSymbol.optimal)
                    .font(.system(size: 12))
                    .foregroundStyle(HDTheme.ledLive)
                Text("已是最佳状态")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HDTheme.textSecondary)
            }
        } else {
            Color.clear.frame(height: 0)
        }
    }

    private func optimize() {
        if display.canOptimizeMode {
            store.oneTapOptimize(display.id)
        } else if display.hdrActive {
            // No HiDPI mode to switch to: still fix the colour side, HDR first.
            store.setHDRModeEnabled(false, on: display.id)
        } else {
            store.applyColorPreset(.macMatch, on: display.id)
        }
    }

    private var optimizeCaption: String {
        let hdrNote = display.hdrActive ? "先关闭 HDR，" : ""
        guard display.canOptimizeMode, let tier = display.recommendedTier else {
            return display.hdrActive ? "将关闭 HDR，之后可选择「Mac 同色」" : "将应用「Mac 同色」"
        }
        let badge = tier.isHiDPI ? " HiDPI" : ""
        return "将\(hdrNote)切到「\(tier.id.title) \(HDSize.text(tier.logicalSize))\(badge)」并应用「Mac 同色」"
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(HDTheme.textTertiary)
            .multilineTextAlignment(.center)
    }

    private func noteTrialFinished(_ old: PendingDisplayChange) {
        let kept = display.current.logicalSize == old.to.logicalSize && display.current.refreshHz == old.to.refreshHz
        guard !kept else { return }
        withAnimation(animates ? HDMotion.standard(reduceMotion: reduceMotion) : nil) {
            transientResult = "已恢复为 \(HDSize.text(old.from.logicalSize)) · \(old.from.refreshHz) Hz"
        }
    }
}
