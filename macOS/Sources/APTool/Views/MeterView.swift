import SwiftUI
import AppKit
import APToolCore

enum MeterMath {
    static func value(_ r: Reading, unit: String) -> Double {
        switch unit {
        case "dBFS": return r.level
        case "Hz": return r.frequency
        case "%": return r.ratio * 100
        case "ppm": return r.ratio * 1e6
        default: return 20 * log10(r.ratio)
        }
    }

    static func format(_ value: Double, unit: String) -> String {
        if value == -.infinity { return "−∞" }
        if !value.isFinite { return "—" }
        let digits = unit == "%" ? 5 : (unit == "dBFS" ? 3 : 2)
        let factor = pow(10.0, Double(digits))
        var rounded = (value * factor).rounded() / factor
        if rounded == 0 { rounded = 0 }
        let sign = (unit == "dBFS" && rounded > 0) ? "+" : ""
        return sign + String(format: "%.\(digits)f", rounded)
    }
}

final class MeterNSView: NSView {
    var channels: [Int] = []
    var readings: [Reading?] = []
    var unit = "dBFS"
    var floating = true

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width, h = bounds.height
        if w < 260 || h < 100 { return }
        let dim = NSColor(hex: "#A2B1C6")
        let grid = NSColor(hex: "#304054")
        let plot = NSColor(hex: "#131C28")
        let warning = NSColor(hex: "#FFCA80")
        let overRange = NSColor(hex: "#222E40")

        func drawText(_ s: String, x: CGFloat, y: CGFloat, size: CGFloat, color: NSColor,
                      align: CGFloat = 0, numeric: Bool = false, bold: Bool = false) {
            let font = numeric ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
                : NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let str = s as NSString
            let sz = str.size(withAttributes: attrs)
            str.draw(at: CGPoint(x: x - sz.width * align, y: y - sz.height / 2), withAttributes: attrs)
        }

        let freq = unit == "Hz"
        let level = unit == "dBFS"
        let n = channels.count
        let height = h - 35
        let left: CGFloat = 65
        let font = min(n <= 4 ? 24 : 19, min(w / 33, height / CGFloat(max(1, n)) * 0.66))
        let width = w - left - max(level && w >= 340 ? 172 : 0, font * 6.4 + 54)

        var upper: Double
        if freq {
            upper = 20000
            for r in readings {
                if let r = r, r.frequency.isFinite {
                    upper = max(upper, ceil(r.frequency / 10000) * 10000)
                }
            }
        } else if level {
            upper = floating ? 20 : 0
            for r in readings {
                if let r = r, r.level.isFinite, r.level >= 0.0005 {
                    upper = max(upper, 20 * ceil(r.level / 20))
                }
            }
        } else {
            upper = 0
        }
        let lower: Double = freq ? 0 : -120
        var divisions = freq ? 4 : 6
        if width < 300 && !freq { divisions = 3 }

