import SwiftUI
import AppKit
import APToolCore

// MARK: - Monitor trace plot (NSView for precise interaction and drawing)

final class TracePlotNSView: NSView {
    var frameData: Frame?
    var interpolate = true
    var prompt = "等待输入信号"
    private var previousRange: PlotRange?
    private var xAxis = ViewAxis(0, 1)
    private var manualY: ViewAxis?
    private var dragStart: NSPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var range: PlotRange? { frameData?.range }
    private var logAmplitude: Bool {
        guard let r = range else { return false }
        return r.fft && r.yUnit == "dBFS"
    }

    private var defaultY: ViewAxis {
        guard let view = frameData, let r = range else { return ViewAxis(-1, 2) }
        let peak = view.maxAmplitude
        if logAmplitude {
            let top = max(6, 6 * ceil((Spectrum.decibels(peak) + 2) / 6))
            let bottom = -r.dbDepth - 6
            return ViewAxis(bottom, top - bottom)
        }
        let upper = peak <= 1e-10 ? 1 : 1.1 * pow(2, ceil(log2(peak / 1.05)))
        return r.fft ? ViewAxis(0, upper) : ViewAxis(-upper, 2 * upper)
    }

    private var yAxis: ViewAxis { manualY ?? defaultY }

    func update(frame: Frame?, prompt message: String) {
        if let frame = frame {
            let next = frame.range
            if let prev = previousRange {
                let dataChanged = prev.rate != next.rate || prev.fft != next.fft ||
                    prev.minX != next.minX || prev.maxX != next.maxX || prev.log != next.log ||
                    prev.dbDepth != next.dbDepth
                if dataChanged {
                    xAxis = ViewAxis(0, 1)
                    manualY = nil
                } else if next.fft && prev.yUnit != next.yUnit {
                    manualY = nil
                }
            } else {
                xAxis = ViewAxis(0, 1)
                manualY = nil
            }
            previousRange = next
        }
        frameData = frame
        prompt = message
        needsDisplay = true
    }

    func resetView() {
        xAxis = ViewAxis(0, 1)
        manualY = nil
        needsDisplay = true
    }

    private func plotArea() -> CGRect {
        let r = range
        let left: CGFloat = r?.yUnit == "Float" ? 114 : (r?.fft == true ? 82 : 100)
        let top: CGFloat = 27
        return CGRect(x: left, y: top, width: max(0, bounds.width - left - 26),
                      height: max(0, bounds.height - top - 49))
    }

    private func boundX(_ axis: ViewAxis) -> ViewAxis {
        guard let r = range, r.fft else { return axis.limit(-0.5, 1.5) }
        let margin = 0.25 * axis.span
        let low = (r.log ? r.map(1) : 0) - margin
        let high = r.map(r.rate / 2) + margin
        return axis.limit(low, high)
    }

    private func zoom(x: CGFloat, y: CGFloat, delta: CGFloat, yOnly: Bool) {
        guard let frame = frameData, let r = range else { return }
        let factor = ViewAxis.wheelFactor(Double(delta))
        if !yOnly {
            xAxis = boundX(xAxis.zoom(anchor: Double(x), factor: factor, min: 1.0 / 4096, max: r.fft ? 1.5 : 2))
        }
        if logAmplitude {
            manualY = yAxis.zoom(anchor: Double(y), factor: factor,
                                 min: min(yAxis.span, 320 / 1e7),
                                 max: max(640, defaultY.span * 2))
        } else {
            manualY = yAxis.zoomFS(anchor: Double(y), factor: factor, peak: frame.maxAmplitude)
        }
        needsDisplay = true
    }

    private func pan(dx: CGFloat, dy: CGFloat) {
        guard let frame = frameData else { return }
        xAxis = boundX(xAxis.move(-Double(dx)))
        if logAmplitude {
            manualY = yAxis.move(Double(dy)).limit(-320 - yAxis.span, max(32, defaultY.end) + yAxis.span)
        } else {
            manualY = yAxis.panFS(Double(dy), peak: frame.maxAmplitude)
        }
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard frameData != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        let area = plotArea()
        guard area.contains(p) else { return }
        var delta = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas { delta *= 3 }
        zoom(x: (p.x - area.minX) / area.width, y: (area.maxY - p.y) / area.height,
             delta: delta, yOnly: event.modifierFlags.contains(.control))
    }

