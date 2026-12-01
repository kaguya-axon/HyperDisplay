import SwiftUI

/// Four intuitive sliders under the Mac-side reference card. Drafts preview on drag
/// (`previewColorAdjustment`, throttled by the engine) and commit on release
/// (`commitColorAdjustment`). Snaps to 0 within ±2; double-click a label to reset that axis.
struct StudioControlsView: View {
    let store: ExternalDisplayStore
    let target: ExternalDisplayID
    /// No built-in reference display: the card itself (Display P3, D65) is the reference.
    var singleScreen: Bool = false
    let onDone: () -> Void

    @State private var draft = ColorAdjustment.neutral
    @State private var editing = false
    /// A live preview was pushed during this drag; release must commit so the engine clears it.
    @State private var didPreview = false
    @State private var saveNotice: SaveNotice?
    @State private var noticeID = 0

    private enum SaveNotice: Equatable { case saved, failed }

    enum Axis: CaseIterable, Identifiable {
        case temperature, tint, blackLevel, vibrance
        var id: Self { self }

        var title: String {
            switch self {
            case .temperature: return "色温"
            case .tint: return "色调"
            case .blackLevel: return "黑位"
            case .vibrance: return "鲜艳度"
            }
        }

        /// Engine sign convention (ICCProfileBuilder): +temperature = warmer (higher mired),
        /// +tint = greener (above the daylight locus), +blackLevel = deeper black, +vibrance = fuller.
        var negativeName: String {
            switch self {
            case .temperature: return "偏冷"
            case .tint: return "偏粉"
            case .blackLevel: return "柔和"
            case .vibrance: return "淡雅"
            }
        }

        var positiveName: String {
            switch self {
            case .temperature: return "偏暖"
            case .tint: return "偏绿"
            case .blackLevel: return "实黑"
            case .vibrance: return "饱满"
            }
        }

        func get(_ a: ColorAdjustment) -> Int {
            switch self {
            case .temperature: return a.temperature
            case .tint: return a.tint
            case .blackLevel: return a.blackLevel
            case .vibrance: return a.vibrance
            }
        }

        func set(_ a: inout ColorAdjustment, _ v: Int) {
            switch self {
            case .temperature: a.temperature = v
            case .tint: a.tint = v
            case .blackLevel: a.blackLevel = v
            case .vibrance: a.vibrance = v
            }
        }
    }

