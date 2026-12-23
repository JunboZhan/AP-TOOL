import Foundation

// MARK: - Latency models

public struct LatencyMatch {
    public var samples: Int?
    public var peak: Double
    public var noise: Double
    public var quality: Double
    public var note: String
    public var curve: [Double]
    public var spanMs: Double
}

public struct LatencyDevice: Equatable {
    public var uid: String
    public var name: String
    public var rate: Int
    public var frames: Int
    public var inputs: [String]
    public var outputs: [String]
    public var rates: [Int]
    public var sizes: [Int]
    public var inputReport: Int?
    public var outputReport: Int?

    public init(uid: String, name: String, rate: Int, frames: Int, inputs: [String], outputs: [String],
                rates: [Int], sizes: [Int], inputReport: Int?, outputReport: Int?) {
        self.uid = uid; self.name = name; self.rate = rate; self.frames = frames
        self.inputs = inputs; self.outputs = outputs; self.rates = rates; self.sizes = sizes
        self.inputReport = inputReport; self.outputReport = outputReport
    }

    public init(info: AudioDeviceInfo) {
        self.init(uid: info.uid, name: info.name, rate: info.currentRate, frames: info.currentBuffer,
                  inputs: info.inputChannels, outputs: info.outputChannels, rates: info.rates,
                  sizes: info.bufferSizes, inputReport: info.inputReport, outputReport: info.outputReport)
    }

    public init(session: AudioSession) {
        self.init(uid: session.uid, name: session.name, rate: Int(session.rate), frames: session.frames,
                  inputs: session.inputs, outputs: session.outputs, rates: session.rates,
                  sizes: session.sizes, inputReport: session.inputReport, outputReport: session.outputReport)
    }
}

public struct LatencyPort: Equatable {
    public var device: LatencyDevice
    public var channel: Int
    public var input: Bool
    public init(device: LatencyDevice, channel: Int, input: Bool) {
        self.device = device; self.channel = channel; self.input = input
    }
    public var label: String {
        let labels = input ? device.inputs : device.outputs
        return channel >= 0 && channel < labels.count ? labels[channel] : "—"
    }
    public var description: String { "\(device.name) / \(label)" }
    public func resolve(_ current: LatencyDevice) throws -> LatencyPort {
        guard device.uid == current.uid, device.rate == current.rate, device.frames == current.frames else {
            throw AudioEngineError.message("\(device.name) 未接受 \(device.rate) Hz、\(device.frames) 帧")
        }
        let labels = input ? current.inputs : current.outputs
        if channel >= 0 && channel < labels.count && labels[channel] == label {
            return LatencyPort(device: current, channel: channel, input: input)
        }
        func nameOf(_ text: String) -> String {
            guard let space = text.firstIndex(of: " ") else { return text }
            return text[text.index(after: space)...].trimmingCharacters(in: .whitespaces)
        }
        let name = nameOf(label)
        let matches = labels.indices.filter { nameOf(labels[$0]) == name }
        if !name.isEmpty && matches.count == 1 {
            return LatencyPort(device: current, channel: matches[0], input: input)
        }
        throw AudioEngineError.message("无法确认原通道 \(description)")
    }
}

public struct LatencyRoute: Equatable {
    public var group: Int
    public var out: LatencyPort
    public var input: LatencyPort
    public init(group: Int, out: LatencyPort, input: LatencyPort) {
        self.group = group; self.out = out; self.input = input
    }
    public var sameDevice: Bool { input.device.uid == out.device.uid }
    public var commonRates: [Int] {
        out.device.rates.filter { input.device.rates.contains($0) && $0 >= 8000 && $0 <= 384000 }
    }
    public func at(_ hz: Int) -> LatencyRoute {
        var o = out, i = input
        o.device.rate = hz
        i.device.rate = hz
        return LatencyRoute(group: group, out: o, input: i)
    }

    public static func plan(_ routes: [LatencyRoute], auto: Bool) throws -> [[LatencyRoute]] {
        if !auto { return [routes] }
        for route in routes where route.commonRates.isEmpty {
            throw AudioEngineError.message("第 \(route.group) 组没有共同采样率")
        }
        var groups: [Int: [LatencyRoute]] = [:]
        for route in routes {
            for hz in route.commonRates { groups[hz, default: []].append(route.at(hz)) }
        }
        return groups.keys.sorted().map { groups[$0]! }
    }
}

// MARK: - DSP

public enum LatencyDsp {
    public static func db(_ value: Double) -> Double { 20 * log10(max(value, 1e-7)) }