    override func mouseDown(with event: NSEvent) {
        guard frameData != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        let area = plotArea()
        guard area.contains(p) else { return }
        if event.clickCount == 2 {
            resetView()
        } else {
            dragStart = p
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard frameData != nil, let start = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        let area = plotArea()
        if area.width > 0 && area.height > 0 {
            pan(dx: (p.x - start.x) / area.width, dy: (p.y - start.y) / area.height)
        }
        dragStart = p
    }

    override func mouseUp(with event: NSEvent) {
        if dragStart != nil {
            dragStart = nil
            NSCursor.pop()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let bg = NSColor(hex: "#101722")
        let labels = NSColor(hex: "#AEC0D5")
        let major = NSColor(hex: "#334458")
        let minor = NSColor(hex: "#222F40")

        func drawText(_ s: String, x: CGFloat, y: CGFloat, align: CGFloat = 0.5, color: NSColor? = nil, size: CGFloat = 12) {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color ?? labels]
            let str = s as NSString
            let sz = str.size(withAttributes: attrs)
            str.draw(at: CGPoint(x: x - sz.width * align, y: y - sz.height / 2), withAttributes: attrs)
        }

        guard let view = frameData, let r = range else {
            drawText(prompt, x: bounds.width / 2, y: bounds.height / 2)
            return
        }
        let area = plotArea()
        if area.width < 50 || area.height < 50 { return }
        ctx.setFillColor(bg.cgColor)
        ctx.fill(area)
        ctx.setStrokeColor(major.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(area)
        drawText(r.yUnit, x: area.minX, y: 10)
        drawText(r.xUnit, x: area.midX, y: bounds.height - 9)

        let axisY = yAxis
        var yStep = Format.step(axisY.span, max(3, Int(area.height / 24)))
        let integerUnit = r.yUnit == "Hex" || r.yUnit == "Int32"
        if integerUnit { yStep = max(yStep, 1.0 / 2147483648.0) }
        let yBase = ceil(axisY.start / yStep)
        var yi = 0
        while yi < 100 {
            let value = (yBase + Double(yi)) * yStep
            if value > axisY.end { break }
            let y = area.minY + area.height * CGFloat(1 - axisY.fraction(value))
            ctx.setStrokeColor((value == 0 ? labels : major).cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: area.minX, y: y))
            ctx.addLine(to: CGPoint(x: area.maxX, y: y))
            ctx.strokePath()
            if !integerUnit || abs(value) <= 1 {
                drawText(Format.amplitude(value, unit: r.yUnit, step: yStep), x: area.minX - 9, y: y, align: 1)
            }
            yi += 1
        }

        var lastLabelX = -CGFloat.greatestFiniteMagnitude
        func vertical(_ value: Double, _ label: String, _ isMajor: Bool) {
            let x = area.minX + area.width * CGFloat(xAxis.fraction(r.map(value)))
            ctx.setStrokeColor((isMajor ? major : minor).cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: x, y: area.minY))
            ctx.addLine(to: CGPoint(x: x, y: area.maxY))
            ctx.strokePath()
            if isMajor && x - lastLabelX >= 59 {
                drawText(label, x: x, y: area.maxY + 15)
                lastLabelX = x
            }
        }
        let minX = r.unmap(xAxis.start)
        let maxX = r.unmap(xAxis.end)
        if r.log && maxX / minX > 5 && minX > 0 {
            var decade = pow(10, floor(log10(minX)))
            while decade <= maxX {
                for j in 1..<10 {
                    let f = decade * Double(j)
                    if f < minX || f > maxX { continue }
                    let label: String
                    if f >= 1000 {
                        label = Format.plain(f / 1000) + "k"
                    } else {
                        label = Format.plain(f)
                    }
                    vertical(f, label, j == 1 || j == 2 || j == 5)
                }
                decade *= 10
            }
        } else {
            let scale: Double
            switch r.xUnit {
            case "s": scale = 1 / r.rate
            case "ms": scale = 1000 / r.rate
            default: scale = 1
            }
            var step = Format.step((maxX - minX) * scale, max(3, Int(area.width / 75)))
            if r.xUnit == "采样点" { step = max(1, ceil(step)) }
            let first = ceil(minX * scale / step)
            var i = 0
            while i < 100 {
                let value = (first + Double(i)) * step
                if value > maxX * scale { break }
                if r.fft && value < 0 { continue }
                vertical(value / scale, Format.plain(value), true)
                i += 1
            }
        }

        ctx.saveGState()
        ctx.clip(to: area)
        for trace in view.lines {
            let color = NSColor.palette(trace.index)
            if !r.fft && interpolate && (maxX - minX) <= 2 * Double(area.width) {
                let segments = Int(ceil(min(4 * Double(area.width), max(64, 96 * (maxX - minX)))))
                let path = CGMutablePath()
                var started = false
                for i in 0...max(1, segments) {
                    let frac = Double(i) / Double(max(1, segments))
                    let pos = trace.origin + minX + frac * (maxX - minX)
                    let index = Int(pos)
                    guard index - ScopeInterpolation.radius >= 0, index + ScopeInterpolation.radius < trace.samples.count else { continue }
                    let value = ScopeInterpolation.at(trace.samples, pos)
                    let point = CGPoint(x: area.minX + area.width * CGFloat(frac),
                                        y: area.minY + area.height * CGFloat(1 - axisY.fraction(value)))
                    if !started {
                        path.move(to: point)
                        started = true
                    } else {
                        path.addLine(to: point)
                    }
                }
                if started {
                    ctx.addPath(path)
                    ctx.setStrokeColor(color.cgColor)
                    ctx.setLineWidth(1.6)
                    ctx.setLineJoin(.round)
                    ctx.strokePath()
                }
            } else {
                drawEnvelope(ctx, trace: trace, range: r, area: area, minX: minX, maxX: maxX, axis: axisY, color: color, logAmp: logAmplitude)
            }
        }
        ctx.restoreGState()
        ctx.setStrokeColor(major.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(area)
    }

    private func drawEnvelope(_ ctx: CGContext, trace: Trace, range r: PlotRange, area: CGRect,
                              minX: Double, maxX: Double, axis: ViewAxis, color: NSColor, logAmp: Bool) {
        let data = trace.samples
        if data.count < 2 { return }
        let step = r.fft ? r.rate / (2 * Double(data.count - 1)) : 1
        let offset = trace.origin
        let start = max(r.log ? 1 : 0, Int(floor(minX / step + offset)))
        let end = min(data.count - 1, Int(ceil(maxX / step + offset)))
        if start > end { return }
        let path = CGMutablePath()
        var started = false
        func point(_ i: Int) -> CGPoint {
            let xNorm = xAxis.fraction(r.map((Double(i) - offset) * step))
            let amplitude = logAmp ? Spectrum.decibels(data[i]) : data[i]
            return CGPoint(x: area.minX + area.width * CGFloat(xNorm),
                           y: area.minY + area.height * CGFloat(1 - axis.fraction(amplitude)))
        }
        func emit(_ i: Int) {
            let p = point(i)
            if !started {
                path.move(to: p)
                started = true
            } else {
                path.addLine(to: p)
            }
        }
        var low = start, high = start
        var boundary = r.unmap(xAxis.at(1 / Double(area.width))) / step + offset
        var i = start
        while i <= end {
            if Double(i) >= boundary && i > start {
                emit(min(low, high))
                if low != high { emit(max(low, high)) }
                low = i
                high = i
                let column = floor(Double(area.width) * xAxis.fraction(r.map((Double(i) - offset) * step)))
                boundary = r.unmap(xAxis.at((column + 1) / Double(area.width))) / step + offset
            }
            if data[i] < data[low] { low = i }
            if data[i] > data[high] { high = i }
            i += 1
        }
        emit(min(low, high))
        if low != high { emit(max(low, high)) }
        if started {
            ctx.addPath(path)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(r.fft ? 1.05 : 1.6)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
    }
}

final class TracePlotHandle {
    weak var view: TracePlotNSView?
    private var pendingFrame: Frame?
    private var pendingPrompt = "等待输入信号"
    var interpolate = true {
        didSet {
            view?.interpolate = interpolate
            view?.needsDisplay = true
        }
    }
    func attach(_ v: TracePlotNSView) {
        view = v
        v.interpolate = interpolate
        v.update(frame: pendingFrame, prompt: pendingPrompt)
    }
    func present(frame: Frame?, prompt: String) {
        pendingFrame = frame
        pendingPrompt = prompt
        view?.update(frame: frame, prompt: prompt)
    }
    func resetView() { view?.resetView() }
}

struct TracePlotContainer: NSViewRepresentable {
    let handle: TracePlotHandle
    func makeNSView(context: Context) -> TracePlotNSView {
        let v = TracePlotNSView()
        handle.attach(v)
        return v
    }
    func updateNSView(_ nsView: TracePlotNSView, context: Context) {}
}

// MARK: - Latency correlation curve

struct LatencyCurveView: View {
    var match: LatencyMatch?

    var body: some View {
        Canvas { context, size in
            let bg = Color(hex: "#131C28")
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(bg))
            let border = Path(CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5))
            context.stroke(border, with: .color(Color(hex: "#334458")), lineWidth: 1)
            guard let match = match, !match.curve.isEmpty else {
                let text = Text("尚无曲线").font(.system(size: 12)).foregroundColor(Theme.dim)
                context.draw(text, at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let labelAttrs = Text("\(Format.plain(match.spanMs)) ms").font(.system(size: 11)).foregroundColor(Theme.dim)
            context.draw(labelAttrs, at: CGPoint(x: size.width - 46, y: size.height - 12))
            let plot = CGRect(x: 10, y: 10, width: size.width - 20, height: size.height - 28)
            var path = Path()
            let n = match.curve.count
            for i in 0..<n {
                let x = plot.minX + plot.width * CGFloat(i) / CGFloat(max(1, n - 1))
                let y = plot.maxY - plot.height * CGFloat(min(1, max(0, match.curve[i])))
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(Theme.aqua), lineWidth: 1.3)
            if let samples = match.samples, !match.curve.isEmpty {
                let t = Double(samples) / (match.spanMs / 1000.0)
                _ = t
            }
        }
    }
}
