import Foundation

// MARK: - Capture ring for live measurement / monitors

public final class Capture {
    public let channel: Int
    public let rate: Double
    public let format: SampleFormat
    public let analyzer: Analyzer
    private var ring: [Double]
    private let lock = NSLock()
    private var written: Int64 = 0
    private var start: Int64 = 0
    private var last: Int64 = 0
    private var window: [Double]

    public var end: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return written
    }

    public init(channel: Int, rate: Double, format: SampleFormat = .float64) {
        self.channel = channel
        self.rate = rate
        self.format = format
        analyzer = Analyzer(sampleRate: rate, format: format)
        let capacity = rate > 218450 ? 524288 : 262144
        ring = [Double](repeating: 0, count: capacity)
        window = [Double](repeating: 0, count: analyzer.size)
    }

    /// Single producer (audio thread). `pos` is the stream's absolute sample position.
    public func push(_ samples: [Double], pos: Int64) {
        lock.lock()
        if written == 0 { start = pos }
        let mask = ring.count - 1
        var p = pos
        for sample in samples {
            ring[Int(p & Int64(mask))] = sample
            p += 1
        }
        written = p
        lock.unlock()
    }

    /// Copies the last `dst.count` samples ending at `end` (exclusive).
    public func copy(end: Int64, into dst: inout [Double]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let current = written
        let count = dst.count
        if end > current || end - Int64(count) < start { return false }
        let mask = ring.count - 1
        let index = Int((end - Int64(count)) & Int64(mask))
        let first = min(ring.count - index, count)
        if first < count {
            dst.withUnsafeMutableBufferPointer { out in
                ring.withUnsafeBufferPointer { src in
                    for i in 0..<first { out[i] = src[index + i] }
                    for i in first..<count { out[i] = src[i - first] }
                }
            }
        } else {
            dst.withUnsafeMutableBufferPointer { out in
                ring.withUnsafeBufferPointer { src in
                    for i in 0..<count { out[i] = src[index + i] }
                }
            }
        }
        return current - end <= Int64(ring.count - count - 16384)
    }

    public func read(levelOnly: Bool = false) -> Reading? {
        lock.lock()
        let end = written
        let n = analyzer.size
        if end < Int64(n) || end == last {
            lock.unlock()
            return nil
        }
        lock.unlock()
        if !copy(end: end, into: &window) { return nil }
        last = end
        return analyzer.measure(window, levelOnly: levelOnly)
    }

    public func copyRecent(seconds: Double) -> [Double]? {
        let count = Int(rate * seconds)
        var out = [Double](repeating: 0, count: count)
        lock.lock()
        let end = written
        lock.unlock()
        if end < Int64(count) { return nil }
        return copy(end: end, into: &out) ? out : nil
    }
}

// MARK: - Recorder hook on a device session

public final class RecorderInput {
    public let name: String
    public let rate: Int
    public let frames: Int
    public let names: [String]
    public let formats: [SampleFormat]
    private let lock = NSLock()
    private var _active: Recording?

    public init(name: String, rate: Int, frames: Int, names: [String], formats: [SampleFormat]) {
        self.name = name
        self.rate = rate
        self.frames = frames
        self.names = names
        self.formats = formats
    }

    public var active: Recording? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _active
        }
        set {
            lock.lock()
            _active = newValue
            lock.unlock()
        }
    }
}

// MARK: - Recording storage

public enum RecordingFormat: Int, CaseIterable {
    case wav = 0
    case decimalCsv = 1
    case hexCsv = 2
}

public enum RecordingError: Error, LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

public struct RecordingPeak {
    public var low: Float
    public var high: Float
    public init(low: Float = 0, high: Float = 0) {
        self.low = low
        self.high = high
    }
    public mutating func add(_ value: Float) {
        if value < low { low = value }
        if value > high { high = value }
    }
}

public final class Recording {
    public static let group = 64

    public let rate: Int
    public let channels: [Int]          // physical channel numbers, 0-based, ascending
    public let formats: [SampleFormat]
    public let device: String
    public let imported: Bool
    public var originalFormat: RecordingFormat = .wav
    public var warning: String?
    public let started: Date = Date()

