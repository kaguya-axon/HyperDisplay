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
                    Text("\(display.name) · \(display.current.compactTitle) · \(display.current.refreshReadout)")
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
        let top = Array(display.chipDiagnoses.prefix(2))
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
        let fixable = needsModeChange || needsColorFix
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
                caption(display.limitedSignalAdvice ?? "请在显示器菜单检查「黑电平 / RGB 范围 / 色彩格式」")
            }
        } else if display.isInGoodShape {
            HStack(spacing: 6) {
                Image(systemName: HDSymbol.optimal)
                    .font(.system(size: 12))
                    .foregroundStyle(HDTheme.ledLive)
                Text(display.isCalibrated ? "已是最佳状态" : "显示状态良好")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HDTheme.textSecondary)
            }
        } else {
            Color.clear.frame(height: 0)
        }
    }

    /// Already-HiDPI displays (4K / 5K, or a size the user picked) keep their mode: only the colour
    /// side is fixed, so one-tap never silently changes a chosen HiDPI size.
    private var needsModeChange: Bool {
        display.canOptimizeMode && !display.current.isHiDPI
    }

    private var needsColorFix: Bool {
        display.diagnoses.contains {
            switch $0 {
            case .hdrActive, .bt2020OverWideICC: return true
            case .factoryColor(let wideGamut): return wideGamut
            case .notHiDPI, .limitedSignal, .calibrated, .hiDPIActive: return false
            }
        }
    }

    private func optimize() {
        store.oneTapOptimize(display.id)
    }

    private var optimizeCaption: String {
        let hdrNote = display.hdrActive ? "先关闭 HDR，" : ""
        if needsModeChange, let tier = display.recommendedTier {
            let note = tier.path.badgeNote.map { " · \($0)" } ?? ""
            return "将\(hdrNote)切到「\(tier.id.title) \(HDSize.text(tier.logicalSize)) HiDPI\(note)」并应用「Mac 同色」"
        }
        return display.hdrActive ? "保持当前分辨率，关闭 HDR 并应用「Mac 同色」" : "保持当前分辨率，应用「Mac 同色」"
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(HDTheme.textTertiary)
            .multilineTextAlignment(.center)
    }

    private func noteTrialFinished(_ old: PendingDisplayChange) {
        let kept = display.current.matchesTrial(old.to)
        guard !kept else { return }
        withAnimation(animates ? HDMotion.standard(reduceMotion: reduceMotion) : nil) {
            transientResult = "已恢复为 \(HDSize.text(old.from.logicalSize)) · \(old.from.refreshReadout)"
        }
    }
}
