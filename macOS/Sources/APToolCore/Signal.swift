import Foundation
import AVFoundation

// MARK: - Audio clips (signal source files)

public final class Clip {
    public let channels: Int
    public let rate: Double
    public let frames: Int
    public let name: String
    private var pages: [[Float]]   // pages[channel][frame]
    private let pageFrames = 16384

    public static func load(url: URL) throws -> Clip {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw NSError(domain: "APTool", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法解码音频文件：\(error.localizedDescription)"])
        }
        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        guard channelCount >= 1 && channelCount <= 64, format.sampleRate > 0 else {
            throw NSError(domain: "APTool", code: 2, userInfo: [NSLocalizedDescriptionKey: "不支持该音频格式"])
        }
        let estimate = Int(file.length)
        guard estimate <= 134_217_728 / max(1, channelCount) else {
            throw NSError(domain: "APTool", code: 3, userInfo: [NSLocalizedDescriptionKey: "文件解码后超过 512 MiB，请选择较短的音频。"])
        }
        let capacity: AVAudioFrameCount = 65536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw NSError(domain: "APTool", code: 4, userInfo: [NSLocalizedDescriptionKey: "无法分配解码缓冲"])
        }
        var pages = [[Float]](repeating: [], count: channelCount)
        for c in 0..<channelCount { pages[c].reserveCapacity(min(estimate, 4_000_000)) }
        var total = 0
        let expected = Int(file.length)
        while true {
            let remaining = expected - total
            let want = remaining > 0 ? Int(min(capacity, AVAudioFrameCount(remaining))) : Int(capacity)
            if expected > 0 && remaining <= 0 { break }
            buffer.frameLength = 0
            do {
                try file.read(into: buffer, frameCount: AVAudioFrameCount(want))
            } catch {
                if total > 0 { break }
                throw NSError(domain: "APTool", code: 7,
                              userInfo: [NSLocalizedDescriptionKey: "读取音频文件失败：\(error.localizedDescription)"])
            }
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let data = buffer.floatChannelData else {
                throw NSError(domain: "APTool", code: 5, userInfo: [NSLocalizedDescriptionKey: "不支持的音频缓冲格式"])
            }
            guard (total + n) * channelCount <= 134_217_728 else {
                throw NSError(domain: "APTool", code: 3, userInfo: [NSLocalizedDescriptionKey: "文件解码后超过 512 MiB，请选择较短的音频。"])
            }
            for c in 0..<channelCount {
                let src = data[c]
                pages[c].reserveCapacity(total + n)
                for i in 0..<n {
                    let v = src[i]
                    pages[c].append(v.isFinite ? v : 0)
                }
            }
            total += n
            if n < want { break }
        }
        if total == 0 {
            throw NSError(domain: "APTool", code: 6, userInfo: [NSLocalizedDescriptionKey: "音频文件为空"])
        }
        return Clip(name: url.lastPathComponent, channels: channelCount, rate: format.sampleRate, frames: total, pages: pages)
    }

    private init(name: String, channels: Int, rate: Double, frames: Int, pages: [[Float]]) {
        self.name = name
        self.channels = channels
        self.rate = rate
        self.frames = frames
        self.pages = pages
    }

    private func at(_ frame: Int, _ channel: Int) -> Double {
        Double(pages[channel][frame])
    }

    /// Linearly interpolated sample; position wraps at the end of the clip.
    public func sample(_ position: Double, _ channel: Int) -> Double {
        let i = Int(position)
        if i >= frames || i < 0 { return 0 }
        let a = at(i, channel)
        if position == Double(i) { return a }
        let next = i + 1 == frames ? 0 : i + 1
        return a + (at(next, channel) - a) * (position - Double(i))
    }
}

// MARK: - Signal generator

public enum Signal: Int, CaseIterable {
    case sine, square, noise, constant, file
}

public struct ChannelTone: Equatable {
    public var hertz: Double
    public var db: Double
    public init(hertz: Double, db: Double) {
        self.hertz = hertz
        self.db = db
    }
    public var gain: Double { pow(10, db / 20) }
}

