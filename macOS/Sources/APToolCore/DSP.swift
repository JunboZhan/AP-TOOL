import Foundation

public let tau = Double.pi * 2

// MARK: - FFT

public enum FFT {
    private static let lock = NSLock()
    private static var tables: [Int: ([Double], [Double])] = [:]

    private static func roots(_ n: Int) -> ([Double], [Double]) {
        lock.lock()
        defer { lock.unlock() }
        if let cached = tables[n] { return cached }
        var re = [Double](repeating: 0, count: n / 2)
        var im = [Double](repeating: 0, count: n / 2)
        for i in 0..<(n / 2) {
            let angle = -tau * Double(i) / Double(n)
            re[i] = cos(angle)
            im[i] = sin(angle)
        }
        tables[n] = (re, im)
        return (re, im)
    }

    /// In-place radix-2 forward FFT, matching the Windows implementation.
    public static func transform(re: inout [Double], im: inout [Double]) {
        let n = re.count
        precondition(im.count == n && n > 0 && (n & (n - 1)) == 0)
        if n == 1 { return }
        let (rootRe, rootIm) = roots(n)
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while (j & bit) != 0 {
                j ^= bit
                bit >>= 1
            }
            j |= bit
            if i < j {
                re.swapAt(i, j)
                im.swapAt(i, j)
            }
        }
        var size = 2
        while size <= n {
            let half = size >> 1
            let stride = n / size
            var start = 0
            while start < n {
                var k = 0
                for p in start..<(start + half) {
                    let q = p + half
                    let wr = rootRe[k], wi = rootIm[k]
                    let br = re[q] * wr - im[q] * wi
                    let bi = re[q] * wi + im[q] * wr
                    re[q] = re[p] - br
                    im[q] = im[p] - bi
                    re[p] += br
                    im[p] += bi
                    k += stride
                }
                start += size
            }
            size <<= 1
        }
    }

    public static func inverseUnscaled(re: inout [Double], im: inout [Double]) {
        for i in 0..<im.count { im[i] = -im[i] }
        transform(re: &re, im: &im)
    }

    public static func nextPowerOfTwo(_ n: Int) -> Int {
        var v = 1
        while v < n { v <<= 1 }
        return v
    }
}

// MARK: - Sample formats

public enum SampleFormat: String, Codable, CaseIterable {
    case int16 = "Int16"
    case int24 = "Int24"
    case int32 = "Int32"
    case float32 = "Float32"
    case float64 = "Float64"

    public var isFloating: Bool { self == .float32 || self == .float64 }
    public var bytes: Int {
        switch self {
        case .int16: return 2
        case .int24: return 3
        case .int32, .float32: return 4
        case .float64: return 8
        }
    }
}

// MARK: - Meter analyzer

public struct Reading: Equatable {
    public var level: Double
    public var frequency: Double
    public var ratio: Double
    public var clipped: Bool
    public var peak: Double
    public var sineEstimate: Double?

    public init(level: Double, frequency: Double, ratio: Double, clipped: Bool,
                peak: Double, sineEstimate: Double?) {
        self.level = level
        self.frequency = frequency
        self.ratio = ratio
        self.clipped = clipped
        self.peak = peak
        self.sineEstimate = sineEstimate
    }

    public static let empty = Reading(level: .nan, frequency: .nan, ratio: .nan, clipped: false, peak: 0, sineEstimate: nil)
}

public final class Analyzer {
    private let rate: Double
    private let n: Int
    private let weights: [Double]
    private let weightSum: Double
    private let rail: Double
    private let floating: Bool
    private var binsRe: [Double]
    private var binsIm: [Double]
    private var scaled: [Double]

    public init(sampleRate: Double, format: SampleFormat = .float64) {
        rate = sampleRate
        floating = format.isFloating
        rail = format == .int16 ? 32767.0 / 32768.0 : 1 - 1.0 / 8388608.0
        var size = 1
        let target = Int(sampleRate * 0.30) + 1
        while size < target { size <<= 1 }
        n = size
        var w = [Double](repeating: 0, count: size)
        var sum = 0.0
        for i in 0..<size {
            let a = tau * Double(i) / Double(size)
            let v = 0.35875 - 0.48829 * cos(a) + 0.14128 * cos(2 * a) - 0.01168 * cos(3 * a)
            w[i] = v
            sum += v
        }
        weights = w
        weightSum = sum
        binsRe = [Double](repeating: 0, count: size)
        binsIm = [Double](repeating: 0, count: size)
        scaled = [Double](repeating: 0, count: size)
    }