    private let lock = NSLock()
    private var data: [[Double]]
    private var terminated = false
    private var indexBuilt = false
    private var lows: [[Float]] = []
    private var highs: [[Float]] = []
    private var maxima: [Double] = []

    public init(device: String, rate: Int, channels: [Int], formats: [SampleFormat], imported: Bool) {
        self.device = device
        self.rate = rate
        self.channels = channels
        self.formats = formats
        self.imported = imported
        data = [[Double]](repeating: [], count: channels.count)
        maxima = [Double](repeating: 0, count: channels.count)
    }

    public var count: Int { channels.count }
    public var frames: Int {
        lock.lock()
        defer { lock.unlock() }
        return data.first?.count ?? 0
    }
    public var seconds: Double { Double(frames) / Double(max(1, rate)) }
    public var sampleFormatLabel: String {
        var seen: [String] = []
        for f in formats where !seen.contains(f.rawValue) { seen.append(f.rawValue) }
        return seen.joined(separator: " / ")
    }
    public var bytes: Int { frames * count * 4 }
    public var maxFrames: Int { Int((UInt64(UInt32.max) - 65536) / UInt64(max(1, count * 4))) }

    /// Audio-thread producer; one complete multi-channel block at a time.
    public func push(_ blocks: [[Double]]) {
        guard blocks.count == count else { return }
        let n = blocks.first?.count ?? 0
        if n == 0 { return }
        lock.lock()
        defer { lock.unlock() }
        if terminated { return }
        let current = data[0].count
        if current + n > maxFrames {
            warning = "已达到单个 WAV 文件的大小上限。"
            terminated = true
            return
        }
        for c in 0..<count {
            data[c].append(contentsOf: blocks[c])
            var peak = maxima[c]
            for v in blocks[c] where abs(v) > peak { peak = abs(v) }
            maxima[c] = peak
        }
        indexBuilt = false
    }

    public func terminate() {
        lock.lock()
        terminated = true
        lock.unlock()
    }

    public var isTerminated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }

    public var overflowed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return warning != nil
    }

    public func pushWarning(_ text: String) {
        lock.lock()
        warning = text
        terminated = true
        lock.unlock()
    }

    public func snapshot() -> [[Double]] {
        lock.lock()
        defer { lock.unlock() }
        return data
    }

    public var peakMax: Double {
        lock.lock()
        defer { lock.unlock() }
        return maxima.max() ?? 0
    }

    public var maximums: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return maxima
    }

    public func copyRange(channel: Int, start: Int, count: Int) -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        guard channel >= 0, channel < data.count else { return [] }
        let n = data[channel].count
        let s = max(0, min(start, n))
        let e = max(s, min(start + count, n))
        if s >= e { return [] }
        return Array(data[channel][s..<e])
    }

    public func value(channel: Int, frame: Int) -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard channel >= 0, channel < data.count, frame >= 0, frame < data[channel].count else { return 0 }
        return data[channel][frame]
    }

    /// Builds per-channel sample peaks and a 64-frame-group envelope for drawing.
    public func finalize() {
        let snap = snapshot()
        let n = snap.first?.count ?? 0
        var newMax = [Double](repeating: 0, count: count)
        let groups = (n + Recording.group - 1) / Recording.group
        var newLow = [[Float]](repeating: [Float](repeating: 0, count: groups), count: count)
        var newHigh = [[Float]](repeating: [Float](repeating: 0, count: groups), count: count)
        for c in 0..<count {
            let samples = snap[c]
            var peak = 0.0
            for v in samples { if abs(v) > peak { peak = abs(v) } }
            newMax[c] = peak
            if groups > 0 {
                for g in 0..<groups {
                    let s = g * Recording.group
                    let e = min(n, s + Recording.group)
                    var lo = Float.greatestFiniteMagnitude
                    var hi = -Float.greatestFiniteMagnitude
                    for i in s..<e {
                        let v = Float(samples[i])
                        if v < lo { lo = v }
                        if v > hi { hi = v }
                    }
                    newLow[c][g] = lo
                    newHigh[c][g] = hi
                }
            }
        }
        lock.lock()
        maxima = newMax
        lows = newLow
        highs = newHigh
        indexBuilt = true
        lock.unlock()
    }

    private func ensureIndex() -> Bool {
        lock.lock()
        let built = indexBuilt
        lock.unlock()
        if !built { finalize() }
        return true
    }

    public func groupPeak(channel: Int, group index: Int) -> RecordingPeak {
        _ = ensureIndex()
        return RecordingPeak(low: lows[channel][index], high: highs[channel][index])
    }

    public func envelope(channel: Int, groupStart: Int, groupEnd: Int) -> RecordingPeak {
        _ = ensureIndex()
        guard channel >= 0, channel < count else { return RecordingPeak() }
        let hiArray = highs[channel]
        let loArray = lows[channel]
        let lo = max(0, groupStart)
        let hi = min(hiArray.count - 1, groupEnd)
        if lo > hi { return RecordingPeak() }
        var peak = RecordingPeak(low: loArray[lo], high: hiArray[lo])
        if hi > lo {
            for g in (lo + 1)...hi {
                if loArray[g] < peak.low { peak.low = loArray[g] }
                if hiArray[g] > peak.high { peak.high = hiArray[g] }
            }
        }
        return peak
    }

    public func groupCount() -> Int {
        (frames + Recording.group - 1) / Recording.group
    }
}

