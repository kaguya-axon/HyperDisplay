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
            return wideGamut ? "出厂色彩 · 与 Mac 有差异" : "出厂色彩"
        case .calibrated(let preset):
            switch preset {
            case .macMatch: return "已对齐 · Mac 同色"
            case .vivid: return "已校色 · 鲜艳通透"
            case .srgb: return "已校色 · 标准 sRGB"
            case nil: return "已自定义校色"
            }
        case .hiDPIActive(let path):
            return path == .skyLightNative ? "HiDPI · 原生高刷" : "HiDPI"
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
            return range == .limited ? "显示器收到的是有限范围信号，纯黑会变成深灰" : "显示器收到的是 YCbCr 信号，细小彩色文字会偏软"
        case .notHiDPI:
            return "非 HiDPI 渲染，文字边缘偏软"
        case .factoryColor(let wideGamut):
            return wideGamut ? "色彩为出厂配置，与 Mac 屏有差异" : nil
        case .calibrated, .hiDPIActive:
            return nil
        }
    }

    /// Whether the one-tap optimize transaction (HDR off → HiDPI tier → Mac 同色) addresses it.
    var isFixedByOptimize: Bool {
        switch self {
        case .hdrActive, .bt2020OverWideICC, .notHiDPI, .factoryColor: return true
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

extension SignalInfo.Range {
    var title: String {
        switch self {
        case .full: return "全范围"
        case .limited: return "有限范围"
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

    var isCalibrated: Bool {
        diagnoses.contains { if case .calibrated = $0 { return true } else { return false } }
    }

    var hdrActive: Bool { signal.hdrActive == true }

    var heroStatus: HDStatus {
        if lastError != nil { return .fault }
        if hasAttention { return .attention }
        if current.isHiDPI && isCalibrated { return .live }
        return .standby
    }

    /// Small dot used on stage tiles, lane switcher and menu rows (nil = neutral, no dot).
    var laneDot: Color? {
        if lastError != nil { return HDTheme.ledFault }
        if hasAttention { return HDTheme.ledAttention }
        if current.isHiDPI && isCalibrated { return HDTheme.ledLive }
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
        "\(name) · \(current.compactTitle) · \(current.refreshHz) Hz · \(current.isHiDPI ? "HiDPI" : "非 HiDPI")"
    }
}

// MARK: - Mode / tier / Hz / preset text

enum HDSize {
    static func text(_ size: CGSize) -> String {
        "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }
}

extension ModeSummary {
    var compactTitle: String { HDSize.text(logicalSize) }

    /// "2048 × 1152 HiDPI · 540 Hz"
    var fullTitle: String {
        "\(HDSize.text(logicalSize))\(isHiDPI ? " HiDPI" : "") · \(refreshHz) Hz"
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

    var caption: String {
        switch self {
        case .macMatch: return "与 MacBook 屏的白点与饱和度对齐（显示器菜单请保持「原生/标准」模式）"
        case .vivid: return "更饱满的颜色，接近 Windows / 游戏机上的观感"
        case .srgb: return "显示器菜单已选「sRGB 模式」时选这个，可消除发灰"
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
