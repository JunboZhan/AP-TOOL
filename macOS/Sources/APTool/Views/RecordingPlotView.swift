import SwiftUI
import AppKit
import APToolCore

final class RecordingPlotNSView: NSView {
    static let fullScale = ViewAxis(-1.1, 2.2)
    static let autoTime = "自动"

    var recording: Recording?
    var visible: [Bool] = []
    var timeAxis = ViewAxis(0, 0)
    var ampAxis = ViewAxis(-1.1, 2.2)
    var timeUnit = RecordingPlotNSView.autoTime
    var amplitudeUnit = "FS"
    var onViewChanged: (() -> Void)?

    private var dragStart: NSPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var frames: Double { Double(recording?.frames ?? 0) }
    private var rate: Double { Double(recording?.rate ?? 48000) }
    private var peak: Double { recording?.peakMax ?? 0 }

    var resolvedTimeUnit: String {
        if timeUnit == RecordingPlotNSView.autoTime {
            return (recording != nil && spanFrames / max(1, rate) < 0.5) ? "ms" : "s"
        }
        return timeUnit
    }

    var unitsPerFrame: Double {
        guard recording != nil else { return 1 }
        switch resolvedTimeUnit {
        case "ms": return 1000.0 / rate
        case "s": return 1.0 / rate
        default: return 1
        }
    }

    var spanFrames: Double { timeAxis.span }
    var firstFrame: Double { timeAxis.start }
    var gain: Double { RecordingPlotNSView.fullScale.span / max(1e-12, ampAxis.span) }

    var timeRangeText: String {
        guard recording != nil else { return "" }
        if resolvedTimeUnit == "采样点" {
            return "\(Int(ceil(timeAxis.start))) – \(Int(ceil(timeAxis.end)) - 1) 采样点"
        }
        let scale = unitsPerFrame
        return "\(RecordingPlotNSView.trim(timeAxis.start * scale)) – \(RecordingPlotNSView.trim(timeAxis.end * scale)) \(resolvedTimeUnit)"
    }

    static func trim(_ v: Double) -> String {
        if !v.isFinite { return "—" }
        if abs(v) >= 1e7 { return String(format: "%.6g", v) }
        var s = String(format: "%.9f", v)
        s = s.replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
        if s == "-0" || s.isEmpty { s = "0" }
        return s
    }

    // MARK: Commands

    func showRecording(_ rec: Recording?) {
        recording = rec
        visible = Array(repeating: true, count: rec?.count ?? 0)
        autoFit(center: Double(rec?.frames ?? 0) * 0.5, opening: true)
    }

    func autoFit(center: Double, opening: Bool = false) {
        if let rec = recording,
           let fit = PeriodicView.find(audio: rec, visible: visible, center: center, opening: opening) {
            timeAxis = fit.time
            ampAxis = fit.amplitude
            changed()
        } else {
            reset()
        }
    }

    func setVisible(_ channels: [Bool]) {
        guard channels.count == recording?.count else { return }
        visible = channels
        needsDisplay = true
        onViewChanged?()
    }

    func setUnits(time: String, amplitude: String) {
        timeUnit = time
        amplitudeUnit = amplitude
        needsDisplay = true
        onViewChanged?()
    }

    func reset() {
        timeAxis = ViewAxis(0, frames)
        resetAmplitude()
    }

    func resetAmplitude() {
        let scale = max(1, peak)
        ampAxis = ViewAxis(RecordingPlotNSView.fullScale.start * scale,
                           RecordingPlotNSView.fullScale.span * scale)
        changed()
    }

    func move(first: Double) {
        guard recording != nil else { return }
        timeAxis = ViewAxis(first, timeAxis.span)
        changed()
    }

    private func changed() {
        let maxFrames = frames
        timeAxis = timeAxis.limit(0, maxFrames)
        needsDisplay = true
        onViewChanged?()
    }

    private func limitAxes() {
        timeAxis = ViewAxis(timeAxis.start, max(1, timeAxis.span)).limit(0, max(0, frames))
    }

