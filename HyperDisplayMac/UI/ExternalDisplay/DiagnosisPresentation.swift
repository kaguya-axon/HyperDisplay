import SwiftUI

// MARK: - Diagnosis presentation (single truth table; the engine only emits typed `Diagnosis`)

enum DiagnosisLevel: Int, Comparable {
    case good = 0
    case info = 1
    case attention = 2

    static func < (lhs: DiagnosisLevel, rhs: DiagnosisLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    var chipTone: HDChipTone {
        switch self {
        case .attention: return .attention
        case .info: return .info
        case .good: return .good
        }
    }
}

extension Diagnosis {
    var level: DiagnosisLevel {
        switch self {
        case .hdrActive, .bt2020OverWideICC, .limitedSignal, .notHiDPI: return .attention
        case .factoryColor: return .info
        case .calibrated, .hiDPIActive: return .good
        }
    }

    var chipSymbol: String {
        switch self {
        case .hdrActive: return HDSymbol.hdr
        case .bt2020OverWideICC, .factoryColor: return HDSymbol.compare
        case .limitedSignal, .notHiDPI: return HDSymbol.warning
        case .calibrated, .hiDPIActive: return HDSymbol.saved
        }
    }

    var chipText: String {
        switch self {
        case .hdrActive:
            return "HDR 已开启 · 桌面偏灰"
        case .bt2020OverWideICC:
            return "色域配置过宽 · 色彩被压淡"
        case .limitedSignal(let encoding, let range):
            if range == .limited { return "信号受限 · 黑色泛灰" }
            return "信号为 \(encoding.title) · 色彩偏软"
        case .notHiDPI:
            return "非 HiDPI · 文字偏软"
        case .factoryColor(let wideGamut):
            return wideGamut ? "出厂色彩 · 广色域未对齐" : "出厂色彩"
        case .calibrated(let preset):
            switch preset {
            case .macMatch: return "已对齐 · Mac 同色"
            case .vivid: return "已校色 · 鲜艳通透"
            case .srgb: return "已校色 · 标准 sRGB"
            case nil: return "已自定义校色"
            }
        case .hiDPIActive(let path):
            return path.badgeNote.map { "HiDPI · \($0)" } ?? "HiDPI"
        }
    }

    /// One plain-language sentence for the hero's detail line (nil = nothing worth saying).
    var detail: String? {
        switch self {
        case .hdrActive:
            return "HDR 模式会把普通桌面压暗、显得发灰；不看 HDR 内容时建议关闭"
        case .bt2020OverWideICC:
            return "系统套用了 BT.2020 配置，超出面板实际色域导致画面发淡"
        case .limitedSignal(_, let range):
            return range == .limited ? "显示器收到的是受限范围信号，黑色容易发灰" : "显示器收到的是 YCbCr 信号，细小彩色文字容易偏软"
        case .notHiDPI:
            return "非 HiDPI 渲染，文字边缘偏软"
        case .factoryColor(let wideGamut):
            return wideGamut ? "广色域面板仍为出厂配置，普通内容的颜色会偏离 Mac 标准观感" : nil
        case .calibrated, .hiDPIActive:
            return nil
        }
    }

