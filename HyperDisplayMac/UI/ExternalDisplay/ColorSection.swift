import SwiftUI

/// 色彩 card: HDR / signal guide bar → three presets → A/B, 校色板, undoable factory reset.
struct ColorSection: View {
    let store: ExternalDisplayStore
    let display: ExternalDisplaySnapshot
    let isLocked: Bool

    @State private var undoToken: UndoToken?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var studioOpen: Bool { store.studio?.target.uuid == display.id.uuid }

    var body: some View {
        let color = display.color
        let colorLocked = color.hdrLocksColor || isLocked

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label {
                    HDSectionLabel(text: "色彩")
                } icon: {
                    Image(systemName: HDSymbol.color)
                        .font(.system(size: 10))
                        .foregroundStyle(HDTheme.textTertiary)
                }
                Spacer()
                summary
            }

            guideBars

            VStack(alignment: .leading, spacing: 8) {
                HDSegmentedTrack(
                    items: ColorPreset.allCases,
                    selection: display.highlightedPreset,
                    onSelect: { preset in
                        withAnimation(HDMotion.standard(reduceMotion: reduceMotion)) {
                            store.applyColorPreset(preset, on: display.id)
                        }
                    }
                ) { preset, isSelected in
                    HDSegmentText(text: preset.title, isSelected: isSelected)
                }
                .disabled(colorLocked)
                .opacity(colorLocked ? 0.55 : 1)

                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(HDTheme.textTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                CompareHoldButton(
                    onBegin: { store.beginCompareOriginal(on: display.id) },
                    onEnd: { store.endCompareOriginal(on: display.id) }
                )
                .disabled(colorLocked || color.isFactory)

                Button {
                    if studioOpen {
                        store.closeStudio()
                    } else {
                        store.openStudio(target: display.id)
                    }
                } label: {
                    Label(studioOpen ? "关闭校色板" : "校色板…", systemImage: HDSymbol.studio)
                }
                .buttonStyle(HDSecondaryButtonStyle(isSelected: studioOpen))
                .disabled((colorLocked && !studioOpen) || store.referenceDisplayID == nil)
                .help(store.referenceDisplayID == nil ? "没有可作为参照的另一块屏幕" : "在 Mac 屏与此屏相邻边各显示一张参考卡，拖动滑杆实时对齐")

                Spacer()

                if let token = undoToken {
                    Button {
                        store.undo(token)
                        undoToken = nil
                    } label: {
                        Label("撤销", systemImage: HDSymbol.reset)
                    }
                    .buttonStyle(HDTextButtonStyle(tint: HDTheme.textPrimary))
                    .transition(.opacity)
                } else {
                    Button {
                        let token = store.resetColorToFactory(on: display.id)
                        withAnimation(HDMotion.standard(reduceMotion: reduceMotion)) {
                            undoToken = token
                        }
                    } label: {
                        Label("恢复出厂", systemImage: HDSymbol.reset)
                    }
                    .buttonStyle(HDTextButtonStyle())
                    .disabled(color.isFactory || isLocked)
                    .help("恢复显示器出厂色彩配置，8 秒内可撤销")
                }
            }
        }
        .hdCard()
        .task(id: undoToken) {
            guard undoToken != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            withAnimation(HDMotion.standard(reduceMotion: reduceMotion)) {
                undoToken = nil
            }
        }
    }

    // MARK: Summary / caption

    @ViewBuilder
    private var summary: some View {
        let text: String = {
            if undoToken != nil { return "已恢复出厂 · 8 秒内可撤销" }
            if studioOpen { return "校色中…" }
            if display.color.isComparingOriginal { return "正在显示原色" }
            if display.color.isFactory { return "出厂配置" }
            if display.color.adjustment != .neutral { return "✓ 已自定义" }
            if let preset = display.color.preset { return "✓ \(preset.title)" }
            return display.color.profileName
        }()
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(HDTheme.textTertiary)
            .lineLimit(1)
    }

    private var caption: String {
        if display.color.hdrLocksColor {
            return display.signal.hdrActive == nil
                ? "无法确认 HDR 状态，暂不改写色彩配置"
                : "关闭 HDR 后可启用 Mac 同色与校色板"
        }
        if let preset = display.highlightedPreset { return preset.caption }
        if display.color.adjustment != .neutral {
            return "已在校色板中自定义；选择任一预设会重置四个滑杆"
        }
        return ColorPreset.macMatch.caption
    }

    // MARK: Guide bars

    @ViewBuilder
    private var guideBars: some View {
        if display.hdrActive {
            guideBar(symbol: HDSymbol.hdr, text: "已开启 HDR：桌面内容会被压暗发灰。日常使用建议关闭。") {
                if display.signal.hdrSupported == true {
                    Button("关闭 HDR") {
                        store.setHDRModeEnabled(false, on: display.id)
                    }
                    .buttonStyle(HDSecondaryButtonStyle(isSelected: true))
                    .disabled(isLocked)
                    .help("直接关闭此显示器的 HDR 模式")
                }
                settingsButton
            }
        } else if display.diagnoses.contains(.bt2020OverWideICC) {
            guideBar(symbol: HDSymbol.compare, text: "系统套用了 BT.2020 配置，超出面板实际色域导致画面发淡。选一个预设即可修正。") {
                EmptyView()
            }
        }
        if let limited = limitedSignal {
            guideBar(symbol: HDSymbol.warning, text: limited) {
                Image(systemName: HDSymbol.info)
                    .font(.system(size: 11))
                    .foregroundStyle(HDTheme.textTertiary)
                    .help("显示器菜单无法由软件远程控制；DP Alt Mode 线缆通常直接输出全范围 RGB。")
            }
        }
    }

    private var limitedSignal: String? {
        for diagnosis in display.diagnoses {
            if case .limitedSignal(let encoding, let range) = diagnosis {
                if range == .limited {
                    return "信号为有限范围：纯黑会发灰。在显示器菜单把「黑电平」设为「高」，或换用支持 DP 的 USB-C 线。"
                }
                return "信号为 \(encoding.title)：细小彩色文字会偏软。换用支持 DP 的 USB-C 线通常可恢复 RGB。"
            }
        }
        return nil
    }

    private var settingsButton: some View {
        Button {
            store.openDisplaySettings()
        } label: {
            Label("显示器设置", systemImage: HDSymbol.openSettings)
        }
        .buttonStyle(HDTextButtonStyle())
    }

    private func guideBar<Actions: View>(symbol: String, text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(HDTheme.ledAttention.opacity(0.9))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(HDTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(HDTheme.surface2, in: RoundedRectangle(cornerRadius: HDTheme.controlRadius, style: .continuous))
    }
}