    public var size: Int { n }

    public func measure(_ input: [Double], levelOnly: Bool = false) -> Reading {
        precondition(input.count == n)
        var x = input
        var dc = 0.0, power = 0.0, peak = 0.0
        var adjacent = 0
        var previous = false
        for i in 0..<n {
            let magnitude = abs(x[i])
            if magnitude > peak { peak = magnitude }
            let atRail = magnitude >= rail && magnitude <= 1
            if atRail && previous { adjacent += 1 }
            previous = atRail
        }
        let clip = peak <= 1 && adjacent >= max(3, n / 100)
        var offsetDb = 0.0
        if floating && (peak > 1e100 || (peak > 0 && peak < 1e-100)) {
            for i in 0..<n { scaled[i] = x[i] / peak }
            x = scaled
            offsetDb = 20 * log10(peak)
        }
        for i in 0..<n { dc += weights[i] * x[i] }
        dc /= weightSum
        for i in 0..<n {
            let y = x[i] - dc
            binsRe[i] = weights[i] * y
            binsIm[i] = 0
            power += y * binsRe[i]
        }
        let level = 10 * log10(2 * power / weightSum) + offsetDb
        let noTone = Reading(level: level, frequency: .nan, ratio: .nan, clipped: clip, peak: peak, sineEstimate: nil)
        if (levelOnly && !clip) || level < -145 || !level.isFinite { return noTone }

        FFT.transform(re: &binsRe, im: &binsIm)
        var k = 1
        var kMag = binsRe[1] * binsRe[1] + binsIm[1] * binsIm[1]
        for i in 2..<(n / 2) {
            let m = binsRe[i] * binsRe[i] + binsIm[i] * binsIm[i]
            if m > kMag { k = i; kMag = m }
        }
        if k < 5 || k >= n / 2 - 4 || kMag < 0.04 * weightSum * power { return noTone }

        let left = log(hypot(binsRe[k - 1], binsIm[k - 1]))
        let right = log(hypot(binsRe[k + 1], binsIm[k + 1]))
        let center = log(hypot(binsRe[k], binsIm[k]))
        var f = Double(k) + 0.5 * (left - right) / (left + right - 2 * center)

        var residual = 0.0
        for iteration in 0..<4 {
            var ss = 0.0, cc = 0.0, sc = 0.0, ys = 0.0, yc = 0.0
            let step = tau * f / Double(n)
            let ds = sin(step), cosStep = cos(step)
            var s = sin(-Double.pi * f), c = cos(-Double.pi * f)
            for i in 0..<n {
                let ws = weights[i] * s
                let wc = weights[i] * c
                ss += s * ws
                cc += c * wc
                sc += s * wc
                ys += (x[i] - dc) * ws
                yc += (x[i] - dc) * wc
                let ns = s * cosStep + c * ds
                let nc = c * cosStep - s * ds
                s = ns; c = nc
            }
            let det = ss * cc - sc * sc
            if abs(det) < 1e-300 { return noTone }
            let a = (cc * ys - sc * yc) / det
            let b = (ss * yc - sc * ys) / det
            var slope = 0.0, norm = 0.0, offset = 0.0
            residual = 0.0
            s = sin(-Double.pi * f)
            c = cos(-Double.pi * f)
            for i in 0..<n {
                let err = x[i] - dc - a * s - b * c
                offset += weights[i] * err
                let deriv = (a * c - b * s) * (tau / Double(n) * Double(i) - Double.pi)
                residual += weights[i] * err * err
                slope += weights[i] * err * deriv
                norm += weights[i] * deriv * deriv
                let ns = s * cosStep + c * ds
                let nc = c * cosStep - s * ds
                s = ns; c = nc
            }
            let correction = slope / norm
            if iteration == 3 || (iteration > 0 && abs(correction) < 1e-10) { break }
            dc += offset / weightSum
            f += correction
        }
        if !f.isFinite || residual > 0.90 * power { return noTone }
        let estimate: Double? = clip ? Analyzer.estimateClippedSine(x: x, cycles: f) : nil
        return Reading(level: level, frequency: f * rate / Double(n), ratio: sqrt(residual / power),
                       clipped: clip, peak: peak, sineEstimate: estimate)
    }

