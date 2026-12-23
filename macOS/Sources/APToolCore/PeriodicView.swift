import Foundation

public struct PeriodicViewResult {
    public var time: ViewAxis
    public var amplitude: ViewAxis
}

/// Finds a stable periodic region of a recording and fits an amplitude window for about 6.5 cycles.
public enum PeriodicView {
    private static let cycles = 6.5

    public static func find(audio: Recording, visible: [Bool], center: Double, opening: Bool) -> PeriodicViewResult? {
        let frames = audio.frames
        guard frames >= 16, visible.contains(true) else { return nil }
        let samples = audio.snapshot()
        var target = center
        var period = probe(samples: samples, rate: audio.rate, visible: visible, center: target, seconds: 0.04)
        if period == nil && Double(frames) > Double(audio.rate) * 0.04 {
            period = probe(samples: samples, rate: audio.rate, visible: visible, center: target, seconds: 0.36)
        }
        if period == nil && opening {
            let step = max(64, frames / 512)
            let groups = (frames + step - 1) / step
            var best = 0.0
            var active = -1
            var bestGroup = 0
            func activity(_ g: Int, _ c: Int) -> Double {
                let s = g * step, e = min(frames, s + step)
                guard s < e else { return 0 }
                var lo = Double.greatestFiniteMagnitude, hi = -Double.greatestFiniteMagnitude
                for i in s..<e {
                    let v = samples[c][i]
                    if v < lo { lo = v }
                    if v > hi { hi = v }
                }
                return hi - lo
            }
            if groups > 0 {
                for g in 0..<groups {
                    for c in 0..<audio.count where visible[c] {
                        let x = (Double(g) + 0.5) * Double(step)
                        let score = activity(g, c) / (1 + abs(x - center) / Double(frames))
                        if score > best { best = score; bestGroup = g; active = c }
                    }
                }
            }
            if active >= 0 && best > 0 {
                var left = bestGroup, right = bestGroup
                while left > 0 && activity(left - 1, active) > best * 0.08 { left -= 1 }
                while right + 1 < groups && activity(right + 1, active) > best * 0.08 { right += 1 }
                let position = Double(left + right + 1) * 0.5 * Double(step)
                if abs(position - center) > 1 {
                    target = position
                    period = probe(samples: samples, rate: audio.rate, visible: visible, center: target, seconds: 0.04)
                        ?? probe(samples: samples, rate: audio.rate, visible: visible, center: target, seconds: 0.36)
                }
            }
        }
        guard let periodValue = period else { return nil }
        let span = min(Double(frames), cycles * periodValue)
        let margin = min(Double(ScopeInterpolation.padding), (Double(frames) - span) * 0.5)
        let time = ViewAxis(target - span * 0.5, span).limit(margin, Double(frames) - margin)
        let amplitude = fitAmplitude(samples: samples, rate: audio.rate, visible: visible, time: time)
        return PeriodicViewResult(time: time, amplitude: amplitude)
    }

    private static func probe(samples: [[Double]], rate: Int, visible: [Bool], center: Double, seconds: Double) -> Double? {
        let total = samples.first?.count ?? 0
        let n = min(total, Int(ceil(Double(rate) * seconds)))
        guard n >= 16 else { return nil }
        let start = max(0, min(Int(center) - n / 2, total - n))
        let crossingsCapacity = n / 2 + 1
        for c in 0..<samples.count where visible[c] && c < visible.count {
            guard let p = estimate(samples[c], start: start, n: n, rate: rate, crossingsCapacity: crossingsCapacity) else { continue }
            let radius = Int(ceil(p))
            let local = Int(center) - start
            let lo = max(0, local - radius), hi = min(n, local + radius)
            var minV = Double.greatestFiniteMagnitude, maxV = -Double.greatestFiniteMagnitude
            if lo < hi {
                for i in lo..<hi {
                    let v = samples[c][start + i]
                    if v < minV { minV = v }
                    if v > maxV { maxV = v }
                }
            }
            if maxV - minV > 1e-8 { return p }
        }
        return nil
    }

