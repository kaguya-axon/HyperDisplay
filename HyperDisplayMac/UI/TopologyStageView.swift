import SwiftUI
import CoreGraphics

/// Spatial stage: real CGDisplayBounds proportions of the Mac displays + the HyperDisplay iPad.
struct TopologyStageView: View {
    @ObservedObject var controller: DisplayController

    var body: some View {
        let topology = controller.topology
        let phase = controller.phase
        let hasVirtual = topology.virtualDisplay != nil

        VStack(spacing: 10) {
            HStack(alignment: .center) {
                HDSectionLabel(text: "显示器排列")
                Spacer()
                Button {
                    controller.openDisplaySettings()
                } label: {
                    Label("显示器设置", systemImage: "display.2")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(HDTextButtonStyle())
                .help("打开 macOS 显示器排列设置")
            }

            Group {
                if hasVirtual {
                    TopologyCanvas(
                        topology: topology,
                        iPadName: controller.deviceProfile.marketingName,
                        isLive: phase == .streaming,
                        compact: false
                    )
                    .frame(height: 150)
                    .transition(.opacity)
                } else {
                    TopologyGuide(controller: controller)
                        .frame(height: 150)
                        .transition(.opacity)
                }
            }
            .opacity(phase == .needsPermission ? 0.45 : 1)

            if hasVirtual {
                HStack(spacing: 8) {
                    Text(edgeSummary(topology.virtualEdge))
                        .font(.system(size: 11))
                        .foregroundStyle(HDTheme.textTertiary)
                    Spacer()
                    EdgePlacementControl(controller: controller, current: topology.virtualEdge)
                }
            }
        }
        .hdCard()
    }

    private func edgeSummary(_ edge: DisplayTopologyMonitor.RelativeEdge?) -> String {
        guard let edge else { return "iPad 位置未知 · 可在右侧快速摆放" }
        return "iPad 在主屏\(edge.title) · 点击方位按钮快速换边"
    }
}

/// ◀ ▶ ▲ ▼ quick placement (CGConfigureDisplayOrigin, no virtual display rebuild).
struct EdgePlacementControl: View {
    @ObservedObject var controller: DisplayController
    let current: DisplayTopologyMonitor.RelativeEdge?
    var showsTitles: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(DisplayTopologyMonitor.RelativeEdge.allCases) { edge in
                Button {
                    controller.placeDisplay(at: edge)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: symbol(for: edge))
                            .font(.system(size: 8, weight: .bold))
                        if showsTitles {
                            Text(edge.title)
                        }
                    }
                    .frame(minWidth: showsTitles ? 52 : 18)
                }
                .buttonStyle(HDSecondaryButtonStyle(isSelected: current == edge))
                .help("把 iPad 放到主屏\(edge.title)")
                .accessibilityLabel("把 iPad 放到主屏\(edge.title)")
            }
        }
        .disabled(controller.topology.virtualDisplay == nil)
    }

    private func symbol(for edge: DisplayTopologyMonitor.RelativeEdge) -> String {
        switch edge {
        case .left: return "arrowtriangle.left.fill"
        case .right: return "arrowtriangle.right.fill"
        case .above: return "arrowtriangle.up.fill"
        case .below: return "arrowtriangle.down.fill"
        }
    }
}

// MARK: - Proportional canvas

struct TopologyCanvas: View {
    let topology: DisplayTopologyMonitor
    let iPadName: String
    let isLive: Bool
    let compact: Bool

    private var gap: CGFloat { compact ? 3 : 6 }