    private static func estimateClippedSine(x: [Double], cycles: Double) -> Double? {
        let n = x.count
        let step = tau * cycles / Double(n)
        let ds = sin(step), dcStep = cos(step)
        var s = 0.0, c = 1.0
        var ss = 0.0, cc = 0.0, sc = 0.0, sy = 0.0, cy = 0.0, yy = 0.0
        var count = 0
        for sample in x {
            if abs(sample) < 0.999 {
                ss += s * s
                cc += c * c
                sc += s * c
                sy += s * sample
                cy += c * sample
                yy += sample * sample
                count += 1
            }
            let ns = s * dcStep + c * ds
            let nc = c * dcStep - s * ds
            s = ns; c = nc
        }
        let det = ss * cc - sc * sc
        if count < max(48, n / 100) || det < 1e-5 * Double(count * count) || yy < 0.01 * Double(count) { return nil }
        let a = (cc * sy - sc * cy) / det
        let b = (ss * cy - sc * sy) / det
        let gain = hypot(a, b)
        if !(gain > 1.001) || yy - a * sy - b * cy > yy * 0.0001 { return nil }
        s = 0; c = 1
        var error = 0.0
        for sample in x {
            let delta = sample - min(max(a * s + b * c, -1), 1)
            error += delta * delta
            let ns = s * dcStep + c * ds
            let nc = c * dcStep - s * ds
            s = ns; c = nc
        }
        return error <= Double(n) * 0.000025 ? 20 * log10(gain) : nil
    }
}

// MARK: - FFT spectrum windows

public final class Spectrum {
    public static let windows: [String] = [
        "AP-Equiripple", "Blackman-Harris 3-term", "Blackman-Harris 4-term",
        "Dolph-Chebyshev 150 dB", "Dolph-Chebyshev 200 dB", "Dolph-Chebyshev 250 dB",
        "Flat Top", "Hann", "None", "Hamming", "Blackman"
    ]

    private let weights: [Double]
    private let sum: Double
    private var binsRe: [Double]
    private var binsIm: [Double]

    public init(size: Int, window: Int) {
        var w = [Double](repeating: 0, count: size)
        binsRe = [Double](repeating: 0, count: size)
        binsIm = [Double](repeating: 0, count: size)
        switch Spectrum.windows[window] {
        case "AP-Equiripple":
            Spectrum.chebyshev(&w, size: size, attenuation: 144.15,
                               smoothLength: 1 + Int((0.05 * Double(size)).rounded()))
        case "Dolph-Chebyshev 150 dB":
            Spectrum.chebyshev(&w, size: size, attenuation: 150)
        case "Dolph-Chebyshev 200 dB":
            Spectrum.chebyshev(&w, size: size, attenuation: 200)
        case "Dolph-Chebyshev 250 dB":
            Spectrum.chebyshev(&w, size: size, attenuation: 250)
        case "Blackman-Harris 3-term":
            Spectrum.cosine(&w, [0.42323, -0.49755, 0.07922])
        case "Blackman-Harris 4-term":
            Spectrum.cosine(&w, [0.35875, -0.48829, 0.14128, -0.01168])
        case "Flat Top":
            Spectrum.cosine(&w, [0.21557895, -0.41663158, 0.277263158, -0.083578947, 0.006947368])
        case "Hann":
            Spectrum.cosine(&w, [0.5, -0.5])
        case "None":
            for i in 0..<size { w[i] = 1 }
        case "Hamming":
            Spectrum.cosine(&w, [0.54, -0.46])
        case "Blackman":
            Spectrum.cosine(&w, [0.42, -0.5, 0.08])
        default:
            for i in 0..<size { w[i] = 1 }
        }
        weights = w
        sum = w.reduce(0, +)
    }

    private static func cosine(_ w: inout [Double], _ terms: [Double]) {
        let n = w.count
        for i in 0..<n {
            let angle = tau * Double(i) / Double(n)
            var v = terms[0]
            for j in 1..<terms.count { v += terms[j] * cos(Double(j) * angle) }
            w[i] = v
        }
    }