    public static func probe(rate: Int, commonRate: Int, code: Int?, level: Double = 0) -> [Double] {
        let duration = code != nil ? 0.112 : 0.04
        let gain = pow(10, level / 20)
        let slope = (min(10000, 0.4 * Double(commonRate)) - 350) / duration
        let chips = min(18000, 0.65 * Double(commonRate))
        var symbols: [Double] = []
        if code != nil {
            let count = Int(chips * duration) + 3
            symbols = [Double](repeating: 0, count: count)
            var state = UInt64(bitPattern: Int64((code ?? 0) + 1)) &* 0x9E3779B97F4A7C15
            for j in 0..<count {
                state ^= state >> 12
                state ^= state << 25
                state ^= state >> 27
                symbols[j] = ((state &* 2685821657736338717) >> 63) == 0 ? -1 : 1
            }
        }
        let count = Int((Double(rate) * duration).rounded())
        var result = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(rate)
            let edge = min(1, min(t, duration - t) / 0.003)
            if code != nil {
                let x = t * chips
                let k = Int(x)
                let f = 0.5 - 0.5 * cos(Double.pi * (x - Double(k)))
                let s0 = symbols[min(k, symbols.count - 1)]
                let s1 = symbols[min(k + 1, symbols.count - 1)]
                result[i] = gain * edge * (s0 + (s1 - s0) * f)
            } else {
                result[i] = gain * (0.5 - 0.5 * cos(Double.pi * edge)) * sin(tau * t * (350 + slope * t / 2))
            }
        }
        return result
    }

    public static func analyze(audio: [Double], start: Int, rate: Int, reference: [Double]) throws -> LatencyMatch {
        let before = rate / 8
        let n = rate + reference.count
        guard start >= before, start + n <= audio.count else {
            throw AudioEngineError.message("设备时钟未对齐，请重试")
        }
        var noise = 0.0
        for i in (start - before)..<start { noise += audio[i] * audio[i] }
        let noiseDb = db(sqrt(noise / Double(before)))
        var mean = 0.0, raw = 0.0
        for i in start..<(start + n) {
            let x = audio[i]
            mean += x
            raw = max(raw, abs(x))
        }
        mean /= Double(n)
        if !(mean + noiseDb).isFinite { throw AudioEngineError.message("输入信号无效") }
        if raw < 1e-7 {
            return LatencyMatch(samples: nil, peak: db(raw), noise: noiseDb, quality: 0,
                                note: "输入过低，请检查回环接线和增益", curve: [], spanMs: 1000)
        }
        let size = FFT.nextPowerOfTwo(n)
        var aRe = [Double](repeating: 0, count: size), aIm = [Double](repeating: 0, count: size)
        var bRe = [Double](repeating: 0, count: size), bIm = [Double](repeating: 0, count: size)
        for i in 0..<n { aRe[i] = audio[start + i] - mean }
        var energy = 0.0
        for i in 0..<reference.count {
            bRe[i] = reference[i]
            energy += reference[i] * reference[i]
        }
        FFT.transform(re: &aRe, im: &aIm)
        FFT.transform(re: &bRe, im: &bIm)
        for i in 0..<size {
            let ar = aRe[i], ai = aIm[i], br = bRe[i], bi = bIm[i]
            aRe[i] = ar * br + ai * bi
            aIm[i] = ar * bi - ai * br
        }
        FFT.transform(re: &aRe, im: &aIm)
        var magnitude = 0.0, power = 0.0
        var best = 0
        for i in 0...rate {
            let value = abs(aRe[i]) / Double(size)
            if value > magnitude { magnitude = value; best = i }
            power += value * value
        }
        var peak = 0.0, signal = 0.0
        for i in best..<(best + reference.count) {
            let v = audio[start + i] - mean
            peak = max(peak, abs(v))
            signal += v * v
        }
        let quality = min(1, magnitude / sqrt(max(1e-24, energy * signal)))
        let minimum = reference.count > Int(Double(rate) * 0.05) ? 0.22 : 0.16
        var note = ""
        var valid = false
        if db(raw) < -85 {
            note = "输入过低，请检查回环接线、通道和增益"
        } else if quality < minimum || magnitude < 7 * sqrt(power / Double(rate + 1)) || db(magnitude / max(energy, 1e-300)) < -90 {
            note = "未检测到可靠回传，请检查路由或降低底噪"
        } else {
            valid = true
            if raw >= 0.999 { note = "疑似削波，请降低增益复测" }
            else if db(peak) < -60 { note = "回传较弱" }
            else if db(peak) - noiseDb < 12 { note = "底噪偏高" }
            for i in 0...rate where abs(i - best) > rate / 1000 && abs(aRe[i]) > 0.82 * magnitude * Double(size) {
                note = "存在多个相近峰值，请检查监听路由"
                break
            }
            if aRe[best] < 0 { note = note.isEmpty ? "反相回传" : note + " · 反相" }
        }
        let end = valid ? min(rate, max(rate / 40, best * 3 / 2)) : rate
        let curveCount = min(720, end + 1)
        var curve = [Double](repeating: 0, count: curveCount)
        for i in 0...end {
            let index = i * curveCount / (end + 1)
            curve[index] = max(curve[index], abs(aRe[i]) / Double(size) / max(magnitude, 1e-12))
        }
        return LatencyMatch(samples: valid ? best : nil, peak: db(valid ? peak : raw), noise: noiseDb,
                            quality: quality, note: note, curve: curve,
                            spanMs: Double(end) * 1000.0 / Double(rate))
    }
}