// MARK: - Export

extension Recording {
    public func save(to url: URL, format: RecordingFormat,
                     progress: ((Int) -> Void)? = nil, cancelled: (() -> Bool)? = nil) throws {
        let snap = snapshot()
        guard let frames = snap.first?.count, frames > 0 else {
            throw RecordingError.message("尚无可保存的录音。")
        }
        let dir = url.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".aptool-" + UUID().uuidString)
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        do {
            let handle = try FileHandle(forWritingTo: temp)
            defer { try? handle.close() }
            switch format {
            case .wav:
                try writeWav(handle: handle, snap: snap, frames: frames, progress: progress, cancelled: cancelled)
            case .decimalCsv, .hexCsv:
                try writeCsv(handle: handle, snap: snap, frames: frames, hex: format == .hexCsv,
                             progress: progress, cancelled: cancelled)
            }
            if cancelled?() == true { throw CancellationError() }
            try? handle.close()
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    private func writeWav(handle: FileHandle, snap: [[Double]], frames: Int,
                          progress: ((Int) -> Void)?, cancelled: (() -> Bool)?) throws {
        let n = count
        var header = Data()
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { header.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { header.append(contentsOf: $0) } }
        let dataBytes = UInt32(frames) * UInt32(n) * 4
        let hasMap = channels != Array(0..<n)
        var riffSize = 36 + dataBytes
        let mapBytes = hasMap ? UInt32(8 + n * 4) : 0
        riffSize += mapBytes
        header.append(contentsOf: Array("RIFF".utf8))
        u32(riffSize)
        header.append(contentsOf: Array("WAVE".utf8))
        header.append(contentsOf: Array("fmt ".utf8))
        u32(16)
        u16(3) // IEEE float
        u16(UInt16(n))
        u32(UInt32(rate))
        u32(UInt32(rate) * UInt32(n) * 4)
        u16(UInt16(n * 4))
        u16(32)
        header.append(contentsOf: Array("data".utf8))
        u32(dataBytes)
        try handle.write(contentsOf: header)

        let chunkFrames = 8192
        var buffer = [Float](repeating: 0, count: chunkFrames * n)
        var first = 0
        var lastPercent = -1
        while first < frames {
            if cancelled?() == true { throw CancellationError() }
            let f = min(chunkFrames, frames - first)
            for i in 0..<f {
                let frame = first + i
                for c in 0..<n {
                    buffer[i * n + c] = Float(snap[c][frame])
                }
            }
            let bytes = buffer.withUnsafeBytes { Data($0[0..<(f * n * 4)]) }
            try handle.write(contentsOf: bytes)
            first += f
            let pct = first * 100 / frames
            if pct != lastPercent { progress?(pct); lastPercent = pct }
        }
        if hasMap {
            var map = Data()
            map.append(contentsOf: Array("apCH".utf8))
            var size = UInt32(n * 4).littleEndian
            withUnsafeBytes(of: &size) { map.append(contentsOf: $0) }
            for c in channels {
                var id = Int32(c + 1).littleEndian
                withUnsafeBytes(of: &id) { map.append(contentsOf: $0) }
            }
            try handle.write(contentsOf: map)
        }
        try handle.synchronize()
    }

    private func decimalText(_ value: Double, format: SampleFormat) -> String {
        switch format {
        case .int16:
            let v = Int16(clamping: Int((value * 32768.0).rounded()))
            return String(Int(v))
        case .int24:
            let v = Int32(clamping: Int((value * 8388608.0).rounded()))
            return String(Int(v))
        case .int32:
            let v = Int32(clamping: Int((value * 2147483648.0).rounded()))
            return String(Int(v))
        case .float32:
            return String(Float(value))
        case .float64:
            return String(value)
        }
    }

    private func hexText(_ value: Double, format: SampleFormat) -> String {
        func padded(_ bits: UInt64, _ width: Int) -> String {
            let hex = String(bits, radix: 16, uppercase: true)
            return "0x" + String(repeating: "0", count: max(0, width * 2 - hex.count)) + hex
        }
        switch format {
        case .int16:
            let v = Int32(clamping: Int((value * 32768.0).rounded()))
            return padded(UInt64(UInt16(truncatingIfNeeded: v)), 2)
        case .int24:
            let v = Int32(clamping: Int((value * 8388608.0).rounded()))
            return padded(UInt64(UInt32(bitPattern: v) & 0xFFFFFF), 3)
        case .int32:
            let v = Int32(clamping: Int((value * 2147483648.0).rounded()))
            return padded(UInt64(UInt32(bitPattern: v)), 4)
        case .float32:
            return padded(UInt64(Float(value).bitPattern), 4)
        case .float64:
            return padded(Double(value).bitPattern, 8)
        }
    }

    private func writeCsv(handle: FileHandle, snap: [[Double]], frames: Int, hex: Bool,
                          progress: ((Int) -> Void)?, cancelled: (() -> Bool)?) throws {
        let n = count
        var header = "Sample,Time_s"
        for c in 0..<n { header += ",CH\(channels[c] + 1)_\(formats[c].rawValue)" }
        header += "\r\n"
        var headData = Data([0xEF, 0xBB, 0xBF])
        headData.append(header.data(using: .utf8)!)
        try handle.write(contentsOf: headData)

        let chunk = 4096
        var lastPercent = -1
        var first = 0
        while first < frames {
            if cancelled?() == true { throw CancellationError() }
            let f = min(chunk, frames - first)
            var lines = ""
            lines.reserveCapacity(f * (24 + n * 14))
            for i in 0..<f {
                let frame = first + i
                lines += "\(frame),"
                lines += String(format: "%.12f", Double(frame) / Double(rate))
                for c in 0..<n {
                    lines += ","
                    let v = snap[c][frame]
                    lines += hex ? hexText(v, format: formats[c]) : decimalText(v, format: formats[c])
                }
                lines += "\r\n"
            }
            try handle.write(contentsOf: Data(lines.utf8))
            first += f
            let pct = first * 100 / frames
            if pct != lastPercent { progress?(pct); lastPercent = pct }
        }
        try handle.synchronize()
    }
}

// MARK: - Import

private struct WavInfo {
    var formatTag: Int
    var channels: Int
    var rate: Int
    var bits: Int
    var blockAlign: Int
    var dataOffset: Int
    var dataSize: Int
    var channelMap: [Int]?
}

extension Recording {
    public static func importFile(url: URL, progress: ((Int) -> Void)? = nil,
                                  cancelled: (() -> Bool)? = nil) throws -> Recording {
        if cancelled?() == true { throw CancellationError() }
        switch url.pathExtension.lowercased() {
        case "wav": return try importWav(url: url, progress: progress, cancelled: cancelled)
        case "csv": return try importCsv(url: url, progress: progress, cancelled: cancelled)
        default:
            throw RecordingError.message("请选择 WAV 或 AP Tool 导出的 CSV 文件。")
        }
    }

