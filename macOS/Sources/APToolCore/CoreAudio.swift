import Foundation
import CoreAudio

// MARK: - Device information

public struct AudioDeviceInfo: Identifiable, Equatable {
    public let uid: String
    public let name: String
    public let inputChannels: [String]
    public let outputChannels: [String]
    public let rates: [Int]
    public let currentRate: Int
    public let bufferSizes: [Int]
    public let currentBuffer: Int
    public let inputFormat: SampleFormat
    public let outputFormat: SampleFormat
    public let inputReport: Int?
    public let outputReport: Int?
    public let inputLatency: Int?
    public let outputLatency: Int?

    public var id: String { uid }
    public var hasInput: Bool { !inputChannels.isEmpty }
    public var hasOutput: Bool { !outputChannels.isEmpty }
}

public enum AudioEngineError: Error, LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

private let standardRates = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000,
                             64000, 88200, 96000, 128000, 176400, 192000, 352800, 384000]

private func makeAddress(_ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
}

private func getUInt32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> UInt32? {
    var address = makeAddress(selector, scope, element)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

private func getDouble(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Double? {
    var address = makeAddress(selector)
    var value: Double = 0
    var size = UInt32(MemoryLayout<Double>.size)
    let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

private func getCFString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> String? {
    var address = makeAddress(selector, scope, element)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = withUnsafeMutablePointer(to: &value) { pointer in
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer)
    }
    guard status == noErr, let string = value else { return nil }
    return string.takeRetainedValue() as String
}

/// Per-channel names come from the HAL element name property (`kAudioObjectPropertyElementName`),
/// e.g. a Volt 876 reports "MIC/LINE/HI-Z 1", "MON L", "ADAT 3" for elements 1…N.
private func deviceChannelNames(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope,
                                count: Int, isInput: Bool) -> [String] {
    (0..<count).map { index in
        let element = AudioObjectPropertyElement(index + 1)
        let raw = (getCFString(id, kAudioObjectPropertyElementName, scope, element) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = "\(isInput ? "Input" : "Output") \(index + 1)"
        // Some devices (built-in speakers, virtual devices) only report bare numbers as names.
        let name: String
        if !raw.isEmpty && raw != String(index + 1) {
            name = raw
        } else {
            name = fallback
        }
        return String(format: "%02d    %@", index + 1, name)
    }
}

private func channelCount(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
    var address = makeAddress(kAudioDevicePropertyStreamConfiguration, scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
    let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    var total = 0
    for buffer in list { total += Int(buffer.mNumberChannels) }
    return total
}

private func streamFormat(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> AudioStreamBasicDescription? {
    var address = makeAddress(kAudioDevicePropertyStreamFormat, scope)
    var asbd = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &asbd)
    return status == noErr ? asbd : nil
}

private func formatFromASBD(_ asbd: AudioStreamBasicDescription?) -> SampleFormat {
    guard let asbd = asbd else { return .float32 }
    let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
    if isFloat && asbd.mBitsPerChannel == 64 { return .float64 }
    return .float32
}

private func availableRates(_ id: AudioObjectID, current: Int) -> [Int] {
    var address = makeAddress(kAudioDevicePropertyAvailableNominalSampleRates)
    var size: UInt32 = 0
    var ranges: [AudioValueRange] = []
    if AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 {
        let count = Int(size) / MemoryLayout<AudioValueRange>.size
        var buffer = [AudioValueRange](repeating: AudioValueRange(), count: count)
        var dataSize = size
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &buffer)
        if status == noErr { ranges = buffer }
    }
    var set = Set<Int>()
    if current > 0 { set.insert(current) }
    for candidate in standardRates {
        let value = Double(candidate)
        for range in ranges {
            if value >= range.mMinimum - 0.5 && value <= range.mMaximum + 0.5 {
                set.insert(candidate)
                break
            }
        }
    }
    if ranges.isEmpty { set.formUnion(standardRates) }
    return set.sorted()
}

private func availableBuffers(_ id: AudioObjectID, current: Int) -> [Int] {
    var set = Set<Int>()
    if current > 0 { set.insert(current) }
    var address = makeAddress(kAudioDevicePropertyBufferFrameSizeRange)
    var range = AudioValueRange()
    var size = UInt32(MemoryLayout<AudioValueRange>.size)
    if AudioObjectGetPropertyData(id, &address, 0, nil, &size, &range) == noErr {
        let low = max(16, Int(range.mMinimum.rounded(.up)))
        let high = min(16384, Int(range.mMaximum.rounded(.down)))
        var n = 16
        while n <= high {
            if n >= low { set.insert(n) }
            n <<= 1
        }
    }
    return set.sorted()
}

private func streamLatency(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
    var address = makeAddress(kAudioDevicePropertyStreams, scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let count = Int(size) / MemoryLayout<AudioStreamID>.size
    var streams = [AudioStreamID](repeating: 0, count: count)
    var dataSize = size
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &streams) == noErr else { return 0 }
    var total = 0
    for stream in streams {
        if let value = getUInt32(stream, kAudioStreamPropertyLatency) { total += Int(value) }
    }
    return total
}

private func directionReport(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int? {
    guard let deviceLatency = getUInt32(id, kAudioDevicePropertyLatency, scope) else { return nil }
    let safety = getUInt32(id, kAudioDevicePropertySafetyOffset, scope) ?? 0
    return Int(deviceLatency) + Int(safety) + streamLatency(id, scope)
}

private func describeDevice(_ id: AudioDeviceID) -> AudioDeviceInfo? {
    guard let uid = getCFString(id, kAudioDevicePropertyDeviceUID),
          let name = getCFString(id, kAudioObjectPropertyName) else { return nil }
    let inCount = channelCount(id, kAudioObjectPropertyScopeInput)
    let outCount = channelCount(id, kAudioObjectPropertyScopeOutput)
    if inCount == 0 && outCount == 0 { return nil }
    let rate = Int((getDouble(id, kAudioDevicePropertyNominalSampleRate) ?? 48000).rounded())
    let buffer = Int(getUInt32(id, kAudioDevicePropertyBufferFrameSize) ?? 512)
    let inputNames = deviceChannelNames(id, kAudioObjectPropertyScopeInput, count: inCount, isInput: true)
    let outputNames = deviceChannelNames(id, kAudioObjectPropertyScopeOutput, count: outCount, isInput: false)
    return AudioDeviceInfo(
        uid: uid, name: name, inputChannels: inputNames, outputChannels: outputNames,
        rates: availableRates(id, current: rate), currentRate: rate,
        bufferSizes: availableBuffers(id, current: buffer), currentBuffer: buffer,
        inputFormat: formatFromASBD(streamFormat(id, kAudioObjectPropertyScopeInput)),
        outputFormat: formatFromASBD(streamFormat(id, kAudioObjectPropertyScopeOutput)),
        inputReport: inCount > 0 ? directionReport(id, kAudioObjectPropertyScopeInput) : nil,
        outputReport: outCount > 0 ? directionReport(id, kAudioObjectPropertyScopeOutput) : nil,
        inputLatency: inCount > 0 ? getUInt32(id, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeInput).map(Int.init) : nil,
        outputLatency: outCount > 0 ? getUInt32(id, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput).map(Int.init) : nil
    )
}

public enum AudioDevices {
    public static func list() -> [AudioDeviceInfo] {
        var address = makeAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        var dataSize = size
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &ids) == noErr else {
            return []
        }
        return ids.compactMap { describeDevice($0) }
    }

    public static func info(uid: String) -> AudioDeviceInfo? {
        list().first { $0.uid == uid }
    }

    public static func deviceID(uid: String) -> AudioDeviceID? {
        var address = makeAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return nil }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        var dataSize = size
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &ids) == noErr else {
            return nil
        }
        for id in ids where getCFString(id, kAudioDevicePropertyDeviceUID) == uid { return id }
        return nil
    }
}

// MARK: - Full-duplex session for one CoreAudio device

public final class AudioSession {
    public let deviceID: AudioDeviceID
    public let uid: String
    public let name: String
    public let rate: Double
    public let frames: Int
    public let inputs: [String]
    public let outputs: [String]
    public let inputCount: Int
    public let outputCount: Int
    public let rates: [Int]
    public let sizes: [Int]
    public let inputFormat: SampleFormat
    public let outputFormat: SampleFormat
    public let inputReport: Int?
    public let outputReport: Int?
    public let recorder: RecorderInput

    private let path: SignalPath
    private let queue = DispatchQueue(label: "ap.tool.audio", qos: .userInteractive)
    private var procID: AudioDeviceIOProcID?
    private var started = false
    private var disposed = false
    private let stateLock = NSLock()
    private var _captures: [Capture]?
    private var _tone: Tone?
    private var _test: LatencyTestSink?
    private var lastCallback: Double = 0

    public init(uid: String, rate requestedRate: Int? = nil, frames requestedFrames: Int? = nil) throws {
        guard let info = AudioDevices.info(uid: uid), let deviceID = AudioDevices.deviceID(uid: uid) else {
            throw AudioEngineError.message("未找到音频设备。请刷新设备列表。")
        }
        self.deviceID = deviceID
        self.uid = uid
        name = info.name
        if info.inputChannels.isEmpty && info.outputChannels.isEmpty {
            throw AudioEngineError.message("设备没有可用通道。")
        }
        // Apply sample rate.
        if let wanted = requestedRate, wanted != info.currentRate {
            var value = Double(wanted)
            var address = makeAddress(kAudioDevicePropertyNominalSampleRate)
            let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &value)
            if status != noErr {
                throw AudioEngineError.message("设备未接受 \(wanted) Hz 采样率（错误 \(status)）。")
            }
        }
        guard let actualRate = getDouble(deviceID, kAudioDevicePropertyNominalSampleRate), actualRate > 0 else {
            throw AudioEngineError.message("无法读取设备采样率。")
        }
        if let wanted = requestedRate, Int(actualRate.rounded()) != wanted {
            throw AudioEngineError.message("设备未接受所选采样率（当前 \(Int(actualRate.rounded())) Hz）。")
        }
        let rateInt = Int(actualRate.rounded())
        guard rateInt >= 8000 && rateInt <= 384000 else {
            throw AudioEngineError.message("请检查设备采样率。")
        }
        // Apply buffer size.
        if let wanted = requestedFrames {
            var value = UInt32(wanted)
            var address = makeAddress(kAudioDevicePropertyBufferFrameSize)
            let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
            if status != noErr {
                throw AudioEngineError.message("设备未接受 \(wanted) 帧缓冲区（错误 \(status)）。")
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard let actualBuffer = getUInt32(deviceID, kAudioDevicePropertyBufferFrameSize), actualBuffer > 0, actualBuffer <= 16384 else {
            throw AudioEngineError.message("请调整设备缓冲区大小。")
        }
        if let wanted = requestedFrames, Int(actualBuffer) != wanted {
            // Some devices round the request; continue only when it matches a usable size.
            if !availableBuffers(deviceID, current: Int(actualBuffer)).contains(wanted) {
                throw AudioEngineError.message("设备未接受所选缓冲区（当前 \(actualBuffer) 帧）。")
            }
        }
        let inFmt = formatFromASBD(streamFormat(deviceID, kAudioObjectPropertyScopeInput))
        let outFmt = formatFromASBD(streamFormat(deviceID, kAudioObjectPropertyScopeOutput))
        guard inFmt == .float32 || info.inputChannels.isEmpty else {
            throw AudioEngineError.message("此版本仅支持 32 位浮点设备格式（输入为 \(inFmt.rawValue)）。")
        }
        guard outFmt == .float32 || info.outputChannels.isEmpty else {
            throw AudioEngineError.message("此版本仅支持 32 位浮点设备格式（输出为 \(outFmt.rawValue)）。")
        }
        inputFormat = .float32
        outputFormat = .float32
        self.rate = Double(rateInt)
        frames = Int(actualBuffer)
        inputs = info.inputChannels
        outputs = info.outputChannels
        inputCount = inputs.count
        outputCount = outputs.count
        var r = info.rates
        if !r.contains(rateInt) { r.append(rateInt); r.sort() }
        rates = r
        var s = availableBuffers(deviceID, current: Int(actualBuffer))
        if !s.contains(frames) { s.append(frames); s.sort() }
        sizes = s
        inputReport = info.inputReport
        outputReport = info.outputReport
        path = SignalPath(rate: Double(rateInt), frames: Int(actualBuffer), outputChannels: outputCount)
        recorder = RecorderInput(name: name, rate: rateInt, frames: Int(actualBuffer),
                                 names: inputs, formats: [SampleFormat](repeating: .float32, count: inputCount))
        do {
            try createIOProc()
            let status = AudioDeviceStart(deviceID, procID)
            guard status == noErr else {
                throw AudioEngineError.message("无法启动设备数据流（错误 \(status)）。请检查设备是否被其他程序占用。")
            }
            started = true
            lastCallback = DispatchTime.now().uptimeNanoseconds > 0 ? Double(DispatchTime.now().uptimeNanoseconds) * 1e-9 : 0
        } catch {
            dispose()
            throw error
        }
    }

    private func createIOProc() throws {
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, queue) { [weak self] _, inputData, _, outputData, _ in
            guard let self = self else { return }
            self.handleIO(inputData: inputData, outputData: outputData)
        }
        if status != noErr || procID == nil {
            throw AudioEngineError.message("无法创建设备数据流（错误 \(status)）。")
        }
    }

    private func handleIO(inputData: UnsafePointer<AudioBufferList>, outputData: UnsafeMutablePointer<AudioBufferList>) {
        if disposed { return }
        let stamp = Double(DispatchTime.now().uptimeNanoseconds) * 1e-9
        // Input pointers.
        var inputPointers = [UnsafePointer<Float>?](repeating: nil, count: inputCount)
        var inputStrides = [Int](repeating: 1, count: inputCount)
        if inputCount > 0 {
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            var channel = 0
            for buffer in list {
                let channels = Int(buffer.mNumberChannels)
                if let raw = buffer.mData {
                    let base = raw.assumingMemoryBound(to: Float.self)
                    for j in 0..<channels where channel < inputCount {
                        inputPointers[channel] = UnsafePointer(base.advanced(by: j))
                        inputStrides[channel] = max(1, channels)
                        channel += 1
                    }
                } else {
                    channel += channels
                }
            }
        }
        // Output pointers.
        var outputPointers = [UnsafeMutablePointer<Float>?](repeating: nil, count: outputCount)
        var outputStrides = [Int](repeating: 1, count: outputCount)
        if outputCount > 0 {
            let list = UnsafeMutableAudioBufferListPointer(outputData)
            var channel = 0
            for buffer in list {
                let channels = Int(buffer.mNumberChannels)
                if let raw = buffer.mData {
                    let base = raw.assumingMemoryBound(to: Float.self)
                    for j in 0..<channels where channel < outputCount {
                        outputPointers[channel] = base.advanced(by: j)
                        outputStrides[channel] = max(1, channels)
                        channel += 1
                    }
                } else {
                    channel += channels
                }
            }
        }
        stateLock.lock()
        let captures = _captures
        let tone = _tone
        let test = _test
        lastCallback = stamp
        stateLock.unlock()
        path.process(inputs: inputPointers, inputStrides: inputStrides,
                     outputs: outputPointers, outputStrides: outputStrides,
                     captures: captures, tone: tone, recorder: recorder,
                     test: test, stamp: stamp)
    }

    public func setCaptures(_ captures: [Capture]?) {
        stateLock.lock()
        _captures = captures
        stateLock.unlock()
    }

    public var tone: Tone? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _tone
        }
        set {
            stateLock.lock()
            _tone = newValue
            stateLock.unlock()
        }
    }

    public var test: LatencyTestSink? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _test
        }
        set {
            stateLock.lock()
            _test = newValue
            stateLock.unlock()
        }
    }

    public var lastCallbackSeconds: Double {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lastCallback
    }

    public var isInterrupted: Bool {
        if disposed { return true }
        let now = Double(DispatchTime.now().uptimeNanoseconds) * 1e-9
        let last = lastCallbackSeconds
        if last > 0 && now - last > 2.5 { return true }
        if let current = getDouble(deviceID, kAudioDevicePropertyNominalSampleRate), Int(current.rounded()) != Int(rate) {
            return true
        }
        return false
    }

    public var descriptions: String {
        "\(name)    \(Int(rate)) Hz    \(frames) 帧"
    }

    public func dispose() {
        stateLock.lock()
        if disposed {
            stateLock.unlock()
            return
        }
        disposed = true
        _captures = nil
        _tone = nil
        _test = nil
        stateLock.unlock()
        recorder.active = nil
        if let proc = procID {
            if started { AudioDeviceStop(deviceID, proc) }
            AudioDeviceDestroyIOProcID(deviceID, proc)
            procID = nil
            started = false
        }
    }

    deinit {
        dispose()
    }
}