// MARK: - Streams and rounds

/// Single writer per device; no allocation or I/O inside the audio callback beyond the probe arrays.
public final class LatencyStream: LatencyTestSink {
    public let device: LatencyDevice
    public let rate: Int
    public let length: Int
    public let start: Int
    public var received: [Int: [Double]] = [:]
    public var sent: [Int: [Double]] = [:]
    private var position = 0
    private var previous = 0.0
    private var earliest = Double.infinity
    private let stateLock = NSLock()
    private var _armed = false
    private var _ready = false
    private var _done = false
    private var _broken = false
    private var _peak: Float = 0

    public var armed: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _armed }
        set { stateLock.lock(); _armed = newValue; stateLock.unlock() }
    }
    public var ready: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _ready }
        set { stateLock.lock(); _ready = newValue; stateLock.unlock() }
    }
    public var done: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _done }
        set { stateLock.lock(); _done = newValue; stateLock.unlock() }
    }
    public var broken: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _broken }
        set { stateLock.lock(); _broken = newValue; stateLock.unlock() }
    }
    public var peak: Float {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _peak }
        set { stateLock.lock(); _peak = newValue; stateLock.unlock() }
    }
    public var origin: Double { earliest }

    public init(device: LatencyDevice, routes: [LatencyRoute], level: Int, guardTime: Double) {
        self.device = device
        rate = device.rate
        start = Int((Double(rate) * (0.25 + guardTime)).rounded())
        length = start + Int(ceil(Double(rate) * (1.13 + guardTime)))
        for channel in Set(routes.filter { $0.input.device.uid == device.uid }.map { $0.input.channel }) {
            received[channel] = [Double](repeating: 0, count: length)
        }
        var seen = Set<Int>()
        for route in routes where route.out.device.uid == device.uid {
            if seen.contains(route.out.channel) { continue }
            seen.insert(route.out.channel)
            sent[route.out.channel] = LatencyRound.probe(routes: routes, route: route, rate: rate, level: level)
        }
    }

    public func process(inputs: [UnsafePointer<Float>?], inputStrides: [Int],
                        outputs: [UnsafeMutablePointer<Float>?], outputStrides: [Int],
                        frames: Int, stamp: Double) {
        if done || broken { return }
        if !ready {
            armed = true
            return
        }
        let seconds = stamp
        if position > 0 && seconds - previous > max(0.075, 4.0 * Double(frames) / Double(rate)) {
            broken = true
            return
        }
        previous = seconds
        if position == 0 || position >= Int(Double(rate) * 0.08) {
            earliest = min(earliest, seconds - Double(position) / Double(rate))
        }
        let count = min(length - position, frames)
        var blockPeak: Float = 0
        for channel in Array(received.keys) {
            guard channel < inputs.count, let p = inputs[channel] else { continue }
            let stride = inputStrides[channel]
            for i in 0..<count {
                let v = p[i * stride]
                received[channel]![position + i] = Double(v)
                let a = abs(v)
                if a > blockPeak { blockPeak = a }
            }
        }
        if blockPeak > peak { peak = blockPeak }
        for (channel, signal) in sent {
            guard channel < outputs.count, let p = outputs[channel] else { continue }
            let stride = outputStrides[channel]
            let offset = position - start
            let from = max(0, -offset)
            let to = min(frames, signal.count - offset)
            if from >= to { continue }
            for i in from..<to {
                p[i * stride] = Float(signal[offset + i])
            }
        }
        position += count
        if position == length { done = true }
    }
}

public final class LatencyRound {
    public let streams: [String: LatencyStream]
    private let routes: [LatencyRoute]