public struct Tone {
    public var channels: [Int]
    public var hertz: Double
    public var db: Double
    public var enabled: Bool
    public var mode: Signal
    public var code: Int32
    public var file: Clip?
    public var independent: [ChannelTone]?

    public init(channels: [Int], hertz: Double, db: Double, enabled: Bool,
                mode: Signal = .sine, code: Int32 = 0, file: Clip? = nil, independent: [ChannelTone]? = nil) {
        self.channels = channels
        self.hertz = hertz
        self.db = db
        self.enabled = enabled
        self.mode = mode
        self.code = code
        self.file = file
        self.independent = independent
    }

    public func at(_ index: Int) -> ChannelTone {
        if let independent = independent, index < independent.count { return independent[index] }
        return ChannelTone(hertz: hertz, db: db)
    }
}

public struct Generator {
    let rate: Double
    private var phase = 0.0
    private var gain = 0.0
    private var target = 0.0
    private var delta = 0.0
    private var left = 0
    private var seed: UInt32 = 0x326aff97

    public init(rate: Double) {
        self.rate = rate
    }

    public var silent: Bool { gain == 0 && target == 0 }

    private mutating func nextNoise() -> Double {
        seed ^= seed << 13
        seed ^= seed >> 17
        seed ^= seed << 5
        return Double(seed) / 2147483648.0 - 1
    }

    public mutating func reset() {
        phase = 0
        gain = 0
        target = 0
        delta = 0
        left = 0
        seed = 0x326aff97
    }

    public mutating func follow(_ source: Generator) {
        phase = source.phase
        seed = source.seed
    }

    public mutating func fill(_ samples: inout [Double], _ tone: Tone, _ index: Int) {
        let frames = samples.count
        if !tone.enabled && gain == 0 {
            for i in 0..<frames { samples[i] = 0 }
            return
        }
        let channel = tone.at(index)
        let next = tone.enabled ? channel.gain : 0
        if target != next {
            target = next
            left = Int(rate * 0.005)
            delta = left > 0 ? (target - gain) / Double(left) : (target - gain)
        }
        let step = tau * channel.hertz / rate
        for i in 0..<frames {
            if left > 0 {
                left -= 1
                gain = left == 0 ? target : gain + delta
            }
            let value: Double
            switch tone.mode {
            case .noise: value = nextNoise()
            case .square: value = phase < Double.pi ? 1.0 : -1.0
            case .file: value = 1.0
            default: value = sin(phase)
            }
            samples[i] = gain * value
            phase += step
            if phase >= tau { phase -= tau }
        }
    }
}

// MARK: - Latency test hook

public protocol LatencyTestSink: AnyObject {
    func process(inputs: [UnsafePointer<Float>?], inputStrides: [Int],
                 outputs: [UnsafeMutablePointer<Float>?], outputStrides: [Int],
                 frames: Int, stamp: Double)
}

// MARK: - Signal path

/// Owns the per-output generators. Called only from the device IO thread.
public final class SignalPath {
    public let rate: Double
    public let frames: Int
    private var generators: [Generator]
    private var active: [Int]?
    private var block: [Double]
    private var fileSamples: [Double]
    private var sampleTime: Int64 = 0
    private var playing: Clip?
    private var cursor = 0.0
    private var mode: Signal = .sine

    public init(rate: Double, frames: Int, outputChannels: Int) {
        self.rate = rate
        self.frames = frames
        generators = (0..<max(1, outputChannels)).map { _ in Generator(rate: rate) }
        block = [Double](repeating: 0, count: frames)
        fileSamples = [Double](repeating: 0, count: frames)
    }

    private func playChannel(_ clip: Clip, _ track: Int) -> Double {
        let step = clip.rate / rate
        var pos = cursor
        for i in 0..<frames {
            fileSamples[i] = min(max(block[i] * clip.sample(pos, track), -1), 1)
            pos += step
            if pos >= Double(clip.frames) {
                pos = pos.truncatingRemainder(dividingBy: Double(clip.frames))
            }
        }
        return pos
    }

