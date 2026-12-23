import SwiftUI
import AppKit
import APToolCore

// MARK: - THD+N trend plot

final class ThdTrendPlotNSView: NSView {
    weak var recorder: ThdRecorder?
    var unit = "dB"

    private var lastRevision = -1
    private var lastSession = -1
    private var xAxis = ViewAxis(0, 1)
    private var manualY: ViewAxis?
    private var autoFollow = true
    private var cachedAutoY: ViewAxis?
    private var dragStart: NSPoint?
    private var hoverPoint: NSPoint?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingArea { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    private func dataTotal(_ rec: ThdRecorder) -> Double {
        let last = rec.series.first?.times.last ?? 0
        return max(rec.elapsed, last)
    }

    private func domainMax(_ rec: ThdRecorder) -> Double {
        max(1.0, dataTotal(rec) * 1.08, 1.0)
    }

    private func autoSpan(_ rec: ThdRecorder) -> Double {
        max(1.05, dataTotal(rec) * 1.05)
    }

    func update(recorder: ThdRecorder?, unit: String) {
        if let rec = recorder {
            if lastSession == -1 || rec.sessionID != lastSession {
                lastSession = rec.sessionID
                autoFollow = true
                manualY = nil
                cachedAutoY = nil
                xAxis = ViewAxis(0, autoSpan(rec))
            }
            if rec.revision != lastRevision {
                lastRevision = rec.revision
                cachedAutoY = nil
                if autoFollow && rec.hasData {
                    xAxis = ViewAxis(0, autoSpan(rec))
                }
            }
        } else {
            lastSession = -1
            lastRevision = -1
        }
        self.recorder = recorder
        self.unit = unit
        needsDisplay = true
    }

    func showHoverForSnapshot(_ point: NSPoint) {
        hoverPoint = point
        needsDisplay = true
    }

    func resetView() {
        manualY = nil
        cachedAutoY = nil
        autoFollow = true
        if let rec = recorder {
            xAxis = ViewAxis(0, autoSpan(rec))
        } else {
            xAxis = ViewAxis(0, 1)
        }
        needsDisplay = true
    }

    private func plotArea() -> CGRect {
        let left: CGFloat = 74, top: CGFloat = 28, right: CGFloat = 20, bottom: CGFloat = 44
        return CGRect(x: left, y: top, width: max(0, bounds.width - left - right),
                      height: max(0, bounds.height - top - bottom))
    }

    private func computeAutoY(_ rec: ThdRecorder) -> ViewAxis {
        var low = Double.infinity, high = -Double.infinity
        let start = xAxis.start, end = xAxis.end
        for series in rec.series where rec.isVisible(series.channel) {
            if series.times.isEmpty { continue }
            var i = lowerBound(series.times, start)
            while i < series.times.count && series.times[i] <= end {
                let v = series.values[i]
                if v.isFinite {
                    if v < low { low = v }
                    if v > high { high = v }
                }
                i += 1
            }
        }
        if !low.isFinite || !high.isFinite { return ViewAxis(-120, 120) }
        if high - low < 12 {
            let mid = (high + low) * 0.5
            low = mid - 6
            high = mid + 6
        }
        let step = max(0.1, Format.step(high - low, 5))
        low = floor(low / step) * step - step * 0.5
        high = ceil(high / step) * step + step * 0.5
        if high - low < step * 2 { high = low + step * 2 }
        return ViewAxis(low, high - low)
    }

    private func yAxisNow(_ rec: ThdRecorder) -> ViewAxis {
        if let manualY = manualY { return manualY }
        if let cached = cachedAutoY { return cached }
        let value = computeAutoY(rec)
        cachedAutoY = value
        return value
    }

    private func lowerBound(_ values: [Double], _ target: Double) -> Int {
        var lo = 0, hi = values.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if values[mid] < target { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func upperBound(_ values: [Double], _ target: Double) -> Int {
        var lo = 0, hi = values.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if values[mid] <= target { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func nearestIndex(_ values: [Double], _ target: Double) -> Int {
        if values.isEmpty { return 0 }
        let i = lowerBound(values, target)
        if i <= 0 { return 0 }
        if i >= values.count { return values.count - 1 }
        return abs(values[i] - target) < abs(values[i - 1] - target) ? i : i - 1
    }

    // MARK: Interaction

    private func zoom(x: Double, y: Double, delta: Double, yOnly: Bool, rec: ThdRecorder) {
        guard rec.hasData else { return }
        let factor = ViewAxis.wheelFactor(delta)
        let domain = domainMax(rec)
        if !yOnly {
            let minSpan = max(0.15, domain / 4000)
            let maxSpan = max(1.0, domain)
            let span = min(max(xAxis.span * factor, minSpan), maxSpan)
            let anchor = xAxis.at(x)
            var start = anchor - span * x
            if span >= domain { start = 0 } else { start = min(max(start, 0), domain - span) }
            xAxis = ViewAxis(start, span)
            autoFollow = false
        }
        let baseY = yAxisNow(rec)
        manualY = baseY.zoom(anchor: y, factor: factor, min: min(baseY.span, 0.5), max: max(3000, baseY.span * 2))
        cachedAutoY = nil
        needsDisplay = true
    }

    private func pan(dx: Double, dy: Double, rec: ThdRecorder) {
        guard rec.hasData else { return }
        let domain = domainMax(rec)
        let span = xAxis.span
        var start = xAxis.start - dx * span
        if span >= domain { start = 0 } else { start = min(max(start, 0), domain - span) }
        xAxis = ViewAxis(start, span)
        autoFollow = false
        let baseY = yAxisNow(rec)
        manualY = ViewAxis(baseY.start + dy * baseY.span, baseY.span)
        cachedAutoY = nil
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard let rec = recorder, rec.hasData else { return }
        let p = convert(event.locationInWindow, from: nil)
        let area = plotArea()
        guard area.contains(p) else { return }
        var delta = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas { delta *= 3 }
        zoom(x: Double((p.x - area.minX) / area.width),
             y: Double((area.maxY - p.y) / area.height),
             delta: Double(delta), yOnly: event.modifierFlags.contains(.control), rec: rec)
    }

    override func mouseDown(with event: NSEvent) {
        guard let rec = recorder, rec.hasData else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard plotArea().contains(p) else { return }
        if event.clickCount == 2 {
            resetView()
        } else {
            dragStart = p
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let rec = recorder, rec.hasData, let old = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        let area = plotArea()
        guard area.width > 0, area.height > 0 else { return }
        dragStart = p
        pan(dx: Double((p.x - old.x) / area.width), dy: Double((p.y - old.y) / area.height), rec: rec)
    }

    override func mouseUp(with event: NSEvent) {
        if dragStart != nil {
            dragStart = nil
            NSCursor.pop()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard let rec = recorder, rec.hasData else { return }
        hoverPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        if hoverPoint != nil {
            hoverPoint = nil
            needsDisplay = true
        }
    }

    /// Axis ticks in dB space. For % and ppm the ticks fall on 1-2-5 values of those units
    /// (clean labels such as 0.001 / 0.002 / 0.005 %), falling back to uniform dB steps when zoomed in.
    private func yTicks(axis: ViewAxis, height: CGFloat) -> [(value: Double, label: String)] {
        if unit == "%" || unit == "ppm" {
            let offset = unit == "%" ? 2.0 : 6.0
            let minLog = offset + axis.start / 20
            let maxLog = offset + axis.end / 20
            let decMin = Int(floor(minLog)) - 1
            let decMax = Int(ceil(maxLog)) + 1
            var values: [Double] = []
            if decMax >= decMin {
                for dec in decMin...decMax {
                    for m in [1.0, 2.0, 5.0] {
                        let logValue = Double(dec) + log10(m)
                        let db = 20 * (logValue - offset)
                        if db >= axis.start - 1e-9 && db <= axis.end + 1e-9 { values.append(db) }
                    }
                }
            }
            values.sort()
            if values.count >= 2 {
                return values.map { ($0, Format.plain(ThdFormat.unitValue($0, unit: unit))) }
            }
        }
        let step = max(0.1, Format.step(axis.span, max(3, Int(height / 52))))
        var ticks: [(value: Double, label: String)] = []
        var value = ceil(axis.start / step - 1e-9) * step
        var guardCount = 0
        while value <= axis.end + 1e-9 && guardCount < 60 {
            ticks.append((value, ThdFormat.axisLabel(value, unit: unit, step: step)))
            value += step
            guardCount += 1
        }
        return ticks
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let background = NSColor(hex: "#101722")
        let plotBackground = NSColor(hex: "#131C28")
        let labels = NSColor(hex: "#AEC0D5")
        let major = NSColor(hex: "#334458")
        let grid = NSColor(hex: "#2C3B4E")
        background.setFill()
        bounds.fill()

        func drawText(_ s: String, x: CGFloat, y: CGFloat, size: CGFloat = 12, color: NSColor = labels,
                      align: CGFloat = 0.5, bold: Bool = false, numeric: Bool = false) {
            let font: NSFont
            if numeric {
                font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
            } else {
                font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            }
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let str = s as NSString
            let sz = str.size(withAttributes: attrs)
            str.draw(at: CGPoint(x: x - sz.width * align, y: y - sz.height / 2), withAttributes: attrs)
        }

        let area = plotArea()
        guard area.width > 80, area.height > 60 else { return }
        ctx.setFillColor(plotBackground.cgColor)
        ctx.fill(area)
        ctx.setStrokeColor(major.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(area)

        let unitTitle = "THD+N (\(unit))"
        drawText(unitTitle, x: area.minX, y: 14, color: labels, align: 0)
        drawText("时间 (s)", x: area.midX, y: bounds.height - 11, color: labels)

        guard let rec = recorder, !rec.series.isEmpty, rec.hasData else {
            let prompt: String
            if recorder?.isRecording == true {
                prompt = "正在录制，等待测量数据…"
            } else {
                prompt = "点击「开始录制」记录 THD+N 随时间的变化"
            }
            drawText(prompt, x: area.midX, y: area.midY, size: 14, color: labels)
            return
        }
        if rec.visibleCount == 0 {
            drawText("已隐藏全部通道，请在右侧勾选通道", x: area.midX, y: area.midY, size: 14, color: labels)
            return
        }

        let yAxis = yAxisNow(rec)
        let ticks = yTicks(axis: yAxis, height: area.height)
        var lastLabelY: CGFloat?
        for tick in ticks {
            let y = area.minY + area.height * CGFloat(1 - yAxis.fraction(tick.value))
            ctx.setStrokeColor(grid.cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: area.minX, y: y))
            ctx.addLine(to: CGPoint(x: area.maxX, y: y))
            ctx.strokePath()
            if lastLabelY == nil || abs(lastLabelY! - y) >= 22 {
                drawText(tick.label, x: area.minX - 8, y: y, color: labels, align: 1, numeric: true)
                lastLabelY = y
            }
        }

        let xStep = max(0.05, Format.step(xAxis.span, max(3, Int(area.width / 100))))
        var xValue = ceil(xAxis.start / xStep) * xStep
        var xTicks = 0
        while xValue <= xAxis.end + 1e-9 && xTicks < 40 {
            let x = area.minX + area.width * CGFloat(xAxis.fraction(xValue))
            ctx.setStrokeColor(grid.cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: x, y: area.minY))
            ctx.addLine(to: CGPoint(x: x, y: area.maxY))
            ctx.strokePath()
            drawText(Format.plain(xValue) + " s", x: x, y: area.maxY + 16, color: labels, numeric: true)
            xValue += xStep
            xTicks += 1
        }

        ctx.saveGState()
        ctx.clip(to: area)
        for series in rec.series where rec.isVisible(series.channel) {
            let times = series.times
            if times.isEmpty { continue }
            let startIdx = max(0, lowerBound(times, xAxis.start) - 1)
            let endIdx = min(times.count - 1, upperBound(times, xAxis.end))
            if startIdx > endIdx { continue }
            let color = NSColor.palette(series.row)
            let path = CGMutablePath()
            var started = false
            var dots: [CGPoint] = []
            for i in startIdx...endIdx {
                let value = series.values[i]
                if !value.isFinite {
                    started = false
                    continue
                }
                let x = area.minX + area.width * CGFloat(xAxis.fraction(times[i]))
                let y = area.minY + area.height * CGFloat(1 - yAxis.fraction(value))
                let point = CGPoint(x: x, y: y)
                if !started {
                    path.move(to: point)
                    started = true
                } else {
                    path.addLine(to: point)
                }
                if endIdx - startIdx + 1 <= 300 { dots.append(point) }
            }
            if started {
                ctx.addPath(path)
                ctx.setStrokeColor(color.withAlphaComponent(0.95).cgColor)
                ctx.setLineWidth(1.7)
                ctx.setLineJoin(.round)
                ctx.strokePath()
            }
            if !dots.isEmpty {
                ctx.setFillColor(color.cgColor)
                for p in dots {
                    ctx.fillEllipse(in: CGRect(x: p.x - 2.2, y: p.y - 2.2, width: 4.4, height: 4.4))
                }
            }
        }
        ctx.restoreGState()

        drawHover(ctx: ctx, rec: rec, area: area, yAxis: yAxis, drawText: drawText)
        ctx.setStrokeColor(major.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(area)
    }

    private func drawHover(ctx: CGContext, rec: ThdRecorder, area: CGRect, yAxis: ViewAxis,
                           drawText: (String, CGFloat, CGFloat, CGFloat, NSColor, CGFloat, Bool, Bool) -> Void) {
        guard let hp = hoverPoint, area.contains(hp) else { return }
        guard let first = rec.series.first, !first.times.isEmpty else { return }
        let frac = min(max(Double((hp.x - area.minX) / area.width), 0), 1)
        let target = xAxis.at(frac)
        let idx = nearestIndex(first.times, target)
        let time = first.times[idx]
        if time < xAxis.start || time > xAxis.end { return }
        let px = area.minX + area.width * CGFloat(xAxis.fraction(time))
        ctx.saveGState()
        ctx.setStrokeColor(NSColor(hex: "#52E2C2").withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.move(to: CGPoint(x: px, y: area.minY))
        ctx.addLine(to: CGPoint(x: px, y: area.maxY))
        ctx.strokePath()
        ctx.restoreGState()

        var rows: [(color: NSColor, text: String)] = []
        for series in rec.series where rec.isVisible(series.channel) {
            guard !series.values.isEmpty else { continue }
            let i = min(idx, series.values.count - 1)
            let value = series.values[i]
            if value.isFinite {
                let py = area.minY + area.height * CGFloat(1 - yAxis.fraction(value))
                if py >= area.minY && py <= area.maxY {
                    let color = NSColor.palette(series.row)
                    ctx.setFillColor(NSColor(hex: "#131C28").cgColor)
                    ctx.fillEllipse(in: CGRect(x: px - 3.5, y: py - 3.5, width: 7, height: 7))
                    ctx.setStrokeColor(color.cgColor)
                    ctx.setLineWidth(1.6)
                    ctx.strokeEllipse(in: CGRect(x: px - 3.5, y: py - 3.5, width: 7, height: 7))
                }
            }
            rows.append((NSColor.palette(series.row),
                         "CH\(series.channel + 1)  " + ThdFormat.valueText(value, unit: unit)))
        }
        let shown = Array(rows.prefix(8))
        let title = String(format: "t = %.2f s", time)
        let titleAttr: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor(hex: "#AEC0D5")]
        let rowAttr: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor(hex: "#F0F4FA")]
        var maxWidth = (title as NSString).size(withAttributes: titleAttr).width
        for row in shown {
            maxWidth = max(maxWidth, (row.text as NSString).size(withAttributes: rowAttr).width)
        }
        let boxW = max(170, maxWidth + 46)
        let lineH: CGFloat = 16
        let extra = rows.count > shown.count ? lineH : 0
        let boxH = lineH * CGFloat(shown.count + 1) + 12 + extra
        let boxX = hp.x > area.midX ? area.minX + 10 : area.maxX - boxW - 10
        let boxY = area.minY + 10
        let box = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)
        ctx.setFillColor(NSColor(hex: "#0E1621").withAlphaComponent(0.94).cgColor)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(NSColor(hex: "#3A4D66").cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.strokePath()
        drawText(title, boxX + 10, boxY + 13, 11, NSColor(hex: "#AEC0D5"), 0, true, true)
        var lineY = boxY + 13 + lineH
        for row in shown {
            ctx.setFillColor(row.color.cgColor)
            ctx.fill(CGRect(x: boxX + 10, y: lineY - 4, width: 7, height: 7))
            drawText(row.text, boxX + 22, lineY, 11, NSColor(hex: "#F0F4FA"), 0, false, true)
            lineY += lineH
        }
        if rows.count > shown.count {
            drawText("… 其余 \(rows.count - shown.count) 路", boxX + 10, lineY, 11, NSColor(hex: "#A2B1C6"), 0, false, true)
        }
    }
}

private extension NSGraphicsContext {
    static func currentCGContext() -> CGContext? { current?.cgContext }
}

final class ThdTrendPlotHandle {
    weak var view: ThdTrendPlotNSView?
    func attach(_ view: ThdTrendPlotNSView) { self.view = view }
    func resetView() { view?.resetView() }
}

struct ThdTrendPlotRepresentable: NSViewRepresentable {
    let recorder: ThdRecorder
    let unit: String
    let revision: Int
    let handle: ThdTrendPlotHandle

    func makeNSView(context: Context) -> ThdTrendPlotNSView {
        let view = ThdTrendPlotNSView()
        handle.attach(view)
        view.update(recorder: recorder, unit: unit)
        return view
    }

    func updateNSView(_ nsView: ThdTrendPlotNSView, context: Context) {
        nsView.update(recorder: recorder, unit: unit)
    }
}

// MARK: - Controls embedded in the main window's THD+N page

struct ThdRecordControls: View {
    @ObservedObject var model: AppModel
    @ObservedObject var recorder: ThdRecorder

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if recorder.isRecording {
                    model.stopThdRecording()
                } else if model.startThdRecording() {
                    WindowManager.shared.openThdTrend(model: model)
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(recorder.isRecording ? Color(hex: "#FFE1E5") : Theme.coral)
                        .frame(width: 7, height: 7)
                    Text(recorder.isRecording ? "停止录制" : "录制 THD+N")
                        .font(.system(size: 12, weight: recorder.isRecording ? .semibold : .regular))
                        .foregroundColor(recorder.isRecording ? Color(hex: "#FFD1D8") : Color(hex: "#E0E9F7"))
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(recorder.isRecording ? Color(hex: "#4A2A31") : Theme.button))
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .stroke(recorder.isRecording ? Theme.coral.opacity(0.65) : Color.clear, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!recorder.isRecording && !model.canRecordThd)
            .opacity((!recorder.isRecording && !model.canRecordThd) ? 0.45 : 1)
            .help(recorder.isRecording
                  ? "停止录制 THD+N 并保留已记录的趋势"
                  : (model.canRecordThd
                     ? "录制一段时间内各输入通道的 THD+N 变化，并打开趋势图"
                     : "请先在左侧选择输入设备和通道"))

            Button("趋势图") {
                WindowManager.shared.openThdTrend(model: model)
            }
            .buttonStyle(CompactButtonStyle())
            .help("打开 THD+N 趋势窗口，查看已录制或正在录制的变化曲线")
        }
    }
}

// MARK: - THD+N trend window

struct ThdTrendView: View {
    @ObservedObject var recorder: ThdRecorder
    @ObservedObject var model: AppModel
    @State private var handle = ThdTrendPlotHandle()

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 0) {
                ThdTrendPlotRepresentable(recorder: recorder, unit: model.thdUnit,
                                          revision: recorder.revision, handle: handle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(Theme.border).frame(width: 1)
                sidebar
                    .frame(width: 216)
            }
        }
        .background(Theme.background)
        .foregroundColor(Theme.text)
        .frame(minWidth: 920, minHeight: 560)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("THD+N")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(Theme.aqua)
                .frame(width: 52, height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.switchOn))
            Button {
                if recorder.isRecording {
                    model.stopThdRecording()
                } else {
                    _ = model.startThdRecording()
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(recorder.isRecording ? Color(hex: "#FFE1E5") : Theme.coral)
                        .frame(width: 7, height: 7)
                    Text(recorder.isRecording ? "停止录制" : "开始录制")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(recorder.isRecording ? Color(hex: "#FFD1D8") : Theme.text)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(recorder.isRecording ? Color(hex: "#4A2A31") : Theme.switchOn))
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .stroke(recorder.isRecording ? Theme.coral.opacity(0.65) : Theme.aqua.opacity(0.4), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(!recorder.isRecording && !model.canRecordThd)
            .opacity((!recorder.isRecording && !model.canRecordThd) ? 0.45 : 1)
            .help(recorder.isRecording ? "停止录制并保留已记录的趋势" : "开始一段新的 THD+N 录制（会清除上一次曲线）")

            Button("清除") {
                recorder.clear()
            }
            .buttonStyle(CompactButtonStyle())
            .disabled(recorder.isRecording || !recorder.hasData)
            .help("清除当前曲线（停止录制后可用）")

            Text("纵轴")
                .font(.system(size: 12))
                .foregroundColor(Theme.dim)
            DarkMenuPicker(options: ["%", "ppm", "dB"], label: { $0 },
                           selection: Binding(get: { model.thdUnit }, set: { model.thdUnit = $0 }),
                           width: 74, height: 30)
                .help("切换纵轴与读数的 THD+N 单位，已记录的数据不受影响")

            Spacer(minLength: 8)
            Circle()
                .fill(recorder.isRecording ? Theme.coral : Theme.dim.opacity(0.5))
                .frame(width: 8, height: 8)
            Text(recorder.isRecording ? "录制中" : (recorder.hasData ? "已停止" : "未录制"))
                .font(.system(size: 12))
                .foregroundColor(recorder.isRecording ? Theme.coral : Theme.dim)
            Text(ThdFormat.duration(recorder.elapsed))
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .foregroundColor(Theme.text)
                .fixedSize()
            Button("恢复视图") { handle.resetView() }
                .buttonStyle(CompactButtonStyle())
                .disabled(!recorder.hasData)
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(Theme.header)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("输入通道")
                .font(.system(size: 12))
                .foregroundColor(Theme.dim)
                .padding(.horizontal, 10)
                .padding(.top, 12)
                .padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if recorder.series.isEmpty {
                        Text("开始录制后显示通道")
                            .font(.system(size: 12))
                            .foregroundColor(Theme.dim.opacity(0.8))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(Array(recorder.series.enumerated()), id: \.element.channel) { index, series in
                            channelRow(index: index, series: series)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 6) {
                Button("全显") { recorder.showAll() }
                    .buttonStyle(CompactButtonStyle())
                Button("全隐") { recorder.hideAll() }
                    .buttonStyle(CompactButtonStyle())
            }
            .disabled(recorder.series.isEmpty)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Rectangle().fill(Theme.border).frame(height: 1)
            VStack(alignment: .leading, spacing: 5) {
                infoRow("时长", ThdFormat.duration(recorder.elapsed))
                infoRow("采样点", "\(recorder.sampleCount)")
                infoRow("可见通道", "\(recorder.visibleCount) / \(recorder.series.count)")
                if !recorder.stopReason.isEmpty {
                    Text(recorder.stopReason)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("横轴为时间，纵轴为 THD+N。\n滚轮缩放 X/Y（Ctrl 仅 Y），按住左键拖动平移，双击或「恢复视图」复位；悬停显示各通道数值。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.dim.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .padding(10)
        }
        .background(Theme.panel)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(Theme.dim)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(Theme.text)
        }
    }

    private func channelRow(index: Int, series: ThdSeries) -> some View {
        let visible = recorder.isVisible(series.channel)
        let color = Color.palette(series.row)
        return Button {
            recorder.toggleVisible(series.channel)
        } label: {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: visible ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundColor(visible ? color : Theme.dim.opacity(0.6))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text("CH \(series.channel + 1)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(visible ? color : Theme.dim.opacity(0.65))
                        Spacer(minLength: 2)
                        Text(ThdFormat.valueText(recorder.latestValue(index), unit: model.thdUnit))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(visible ? Theme.text : Theme.dim.opacity(0.6))
                            .lineLimit(1)
                    }
                    Text(series.name)
                        .font(.system(size: 10))
                        .foregroundColor(Theme.dim.opacity(0.8))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(visible ? Color.white.opacity(0.025) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(series.name)   ·   最新 \(ThdFormat.valueText(recorder.latestValue(index), unit: model.thdUnit))")
    }
}