    public static func probe(routes: [LatencyRoute], route: LatencyRoute, rate: Int, level: Int) -> [Double] {
        let same = routes.filter { $0.out.device.uid == route.out.device.uid && $0.out.channel == route.out.channel }
        let common = min(route.out.device.rate, same.map { $0.input.device.rate }.min() ?? route.out.device.rate)
        let code: Int? = same.count == routes.count ? nil : same[0].group - 1
        return LatencyDsp.probe(rate: rate, commonRate: common, code: code, level: Double(level))
    }

    public init(routes: [LatencyRoute], level: Int) {
        self.routes = routes
        var seen: [String: LatencyDevice] = [:]
        for route in routes {
            seen[route.out.device.uid] = route.out.device
            seen[route.input.device.uid] = route.input.device
        }
        let devices = Array(seen.values)
        let guardTime = devices.count == 1 ? 0 : (devices.map { Double($0.frames) / Double($0.rate) }.max() ?? 0) + 0.04
        var streams: [String: LatencyStream] = [:]
        for device in devices {
            streams[device.uid] = LatencyStream(device: device, routes: routes, level: level, guardTime: guardTime)
        }
        self.streams = streams
    }

    public func analyze(_ route: LatencyRoute) throws -> LatencyMatch {
        guard let output = streams[route.out.device.uid], let input = streams[route.input.device.uid] else {
            throw AudioEngineError.message("设备流不存在")
        }
        let rate = route.input.device.rate
        guard output.done && input.done else { throw AudioEngineError.message("收发未完成") }
        let start: Int
        if route.sameDevice {
            start = output.start
        } else {
            start = Int((Double(rate) * (output.origin - input.origin + Double(output.start) / Double(route.out.device.rate))).rounded())
        }
        let reference = LatencyRound.probe(routes: routes, route: route, rate: rate, level: 0)
        guard let audio = input.received[route.input.channel] else { throw AudioEngineError.message("未收到回传数据") }
        return try LatencyDsp.analyze(audio: audio, start: start, rate: rate, reference: reference)
    }
}

// MARK: - Result rows and persistent log

public struct LatencyRow: Codable, Identifiable, Equatable {
    public var time: Date
    public var batch: String
    public var group: Int
    public var round: Int
    public var auto: Bool
    public var cross: Bool
    public var output: String
    public var input: String
    public var outHz: Int
    public var inHz: Int
    public var outSize: Int
    public var inSize: Int
    public var level: Int
    public var samples: Int?
    public var outReport: Int?
    public var inReport: Int?
    public var peak: Double?
    public var noise: Double?
    public var quality: Double?
    public var note: String

    public var id: String {
        "\(batch)-\(group)-\(round)-\(outHz)-\(inHz)-\(outSize)-\(inSize)-\(output)-\(input)-\(samples.map(String.init) ?? "none")"
    }

    public init(time: Date = Date(), batch: String, group: Int, round: Int, auto: Bool, cross: Bool,
                output: String, input: String, outHz: Int, inHz: Int, outSize: Int, inSize: Int,
                level: Int, samples: Int?, outReport: Int?, inReport: Int?,
                peak: Double?, noise: Double?, quality: Double?, note: String) {
        self.time = time; self.batch = batch; self.group = group; self.round = round
        self.auto = auto; self.cross = cross; self.output = output; self.input = input
        self.outHz = outHz; self.inHz = inHz; self.outSize = outSize; self.inSize = inSize
        self.level = level; self.samples = samples; self.outReport = outReport; self.inReport = inReport
        self.peak = peak; self.noise = noise; self.quality = quality; self.note = note
    }

    public static func from(route: LatencyRoute, batch: String, round: Int, auto: Bool, level: Int,
                            match: LatencyMatch?, error: String = "") -> LatencyRow {
        let o = route.out.device, i = route.input.device
        return LatencyRow(time: Date(), batch: batch, group: route.group, round: round, auto: auto,
                   cross: !route.sameDevice, output: route.out.description, input: route.input.description,
                   outHz: o.rate, inHz: i.rate, outSize: o.frames, inSize: i.frames, level: level,
                   samples: match?.samples, outReport: match == nil ? nil : o.outputReport,
                   inReport: match == nil ? nil : i.inputReport, peak: match?.peak, noise: match?.noise,
                   quality: match?.quality, note: match?.note ?? error)
    }