    private static func chebyshev(_ weights: inout [Double], size: Int, attenuation: Double, smoothLength: Int = 1) {
        let n = size
        let order = Double(n - 1 - 2 * (smoothLength - 1))
        let ratio = pow(10, attenuation / 20)
        let sh = sinh(acosh(ratio) / (2 * order))
        var re = [Double](repeating: 0, count: n)
        var im = [Double](repeating: 0, count: n)
        re[0] = 1
        re[n / 2] = 0
        for k in 1..<(n / 2) {
            let theta = Double.pi * Double(k) / Double(n)
            let s = sin(theta / 2)
            let d = sh * sh * cos(theta) - s * s
            var response = (d > 0
                ? cosh(2 * order * asinh(sqrt(d)))
                : cos(2 * order * asin(sqrt(-d)))) / ratio
            if smoothLength > 1 {
                let box = sin(Double(smoothLength) * theta) / (Double(smoothLength) * sin(theta))
                response *= box * box
            }
            let sign = k % 2 == 0 ? 1.0 : -1.0
            let r = sign * response
            let br = r * cos(-theta) - 0
            let bi = r * sin(-theta)
            re[k] = br
            im[k] = bi
            re[n - k] = br
            im[n - k] = -bi
        }
        FFT.transform(re: &re, im: &im)
        // The synthesis paths above fill bins as complex values; FFT is complex to real by symmetry.
        for i in 0..<(n / 2) {
            let v = (re[i] + re[n - 1 - i]) * 0.5
            weights[i] = v
            weights[n - 1 - i] = v
        }
    }

    /// Replaces data[0...n/2] with amplitudes (linear) or dBFS (one-sided, coherent gain corrected).
    public func transform(_ data: inout [Double], linear: Bool = false) {
        let n = binsRe.count
        for i in 0..<n {
            binsRe[i] = data[i] * weights[i]
            binsIm[i] = 0
        }
        FFT.transform(re: &binsRe, im: &binsIm)
        for i in 0...(n / 2) {
            let scale = (i == 0 || i == n / 2) ? 1.0 : 2.0
            let amplitude = scale * hypot(binsRe[i], binsIm[i]) / sum
            data[i] = linear ? amplitude : Spectrum.decibels(amplitude)
        }
    }

    public static func decibels(_ amplitude: Double) -> Double {
        20 * log10(max(1e-16, amplitude))
    }
}

// MARK: - View axes and plot ranges

public struct ViewAxis: Equatable {
    public var start: Double
    public var span: Double

    public init(_ start: Double, _ span: Double) {
        self.start = start
        self.span = span
    }

    public var end: Double { start + span }
    public func at(_ fraction: Double) -> Double { start + span * fraction }
    public func fraction(_ value: Double) -> Double { (value - start) / span }

    public static func wheelFactor(_ delta: Double) -> Double { pow(1.25, -delta / 120.0) }

    public func zoom(anchor: Double, factor: Double, min minimum: Double, max maximum: Double) -> ViewAxis {
        let next = Swift.min(Swift.max(span * factor, minimum), maximum)
        return ViewAxis(at(anchor) - next * anchor, next)
    }

    public func zoomFS(anchor: Double, factor: Double, peak: Double) -> ViewAxis {
        let minimum = peak > 0 ? Swift.min(peak, 1) * 2e-7 : 2e-7
        return zoom(anchor: anchor, factor: factor, min: Swift.min(span, minimum), max: Swift.max(span, Swift.max(32, 4 * peak)))
    }

    public func panFS(_ fraction: Double, peak: Double) -> ViewAxis {
        let bound = Swift.max(1, peak) + span
        return move(fraction).limit(-bound, bound)
    }

    public func move(_ fraction: Double) -> ViewAxis { ViewAxis(start + span * fraction, span) }

    public func limit(_ minimum: Double, _ maximum: Double) -> ViewAxis {
        ViewAxis(Swift.min(Swift.max(start, minimum), Swift.max(minimum, maximum - span)), span)
    }
}

public struct PlotRange: Equatable {
    public var rate: Double
    public var fft: Bool
    public var minX: Double
    public var maxX: Double
    public var log: Bool
    public var xUnit: String
    public var yUnit: String
    public var dbDepth: Double

    public init(rate: Double, fft: Bool, minX: Double, maxX: Double, log: Bool, xUnit: String, yUnit: String, dbDepth: Double = 180) {
        self.rate = rate
        self.fft = fft
        self.minX = minX
        self.maxX = maxX
        self.log = log
        self.xUnit = xUnit
        self.yUnit = yUnit
        self.dbDepth = dbDepth
    }

    public func map(_ x: Double) -> Double {
        if log {
            let a = Darwin.log(x / minX)
            let b = Darwin.log(maxX / minX)
            return a / b
        }
        return (x - minX) / (maxX - minX)
    }
    public func unmap(_ p: Double) -> Double {
        if log { return minX * pow(maxX / minX, p) }
        return minX + p * (maxX - minX)
    }
}

// MARK: - Band-limited scope interpolation

public enum ScopeInterpolation {
    public static let radius = 128
    static let taps = 256
    static let phases = 512
    public static let padding = radius + 2