    private static func validChannelIDs(_ ids: [Int]) throws -> [Int] {
        guard ids.count >= 1 && ids.count <= 16 else {
            throw RecordingError.message("请使用 1 至 16 个通道的 WAV 文件。")
        }
        for (i, id) in ids.enumerated() {
            if id < 0 || (i > 0 && id <= ids[i - 1]) {
                throw RecordingError.message("WAV 通道编号无效。")
            }
        }
        return ids
    }

    private static func importWav(url: URL, progress: ((Int) -> Void)?,
                                  cancelled: (() -> Bool)?) throws -> Recording {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) }
        catch { throw RecordingError.message("无法读取文件：\(error.localizedDescription)") }
        let size = data.count
        guard size >= 12 else { throw RecordingError.message("WAV 文件无效。") }
        let info: WavInfo = try data.withUnsafeBytes { raw in
            func u16(_ o: Int) -> Int { Int(raw.loadUnaligned(fromByteOffset: o, as: UInt16.self)) }
            func u32(_ o: Int) -> Int { Int(raw.loadUnaligned(fromByteOffset: o, as: UInt32.self)) }
            func tag(_ o: Int) -> String {
                String(bytes: raw[o..<(o + 4)], encoding: .ascii) ?? ""
            }
            guard tag(0) == "RIFF", tag(8) == "WAVE" else {
                throw RecordingError.message("WAV 文件无效。")
            }
            var formatTag = -1, channels = 0, rate = 0, bits = 0, blockAlign = 0
            var dataOffset = -1, dataSize = 0
            var map: [Int]? = nil
            var offset = 12
            while offset + 8 <= size {
                let id = tag(offset)
                let chunkSize = u32(offset + 4)
                let body = offset + 8
                if id == "fmt " && chunkSize >= 16 && body + chunkSize <= size {
                    formatTag = u16(body)
                    channels = u16(body + 2)
                    rate = u32(body + 4)
                    blockAlign = u16(body + 12)
                    bits = u16(body + 14)
                    if formatTag == 0xFFFE && chunkSize >= 40 {
                        formatTag = u16(body + 24)
                    }
                } else if id == "data" {
                    dataOffset = body
                    let remaining = size - body
                    dataSize = chunkSize == 0xFFFFFFFF ? remaining : min(chunkSize, remaining)
                } else if id == "apCH" && channels > 0 {
                    if chunkSize == channels * 4 && body + chunkSize <= size {
                        var ids: [Int] = []
                        var prev = 0
                        var ok = true
                        for c in 0..<channels {
                            let raw32 = raw.loadUnaligned(fromByteOffset: body + c * 4, as: UInt32.self)
                            let id = Int(Int32(bitPattern: raw32))
                            let zero = id - 1
                            if id <= 0 || (c > 0 && zero <= prev) { ok = false; break }
                            ids.append(zero)
                            prev = zero
                        }
                        if ok { map = ids }
                    }
                }
                if id == "data" && chunkSize == 0xFFFFFFFF { break }
                let step = 8 + chunkSize + (chunkSize & 1)
                if step <= 8 { break }
                offset += step
            }
            guard formatTag >= 0, dataOffset >= 0 else {
                throw RecordingError.message("WAV 文件缺少格式或数据块。")
            }
            return WavInfo(formatTag: formatTag, channels: channels, rate: rate, bits: bits,
                           blockAlign: blockAlign, dataOffset: dataOffset, dataSize: dataSize, channelMap: map)
        }
        let fmt = info
        let n = fmt.channels
        guard n >= 1 && n <= 16, fmt.rate > 0 else {
            throw RecordingError.message("请使用 1 至 16 个通道的 WAV 文件。")
        }
        let sampleFormat: SampleFormat
        switch (fmt.formatTag, fmt.bits) {
        case (1, 16): sampleFormat = .int16
        case (1, 24): sampleFormat = .int24
        case (1, 32): sampleFormat = .int32
        case (3, 32): sampleFormat = .float32
        case (3, 64): sampleFormat = .float64
        default:
            throw RecordingError.message("支持 16/24/32 位 PCM 或 32/64 位浮点 WAV。")
        }
        let bytes = sampleFormat.bytes
        guard fmt.blockAlign == n * bytes, fmt.dataSize > 0, fmt.dataSize % fmt.blockAlign == 0 else {
            throw RecordingError.message("WAV 数据为空或采样帧不完整。")
        }
        let ids = try validChannelIDs(fmt.channelMap ?? Array(0..<n))
        let frames = fmt.dataSize / fmt.blockAlign
        let audio = Recording(device: url.lastPathComponent, rate: fmt.rate, channels: ids,
                              formats: [SampleFormat](repeating: sampleFormat, count: n), imported: true)
        var channels = [[Double]](repeating: [], count: n)
        for c in 0..<n { channels[c].reserveCapacity(frames) }
        try data.withUnsafeBytes { raw in
            let base = fmt.dataOffset
            let blockAlign = fmt.blockAlign
            var reported = -1
            for c in 0..<n {
                if cancelled?() == true { throw CancellationError() }
                var arr = [Double]()
                arr.reserveCapacity(frames)
                for f in 0..<frames {
                    let p = base + f * blockAlign + c * bytes
                    let v: Double
                    switch sampleFormat {
                    case .int16:
                        v = Double(raw.loadUnaligned(fromByteOffset: p, as: Int16.self)) / 32768.0
                    case .int24:
                        let b0 = UInt32(raw[p]), b1 = UInt32(raw[p + 1]), b2 = UInt32(raw[p + 2])
                        var s = Int32(b0 | (b1 << 8) | (b2 << 16))
                        if s & 0x800000 != 0 { s |= ~0xFFFFFF }
                        v = Double(s) / 8388608.0
                    case .int32:
                        v = Double(raw.loadUnaligned(fromByteOffset: p, as: Int32.self)) / 2147483648.0
                    case .float32:
                        let x = raw.loadUnaligned(fromByteOffset: p, as: Float.self)
                        v = x.isFinite ? Double(x) : 0
                    case .float64:
                        let x = raw.loadUnaligned(fromByteOffset: p, as: Double.self)
                        v = x.isFinite ? x : 0
                    }
                    arr.append(v)
                }
                channels[c] = arr
                let pct = (c + 1) * 100 / n
                if pct != reported { progress?(pct); reported = pct }
            }
        }
        audio.replaceData(channels)
        audio.finalize()
        return audio
    }

    private func replaceData(_ newData: [[Double]]) {
        lock.lock()
        data = newData
        indexBuilt = false
        lock.unlock()
    }

    private static func importCsv(url: URL, progress: ((Int) -> Void)?,
                                  cancelled: (() -> Bool)?) throws -> Recording {
        let text: String
        do { text = try String(contentsOf: url, encoding: .utf8) }
        catch { throw RecordingError.message("无法读取 CSV 文件：\(error.localizedDescription)") }
        var content = text
        if content.hasPrefix("\u{FEFF}") { content.removeFirst() }
        let lines = content.components(separatedBy: "\r\n")
            .flatMap { $0.contains("\n") && !$0.contains("\r") ? $0.components(separatedBy: "\n") : [$0] }
        guard let headerLine = lines.first, !headerLine.isEmpty else {
            throw RecordingError.message("请选择 AP Tool 导出的 CSV 表格，需包含 Sample、Time_s 和通道列。")
        }
        let header = headerLine.components(separatedBy: ",")
        let n = header.count - 2
        guard n >= 1 && n <= 16, header[0] == "Sample", header[1] == "Time_s" else {
            throw RecordingError.message("请选择 AP Tool 导出的 CSV 表格，需包含 Sample、Time_s 和通道列。")
        }
        var channels: [Int] = []
        var formats: [SampleFormat] = []
        for c in 0..<n {
            let field = header[c + 2]
            guard field.hasPrefix("CH"), let divider = field.firstIndex(of: "_") else {
                throw RecordingError.message("CSV 通道编号无效。")
            }
            let idPart = field[field.index(field.startIndex, offsetBy: 2)..<divider]
            guard let id = Int(idPart), id > 0 else {
                throw RecordingError.message("CSV 通道编号无效。")
            }
            let zero = id - 1
            if c > 0 && zero <= channels[c - 1] {
                throw RecordingError.message("CSV 通道编号无效。")
            }
            channels.append(zero)
            let label = String(field[field.index(after: divider)...])
            guard let format = SampleFormat(rawValue: label) else {
                throw RecordingError.message("无法识别 CH\(id) 的采样格式。")
            }
            formats.append(format)
        }
        // Skip trailing empty lines produced by the final CRLF.
        var bodyLines = Array(lines.dropFirst())
        while let last = bodyLines.last, last.isEmpty { bodyLines.removeLast() }
        guard let firstRow = bodyLines.first else {
            throw RecordingError.message("CSV 没有采样数据。")
        }
        let secondRow: String? = bodyLines.count > 1 ? bodyLines[1] : nil
        var rate = 48000
        if let second = secondRow {
            let f = second.components(separatedBy: ",")
            guard f.count == n + 2, let t = Double(f[1]), t.isFinite, t > 0 else {
                throw RecordingError.message("无法从 CSV 时间列计算采样率。")
            }
            let reciprocal = 1.0 / t
            guard reciprocal >= 1 && reciprocal <= 1_000_000 else {
                throw RecordingError.message("无法从 CSV 时间列计算采样率。")
            }
            rate = Int(reciprocal.rounded())
        }
        let firstFields = firstRow.components(separatedBy: ",")
        let hex = firstFields.count > 2 && firstFields[2].lowercased().hasPrefix("0x")
        let audio = Recording(device: url.lastPathComponent, rate: rate, channels: channels,
                              formats: formats, imported: true)
        audio.originalFormat = hex ? .hexCsv : .decimalCsv
        if secondRow == nil {
            audio.warning = "仅有一帧，无法推算采样率，按 48 kHz 打开。"
        }
        var columns = [[Double]](repeating: [], count: n)
        let total = bodyLines.count
        for (index, row) in bodyLines.enumerated() {
            if index % 256 == 0 && cancelled?() == true { throw CancellationError() }
            let fields = row.components(separatedBy: ",")
            guard fields.count == n + 2,
                  let number = Int(fields[0]), number == index,
                  let time = Double(fields[1]), time.isFinite,
                  abs(time - Double(index) / Double(rate)) <= 1e-9 else {
                throw RecordingError.message("CSV 第 \(index + 2) 行的帧号、时间或列数无效。")
            }
            for c in 0..<n {
                guard let v = parseCsvValue(fields[c + 2], format: formats[c], hex: hex) else {
                    throw RecordingError.message("CSV 第 \(index + 2) 行 CH\(channels[c] + 1) 的采样值无效。")
                }
                columns[c].append(v)
            }
            if index % 4096 == 0 && total > 0 { progress?(index * 100 / total) }
        }
        audio.replaceData(columns)
        audio.finalize()
        return audio
    }

    private static func parseCsvValue(_ text: String, format: SampleFormat, hex: Bool) -> Double? {
        let width = format.bytes
        if hex {
            guard text.count == 2 + width * 2, text.lowercased().hasPrefix("0x"),
                  let bits = UInt64(text.dropFirst(2), radix: 16) else { return nil }
            switch format {
            case .int16:
                return Double(Int16(bitPattern: UInt16(truncatingIfNeeded: bits))) / 32768.0
            case .int24:
                var s = Int32(truncatingIfNeeded: bits & 0xFFFFFF)
                if s & 0x800000 != 0 { s |= ~0xFFFFFF }
                return Double(s) / 8388608.0
            case .int32:
                return Double(Int32(bitPattern: UInt32(truncatingIfNeeded: bits))) / 2147483648.0
            case .float32:
                let f = Float(bitPattern: UInt32(truncatingIfNeeded: bits))
                return f.isFinite ? Double(f) : 0
            case .float64:
                let d = Double(bitPattern: bits)
                return d.isFinite ? d : 0
            }
        }
        switch format {
        case .float32:
            guard let f = Float(text), f.isFinite else { return nil }
            return Double(f)
        case .float64:
            guard let d = Double(text), d.isFinite else { return nil }
            return d
        case .int16:
            guard let v = Int32(text), v >= -32768, v < 32768 else { return nil }
            return Double(v) / 32768.0
        case .int24:
            guard let v = Int32(text), v >= -8388608, v < 8388608 else { return nil }
            return Double(v) / 8388608.0
        case .int32:
            guard let v = Int64(text), v >= -2147483648, v < 2147483648 else { return nil }
            return Double(v) / 2147483648.0
        }
    }
}
