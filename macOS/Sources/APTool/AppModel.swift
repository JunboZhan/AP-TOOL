import Foundation
import SwiftUI
import AppKit
import APToolCore

enum MeterMetric: Int, CaseIterable {
    case level = 0, thd = 1, frequency = 2
}

enum EditorParameter {
    case level, frequency, fileGain
}

struct OutputValues: Equatable {
    var level: Double = -20
    var hz: Double = 1000
    var fileGain: Double = -20
}

final class AppModel: ObservableObject {
    static let frequencyPoints: [Double] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800,
        1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000
    ]
    static let placeholder = "请选择音频设备"

    @Published var devices: [AudioDeviceInfo] = []
    @Published var inputUID = ""
    @Published var outputUID = ""
    @Published var inputChannels: [Int] = []
    @Published var outputChannels: [Int] = []
    @Published var inputChannelNames: [String] = []
    @Published var outputChannelNames: [String] = []
    @Published var inputRates: [Int] = []
    @Published var inputSizes: [Int] = []
    @Published var outputRates: [Int] = []
    @Published var outputSizes: [Int] = []
    @Published var inputRate = 0
    @Published var inputBuffer = 0
    @Published var outputRate = 0
    @Published var outputBuffer = 0
    @Published var inputFormatLabel = "Float32"
    @Published var sourceName = "等待输入"
    @Published var sourceTooltip = ""
    @Published var readings: [Reading?] = []

    @Published var metric: MeterMetric = .level
    @Published var thdUnit = "%"
    @Published var statusText = ""
    @Published var statusIsError = false
    @Published var sourceActive = false

    @Published var signalMode: Signal = .sine
    @Published var power = false
    @Published var syncChannels = false
    @Published var constantCode: Int32 = 0
    @Published var constantText = "00000000"
    @Published var clip: Clip?
    @Published var clipTitle = "未加载音频"
    @Published var clipTooltip = ""
    @Published var clipLoading = false
    @Published var editedChannel = 0
    @Published var values: [Int: OutputValues] = [0: OutputValues()]
    @Published var driverError = ""
    @Published var notice = ""
    @Published var routeVersion = 0
    @Published var recorderRunning = false
    @Published var latencyBusy = false
    let thdRecorder = ThdRecorder()
    private var thdRouteVersion = 0

    var canRecordThd: Bool {
        inputSession != nil && !inputChannels.isEmpty && !latencyBusy
    }

    private(set) var inputSession: AudioSession?
    private(set) var outputSession: AudioSession?
    private(set) var captures: [Capture] = []
    private var latencyHeld: [String: AudioSession] = [:]
    private var analyzing = false
    private var captureGeneration = 0
    private var timer: Timer?
    private var lastHealthCheck = Date.distantPast
    private var updateDepth = 0

    init() {
        refreshDevices()
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        updateStatus()
    }

    deinit {
        timer?.invalidate()
        if outputSession !== inputSession { outputSession?.dispose() }
        inputSession?.dispose()
        for (_, s) in latencyHeld { s.dispose() }
    }

    // MARK: - Devices

    func refreshDevices() {
        devices = AudioDevices.list()
        driverError = ""
        updateStatus()
    }

    var inputDevices: [AudioDeviceInfo] { devices.filter { $0.hasInput } }
    var outputDevices: [AudioDeviceInfo] { devices.filter { $0.hasOutput } }

    func device(uid: String) -> AudioDeviceInfo? { devices.first { $0.uid == uid } }
    func deviceName(uid: String) -> String {
        if uid.isEmpty { return AppModel.placeholder }
        return device(uid: uid)?.name ?? uid
    }

    func selectInput(_ uid: String) {
        if latencyBusy { return }
        if uid == inputUID && (inputSession != nil || uid.isEmpty) { return }
        notice = ""
        driverError = ""
        let old = inputSession
        inputSession = nil
        captures = []
        readings = []
        captureGeneration += 1
        inputChannelNames = []
        inputChannels = []
        inputRates = []
        inputSizes = []
        inputRate = 0
        inputBuffer = 0
        sourceName = "等待输入"
        sourceTooltip = ""
        sourceActive = false
        if let old = old, old !== outputSession { old.dispose() }
        inputUID = ""
        routeVersion += 1
        guard !uid.isEmpty else {
            updateStatus()
            return
        }
        do {
            let session: AudioSession
            if let shared = outputSession, shared.uid == uid, !shared.isInterrupted {
                session = shared
            } else {
                session = try AudioSession(uid: uid)
            }
            inputSession = session
            inputUID = uid
            inputChannelNames = session.inputs
            if session.inputCount == 0 {
                throw AudioEngineError.message("该设备没有输入通道。")
            }
            inputChannels = [0]
            syncInputControls()
            rebuildCaptures(preserve: [0])
            routeVersion += 1
        } catch {
            let name = deviceName(uid: uid)
            if let session = inputSession, session !== outputSession { session.dispose() }
            inputSession = nil
            inputUID = ""
            inputChannelNames = []
            inputChannels = []
            driverError = "无法打开 \(name)。 \(error.localizedDescription)"
        }
        updateStatus()
    }

    func selectOutput(_ uid: String) {
        if latencyBusy { return }
        if uid == outputUID && (outputSession != nil || uid.isEmpty) { return }
        notice = ""
        driverError = ""
        let wasOn = power
        let old = outputSession
        old?.tone = nil
        outputSession = nil
        power = false
        outputChannelNames = []
        outputChannels = []
        outputRates = []
        outputSizes = []
        outputRate = 0
        outputBuffer = 0
        if let old = old, old !== inputSession { old.dispose() }
        outputUID = ""
        guard !uid.isEmpty else {
            configureEditor()
            updateStatus()
            return
        }
        do {
            let session: AudioSession
            if let shared = inputSession, shared.uid == uid, !shared.isInterrupted {
                session = shared
            } else {
                session = try AudioSession(uid: uid)
            }
            if session.outputCount == 0 {
                if session !== inputSession { session.dispose() }
                throw AudioEngineError.message("该设备没有输出通道。")
            }
            outputSession = session
            outputUID = uid
            outputChannelNames = session.outputs
            outputChannels = [0]
            editedChannel = 0
            syncOutputControls()
            power = wasOn
            configureEditor()
            applyTone()
        } catch {
            let name = deviceName(uid: uid)
            outputSession?.tone = nil
            if outputSession !== inputSession { outputSession?.dispose() }
            outputSession = nil
            outputUID = ""
            driverError = "无法打开 \(name)。 \(error.localizedDescription)"
        }
        updateStatus()
    }

    private func syncInputControls() {
        guard let s = inputSession else { return }
        inputRates = s.rates
        inputSizes = s.sizes
        inputRate = Int(s.rate)
        inputBuffer = s.frames
        inputFormatLabel = s.inputFormat.rawValue
    }

    private func syncOutputControls() {
        guard let s = outputSession else { return }
        outputRates = s.rates
        outputSizes = s.sizes
        outputRate = Int(s.rate)
        outputBuffer = s.frames
    }

    func setInputRate(_ rate: Int) {
        guard let s = inputSession, Int(s.rate) != rate else { return }
        reopen(uid: s.uid, rate: rate, frames: s.frames)
    }

    func setInputBuffer(_ frames: Int) {
        guard let s = inputSession, s.frames != frames else { return }
        reopen(uid: s.uid, rate: Int(s.rate), frames: frames)
    }

    func setOutputRate(_ rate: Int) {
        guard let s = outputSession, Int(s.rate) != rate else { return }
        reopen(uid: s.uid, rate: rate, frames: s.frames)
    }

    func setOutputBuffer(_ frames: Int) {
        guard let s = outputSession, s.frames != frames else { return }
        reopen(uid: s.uid, rate: Int(s.rate), frames: frames)
    }

    private func reopen(uid: String, rate: Int, frames: Int) {
        if latencyBusy { return }
        let affectsInput = inputSession?.uid == uid
        let affectsOutput = outputSession?.uid == uid
        guard let oldSession = affectsInput ? inputSession : outputSession else { return }
        let oldRate = Int(oldSession.rate)
        let oldFrames = oldSession.frames
        let selectedIn = inputChannels
        let selectedOut = outputChannels
        let wasPower = power
        oldSession.tone = nil
        if affectsInput {
            inputSession = nil
            captures = []
            readings = []
            captureGeneration += 1
        }
        if affectsOutput { outputSession = nil }
        let stillReferenced = (affectsInput && oldSession === outputSession) || (affectsOutput && oldSession === inputSession)
        if !stillReferenced { oldSession.dispose() }
        if affectsOutput && !affectsInput && oldSession === inputSession {
            // output shared with input: affectsInput would be true, so this is unreachable
        }
        notice = ""
        driverError = ""
        var next: AudioSession?
        do {
            next = try AudioSession(uid: uid, rate: rate, frames: frames)
        } catch {
            driverError = "设置失败，已恢复原配置。 \(error.localizedDescription)"
            next = try? AudioSession(uid: uid, rate: oldRate, frames: oldFrames)
        }
        guard let session = next else {
            driverError = "无法重新打开设备。 \(driverError)"
            if affectsInput {
                inputChannelNames = []
                inputChannels = []
                sourceName = "等待输入"
                sourceActive = false
                inputRates = []
                inputSizes = []
                routeVersion += 1
            }
            if affectsOutput {
                power = false
                outputChannelNames = []
                outputChannels = []
                outputRates = []
                outputSizes = []
            }
            updateStatus()
            return
        }
        if affectsInput {
            inputSession = session
            inputChannelNames = session.inputs
            inputChannels = selectedIn.filter { $0 < session.inputCount }
            if inputChannels.isEmpty { inputChannels = session.inputCount > 0 ? [0] : [] }
            syncInputControls()
            rebuildCaptures(preserve: inputChannels)
            routeVersion += 1
        }
        if affectsOutput {
            outputSession = session
            outputChannelNames = session.outputs
            outputChannels = selectedOut.filter { $0 < session.outputCount }
            if outputChannels.isEmpty { outputChannels = session.outputCount > 0 ? [0] : [] }
            if outputChannels.count < 2 { syncChannels = false }
            editedChannel = outputChannels.first ?? 0
            syncOutputControls()
            power = wasPower && !outputChannels.isEmpty
            configureEditor()
            applyTone()
        }
        updateStatus()
    }

    func openDriverPanel() {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.audio.AudioMIDISetup")
            ?? URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app")
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
            showNotice("已打开“音频 MIDI 设置”，可在其中配置设备。")
        } else {
            showNotice("未找到“音频 MIDI 设置”，请检查系统安装。")
        }
    }

    // MARK: - Channel selection

    func setInputChannels(_ channels: [Int]) {
        guard let s = inputSession else { return }
        let next = Array(Set(channels.filter { $0 >= 0 && $0 < s.inputCount })).sorted().prefix(16).map { $0 }
        if next == inputChannels { return }
        inputChannels = Array(next)
        rebuildCaptures(preserve: inputChannels)
        routeVersion += 1
        updateStatus()
    }

    func setOutputChannels(_ channels: [Int]) {
        guard let s = outputSession else { return }
        let next = Array(Set(channels.filter { $0 >= 0 && $0 < s.outputCount })).sorted().prefix(16).map { $0 }
        if next == outputChannels { return }
        outputChannels = Array(next)
        if outputChannels.isEmpty { power = false }
        configureEditor()
        applyTone()
        updateStatus()
    }

    private func rebuildCaptures(preserve: [Int]) {
        guard let session = inputSession else {
            captures = []
            readings = []
            return
        }
        let chosen = preserve.filter { $0 < session.inputCount }
        captures = chosen.map { Capture(channel: $0, rate: session.rate, format: .float32) }
        session.setCaptures(captures)
        readings = [Reading?](repeating: nil, count: captures.count)
        captureGeneration += 1
        sourceActive = !captures.isEmpty
        if captures.isEmpty {
            sourceName = "等待输入"
            sourceTooltip = ""
        } else {
            let formats = Set(captures.map { $0.format.rawValue })
            sourceName = "\(session.name)   /   \(captures.count) 路   /   \(formats.sorted().joined(separator: " · "))"
            sourceTooltip = captures.map { "\(session.inputs[$0.channel])   ·   Float32" }.joined(separator: "\n")
        }
    }

    // MARK: - Signal source

    var currentValues: OutputValues {
        values[editedChannel] ?? values[outputChannels.first ?? 0] ?? OutputValues()
    }

    var maxHz: Double {
        min(20000, (outputSession?.rate ?? 48000) / 2 - 20)
    }

    var linked: Bool { syncChannels && outputChannels.count > 1 }

    var visibleOutputChannels: [Int] {
        if outputChannels.isEmpty { return [editedChannel] }
        if linked { return [outputChannels[0]] }
        return outputChannels
    }

    func configureEditor() {
        if outputChannels.count < 2 && syncChannels { syncChannels = false }
        for c in outputChannels {
            if values[c] == nil {
                values[c] = values[outputChannels.first ?? 0] ?? OutputValues()
            }
        }
        let visible = visibleOutputChannels
        if !visible.contains(editedChannel) { editedChannel = visible.first ?? 0 }
        copyLinked()
    }

    private func copyLinked() {
        guard linked else { return }
        guard let first = outputChannels.first, let v = values[first] else { return }
        for c in outputChannels { values[c] = v }
    }

    func setSync(_ on: Bool) {
        syncChannels = on
        configureEditor()
        applyTone()
        updateStatus()
    }

    func value(for channel: Int, _ parameter: EditorParameter) -> Double {
        let v = values[channel] ?? OutputValues()
        switch parameter {
        case .level: return v.level
        case .frequency: return v.hz
        case .fileGain: return v.fileGain
        }
    }

    var displayUnitLabel: String {
        switch metric {
        case .level: return "dBFS"
        case .thd: return thdUnit
        case .frequency: return "Hz"
        }
    }

    func valueText(for channel: Int, parameter: EditorParameter) -> String {
        let v = value(for: channel, parameter)
        return String(format: "%.3f", v).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
    }

    @discardableResult
    func commitValue(channel: Int, parameter: EditorParameter, text: String) -> Bool {
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(cleaned), v.isFinite, v >= (parameter == .frequency ? 20 : -120),
              v <= (parameter == .frequency ? maxHz : 0) else {
            showNotice(parameter == .frequency ? "频率范围为 20 至 \(Int(maxHz)) Hz，已恢复原值。" : "有效范围为 −120 至 0 dB，已恢复原值。")
            return false
        }
        storeValue(channel: channel, parameter: parameter, value: (v * 1000).rounded() / 1000)
        return true
    }

    func storeValue(channel: Int, parameter: EditorParameter, value: Double) {
        let v = (value * 1000).rounded() / 1000
        editedChannel = channel
        var current = values[channel] ?? OutputValues()
        switch parameter {
        case .level: current.level = v
        case .frequency: current.hz = v
        case .fileGain: current.fileGain = v
        }
        values[channel] = current
        copyLinked()
        notice = ""
        applyTone()
        updateStatus()
    }

    /// Adds a fixed delta: ±1 dB for level/gain, ±1 Hz (arrow keys) or ±10 Hz (buttons) for frequency.
    func adjustBy(channel: Int, parameter: EditorParameter, delta: Double) {
        let current = value(for: channel, parameter)
        let next: Double
        if parameter == .frequency {
            next = min(max(current + delta, 20), maxHz)
        } else {
            next = min(max(current + delta, -120), 0)
        }
        storeValue(channel: channel, parameter: parameter, value: next)
    }

    static func scrollFrequency(current: Double, steps: Int, maximum: Double) -> Double {
        if steps == 0 { return current }
        let points = frequencyPoints
        var next: Int
        if let exact = points.firstIndex(of: current) {
            next = exact + steps
        } else {
            // An off-grid value belongs between two points. Count the first point
            // in the requested direction as the first wheel detent.
            var insertion = 0
            while insertion < points.count && points[insertion] < current { insertion += 1 }
            next = insertion + steps - (steps > 0 ? 1 : 0)
        }
        guard let last = points.lastIndex(where: { $0 <= maximum }) else { return current }
        if steps > 0 && current >= points[last] { return current }
        return points[min(max(next, 0), last)]
    }

    func setMode(_ mode: Signal) {
        signalMode = mode
        notice = ""
        configureEditor()
        if mode == .file && clip == nil { power = false }
        applyTone()
        updateStatus()
    }

    func togglePower(_ on: Bool) {
        if latencyBusy {
            power = false
            applyTone()
            updateStatus()
            return
        }
        if on {
            if outputSession == nil || outputChannels.isEmpty {
                power = false
                showNotice("请先选择输出设备和通道。")
                return
            }
            if signalMode == .file && clip == nil {
                power = false
                showNotice("请先加载音频文件。")
                return
            }
            driverError = ""
            notice = ""
        }
        power = on
        applyTone()
        updateStatus()
    }

    func buildTone() -> Tone? {
        guard let session = outputSession else { return nil }
        let channels = outputChannels.filter { $0 >= 0 && $0 < session.outputCount }
        guard !channels.isEmpty else { return nil }
        let current = currentValues
        var independent: [ChannelTone]? = nil
        if !linked && channels.count > 1 {
            independent = channels.map { c in
                let v = values[c] ?? current
                return ChannelTone(hertz: v.hz, db: signalMode == .file ? v.fileGain : v.level)
            }
        }
        return Tone(channels: channels, hertz: current.hz,
                    db: signalMode == .file ? current.fileGain : current.level,
                    enabled: power, mode: signalMode, code: constantCode, file: clip, independent: independent)
    }

    func applyTone() {
        guard let session = outputSession else { return }
        if power {
            let channels = outputChannels.filter { $0 < session.outputCount }
            if channels.isEmpty { power = false }
        }
        session.tone = buildTone()
    }

    func loadClip(url: URL) {
        clipLoading = true
        clipTitle = "正在解码…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Clip.load(url: url) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.clipLoading = false
                switch result {
                case .success(let loaded):
                    self.clip = loaded
                    self.clipTitle = loaded.name
                    self.clipTooltip = "\(loaded.name)   ·   \(Int(loaded.rate)) Hz   ·   \(loaded.channels) 声道   ·   循环播放"
                    self.notice = ""
                    self.applyTone()
                    self.updateStatus()
                case .failure(let error):
                    self.clipTitle = self.clip?.name ?? "未加载音频"
                    self.showNotice("加载失败，未替换原文件。 \(error.localizedDescription)")
                }
            }
        }
    }

    @discardableResult
    func commitConstant(_ text: String) -> Bool {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.lowercased().hasPrefix("0x") { s.removeFirst(2) }
        guard s.count >= 1 && s.count <= 8, let bits = UInt32(s, radix: 16) else {
            constantText = String(format: "%08X", UInt32(bitPattern: constantCode))
            showNotice("请输入 1 至 8 位十六进制数，已恢复原值。")
            return false
        }
        constantCode = Int32(bitPattern: bits)
        constantText = String(format: "%08X", bits)
        notice = ""
        applyTone()
        updateStatus()
        return true
    }

    func outputDescription() -> String {
        var prefix = ""
        if outputChannels.count > 1 && signalMode != .constant {
            prefix = linked ? "同步输出  " : "CH \(editedChannel + 1)   "
        }
        let current = currentValues
        let body: String
        switch signalMode {
        case .constant:
            body = String(format: "恒定值   0x%08X", UInt32(bitPattern: constantCode))
        case .noise:
            body = "白噪声   \(Format.plain(current.level)) dBFS"
        case .file:
            body = "循环播放   \(clip?.name ?? "—")   \(Format.plain(current.fileGain)) dB"
        default:
            let name = signalMode == .sine ? "正弦波" : "方波"
            body = "\(name)   \(Format.plain(current.hz)) Hz   \(Format.plain(current.level)) dBFS"
        }
        return prefix + body
    }

    // MARK: - Status

    func showNotice(_ text: String) {
        notice = text
        updateStatus()
    }

    func updateStatus() {
        guard updateDepth == 0 else { return }
        if !driverError.isEmpty {
            statusText = driverError
            statusIsError = true
            return
        }
        if !notice.isEmpty {
            statusText = notice
            statusIsError = true
            return
        }
        statusIsError = false
        var text: String
        if !sourceActive {
            text = "选择输入设备和通道即可开始测量"
        } else {
            text = "正在测量   ·   全带宽，去直流"
        }
        text += power ? "     |     \(outputDescription())" : "     |     信号输出已关闭"
        if thdRecorder.isRecording { text += "     |     THD+N 录制中" }
        statusText = text
    }

    // MARK: - THD+N trend recording

    /// Starts a fresh THD+N-over-time recording for the currently selected input channels.
    @discardableResult
    func startThdRecording() -> Bool {
        guard !latencyBusy else {
            showNotice("往返延迟测试期间无法录制 THD+N。")
            return false
        }
        guard let session = inputSession, !inputChannels.isEmpty else {
            showNotice("请先选择输入设备和通道。")
            return false
        }
        notice = ""
        let channels: [(id: Int, row: Int, name: String)] = inputChannels.enumerated().map { index, channel in
            let name = channel < session.inputs.count ? session.inputs[channel] : "CH \(channel + 1)"
            return (id: channel, row: index, name: name)
        }
        thdRecorder.start(channels: channels)
        thdRouteVersion = routeVersion
        // Seed t = 0 with the current readings so the time axis starts at zero immediately.
        let seeded = inputChannels.indices.map { index -> Double in
            index < readings.count ? ThdFormat.db(from: readings[index]) : .nan
        }
        thdRecorder.append(time: 0, values: seeded)
        updateStatus()
        return true
    }

    func stopThdRecording(reason: String = "") {
        guard thdRecorder.isRecording else { return }
        thdRecorder.stop(reason: reason)
        updateStatus()
    }

    private func feedThdRecorder(_ results: [Reading?]) {
        guard thdRecorder.isRecording else { return }
        guard let start = thdRecorder.startTime else { return }
        guard inputSession != nil, !inputChannels.isEmpty, thdRecorder.channelIDs == inputChannels,
              thdRouteVersion == routeVersion else {
            thdRecorder.stop(reason: "输入通道或设置已变更，录制已停止。")
            updateStatus()
            return
        }
        let time = Date().timeIntervalSince(start)
        thdRecorder.append(time: time, values: results.map { ThdFormat.db(from: $0) })
    }

    // MARK: - Meter tick

    private func tick() {
        if !latencyBusy && Date().timeIntervalSince(lastHealthCheck) >= 1.0 {
            lastHealthCheck = Date()
            checkHealth()
        }
        if thdRecorder.isRecording &&
            (inputSession == nil || inputChannels.isEmpty || thdRecorder.channelIDs != inputChannels ||
             thdRouteVersion != routeVersion) {
            thdRecorder.stop(reason: "输入通道或设置已变更，录制已停止。")
            updateStatus()
        }
        if analyzing { return }
        let caps = captures
        if caps.isEmpty {
            if !readings.isEmpty { readings = [Reading?](repeating: nil, count: 0) }
            return
        }
        // THD+N trend recording always needs the full measurement, even while the level or frequency page is shown.
        let levelOnly = metric == .level && !thdRecorder.isRecording
        let generation = captureGeneration
        analyzing = true
        var results = [Reading?](repeating: nil, count: caps.count)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: caps.count) { i in
                let reading = caps[i].read(levelOnly: levelOnly)
                lock.lock()
                results[i] = reading
                lock.unlock()
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.analyzing = false
                if self.captureGeneration == generation && self.readings.count == results.count {
                    // Keep previous values for channels that have no new frame yet.
                    for i in 0..<results.count where results[i] == nil {
                        results[i] = self.readings[i]
                    }
                    self.readings = results
                    self.feedThdRecorder(results)
                }
            }
        }
    }

    private func checkHealth() {
        let message = "数据流已中断，请点击刷新设备后重新选择。"
        var interruptedName: String?
        if let s = inputSession, s.lastCallbackSeconds > 0, s.isInterrupted {
            interruptedName = s.name
        } else if let s = outputSession, s.uid != inputSession?.uid, s.lastCallbackSeconds > 0, s.isInterrupted {
            interruptedName = s.name
        }
        if let name = interruptedName {
            let text = "\(name) \(message)"
            if driverError.isEmpty || driverError.contains("数据流已中断") {
                driverError = text
                updateStatus()
            }
        } else if driverError.contains("数据流已中断") {
            driverError = ""
            updateStatus()
        }
    }

    // MARK: - Latency coordinator

    func sessionForUID(_ uid: String) -> AudioSession? {
        if let s = inputSession, s.uid == uid { return s }
        if let s = outputSession, s.uid == uid { return s }
        return latencyHeld[uid]
    }

    func currentLatencyDevice(uid: String) -> LatencyDevice? {
        if let s = sessionForUID(uid) { return LatencyDevice(session: s) }
        if let info = device(uid: uid) { return LatencyDevice(info: info) }
        return nil
    }

    /// Reconfigures (or opens) a device for the latency test; reuses main sessions when possible.
    func configureDeviceForLatency(uid: String, rate: Int, frames: Int) throws -> AudioSession {
        if let existing = sessionForUID(uid), Int(existing.rate) == rate, existing.frames == frames, !existing.isInterrupted {
            return existing
        }
        let roleInput = inputSession?.uid == uid
        let roleOutput = outputSession?.uid == uid
        let old = sessionForUID(uid)
        if let old = old {
            old.tone = nil
            if old !== inputSession && old !== outputSession {
                latencyHeld.removeValue(forKey: uid)
            }
            if inputSession === old {
                inputSession = nil
                captures = []
                readings = []
                captureGeneration += 1
                routeVersion += 1
            }
            if outputSession === old { outputSession = nil }
            old.dispose()
        }
        let next = try AudioSession(uid: uid, rate: rate, frames: frames)
        if roleInput {
            inputSession = next
            inputChannelNames = next.inputs
            syncInputControls()
            inputChannels = inputChannels.filter { $0 < next.inputCount }
            if inputChannels.isEmpty { inputChannels = next.inputCount > 0 ? [0] : [] }
            rebuildCaptures(preserve: inputChannels)
        }
        if roleOutput {
            outputSession = next
            outputChannelNames = next.outputs
            syncOutputControls()
            outputChannels = outputChannels.filter { $0 < next.outputCount }
            if outputChannels.isEmpty { outputChannels = next.outputCount > 0 ? [0] : [] }
            configureEditor()
            power = false
            applyTone()
        }
        if !roleInput && !roleOutput {
            latencyHeld[uid] = next
        }
        return next
    }

    func finishLatencyTest(originals: [String: LatencyDevice]) {
        for (uid, original) in originals {
            let isInputRole = inputUID == uid
            let isOutputRole = outputUID == uid
            let current = sessionForUID(uid)
            if isInputRole || isOutputRole {
                let mismatch = current == nil || Int(current!.rate) != original.rate ||
                    current!.frames != original.frames || current!.isInterrupted
                if mismatch {
                    if let old = current {
                        old.tone = nil
                        if old !== inputSession && old !== outputSession { latencyHeld.removeValue(forKey: uid) }
                        if inputSession === old { inputSession = nil }
                        if outputSession === old { outputSession = nil }
                        old.dispose()
                    }
                    if let next = try? AudioSession(uid: uid, rate: original.rate, frames: original.frames) {
                        if isInputRole {
                            inputSession = next
                            inputChannelNames = next.inputs
                            syncInputControls()
                            inputChannels = inputChannels.filter { $0 < next.inputCount }
                            if inputChannels.isEmpty { inputChannels = next.inputCount > 0 ? [0] : [] }
                            rebuildCaptures(preserve: inputChannels)
                            routeVersion += 1
                        }
                        if isOutputRole {
                            outputSession = next
                            outputChannelNames = next.outputs
                            syncOutputControls()
                            outputChannels = outputChannels.filter { $0 < next.outputCount }
                            if outputChannels.isEmpty { outputChannels = next.outputCount > 0 ? [0] : [] }
                            configureEditor()
                            power = false
                            applyTone()
                            routeVersion += 1
                        }
                    } else {
                        if isInputRole {
                            inputSession = nil
                            captures = []
                            readings = []
                            sourceName = "等待输入"
                            sourceActive = false
                            inputChannelNames = []
                            inputChannels = []
                            driverError = "\((driverError.isEmpty ? "" : driverError + "  "))\(original.name) 恢复失败，请重新选择设备。"
                            routeVersion += 1
                        }
                        if isOutputRole {
                            outputSession?.tone = nil
                            outputSession = nil
                            power = false
                            outputChannelNames = []
                            outputChannels = []
                            outputRates = []
                            outputSizes = []
                            driverError = "\((driverError.isEmpty ? "" : driverError + "  "))\(original.name) 恢复失败，请重新选择设备。"
                        }
                    }
                }
            }
            if let held = latencyHeld.removeValue(forKey: uid) {
                if held !== inputSession && held !== outputSession {
                    let changed = Int(held.rate) != original.rate || held.frames != original.frames
                    held.dispose()
                    if !isInputRole && !isOutputRole && changed {
                        // Apply the original rate/buffer back to a device that was only borrowed for the test.
                        if let restored = try? AudioSession(uid: uid, rate: original.rate, frames: original.frames) {
                            restored.dispose()
                        }
                    }
                }
            }
        }
        // Dispose any remaining held sessions.
        for uid in Array(latencyHeld.keys) {
            if let session = latencyHeld.removeValue(forKey: uid),
               session !== inputSession && session !== outputSession {
                session.dispose()
            }
        }
        updateStatus()
    }

    func disposeAll() {
        timer?.invalidate()
        timer = nil
        outputSession?.tone = nil
        if outputSession !== inputSession { outputSession?.dispose() }
        inputSession?.dispose()
        for (_, s) in latencyHeld { s.dispose() }
        latencyHeld.removeAll()
        inputSession = nil
        outputSession = nil
    }
}