        ctx.setFillColor(plot.cgColor)
        ctx.fill(CGRect(x: left, y: 0, width: width, height: height))
        let extended = level && upper > 0
        let zero = left + width * CGFloat(-lower / (upper - lower))
        if extended {
            ctx.setFillColor(overRange.cgColor)
            ctx.fill(CGRect(x: zero, y: 0, width: left + width - zero, height: height))
        }
        let positive = extended ? max(1, min(4, Int(upper / 20))) : 0
        if extended && upper > 60 { divisions = width < 400 ? 1 : 3 }
        for i in 0...(divisions + positive) {
            let tick: Double
            if extended {
                tick = i <= divisions ? lower - lower * Double(i) / Double(divisions)
                    : upper * Double(i - divisions) / Double(positive)
            } else {
                tick = lower + (upper - lower) * Double(i) / Double(divisions)
            }
            let x = left + width * CGFloat((tick - lower) / (upper - lower))
            if extended && i != divisions && abs(x - zero) < 23 { continue }
            ctx.setStrokeColor(grid.cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: height))
            ctx.strokePath()
            let label: String
            switch unit {
            case "%":
                label = String(format: "%g", pow(10, 2 + tick / 20))
            case "ppm":
                label = String(format: "%.0f", pow(10, 6 + tick / 20))
            case "Hz" where tick > 0:
                label = String(format: "%.3g", tick / 1000) + "k"
            case "dBFS" where tick > 0:
                label = "+\(Int(tick.rounded()))"
            default:
                label = "\(Int(tick.rounded()))"
            }
            drawText(label, x: x, y: height + 16, size: 12, color: dim, align: 0.5)
        }

        if n == 0 {
            let box = CGRect(x: left + width / 2 - 103, y: height / 2 - 20, width: 206, height: 40)
            ctx.setFillColor(plot.cgColor)
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
            drawText("请选择输入设备和通道", x: left + width / 2, y: height / 2, size: 15, color: dim, align: 0.5)
            return
        }

        let pitch = height / CGFloat(n)
        for i in 0..<n {
            let color = NSColor.palette(i)
            let y = (CGFloat(i) + 0.5) * pitch
            ctx.setStrokeColor(grid.cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: left, y: CGFloat(i) * pitch))
            ctx.addLine(to: CGPoint(x: left + width, y: CGFloat(i) * pitch))
            ctx.strokePath()
            ctx.setFillColor(color.cgColor)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: y - 5, width: 5, height: 10), cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.fillPath()
            drawText("CH \(channels[i] + 1)", x: 13, y: y, size: 14, color: NSColor(hex: "#F5F5F5"))

            let r: Reading? = i < readings.count ? readings[i] : nil
            let value = r != nil ? MeterMath.value(r!, unit: unit) : Double.nan
            let scale = (r != nil && !freq && !level) ? MeterMath.value(r!, unit: "dB") : value
            var bar: CGFloat = 0
            let bh = min(38, pitch * 0.56)
            if scale.isFinite {
                bar = width * CGFloat(min(max((scale - lower) / (upper - lower), 0), 1))
                if bar > 0 {
                    ctx.setFillColor(color.cgColor)
                    ctx.addPath(CGPath(roundedRect: CGRect(x: left, y: y - bh / 2, width: bar, height: bh),
                                       cornerWidth: 2, cornerHeight: 2, transform: nil))
                    ctx.fillPath()
                }
            }
            var detail = ""
            let clipped = level && r != nil && r!.clipped
            if level, let reading = r {
                if reading.clipped {
                    if let estimate = reading.sineEstimate {
                        detail = "正弦估算 \(MeterMath.format(estimate, unit: unit)) dBFS"
                    } else {
                        detail = "满幅平台 · 无法估算"
                    }
                } else if reading.peak > 1 {
                    detail = String(format: "采样峰值 %.6g FS", reading.peak)
                }
            }
            let twoLines = !detail.isEmpty && w >= 340 && pitch >= 25
            if clipped {
                let warningText: String
                if !twoLines, let est = r?.sineEstimate, bar > 150 {
                    warningText = "削波 · 正弦估算 \(MeterMath.format(est, unit: unit)) dBFS"
                } else {
                    warningText = "疑似削波"
                }
                if bar > 70 {
                    drawText(warningText, x: left + 7, y: y, size: pitch < 27 ? 11 : 12, color: plot)
                } else if width >= 80 {
                    drawText("满幅平台", x: left + width - 6, y: y, size: 11, color: warning, align: 1)
                }
            } else if !twoLines && !detail.isEmpty && bar > 150 {
                drawText(detail, x: left + 7, y: y, size: 11, color: plot)
            }
            let mainY = twoLines ? y - 8 : y
            let mainFont = twoLines ? min(font, pitch - 15) : font
            drawText(MeterMath.format(value, unit: unit), x: w - 46, y: mainY, size: mainFont, color: .white, align: 1, numeric: true)
            drawText(unit, x: w - 38, y: mainY + 1, size: 13, color: dim)
            if twoLines {
                drawText(detail, x: w - 5, y: y + mainFont * 0.5 + 2, size: 12,
                         color: clipped ? warning : dim, align: 1)
            }
        }
        if extended {
            ctx.setStrokeColor(NSColor(hex: "#B8C9DE").cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: zero, y: 0))
            ctx.addLine(to: CGPoint(x: zero, y: height))
            ctx.strokePath()
        }
        ctx.setStrokeColor(grid.cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: left, y: height))
        ctx.addLine(to: CGPoint(x: left + width, y: height))
        ctx.strokePath()
    }
}

struct MeterView: NSViewRepresentable {
    var channels: [Int]
    var readings: [Reading?]
    var unit: String
    var floating: Bool

    func makeNSView(context: Context) -> MeterNSView {
        MeterNSView()
    }

    func updateNSView(_ view: MeterNSView, context: Context) {
        view.channels = channels
        view.readings = readings
        view.unit = unit
        view.floating = floating
        view.needsDisplay = true
    }
}