    private func plotWidth() -> CGFloat {
        bounds.width - leftMargin() - 24
    }

    private func leftMargin() -> CGFloat {
        amplitudeUnit == "Float" ? 114 : 88
    }

    private let topMargin: CGFloat = 32

    private func inside(_ p: NSPoint) -> Bool {
        recording != nil && plotWidth() > 0 && p.x >= leftMargin() &&
            p.x <= bounds.width - 24 && p.y >= topMargin && p.y <= bounds.height
    }

    // MARK: Interaction

    private func zoom(x: Double, y: Double, delta: Double, modifiers: NSEvent.ModifierFlags) {
        guard recording != nil else { return }
        let factor = ViewAxis.wheelFactor(delta)
        let yOnly = modifiers.contains(.control)
        if !yOnly {
            let minSpan = min(8, frames)
            timeAxis = timeAxis.zoom(anchor: x, factor: factor, min: minSpan, max: max(1, frames))
        }
        if yOnly || !modifiers.contains(.shift) {
            ampAxis = ampAxis.zoomFS(anchor: y, factor: factor, peak: peak)
        }
        changed()
    }

    private func pan(dx: Double, dy: Double) {
        guard recording != nil else { return }
        timeAxis = timeAxis.move(-dx)
        ampAxis = ampAxis.panFS(dy, peak: peak)
        changed()
    }

    override func scrollWheel(with event: NSEvent) {
        guard recording != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard inside(p) else { return }
        let w = plotWidth(), h = bounds.height - topMargin
        guard w > 0, h > 0 else { return }
        var delta = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas { delta *= 3 }
        zoom(x: Double((p.x - leftMargin()) / w), y: Double((bounds.height - p.y) / h),
             delta: Double(delta), modifiers: event.modifierFlags)
    }

    override func mouseDown(with event: NSEvent) {
        guard recording != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard inside(p) else { return }
        let w = plotWidth()
        if event.clickCount == 2 {
            autoFit(center: timeAxis.at(Double((p.x - leftMargin()) / w)))
        } else {
            dragStart = p
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let old = dragStart, recording != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        let w = plotWidth(), h = bounds.height - topMargin
        guard w > 0, h > 0 else { return }
        dragStart = p
        pan(dx: Double((p.x - old.x) / w), dy: Double((p.y - old.y) / h))
    }

    override func mouseUp(with event: NSEvent) {
        if dragStart != nil {
            dragStart = nil
            NSCursor.pop()
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let panel = NSColor(hex: "#101722")
        panel.setFill()
        bounds.fill()
        let w = plotWidth()
        let h = bounds.height - topMargin
        guard let rec = recording, w >= 30, h > 0, timeAxis.span > 0 else { return }
        let left = leftMargin()
        let muted = NSColor(hex: "#A5B7CC")
        let gridColor = NSColor(hex: "#2C3B4E")
        let zeroColor = NSColor(hex: "#4A5C70")
        let font = NSFont.systemFont(ofSize: 12)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: muted]

        func measure(_ s: String) -> CGSize { (s as NSString).size(withAttributes: attrs) }
        func drawText(_ s: String, x: CGFloat, y: CGFloat, align: CGFloat = 0) {
            let sz = measure(s)
            (s as NSString).draw(at: CGPoint(x: x - sz.width * align, y: y - sz.height / 2), withAttributes: attrs)
        }

        let mid = topMargin + h / 2
        func X(_ frame: Double) -> CGFloat {
            left + CGFloat(timeAxis.fraction(frame)) * w
        }
        func Y(_ value: Double) -> CGFloat {
            bounds.height - CGFloat(ampAxis.fraction(value)) * h
        }

        drawText(amplitudeUnit, x: left - 10, y: 15, align: 1)
        drawText(resolvedTimeUnit, x: bounds.width - 4, y: 15, align: 1)

        let integerUnit = amplitudeUnit == "Int32" || amplitudeUnit == "Hex"
        var yStep = Format.step(ampAxis.span, max(3, Int(h / 26)))
        if integerUnit { yStep = max(yStep, 1.0 / 2147483648.0) }
        let yBase = ceil(ampAxis.start / yStep)
        var j = 0
        while j < 100 {
            let level = (yBase + Double(j)) * yStep
            if level > ampAxis.end { break }
            let y = Y(level)
            ctx.setStrokeColor((level == 0 ? zeroColor : gridColor).cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: left, y: y))
            ctx.addLine(to: CGPoint(x: left + w, y: y))
            ctx.strokePath()
            if !integerUnit || abs(level) <= 1 {
                drawText(Format.amplitude(level, unit: amplitudeUnit, step: yStep), x: left - 10, y: y, align: 1)
            }
            j += 1
        }

        let unit = unitsPerFrame
        var tick = Format.step(timeAxis.span * unit, max(3, Int(w / 110)))
        if resolvedTimeUnit == "采样点" { tick = max(1, ceil(tick)) }
        let initial = ceil(timeAxis.start * unit / tick)
        var labelEnd = left - 4
        var ti = 0
        while ti < Int(w / 40) + 2 {
            let time = (initial + Double(ti)) * tick
            let x = left + w * CGFloat((time / unit - timeAxis.start) / timeAxis.span)
            if x > left + w + 0.01 { break }
            ctx.setStrokeColor(gridColor.cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: x, y: topMargin))
            ctx.addLine(to: CGPoint(x: x, y: bounds.height))
            ctx.strokePath()
            if !(resolvedTimeUnit == "采样点" && time >= timeAxis.end) {
                let label = RecordingPlotNSView.trim(time)
                let sz = measure(label)
                let labelLeft = max(left, x - sz.width * 0.5)
                let rightLimit = bounds.width - (resolvedTimeUnit == "采样点" ? 48 : 28)
                if labelLeft >= labelEnd && labelLeft + sz.width <= rightLimit {
                    drawText(label, x: labelLeft, y: 15)
                    labelEnd = labelLeft + sz.width + 8
                }
            }
            ti += 1
        }