    private static func estimate(_ samples: [Double], start: Int, n: Int, rate: Int, crossingsCapacity: Int) -> Double? {
        var mean = 0.0
        for i in 0..<n { mean += samples[start + i] }
        mean /= Double(n)
        var energy = 0.0
        for i in 0..<n {
            let v = samples[start + i] - mean
            energy += v * v
        }
        let rms = sqrt(energy / Double(n))
        if rms < 1e-8 { return nil }
        var crossings = [Double](repeating: 0, count: crossingsCapacity)
        var count = 0
        var previous = samples[start] - mean
        var armed = false
        for i in 1..<n {
            let v = samples[start + i] - mean
            if previous < -0.01 * rms { armed = true }
            if armed && previous < 0 && v >= 0 && count < crossingsCapacity {
                crossings[count] = Double(i) - v / (v - previous)
                count += 1
                armed = false
            }
            previous = v
        }
        var skip = 1
        while skip <= 8 && count >= 4 * skip {
            let points = (count - 1) / skip + 1
            if points >= 2 {
                let middle = Double(points - 1) * 0.5
                var sum = 0.0, slope = 0.0
                for j in 0..<points {
                    let x = crossings[j * skip]
                    sum += x
                    slope += (Double(j) - middle) * x
                }
                let period = 12 * slope / (Double(points) * (Double(points) * Double(points) - 1))
                if period >= 2 && period <= Double(n) / 3.8 {
                    var error = 0.0
                    for j in 0..<points {
                        let d = crossings[j * skip] - sum / Double(points) - (Double(j) - middle) * period
                        error += d * d
                    }
                    if sqrt(error / Double(points)) <= max(0.4, 0.045 * period) {
                        var lag = period
                        if period < 8 {
                            var m = 2
                            while m <= 8 && Double(m) * period <= Double(n) * 0.5 {
                                if abs(Double(m) * period - (Double(m) * period).rounded()) < abs(lag - lag.rounded()) {
                                    lag = Double(m) * period
                                }
                                m += 1
                            }
                        }
                        let shift = Int(lag.rounded())
                        if shift > 0 && shift < n {
                            var total = 0.0, difference = 0.0
                            for i in shift..<n {
                                let a = samples[start + i] - mean
                                let b = samples[start + i - shift] - mean
                                total += a * a + b * b
                                difference += (a - b) * (a - b)
                            }
                            if total > 0 && difference < 0.24 * total { return period }
                        }
                    }
                }
            }
            skip += 1
        }
        return nil
    }

    private static func fitAmplitude(samples: [[Double]], rate: Int, visible: [Bool], time: ViewAxis) -> ViewAxis {
        let pad = ScopeInterpolation.padding
        let total = samples.first?.count ?? 0
        let first = max(0, Int(time.start) - pad)
        let count = min(total, Int(ceil(time.end)) + pad + 1) - first
        var low = Double.greatestFiniteMagnitude
        var high = -Double.greatestFiniteMagnitude
        if count > 0 {
            for c in 0..<samples.count where visible[c] {
                let arr = samples[c]
                let startI = max(0, Int(time.start) - first)
                let endI = min(count - 1, Int(ceil(time.end)) - first)
                if startI <= endI {
                    for i in startI...endI {
                        let v = arr[first + i]
                        if v < low { low = v }
                        if v > high { high = v }
                    }
                }
                let segments = min(max(Int(ceil(8 * time.span)), 256), 4096)
                var channel = [Double](repeating: 0, count: count)
                for i in 0..<count { channel[i] = arr[first + i] }
                for i in 0...segments {
                    let t = time.at(Double(i) / Double(segments)) - Double(first)
                    let k = Int(t)
                    if k >= pad && k + pad < count {
                        let v = ScopeInterpolation.at(channel, t)
                        if v < low { low = v }
                        if v > high { high = v }
                    } else if k >= 0 && k < count {
                        let v = channel[k]
                        if v < low { low = v }
                        if v > high { high = v }
                    }
                }
            }
        }
        if !low.isFinite || !high.isFinite {
            low = -1
            high = 1
        }
        let span = max(2e-7, (high - low) * 1.2)
        return ViewAxis((low + high - span) / 2, span)
    }
}