    public var ms: Double? { samples.map { Double($0) * 1000.0 / Double(inHz) } }
    public var outMs: Double? { outReport.map { Double($0) * 1000.0 / Double(outHz) } }
    public var inMs: Double? { inReport.map { Double($0) * 1000.0 / Double(inHz) } }
    public var total: Double? {
        guard let o = outMs, let i = inMs else { return nil }
        return o + i
    }
    public var report: Int? {
        guard let t = total else { return nil }
        return Int((t * Double(inHz) / 1000.0).rounded(.toNearestOrAwayFromZero))
    }
    public var delta: Int? {
        guard let s = samples, let r = report else { return nil }
        return s - r
    }
    public var difference: Double? {
        guard let m = ms, let t = total else { return nil }
        return m - t
    }
    public var mode: String { (auto ? "自动 · " : "") + (peak == nil ? "未测" : cross ? "跨设备估算" : "同设备实测") }
    public var status: String { note.isEmpty ? "正常" : note }
    public var rateText: String { outHz == inHz ? Format.plain(Double(inHz) / 1000.0) : "\(Format.plain(Double(outHz) / 1000.0)) → \(Format.plain(Double(inHz) / 1000.0))" }
    public var bufferText: String { outSize == inSize ? "\(inSize)" : "\(outSize) → \(inSize)" }
    public var resultText: String { LatencyRow.value(ms) }
    public var sumText: String { LatencyRow.value(total) }
    public var diffText: String { LatencyRow.value(difference) }
    public var pairText: String { output + "   →   " + input }

    public static func value(_ v: Double?) -> String {
        guard let v = v else { return "—" }
        let x = abs(v) < 0.0005 ? 0 : v
        return String(format: "%.3f", x)
    }
}

public struct LatencyChoice: Codable, Equatable {
    public var output: String = ""
    public var outIndex: Int = 0
    public var input: String = ""
    public var inIndex: Int = 0
    public var outLabel: String = ""
    public var inLabel: String = ""

    public init(output: String = "", outIndex: Int = 0, input: String = "", inIndex: Int = 0,
                outLabel: String = "", inLabel: String = "") {
        self.output = output; self.outIndex = outIndex; self.input = input; self.inIndex = inIndex
        self.outLabel = outLabel; self.inLabel = inLabel
    }
}

public final class LatencyLog: Codable {
    public var wait: Int = 20
    public var count: Int = 1
    public var choices: [LatencyChoice] = []
    public var rows: [LatencyRow] = []

    public init() {}

    public static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("APTool", isDirectory: true).appendingPathComponent("latency.json")
    }

    public func add(_ newRows: [LatencyRow]) {
        rows.insert(contentsOf: newRows, at: 0)
        if rows.count > 500 { rows.removeSubrange(500..<rows.count) }
    }

    public static func load(url: URL = LatencyLog.fileURL) -> LatencyLog {
        guard FileManager.default.fileExists(atPath: url.path) else { return LatencyLog() }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let log = try decoder.decode(LatencyLog.self, from: data)
            if log.count < 1 || log.count > 10 { return LatencyLog() }
            return log
        } catch {
            return LatencyLog()
        }
    }

    public func save(url: URL = LatencyLog.fileURL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        let temp = url.appendingPathExtension("tmp")
        try data.write(to: temp, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    }

    public func clearHistory(url: URL = LatencyLog.fileURL) throws {
        let previous = rows
        rows = []
        do { try save(url: url) } catch { rows = previous; throw error }
    }

    public func csv() -> String {
        func q(_ s: String) -> String {
            var str = s
            if let first = str.first, "=+-@\t\r\n".contains(first) { str = "'" + str }
            return "\"" + str.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        func n(_ v: Double?) -> String {
            guard let v = v else { return "" }
            return LatencyRow.value(v)
        }
        var s = "时间,批次,组号,轮次,模式,输出,输入,输出Hz,输入Hz,输出缓冲帧,输入缓冲帧,测试dBFS,往返ms,输入采样点,输出估算ms,输入估算ms,报告总计ms,偏差ms,峰值dBFS,底噪dBFS,相关系数,备注,报告值采样点,差值采样点,输出报告值采样点,输入报告值采样点\r\n"
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for r in rows {
            let fields: [String] = [
                iso.string(from: r.time), r.batch, String(r.group), String(r.round), q(r.mode), q(r.output), q(r.input),
                String(r.outHz), String(r.inHz), String(r.outSize), String(r.inSize), String(r.level),
                n(r.ms), r.samples.map(String.init) ?? "", n(r.outMs), n(r.inMs), n(r.total), n(r.difference),
                n(r.peak), n(r.noise), n(r.quality), q(r.note), r.report.map(String.init) ?? "",
                r.delta.map(String.init) ?? "", r.outReport.map(String.init) ?? "", r.inReport.map(String.init) ?? ""
            ]
            s += fields.joined(separator: ",") + "\r\n"
        }
        return s
    }
}