    /// Whether the one-tap optimize transaction (HDR off → HiDPI tier → Mac 同色) addresses it.
    var isFixedByOptimize: Bool {
        switch self {
        case .hdrActive, .bt2020OverWideICC, .notHiDPI: return true
        // An sRGB office panel in factory state is already fine; only wide gamut needs mapping.
        case .factoryColor(let wideGamut): return wideGamut
        case .limitedSignal, .calibrated, .hiDPIActive: return false
        }
    }
}

extension SignalInfo.Encoding {
    var title: String {
        switch self {
        case .rgb: return "RGB"
        case .ycbcr444: return "YCbCr 4:4:4"
        case .ycbcr422: return "YCbCr 4:2:2"
        case .ycbcr420: return "YCbCr 4:2:0"
        case .unknown: return "未知编码"
        }
    }
}

extension SignalInfo.Transport {
    /// nil when unknown, so the UI never pads text with a guess.
    var title: String? {
        switch self {
        case .displayPort: return "DisplayPort"
        case .hdmi: return "HDMI"
        case .unknown: return nil
        }
    }
}

extension SignalInfo.Range {
    var title: String {
        switch self {
        case .full: return "全范围"
        case .limited: return "受限范围"
        case .unknown: return "范围未知"
        }
    }
}

extension SignalInfo {
    var eotfTitle: String? {
        guard let eotf else { return nil }
        switch eotf {
        case 0: return "SDR"
        case 2: return "PQ"
        case 3: return "HLG"
        default: return "EOTF \(eotf)"
        }
    }
}

// MARK: - Snapshot helpers

extension ExternalDisplaySnapshot {
    var sortedDiagnoses: [Diagnosis] {
        diagnoses.enumerated()
            .sorted { lhs, rhs in
                lhs.element.level != rhs.element.level ? lhs.element.level > rhs.element.level : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    var hasAttention: Bool { diagnoses.contains { $0.level == .attention } }

    /// Chips shown in the hero: an sRGB panel in factory state is not worth a capsule.
    var chipDiagnoses: [Diagnosis] {
        sortedDiagnoses.filter { $0 != .factoryColor(wideGamut: false) }
    }

    var isWideGamut: Bool {
        if diagnoses.contains(.factoryColor(wideGamut: true)) { return true }
        if diagnoses.contains(.factoryColor(wideGamut: false)) { return false }
        return (panel.p3Coverage ?? 0) >= 0.85
    }

    /// HiDPI, nothing to fix, and colour either calibrated or a plain sRGB panel: stay quiet.
    var isInGoodShape: Bool {
        lastError == nil && current.isHiDPI && !diagnoses.contains(where: \.isFixedByOptimize) && !hasAttention
    }

    /// Generic limited-signal advice; names the link only when the engine actually knows it.
    var limitedSignalAdvice: String? {
        for diagnosis in diagnoses {
            guard case .limitedSignal(let encoding, let range) = diagnosis else { continue }
            let cable: String
            switch signal.transport {
            case .hdmi: cable = "或更换支持完整 RGB 的 HDMI 线（也可改用 DisplayPort 连接）"
            case .displayPort: cable = "或更换支持完整 RGB 的 DisplayPort / USB-C 线"
            case .unknown: cable = "或更换支持完整 RGB 的连接线"
            }
            let head = range == .limited
                ? "信号为受限格式：黑色容易发灰。"
                : "信号为 \(encoding.title)：细小彩色文字容易偏软。"
            return head + "请在显示器菜单检查「黑电平 / RGB 范围 / 色彩格式」，" + cable + "。"
        }
        return nil
    }

    var isCalibrated: Bool {
        diagnoses.contains { if case .calibrated = $0 { return true } else { return false } }
    }

    var hdrActive: Bool { signal.hdrActive == true }

    var heroStatus: HDStatus {
        if lastError != nil { return .fault }
        if hasAttention { return .attention }
        if isInGoodShape { return .live }
        return .standby
    }

    /// Small dot used on stage tiles, lane switcher and menu rows (nil = neutral, no dot).
    var laneDot: Color? {
        if lastError != nil { return HDTheme.ledFault }
        if hasAttention { return HDTheme.ledAttention }
        if isInGoodShape { return HDTheme.ledLive }
        return nil
    }

    var recommendedTier: ClarityTier? {
        tiers.first { $0.isRecommended && $0.isAvailable } ?? tiers.first { $0.isAvailable && $0.isHiDPI }
    }

    var canOptimizeMode: Bool { recommendedTier != nil && !isMirrored }

    var currentTier: ClarityTier? { tiers.first(where: \.isCurrent) }

    /// Custom slider tuning leaves all three presets un-highlighted.
    var highlightedPreset: ColorPreset? {
        color.adjustment == .neutral && !color.isFactory ? color.preset : nil
    }

    var stageSummary: String {
        "\(name) · \(current.compactTitle) · \(current.refreshReadout) · \(current.isHiDPI ? "HiDPI" : "非 HiDPI")"
    }
}

// MARK: - Mode / tier / Hz / preset text

enum HDSize {
    static func text(_ size: CGSize) -> String {
        "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }
}

extension ModeSummary {
    var refreshReadout: String { refreshHz > 0 ? "\(refreshHz) Hz" : "— Hz" }
    func matchesTrial(_ other: ModeSummary) -> Bool {
        path == other.path && pixelSize == other.pixelSize && logicalSize == other.logicalSize && (path == .virtualMirror || refreshHz == other.refreshHz)
    }
    var compactTitle: String { HDSize.text(logicalSize) }

    var fullTitle: String {
        "\(HDSize.text(logicalSize))\(isHiDPI ? " HiDPI" : "") · \(refreshReadout)"
    }
}

extension ClarityTier.Kind {
    var title: String {
        switch self {
        case .largeText: return "细腻大字"
        case .balanced: return "均衡清晰"
        case .native: return "原生高空间"
        }
    }
}

extension HiDPIPath {
    /// Light note next to the [HiDPI] plate (`.native` stays a bare plate).
    var badgeNote: String? {
        switch self {
        case .skyLightNative: return "原生高刷"
        case .virtualMirror: return "虚拟超采"
        case .native, .standard: return nil
        }
    }

    var help: String {
        switch self {
        case .native: return "系统原生 HiDPI 模式，2× 渲染，零额外开销"
        case .skyLightNative: return "WindowServer 隐藏的原生高刷 HiDPI 模式，零虚拟屏开销"
        case .virtualMirror:
            return "此显示器缺少内置均衡 HiDPI 档，HyperDisplay 通过独立 2× 虚拟画布实现清晰缩放；退出 App 或拔线后自动还原"
        case .standard: return "1× 渲染，可用空间最大，文字不如 HiDPI 锐利"
        }
    }
}

extension HzInfo {
    var value: Int? {
        switch self {
        case .measured(let hz), .declared(let hz): return hz
        case .unknown: return nil
        }
    }

    var readout: String { value.map { "\($0) Hz" } ?? "— Hz" }

    var confidence: String {
        switch self {
        case .measured: return "实测"
        case .declared: return "标称"
        case .unknown: return "切换后测量"
        }
    }

    var confidenceHelp: String {
        switch self {
        case .measured: return "切换到该模式后，用显示器刷新回调实测的帧间隔"
        case .declared: return "显示模式表声明的刷新率，尚未实测"
        case .unknown: return "首次切换到该模式后测量"
        }
    }
}

extension ColorPreset {
    var title: String {
        switch self {
        case .macMatch: return "Mac 同色"
        case .vivid: return "鲜艳通透"
        case .srgb: return "标准 sRGB"
        }
    }

    /// Wide-gamut panels and sRGB office panels get different advice; an sRGB panel is never told
    /// to switch to a wide-gamut mode.
    func caption(wideGamut: Bool) -> String {
        switch (self, wideGamut) {
        case (.macMatch, true):
            return "按面板实际原色映射到 Display P3 白点与灰阶，与 Mac 标准观感一致（显示器菜单保持「标准 / 原生」色彩模式）"
        case (.macMatch, false):
            return "按面板实际原色做色彩管理，白点与灰阶对齐 Mac 标准观感"
        case (.vivid, true):
            return "适度放宽饱和度，颜色更饱满鲜明，适合游戏与影视"
        case (.vivid, false):
            return "在面板色域内略提饱和度，画面更通透"
        case (.srgb, true):
            return "显示器菜单已切到「sRGB」模式时选这个，可消除双重压缩造成的发灰"
        case (.srgb, false):
            return "按标准 sRGB 描述此屏，适合办公、网页与文档"
        }
    }
}

extension FontSmoothingLevel? {
    var smoothingTitle: String {
        switch self {
        case .none: return "系统默认"
        case .some(.off): return "更细锐"
        case .some(.light): return "轻"
        case .some(.medium): return "中"
        case .some(.strong): return "强"
        }
    }
}