    private func decode(_ pointer: UnsafePointer<Float>?, stride: Int, into dst: inout [Double]) {
        guard let p = pointer else {
            for i in 0..<frames { dst[i] = 0 }
            return
        }
        for i in 0..<frames {
            let v = Double(p[i * stride])
            dst[i] = v.isFinite ? v : 0
        }
    }

    private func encode(_ src: [Double], to pointer: UnsafeMutablePointer<Float>?, stride: Int) {
        guard let p = pointer else { return }
        for i in 0..<frames { p[i * stride] = Float(src[i]) }
    }

    public func process(inputs: [UnsafePointer<Float>?], inputStrides: [Int],
                        outputs: [UnsafeMutablePointer<Float>?], outputStrides: [Int],
                        captures: [Capture]?, tone inputTone: Tone?, recorder: RecorderInput?,
                        test: LatencyTestSink?, stamp: Double) {
        // Clear every output buffer before anything writes to it.
        for i in 0..<outputs.count {
            if let p = outputs[i] { 
                let stride = outputStrides[i]
                if stride == 1 {
                    for j in 0..<frames { p[j] = 0 }
                } else {
                    for j in 0..<frames { p[j * stride] = 0 }
                }
            }
        }
        // Recorder taps the native input, independent of measurement channels.
        if let rec = recorder?.active {
            let selected = rec.channels
            var blocks = [[Double]](repeating: [Double](repeating: 0, count: frames), count: selected.count)
            for (i, ch) in selected.enumerated() where ch < inputs.count {
                decode(inputs[ch], stride: inputStrides[ch], into: &blocks[i])
            }
            rec.push(blocks)
        }
        if let captures = captures, !captures.isEmpty {
            for capture in captures {
                let c = capture.channel
                guard c >= 0 && c < inputs.count else { continue }
                decode(inputs[c], stride: inputStrides[c], into: &block)
                capture.push(block, pos: sampleTime)
            }
        }
        sampleTime += Int64(frames)
        if let test = test {
            test.process(inputs: inputs, inputStrides: inputStrides,
                         outputs: outputs, outputStrides: outputStrides, frames: frames, stamp: stamp)
        }
        let tone = test == nil ? inputTone : nil
        if tone == nil || mode != tone!.mode {
            if let active = active {
                for c in active where c < generators.count { generators[c].reset() }
            }
            active = nil
            playing = nil
            if tone == nil { return }
            mode = tone!.mode
        }
        guard let tone = tone else { return }
        if active != tone.channels {
            if let old = active {
                for c in old where tone.channels.firstIndex(of: c) == nil && c < generators.count {
                    generators[c].reset()
                }
            }
            active = tone.channels
        }
        guard let active = active else { return }
        if mode == .constant {
            if tone.enabled {
                let value = Float(tone.code) / 2147483648.0
                for c in active where c < outputs.count {
                    if let p = outputs[c] {
                        let stride = outputStrides[c]
                        for j in 0..<frames { p[j * stride] = value }
                    }
                }
            }
            return
        }
        if playing !== tone.file {
            cursor = 0
            playing = tone.file
        }
        var nextCursor = cursor
        var i = active.count - 1
        while i >= 0 {
            let c = active[i]
            if c < generators.count {
                if !tone.enabled && generators[c].silent {
                    i -= 1
                    continue
                }
                if i != 0 && tone.independent == nil { generators[c].follow(generators[active[0]]) }
                generators[c].fill(&block, tone, i)
                if mode == .file {
                    if let clip = playing {
                        nextCursor = playChannel(clip, i % clip.channels)
                        if c < outputs.count { encode(fileSamples, to: outputs[c], stride: outputStrides[c]) }
                    }
                } else if c < outputs.count {
                    encode(block, to: outputs[c], stride: outputStrides[c])
                }
            }
            i -= 1
        }
        cursor = tone.enabled ? nextCursor : 0
    }
}