    private static let kernel: [[Double]] = {
        var table = [[Double]](repeating: [Double](repeating: 0, count: taps), count: phases + 1)
        for p in 0...phases {
            var sum = 0.0
            for j in 0..<taps {
                let t = Double(j + 1 - radius) - Double(p) / Double(phases)
                let u = Double.pi * t / Double(radius)
                let window = 0.35875 + 0.48829 * cos(u) + 0.14128 * cos(2 * u) + 0.01168 * cos(3 * u)
                let sinc = t == 0 ? 1.0 : sin(Double.pi * t) / (Double.pi * t)
                let v = sinc * window
                table[p][j] = v
                sum += v
            }
            for j in 0..<taps { table[p][j] /= sum }
        }
        return table
    }()

    public static func at(_ data: [Double], _ position: Double) -> Double {
        let index = Int(position)
        let phase = (position - Double(index)) * Double(phases)
        if phase == 0 { return data[index] }
        let p = Int(phase)
        let a = kernel[p]
        let b = kernel[p + 1]
        let frac = phase - Double(p)
        var lo = 0.0, hi = 0.0
        let first = index + 1 - radius
        for j in 0..<taps {
            let x = data[first + j]
            lo += x * a[j]
            hi += x * b[j]
        }
        return lo + (hi - lo) * frac
    }

    public static func risingEdge(_ data: [Double], _ right: Int) -> Double {
        if data[right] == 0 { return Double(right) }
        var low = Double(right - 1), high = Double(right)
        for _ in 0..<21 {
            let mid = (low + high) * 0.5
            if at(data, mid) < 0 { low = mid } else { high = mid }
        }
        return (low + high) * 0.5
    }
}

// MARK: - Monitor frames

public struct Trace {
    public var index: Int
    public var samples: [Double]
    public var origin: Double
    public var peak: Double

    public init(index: Int, samples: [Double], origin: Double, peak: Double) {
        self.index = index
        self.samples = samples
        self.origin = origin
        self.peak = peak
    }
}

public struct Frame {
    public var range: PlotRange
    public var lines: [Trace]
    public var maxAmplitude: Double

    public init(range: PlotRange, lines: [Trace], maxAmplitude: Double) {
        self.range = range
        self.lines = lines
        self.maxAmplitude = maxAmplitude
    }
}

public struct MonitorChannel {
    public var source: Capture
    public var index: Int
    public init(source: Capture, index: Int) {
        self.source = source
        self.index = index
    }
}

public final class MonitorData {
    public static let durations: [Double] = [0.1, 0.15, 0.2, 0.5, 1, 2, 3, 5, 10, 20, 50, 100, 200]
    public static let units: [String] = ["FS", "%FS", "Hex", "Int32", "Float"]
    public static let times: [String] = ["ms", "s", "采样点"]

    public let fft: Bool
    public let rate: Double
    public let a: Int
    public let b: Int
    public let c: Int
    public let size: Int
    private var spectrum: Spectrum?
    private var buffer: [Double]
    private var lastEnd: Int64 = -1

    public init(fft: Bool, rate: Double, a: Int, b: Int, c: Int) {
        self.fft = fft
        self.rate = rate
        self.a = a
        self.b = b
        self.c = c
        size = fft ? 256 << a : Int(ceil(rate * MonitorData.durations[c] / 1000.0))
        let count = fft ? size : 2 * size + 1 + 2 * ScopeInterpolation.padding
        let lookback = fft ? 0 : Int(ceil(rate * 0.050))
        buffer = [Double](repeating: 0, count: max(size, count + lookback))
    }