    var body: some View {
        GeometryReader { geo in
            let layout = makeLayout(in: geo.size)
            ZStack(alignment: .topLeading) {
                ForEach(layout.items) { item in
                    displayTile(item)
                        .frame(width: item.rect.width, height: item.rect.height)
                        .position(x: item.rect.midX, y: item.rect.midY)
                }
                if let link = layout.link {
                    UsbLink(from: link.0, to: link.1)
                        .stroke(
                            isLive ? AnyShapeStyle(HDTheme.silverGradient) : AnyShapeStyle(HDTheme.textTertiary),
                            style: StrokeStyle(lineWidth: compact ? 1 : 1.5, lineCap: .round, dash: isLive ? [] : [2, 3])
                        )
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        if let edge = topology.virtualEdge {
            return "\(iPadName) 位于主屏\(edge.title)"
        }
        return "显示器排列"
    }

    private struct Item: Identifiable {
        let id: CGDirectDisplayID
        let rect: CGRect
        let display: DisplayTopologyMonitor.DisplayRect
    }

    private struct Layout {
        var items: [Item] = []
        var link: (CGPoint, CGPoint)? = nil
    }

    private func makeLayout(in size: CGSize) -> Layout {
        let displays = topology.displays
        let box = topology.boundingBox
        guard !displays.isEmpty, box.width > 0, box.height > 0 else { return Layout() }

        let pad: CGFloat = compact ? 4 : 10
        let scale = min((size.width - pad * 2) / box.width, (size.height - pad * 2) / box.height)
        let drawnW = box.width * scale
        let drawnH = box.height * scale
        let originX = (size.width - drawnW) / 2
        let originY = (size.height - drawnH) / 2

        func map(_ r: CGRect) -> CGRect {
            CGRect(
                x: originX + (r.minX - box.minX) * scale,
                y: originY + (r.minY - box.minY) * scale,
                width: r.width * scale,
                height: r.height * scale
            ).insetBy(dx: gap / 2, dy: gap / 2)
        }

        var layout = Layout()
        var mainRect: CGRect?
        var virtualRect: CGRect?
        for display in displays {
            let rect = map(display.bounds)
            layout.items.append(Item(id: display.id, rect: rect, display: display))
            if display.isMain { mainRect = rect }
            if display.isVirtual { virtualRect = rect }
        }

        if let main = mainRect, let virt = virtualRect, let edge = topology.virtualEdge {
            switch edge {
            case .left:
                let y = clampedMid(main.minY, main.maxY, virt.minY, virt.maxY)
                layout.link = (CGPoint(x: main.minX, y: y), CGPoint(x: virt.maxX, y: y))
            case .right:
                let y = clampedMid(main.minY, main.maxY, virt.minY, virt.maxY)
                layout.link = (CGPoint(x: main.maxX, y: y), CGPoint(x: virt.minX, y: y))
            case .above:
                let x = clampedMid(main.minX, main.maxX, virt.minX, virt.maxX)
                layout.link = (CGPoint(x: x, y: main.minY), CGPoint(x: x, y: virt.maxY))
            case .below:
                let x = clampedMid(main.minX, main.maxX, virt.minX, virt.maxX)
                layout.link = (CGPoint(x: x, y: main.maxY), CGPoint(x: x, y: virt.minY))
            }
        }
        return layout
    }

    /// Midpoint of the overlapping span of two intervals (falls back to the second interval's center).
    private func clampedMid(_ a0: CGFloat, _ a1: CGFloat, _ b0: CGFloat, _ b1: CGFloat) -> CGFloat {
        let lo = max(a0, b0)
        let hi = min(a1, b1)
        return lo <= hi ? (lo + hi) / 2 : (b0 + b1) / 2
    }

    @ViewBuilder
    private func displayTile(_ item: Item) -> some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 2.5 : 5, style: .continuous)
        if item.display.isVirtual {
            shape
                .fill(HDTheme.bgBase)
                .overlay {
                    if isLive && !compact {
                        GridPattern(spacing: 10)
                            .stroke(Color.white.opacity(0.045), lineWidth: 0.5)
                            .clipShape(shape)
                    }
                }
                .overlay(shape.strokeBorder(HDTheme.silverGradient, lineWidth: compact ? 1 : 1.3))
                .overlay {
                    if !compact {
                        tileLabel(symbol: "ipad.landscape", title: iPadName, emphasized: true, rect: item.rect)
                    }
                }
        } else {
            shape
                .fill(item.display.isMain ? HDTheme.surface2 : HDTheme.surface1)
                .overlay(shape.strokeBorder(item.display.isMain ? HDTheme.hairlineStrong : HDTheme.hairline, lineWidth: 1))
                .overlay {
                    if !compact {
                        let builtin = CGDisplayIsBuiltin(item.display.id) != 0
                        tileLabel(
                            symbol: builtin ? "macbook" : "display",
                            title: builtin ? "Mac" : item.display.name,
                            emphasized: false,
                            rect: item.rect
                        )
                    }
                }
        }
    }

    @ViewBuilder
    private func tileLabel(symbol: String, title: String, emphasized: Bool, rect: CGRect) -> some View {
        if rect.width > 56 && rect.height > 34 {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .light))
                    .foregroundStyle(emphasized ? AnyShapeStyle(HDTheme.silverGradient) : AnyShapeStyle(HDTheme.textTertiary))
                Text(title)
                    .font(.system(size: 10.5, weight: emphasized ? .medium : .regular))
                    .foregroundStyle(emphasized ? HDTheme.textPrimary : HDTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 4)
            }
        }
    }
}

