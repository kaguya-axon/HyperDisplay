import SwiftUI

/// 显示器信息 (collapsed by default): PPI, EDID gamut coverage, peak luminance, signal, ICC, HDR.
/// Unknown values read 未知 — never guessed.
struct DisplayInfoSection: View {
    let store: ExternalDisplayStore
    let display: ExternalDisplaySnapshot
    let isLocked: Bool
    @Binding var isExpanded: Bool

    var body: some View {
        HDDisclosureSection(
            title: "显示器信息",
            symbol: HDSymbol.info,
            summary: summary,
            isExpanded: $isExpanded
        ) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                row("尺寸", sizeText)
                row("像素密度", display.panel.ppi > 0 ? String(format: "%.0f PPI", display.panel.ppi) : "未知")
                row("当前模式", modeText)
                row("色域覆盖", gamutText)
                row("峰值亮度", display.panel.peakNits.map { String(format: "%.0f nits（设备声明）", $0) } ?? "未知")
                if let link = display.signal.transport.title {
                    row("连接", link)
                }
                row("信号", signalText)
                GridRow {
                    label("HDR")
                    HStack(spacing: 10) {
                        value(hdrText)
                        if display.signal.hdrSupported == true {
                            Button(display.hdrActive ? "关闭 HDR" : "开启 HDR") {
                                store.setHDRModeEnabled(!display.hdrActive, on: display.id)
                            }
                            .buttonStyle(HDTextButtonStyle())
                            .disabled(isLocked)
                        }
                    }
                }
                row("色彩配置", display.color.profileName)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var summary: String {
        var parts: [String] = []
        if let link = display.signal.transport.title { parts.append(link) }
        if display.panel.ppi > 0 { parts.append(String(format: "%.0f PPI", display.panel.ppi)) }
        var signal = display.signal.encoding == .unknown ? "" : display.signal.encoding.title
        if let depth = display.signal.bitDepth { signal += signal.isEmpty ? "\(depth)-bit" : " \(depth)-bit" }
        if !signal.isEmpty { parts.append(signal) }
        switch display.signal.hdrActive {
        case .some(true): parts.append("HDR")
        case .some(false): parts.append("SDR")
        case .none: break
        }
        return parts.joined(separator: " · ")
    }

    private var sizeText: String {
        let mm = display.panel.physicalSizeMM
        guard mm.width > 0, mm.height > 0 else { return "未知" }
        let inches = (mm.width * mm.width + mm.height * mm.height).squareRoot() / 25.4
        return String(format: "%.1f″（%.0f × %.0f mm）", inches, mm.width, mm.height)
    }

    private var modeText: String {
        let c = display.current
        var text = "\(HDSize.text(c.logicalSize)) · 像素 \(HDSize.text(c.pixelSize)) · \(c.refreshReadout)"
        if c.isHiDPI {
            text += c.path.badgeNote.map { " · HiDPI（\($0)）" } ?? " · HiDPI"
        } else {
            text += " · 标准"
        }
        return text
    }

    private var gamutText: String {
        func pct(_ v: Double?) -> String { v.map { String(format: "%.0f%%", $0 * 100) } ?? "未知" }
        guard display.panel.srgbCoverage != nil || display.panel.p3Coverage != nil else { return "未知" }
        return "sRGB \(pct(display.panel.srgbCoverage)) · P3 \(pct(display.panel.p3Coverage))（EDID）"
    }

    private var signalText: String {
        let s = display.signal
        var parts = [s.encoding == .unknown ? "编码未知" : s.encoding.title, s.range.title]
        parts.append(s.bitDepth.map { "\($0)-bit" } ?? "位深未知")
        if let eotf = s.eotfTitle { parts.append(eotf) }
        return parts.joined(separator: " · ")
    }

    private var hdrText: String {
        switch (display.signal.hdrSupported, display.signal.hdrActive) {
        case (_, .some(true)): return "已开启"
        case (.some(false), _): return "不支持"
        case (_, .some(false)): return "未开启"
        default: return "未知"
        }
    }

    private func row(_ title: String, _ text: String) -> some View {
        GridRow {
            label(title)
            value(text)
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(HDTheme.textTertiary)
            .gridColumnAlignment(.leading)
    }

    private func value(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(HDTheme.textSecondary)
            .textSelection(.enabled)
            .lineLimit(2)
    }
}