    var body: some View {
        let snapshot = store.snapshot(target)
        let locked = snapshot?.color.hdrLocksColor ?? true
            || store.pendingChange != nil || store.hasPendingConfiguration

        VStack(alignment: .leading, spacing: 6) {
            ForEach(Axis.allCases) { axis in
                sliderRow(axis)
            }
            .disabled(locked)
            .opacity(locked ? 0.5 : 1)

            HStack(spacing: 6) {
                switch saveNotice {
                case .saved:
                    Image(systemName: HDSymbol.saved)
                        .font(.system(size: 10.5))
                        .foregroundStyle(HDTheme.ledLive)
                    Text("已保存到此显示器")
                        .font(.system(size: 11))
                        .foregroundStyle(HDTheme.textSecondary)
                case .failed:
                    Image(systemName: HDSymbol.warning)
                        .font(.system(size: 10.5))
                        .foregroundStyle(HDTheme.ledFault)
                    Button("保存失败 · 重试") { commit() }
                        .buttonStyle(HDTextButtonStyle(tint: HDTheme.ledFault))
                case nil:
                    if locked, snapshot?.color.hdrLocksColor ?? true {
                        Text("关闭 HDR 后可启用 Mac 同色与校色板")
                            .font(.system(size: 11))
                            .foregroundStyle(HDTheme.textTertiary)
                    }
                }
            }
            .frame(height: 18)
            .animation(.easeInOut(duration: 0.18), value: saveNotice)

            HStack(spacing: 8) {
                CompareHoldButton(
                    onBegin: { store.beginCompareOriginal(on: target) },
                    onEnd: { store.endCompareOriginal(on: target) }
                )
                .disabled(locked)
                Spacer()
                Button("完成", action: onDone)
                    .buttonStyle(HDPrimaryButtonStyle(minWidth: 84))
                    .keyboardShortcut(.cancelAction)
                    .help("关闭校色板（esc）· 修改已在松手时保存")
            }

            Text(singleScreen
                ? "未检测到内建参考屏，当前以标准 Display P3 为基准，可根据观感微调"
                : "内建屏开启「原彩显示」时白色会偏暖，以眼前看到的为准")
                .font(.system(size: 10))
                .foregroundStyle(HDTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { syncDraft(from: snapshot) }
        .onChange(of: snapshot?.color.adjustment) { _, _ in
            if !editing { syncDraft(from: store.snapshot(target)) }
        }
        .task(id: noticeID) {
            guard saveNotice == .saved else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            saveNotice = nil
        }
    }

    // MARK: Row

    private func sliderRow(_ axis: Axis) -> some View {
        let value = axis.get(draft)
        return HStack(spacing: 8) {
            Text(axis.title)
                .font(.system(size: 12))
                .foregroundStyle(HDTheme.textSecondary)
                .frame(width: 48, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { reset(axis) }
                .help("双击复位")

            endpoint(axis, positive: false)
            Slider(
                value: Binding(
                    get: { Double(axis.get(draft)) },
                    set: { newValue in
                        let snapped = abs(newValue) <= 2 ? 0 : Int(newValue.rounded())
                        guard snapped != axis.get(draft) else { return }
                        axis.set(&draft, snapped)
                        didPreview = true
                        store.previewColorAdjustment(draft, on: target)
                    }
                ),
                in: -50...50,
                onEditingChanged: { isEditing in
                    editing = isEditing
                    guard !isEditing else { return }
                    // A click without movement must not rewrite the ICC.
                    if didPreview || draft != store.snapshot(target)?.color.adjustment { commit() }
                }
            )
            .controlSize(.small)
            .tint(HDTheme.silverHi)
            endpoint(axis, positive: true)

            Text(Self.signed(value))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(value == 0 ? HDTheme.textTertiary : HDTheme.textPrimary)
                .frame(width: 36, alignment: .trailing)
        }
        .frame(height: 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(axis.title)
        .accessibilityValue(value == 0 ? "中性" : "\(value > 0 ? axis.positiveName : axis.negativeName) \(abs(value))")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 5 : -5
            axis.set(&draft, max(-50, min(50, axis.get(draft) + step)))
            commit()
        }
    }

    @ViewBuilder
    private func endpoint(_ axis: Axis, positive: Bool) -> some View {
        Group {
            switch axis {
            case .temperature:
                Image(systemName: positive ? HDSymbol.warmer : HDSymbol.cooler)
                    .font(.system(size: 11))
                    .foregroundStyle(HDTheme.silverLo)
            case .tint:
                // The only non-status hues in the app, desaturated to 0.6.
                Circle()
                    .fill(positive
                        ? Color(hue: 0.36, saturation: 0.6, brightness: 0.75)
                        : Color(hue: 0.88, saturation: 0.6, brightness: 0.8))
                    .frame(width: 6, height: 6)
            case .blackLevel:
                Text(positive ? "实黑" : "柔和")
                    .font(.system(size: 10))
                    .foregroundStyle(HDTheme.textTertiary)
                    .fixedSize()
            case .vibrance:
                Image(systemName: positive ? HDSymbol.vivid : HDSymbol.muted)
                    .font(.system(size: 11))
                    .foregroundStyle(HDTheme.silverLo)
            }
        }
        .frame(width: 24)
        .help(positive ? axis.positiveName : axis.negativeName)
        .accessibilityHidden(true)
    }

    // MARK: Intents

    private func reset(_ axis: Axis) {
        guard axis.get(draft) != 0 else { return }
        axis.set(&draft, 0)
        commit()
    }

    private func commit() {
        didPreview = false
        store.commitColorAdjustment(draft, on: target)
        let failed = store.snapshot(target)?.lastError != nil
        saveNotice = failed ? .failed : .saved
        noticeID += 1
    }

    private func syncDraft(from snapshot: ExternalDisplaySnapshot?) {
        guard let snapshot else { return }
        draft = snapshot.color.adjustment
    }

    static func signed(_ v: Int) -> String {
        v > 0 ? "+\(v)" : v < 0 ? "−\(abs(v))" : "0"
    }
}