    public func read(_ channels: [MonitorChannel]) -> Frame? {
        if channels.isEmpty { return nil }
        let end = channels.map { $0.source.end }.min()!
        if end == lastEnd { return nil }
        let count = fft ? size / 2 + 1 : 2 * size + 1 + 2 * ScopeInterpolation.padding
        let lookback = fft ? 0 : Int(ceil(rate * 0.050))
        let pre = fft ? 0 : ScopeInterpolation.padding + size / 2
        let upper = c == 0 ? min(20000, rate / 2) : rate / 2
        let depth: Double = {
            if fft {
                switch Spectrum.windows[b] {
                case "Dolph-Chebyshev 200 dB": return 220
                case "Dolph-Chebyshev 250 dB": return 280
                default: return 180
                }
            }
            return 180
        }()
        let range = fft
            ? PlotRange(rate: rate, fft: true, minX: c == 2 ? 0 : 20, maxX: c == 0 ? min(20000, rate / 2) : upper,
                        log: c != 2, xUnit: "Hz", yUnit: "dBFS", dbDepth: depth)
            : PlotRange(rate: rate, fft: false, minX: 0, maxX: rate * MonitorData.durations[c] / 1000.0,
                        log: false, xUnit: MonitorData.times[a], yUnit: MonitorData.units[b])
        var lines: [Trace] = []
        var maxAmp = 0.0
        let startIndex = pre + lookback
        var origin = Double(pre)
        var start = startIndex
        for (row, item) in channels.enumerated() {
            if !item.source.copy(end: end, into: &buffer) { return nil }
            if fft {
                if spectrum == nil { spectrum = Spectrum(size: size, window: b) }
                spectrum!.transform(&buffer, linear: true)
            } else if row == 0 {
                var i = start
                while i >= pre {
                    if buffer[i - 1] < 0 && buffer[i] >= 0 {
                        start = i
                        origin += ScopeInterpolation.risingEdge(buffer, i) - Double(i)
                        break
                    }
                    i -= 1
                }
            }
            let srcStart = start - pre
            let dst = Array(buffer[srcStart..<(srcStart + count)])
            var peak = 0.0
            if fft {
                let first = Int(ceil(range.minX * Double(size) / rate))
                let last = min(count - 1, Int(floor(range.maxX * Double(size) / rate)))
                if first <= last {
                    for i in first...last { peak = max(peak, buffer[i]) }
                }
            } else {
                let from = Int(ceil(origin))
                let to = origin + range.maxX
                if from >= 0 && from < dst.count {
                    let last = min(dst.count - 1, Int(to))
                    if last >= from {
                        for i in from...last { peak = max(peak, abs(dst[i])) }
                    }
                }
                for i in 0..<min(size, 64) {
                    for j in 1..<4 {
                        let pos = Double(start + i) + Double(j) * 0.25
                        if pos >= 0 && Int(pos) + ScopeInterpolation.radius < buffer.count {
                            maxAmp = max(maxAmp, abs(ScopeInterpolation.at(buffer, pos)))
                        }
                    }
                }
            }
            maxAmp = max(maxAmp, peak)
            lines.append(Trace(index: item.index, samples: dst, origin: origin, peak: peak))
        }
        lastEnd = end
        return Frame(range: range, lines: lines, maxAmplitude: maxAmp)
    }
}

// MARK: - Formatting helpers

public enum Format {
    public static func value(_ value: Double, unit: String) -> String {
        if value == -.infinity { return "−∞" }
        if !value.isFinite { return "—" }
        let digits = unit == "%" ? 5 : (unit == "dBFS" ? 3 : 2)
        let factor = pow(10.0, Double(digits))
        var rounded = (value * factor).rounded() / factor
        if rounded == 0 { rounded = 0 }
        let sign = (unit == "dBFS" && rounded > 0) ? "+" : ""
        return sign + String(format: "%.\(digits)f", rounded)
    }

    public static func amplitude(_ y: Double, unit: String, step: Double = 1) -> String {
        if unit == "Float" {
            if abs(y) >= 10000 || step < 1e-9 || (y != 0 && abs(y) < 1e-6) {
                return String(format: "%.9g", y)
            }
            let digits = min(max(1 - Int(floor(log10(step))), 6), 10)
            return String(format: "%.\(digits)f", y)
        }
        if unit == "%FS" {
            return String(format: "%.8g", y * 100)
        }
        if unit != "Hex" && unit != "Int32" {
            return String(format: "%.8g", y)
        }
        let scaled = (y * 2147483648.0).rounded()
        let sample = Int32(min(max(scaled, -2147483648.0), 2147483647.0))
        return unit == "Hex" ? String(format: "%08X", UInt32(bitPattern: sample)) : String(sample)
    }

    public static func step(_ extent: Double, _ ticks: Int) -> Double {
        let raw = extent / Double(max(1, ticks))
        guard raw > 0, raw.isFinite else { return 1 }
        let power = pow(10, floor(log10(raw)))
        let ratio = raw / power
        let mult: Double = ratio <= 1 ? 1 : ratio <= 2 ? 2 : ratio <= 2.5 ? 2.5 : ratio <= 5 ? 5 : 10
        return power * mult
    }

    public static func plain(_ value: Double) -> String {
        if value == 0 { return "0" }
        if abs(value) >= 1e5 || abs(value) < 1e-4 { return String(format: "%.6g", value) }
        return String(format: "%.4f", value).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
    }
}