private struct UsbLink: Shape {
    let from: CGPoint
    let to: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        return path
    }
}

private struct GridPattern: Shape {
    let spacing: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = rect.minX + spacing
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            x += spacing
        }
        var y = rect.minY + spacing
        while y < rect.maxY {
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
            y += spacing
        }
        return path
    }
}

// MARK: - Offline guidance (no virtual display yet)

private struct TopologyGuide: View {
    @ObservedObject var controller: DisplayController

    var body: some View {
        let cableDone = controller.usbDeviceCount > 0 || controller.isTunnelOpen || controller.connectedHello != nil
        let appDone = controller.connectedHello != nil

        HStack(spacing: 28) {
            schematic(cableDone: cableDone, appDone: appDone)
                .frame(width: 210, height: 96)

            VStack(alignment: .leading, spacing: 14) {
                step(index: 1, title: "用 USB-C 数据线连接 iPad", done: cableDone, active: !cableDone)
                step(index: 2, title: "在 iPad 上打开 HyperDisplay", done: appDone, active: cableDone && !appDone)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
    }

    private func schematic(cableDone: Bool, appDone: Bool) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(HDTheme.surface2)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(HDTheme.hairlineStrong, lineWidth: 1)
                    )
                    .frame(width: 96, height: 62)
                    .overlay(
                        Image(systemName: "macbook")
                            .font(.system(size: 14, weight: .light))
                            .foregroundStyle(HDTheme.textTertiary)
                    )
            }
            Rectangle()
                .fill(Color.clear)
                .frame(width: 30, height: 1)
                .overlay(
                    UsbLink(from: CGPoint(x: 0, y: 0.5), to: CGPoint(x: 30, y: 0.5))
                        .stroke(
                            cableDone ? AnyShapeStyle(HDTheme.silverGradient) : AnyShapeStyle(HDTheme.textTertiary),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: cableDone ? [] : [2, 3])
                        )
                )
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(HDTheme.bgBase)
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            appDone ? AnyShapeStyle(HDTheme.silverGradient) : AnyShapeStyle(HDTheme.textTertiary),
                            style: StrokeStyle(lineWidth: 1.2, dash: appDone ? [] : [3, 3])
                        )
                )
                .frame(width: 70, height: 50)
                .overlay(
                    Image(systemName: "ipad.landscape")
                        .font(.system(size: 13, weight: .light))
                        .foregroundStyle(HDTheme.textTertiary)
                )
        }
        .accessibilityHidden(true)
    }

    private func step(index: Int, title: String, done: Bool, active: Bool) -> some View {
        HStack(spacing: 10) {
            ZStack {
                if done {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(HDTheme.silverGradient)
                } else {
                    Circle()
                        .strokeBorder(active ? HDTheme.silverLo : HDTheme.hairlineStrong, lineWidth: 1)
                        .frame(width: 15, height: 15)
                    Text("\(index)")
                        .font(.system(size: 9, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(active ? HDTheme.textPrimary : HDTheme.textTertiary)
                }
            }
            .frame(width: 16, height: 16)
            Text(title)
                .font(.system(size: 13, weight: active ? .medium : .regular))
                .foregroundStyle(done ? HDTheme.textSecondary : (active ? HDTheme.textPrimary : HDTheme.textTertiary))
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "已完成" : (active ? "当前步骤" : "未开始"))
    }
}
