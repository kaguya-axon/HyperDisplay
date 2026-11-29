import SwiftUI

/// One-line live readout shown only while streaming.
/// This view (and its children) are the only main-window views that observe `TelemetryStore`,
/// so the rest of the console never re-renders at the 1 Hz telemetry cadence.
struct TelemetryStrip: View {
    let telemetry: TelemetryStore
    /// True when the console window sits on the HyperDisplay virtual screen: any animation there is
    /// captured & encoded, so trend redraws and numeric transitions are suspended.
    let isOnVirtualDisplay: Bool

    var body: some View {
        HStack(spacing: 0) {
            TelemetryReadouts(telemetry: telemetry, animated: !isOnVirtualDisplay)
            Rectangle()
                .fill(HDTheme.hairline)
                .frame(width: 1, height: 30)
                .padding(.horizontal, 14)
            TelemetryTrend(telemetry: telemetry, frozen: isOnVirtualDisplay)
                .frame(width: 104)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .hdCard(padding: 0)
    }
}

private struct TelemetryReadouts: View {
    let telemetry: TelemetryStore
    let animated: Bool

    var body: some View {
        let snap = telemetry.snapshot
        HStack(spacing: 0) {
            readout(value: "\(Int(snap.actualFPS.rounded()))", unit: "fps", label: "帧率")
            readout(value: HDFormat.ms(snap.p50EncodeMs), unit: "ms", label: "编码 P50")
            readout(value: HDFormat.ms(snap.usbRttMs), unit: "ms", label: "USB 往返")
            readout(value: "\(Int(snap.actualMbps.rounded()))", unit: "Mbps", label: "码率")
        }
        .transaction { transaction in
            if !animated {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private func readout(value: String, unit: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(HDFont.readout)
                    .foregroundStyle(HDTheme.textPrimary)
                    .contentTransition(animated ? .numericText() : .identity)
                    .animation(animated ? .easeOut(duration: 0.25) : nil, value: value)
                Text(unit)
                    .font(HDFont.unit)
                    .foregroundStyle(HDTheme.textTertiary)
            }
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(HDTheme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct TelemetryTrend: View {
    let telemetry: TelemetryStore
    let frozen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if frozen {
                // Do not read fpsHistory at all: no observation, no redraw on the virtual screen.
                Rectangle()
                    .fill(HDTheme.hairlineStrong)
                    .frame(height: 1)
                    .frame(height: 22)
                Text("窗口在 iPad 上 · 趋势暂停")
                    .font(.system(size: 10))
                    .foregroundStyle(HDTheme.textTertiary)
                    .lineLimit(1)
            } else {
                Sparkline(values: telemetry.fpsHistory, floor: 0, ceiling: 125)
                    .stroke(HDTheme.silverGradient, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                    .frame(height: 22)
                Text("60s 帧率趋势")
                    .font(.system(size: 11))
                    .foregroundStyle(HDTheme.textTertiary)
            }
        }
        .accessibilityLabel("60 秒帧率趋势")
    }
}

/// Minimal polyline over a fixed 60-sample window, right-aligned so new samples enter from the right.
struct Sparkline: Shape {
    let values: [Double]
    var floor: Double? = nil
    var ceiling: Double? = nil
    var capacity: Int = 60

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count >= 2, rect.width > 0, rect.height > 0 else {
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            return path
        }
        let lo = floor ?? (values.min() ?? 0)
        var hi = ceiling ?? (values.max() ?? 1)
        if let observedMax = values.max(), observedMax > hi { hi = observedMax }
        let span = max(0.0001, hi - lo)
        let step = rect.width / CGFloat(max(1, capacity - 1))
        let startX = rect.maxX - CGFloat(values.count - 1) * step

        for (index, value) in values.enumerated() {
            let x = startX + CGFloat(index) * step
            let normalized = (min(max(value, lo), hi) - lo) / span
            let y = rect.maxY - CGFloat(normalized) * rect.height
            if index == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }
}