        let shown = visible.filter { $0 }.count
        if shown == 0 {
            drawText("已隐藏全部通道，请在右侧勾选通道", x: left + w / 2, y: mid - 16, align: 0.5)
            return
        }
        let plotRect = CGRect(x: left, y: topMargin, width: w, height: h)
        ctx.saveGState()
        ctx.clip(to: plotRect)
        let span = timeAxis.span
        let framesPerPixel = span / Double(w)
        let padding = ScopeInterpolation.padding

        if span <= 2 * Double(w) {
            // Detailed, band-limited interpolation path.
            let segments = max(1, Int(ceil(min(4 * Double(w), max(64, 96 * span)))))
            let first = max(0, Int(floor(timeAxis.start)) - padding)
            let last = min(rec.frames, Int(ceil(timeAxis.end)) + padding + 1)
            let count = last - first
            for c in 0..<rec.count where visible[c] && count > 0 {
                let arr = rec.copyRange(channel: c, start: first, count: count)
                if arr.isEmpty { continue }
                let color = NSColor.palette(c)
                let path = CGMutablePath()
                var started = false
                for i in 0...segments {
                    let frac = Double(i) / Double(segments)
                    let t = timeAxis.at(frac)
                    let local = t - Double(first)
                    let value: Double
                    let li = Int(local)
                    if local >= Double(padding) && li + padding < arr.count {
                        value = ScopeInterpolation.at(arr, local)
                    } else if arr.count >= 2 {
                        let k = min(max(li, 0), arr.count - 2)
                        let f = min(max(local - Double(k), 0), 1)
                        value = arr[k] + (arr[k + 1] - arr[k]) * f
                    } else {
                        value = arr[0]
                    }
                    let pt = CGPoint(x: left + w * CGFloat(frac), y: Y(value))
                    if !started {
                        path.move(to: pt)
                        started = true
                    } else {
                        path.addLine(to: pt)
                    }
                }
                if started {
                    ctx.addPath(path)
                    ctx.setStrokeColor(color.withAlphaComponent(0.92).cgColor)
                    ctx.setLineWidth(1.5)
                    ctx.setLineJoin(.round)
                    ctx.strokePath()
                }
            }
        } else if framesPerPixel >= Double(Recording.group) {
            // Peak envelope from 64-frame overview groups.
            let groups = rec.groupCount()
            let columns = max(1, Int(ceil(w)))
            for c in 0..<rec.count where visible[c] {
                let color = NSColor.palette(c)
                ctx.setStrokeColor(color.withAlphaComponent(0.88).cgColor)
                ctx.setLineWidth(1)
                for px in 0..<columns {
                    let startFrame = timeAxis.at(Double(px) / Double(columns))
                    let endFrame = timeAxis.at(Double(px + 1) / Double(columns))
                    if endFrame <= 0 || startFrame >= Double(rec.frames) { continue }
                    let g0 = max(0, Int(floor(startFrame / Double(Recording.group))))
                    let g1 = min(groups - 1, Int(ceil(endFrame / Double(Recording.group))) - 1)
                    if g1 < g0 { continue }
                    let p = rec.envelope(channel: c, groupStart: g0, groupEnd: g1)
                    let x = left + (CGFloat(px) + 0.5) * w / CGFloat(columns)
                    let yHigh = Y(Double(p.high))
                    let yLow = Y(Double(p.low))
                    ctx.move(to: CGPoint(x: x, y: yHigh))
                    ctx.addLine(to: CGPoint(x: x, y: max(yLow, yHigh + 1)))
                    ctx.strokePath()
                }
            }
        } else {
            // Dense raw samples, several samples per pixel.
            let first = max(0, Int(floor(timeAxis.start)))
            let last = min(rec.frames, Int(ceil(timeAxis.end)) + 1)
            let count = last - first
            let columns = max(1, Int(ceil(w)))
            for c in 0..<rec.count where visible[c] && count > 0 {
                let arr = rec.copyRange(channel: c, start: first, count: count)
                if arr.isEmpty { continue }
                let color = NSColor.palette(c)
                ctx.setStrokeColor(color.withAlphaComponent(0.88).cgColor)
                ctx.setLineWidth(1)
                var lastY: CGFloat? = nil
                for px in 0..<columns {
                    let f0 = timeAxis.at(Double(px) / Double(columns))
                    let f1 = timeAxis.at(Double(px + 1) / Double(columns))
                    let i0 = max(0, min(arr.count - 1, Int(floor(f0)) - first))
                    let i1 = max(i0, min(arr.count - 1, Int(ceil(f1)) - 1 - first))
                    var lo = arr[i0], hi = arr[i0]
                    if i1 > i0 {
                        for i in (i0 + 1)...i1 {
                            let v = arr[i]
                            if v < lo { lo = v }
                            if v > hi { hi = v }
                        }
                    }
                    let x = left + (CGFloat(px) + 0.52) * w / CGFloat(columns)
                    let yHigh = Y(hi)
                    let yLow = Y(lo)
                    ctx.move(to: CGPoint(x: x, y: yHigh))
                    ctx.addLine(to: CGPoint(x: x, y: max(yLow, yHigh + 1)))
                    ctx.strokePath()
                    lastY = yLow
                }
                _ = lastY
            }
        }
        ctx.restoreGState()
    }
}

final class RecordingPlotHandle {
    weak var view: RecordingPlotNSView?
    var onViewChanged: (() -> Void)?
    func attach(_ v: RecordingPlotNSView) {
        view = v
        v.onViewChanged = { [weak self] in self?.onViewChanged?() }
    }
}

struct RecordingPlotContainer: NSViewRepresentable {
    let handle: RecordingPlotHandle
    func makeNSView(context: Context) -> RecordingPlotNSView {
        let v = RecordingPlotNSView()
        handle.attach(v)
        return v
    }
    func updateNSView(_ nsView: RecordingPlotNSView, context: Context) {}
}
