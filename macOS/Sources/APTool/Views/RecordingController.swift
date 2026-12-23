import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import APToolCore

struct RecordingChannelInfo: Identifiable {
    let id: Int
    let channel: Int
    let rowIndex: Int
    let peakText: String
    var visible: Bool
}

final class CancelFlag {
    private let lock = NSLock()
    private var flag = false
    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
    func cancel() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

final class RecordingController: ObservableObject {
    weak var model: AppModel?
    let plotHandle = RecordingPlotHandle()

    // Source (main window input session)
    @Published private(set) var trackNames: [String] = []
    @Published var selectedChannels: [Int] = [0]
    @Published private(set) var sourceAvailable = false

    // Transport
    @Published private(set) var running = false
    @Published private(set) var stopping = false
    @Published private(set) var saving = false
    @Published private(set) var importing = false
    @Published private(set) var hasWaveform = false
    @Published private(set) var unsaved = false
    @Published private(set) var recordTitle = "开始录制"
    @Published private(set) var recordEnabled = false
    @Published private(set) var saveEnabled = false
    @Published private(set) var saveTitle = "保存"
    @Published private(set) var importTitle = "导入文件"
    @Published private(set) var importEnabled = true
    @Published private(set) var controlsEnabled = true
    @Published var exportFormat: RecordingFormat = .wav
    @Published private(set) var summary = "未连接输入设备"
    @Published private(set) var summaryTooltip = ""
    @Published private(set) var details = "WAV    ·    CSV"
    @Published private(set) var statusText = "可直接拖入 WAV / CSV 文件，录制前请在主窗口选择输入设备"
    @Published private(set) var durationText = "00:00:00.000"
    @Published private(set) var channels: [RecordingChannelInfo] = []
    @Published private(set) var visibleCountText = "0 / 0"
    @Published private(set) var rangeLabel = ""
    @Published var timeUnit = "自动"
    @Published var amplitudeUnit = "FS"
    @Published private(set) var timelineMax = 0.0
    @Published var timelineValue = 0.0
    @Published private(set) var timelineVisible = false

    static let timeUnits = ["自动"] + MonitorData.times
    static let amplitudeUnits = MonitorData.units

    private var take: Recording?
    private var timer: Timer?
    private var sourceUID = ""
    private var sourceRate = 0
    private var sourceFrames = 0
    private var customChannels = false
    private var visibleFlags: [Bool] = []
    private var stopReason = ""
    private var cancelImportFlag: CancelFlag?
    private var cancelSaveFlag: CancelFlag?
    private var movingTimeline = false
    private var lastSourceSelection: [Int] = []
    private(set) var closed = false

    init(model: AppModel) {
        self.model = model
        plotHandle.onViewChanged = { [weak self] in self?.plotViewChanged() }
        selectedChannels = model.inputChannels.isEmpty ? [0] : model.inputChannels
        refreshSource()
        let t = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        updateControls()
        plotHandle.view?.setUnits(time: timeUnit, amplitude: amplitudeUnit)
    }

    deinit {
        timer?.invalidate()
    }

    // MARK: Source tracking

    private func refreshSource() {
        guard let model = model else { return }
        let session = model.inputSession
        let uid = session?.uid ?? ""
        let rate = session.map { Int($0.rate) } ?? 0
        let frames = session?.frames ?? 0
        let names = session?.recorder.names ?? []
        let changed = uid != sourceUID || rate != sourceRate || frames != sourceFrames
        if changed {
            if running && !stopping {
                stopRecording(reason: "输入设备或设置已更改，录制已停止。")
            }
            sourceUID = uid
            sourceRate = rate
            sourceFrames = frames
            customChannels = false
            trackNames = names
            let preferred = model.inputChannels.isEmpty ? [0] : model.inputChannels
            selectedChannels = preferred.filter { $0 < names.count }
            if selectedChannels.isEmpty && !names.isEmpty { selectedChannels = [0] }
            updateControls()
        } else if !customChannels && !running && !stopping {
            let preferred = model.inputChannels.isEmpty ? [0] : model.inputChannels
            let filtered = preferred.filter { $0 < names.count }
            if !filtered.isEmpty && filtered != selectedChannels {
                selectedChannels = filtered
                updateControls()
            }
        }
    }

    func setSelectedChannels(_ channels: [Int]) {
        guard !running && !stopping && !saving && !importing else { return }
        selectedChannels = Array(Set(channels.filter { $0 >= 0 && $0 < trackNames.count })).sorted().prefix(16).map { $0 }
        customChannels = true
        updateControls()
    }

    // MARK: Controls state

    private func updateControls() {
        let sessionAvailable = model?.inputSession != nil
        sourceAvailable = sessionAvailable
        let ready = sessionAvailable && !selectedChannels.isEmpty
        let wave = !running && !stopping && (take?.frames ?? 0) > 0
        hasWaveform = wave
        recordTitle = stopping ? "正在停止" : (running ? "停止录制" : "开始录制")
        recordEnabled = !saving && !importing && !stopping && (running || ready)
        saveEnabled = wave && !importing && !running
        saveTitle = saving ? "取消" : "保存"
        importTitle = importing ? "取消导入" : "导入文件"
        importEnabled = !running && !saving
        controlsEnabled = !running && !stopping && !saving && !importing
        if let rec = take, wave || running {
            summary = (rec.imported ? "已导入    ·    " : (wave ? "已录制    ·    " : "")) +
                "\(rec.device)    /    \(Self.grouped(rec.rate)) Hz    /    \(rec.count) 路    ·    CH \(rec.channels.map { String($0 + 1) }.joined(separator: ", "))"
            summaryTooltip = summary
        } else if let session = model?.inputSession {
            summary = "\(session.name)    /    \(Self.grouped(Int(session.rate))) Hz    /    已选 \(selectedChannels.count) 路"
            summaryTooltip = summary
            details = "WAV    ·    CSV"
        } else {
            summary = "未连接输入设备"
            summaryTooltip = summary
            details = "WAV    ·    CSV"
        }
    }

    static func grouped(_ value: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = ","
        return f.string(from: NSNumber(value: value)) ?? String(value)
    }

    // MARK: Timer

    private func tick() {
        if closed { return }
        refreshSource()
        guard running, let rec = take else { return }
        updateDuration(rec)
        if rec.overflowed {
            stopRecording(reason: rec.warning ?? "已达到单个 WAV 文件的大小上限。")
        }
    }

    private func updateDuration(_ rec: Recording) {
        let seconds = Double(rec.frames) / Double(max(1, rec.rate))
        let ms = Int((seconds * 1000).rounded())
        let h = ms / 3_600_000, m = (ms / 60_000) % 60, s = (ms / 1000) % 60, milli = ms % 1000
        durationText = String(format: "%02d:%02d:%02d.%03d", h, m, s, milli)
        details = String(format: "%.2f MiB    ·    %@", Double(rec.frames * rec.count * 4) / 1_048_576.0, rec.sampleFormatLabel)
    }

    // MARK: Recording

    func toggleRecord() {
        if running {
            stopRecording(reason: "")
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        guard let model = model, let session = model.inputSession, !saving, !importing, !stopping, !running else { return }
        if unsaved && !confirmDiscard("开始新录制") { return }
        let chosen = selectedChannels.filter { $0 < session.inputCount }
        guard !chosen.isEmpty else {
            statusText = "无法开始录制。请选择 1 至 16 路输入通道。"
            updateControls()
            return
        }
        let rec = Recording(device: session.name, rate: Int(session.rate), channels: chosen,
                            formats: [SampleFormat](repeating: .float32, count: chosen.count), imported: false)
        take = rec
        plotHandle.view?.showRecording(nil)
        plotViewChanged()
        populateChannels(rec)
        hasWaveform = false
        unsaved = false
        stopReason = ""
        running = true
        stopping = false
        session.recorder.active = rec
        model.recorderRunning = true
        statusText = "录制中    ·    关闭信号输出不会中断录制"
        updateControls()
        updateDuration(rec)
    }

    private func stopRecording(reason: String) {
        guard running, !stopping else { return }
        stopping = true
        stopReason = reason
        if let session = model?.inputSession, session.recorder.active === take {
            session.recorder.active = nil
        }
        take?.terminate()
        updateControls()
        guard let rec = take else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.06) {
            rec.finalize()
            DispatchQueue.main.async { [weak self] in
                self?.finishStop(rec)
            }
        }
    }

    private func finishStop(_ rec: Recording) {
        guard take === rec else { return }
        running = false
        stopping = false
        model?.recorderRunning = false
        let wave = rec.frames > 0
        unsaved = wave
        if wave {
            populateChannels(rec)
            plotHandle.view?.showRecording(rec)
            plotViewChanged()
            updateDuration(rec)
        }
        if let warning = rec.warning {
            statusText = warning
        } else if !stopReason.isEmpty {
            statusText = stopReason
        } else if wave {
            statusText = "未保存    ·    双击自动适配周期，滚轮缩放 X/Y，Ctrl 仅 Y，Shift 仅 X，左键拖动平移"
        } else {
            statusText = "未收到输入数据，请检查连接。"
        }
        stopReason = ""
        updateControls()
    }

    // MARK: Channels / zoom summary

    private func populateChannels(_ rec: Recording) {
        let maxs = rec.maximums
        channels = rec.channels.enumerated().map { index, ch in
            let peak = index < maxs.count ? maxs[index] : 0
            let text = peak > 0 ? String(format: "%.1f dBFS", 20 * log10(peak)) : "−∞ dBFS"
            return RecordingChannelInfo(id: ch, channel: ch, rowIndex: index, peakText: text, visible: true)
        }
        visibleFlags = [Bool](repeating: true, count: rec.count)
        visibleCountText = "\(rec.count) / \(rec.count)"
        plotHandle.view?.setVisible(visibleFlags)
    }

    func toggleChannel(_ rowIndex: Int) {
        guard rowIndex >= 0 && rowIndex < channels.count else { return }
        channels[rowIndex].visible.toggle()
        applyVisibility()
    }

    func showAllChannels() {
        for i in channels.indices { channels[i].visible = true }
        applyVisibility()
    }

    func hideAllChannels() {
        for i in channels.indices { channels[i].visible = false }
        applyVisibility()
    }

    private func applyVisibility() {
        visibleFlags = channels.map { $0.visible }
        visibleCountText = "\(visibleFlags.filter { $0 }.count) / \(visibleFlags.count)"
        plotHandle.view?.setVisible(visibleFlags)
    }

    private func plotViewChanged() {
        guard let view = plotHandle.view, let rec = take, rec.frames > 0 else {
            timelineVisible = false
            rangeLabel = ""
            return
        }
        let span = view.spanFrames
        let maxValue = max(0, Double(rec.frames) - span)
        timelineMax = maxValue
        timelineVisible = maxValue > 0
        if !movingTimeline {
            timelineValue = min(max(view.firstFrame, 0), maxValue)
        }
        rangeLabel = "\(view.timeRangeText)    ·    Y ×\(String(format: "%.4g", view.gain))"
    }

    func seekTimeline(_ value: Double) {
        movingTimeline = true
        timelineValue = value
        plotHandle.view?.move(first: value)
        movingTimeline = false
    }

    // MARK: Plot commands / units

    func resetView() { plotHandle.view?.reset() }
    func resetAmplitude() { plotHandle.view?.resetAmplitude() }

    func setTimeUnit(_ unit: String) {
        timeUnit = unit
        plotHandle.view?.setUnits(time: unit, amplitude: amplitudeUnit)
        plotViewChanged()
    }

    func setAmplitudeUnit(_ unit: String) {
        amplitudeUnit = unit
        plotHandle.view?.setUnits(time: timeUnit, amplitude: unit)
        plotViewChanged()
    }

    // MARK: Import

    func chooseAndImport() {
        if importing {
            cancelImportFlag?.cancel()
            statusText = "正在取消导入…"
            return
        }
        guard !running && !saving else { return }
        let panel = NSOpenPanel()
        panel.title = "导入录音文件"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        var types: [UTType] = [.commaSeparatedText]
        if let wav = UTType(filenameExtension: "wav") { types.insert(wav, at: 0) }
        panel.allowedContentTypes = types
        if panel.runModal() == .OK, let url = panel.url {
            importFile(url: url)
        }
    }

    func importFile(url: URL) {
        guard !running && !saving && !importing else { return }
        let ext = url.pathExtension.lowercased()
        guard ext == "wav" || ext == "csv" else {
            statusText = "请选择 WAV 或 AP Tool 导出的 CSV 文件。"
            return
        }
        if unsaved && !confirmDiscard("导入文件") { return }
        importing = true
        let flag = CancelFlag()
        cancelImportFlag = flag
        statusText = "正在导入文件…"
        updateControls()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Recording.importFile(url: url, progress: { p in
                DispatchQueue.main.async {
                    guard let self = self, self.importing, self.cancelImportFlag === flag else { return }
                    self.statusText = "正在导入    ·    \(p)%"
                }
            }, cancelled: { flag.isCancelled }) }
            DispatchQueue.main.async {
                self?.finishImport(result: result, flag: flag, path: url.path)
            }
        }
    }

    private func finishImport(result: Result<Recording, Error>, flag: CancelFlag, path: String) {
        importing = false
        if cancelImportFlag === flag { cancelImportFlag = nil }
        switch result {
        case .success(let audio):
            if flag.isCancelled {
                statusText = "已取消导入。"
                updateControls()
                return
            }
            let previous = take
            take = audio
            unsaved = false
            exportFormat = audio.originalFormat
            channels = []
            populateChannels(audio)
            plotHandle.view?.showRecording(audio)
            plotViewChanged()
            updateDuration(audio)
            _ = previous
            statusText = audio.warning ?? "已导入 \(Self.grouped(audio.frames)) 帧    ·    \(path)"
            updateControls()
        case .failure(let error):
            if error is CancellationError || flag.isCancelled {
                statusText = "已取消导入。"
            } else {
                statusText = "导入失败。\(error.localizedDescription)"
            }
            updateControls()
        }
    }

    // MARK: Save

    func saveClick() {
        if saving {
            cancelSaveFlag?.cancel()
            statusText = "正在取消保存…"
            return
        }
        guard let rec = take, !running, !stopping, !importing, rec.frames > 0 else { return }
        let format = exportFormat
        let wav = format == .wav
        let panel = NSSavePanel()
        panel.title = wav ? "保存多通道录音" : "保存所有通道的原始采样数据"
        let suffix: String
        switch format {
        case .wav: suffix = ".wav"
        case .decimalCsv: suffix = "_dec.csv"
        case .hexCsv: suffix = "_hex.csv"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        panel.nameFieldStringValue = "APTool_\(formatter.string(from: rec.started))_\(rec.count)ch\(suffix)"
        panel.allowedContentTypes = [wav ? (UTType(filenameExtension: "wav") ?? .audio) : .commaSeparatedText]
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        var target = selected
        if target.pathExtension.isEmpty { target = target.appendingPathExtension(wav ? "wav" : "csv") }
        saveTo(url: target, format: format)
    }

    func saveTo(url: URL, format: RecordingFormat) {
        guard let rec = take, !running, !stopping, !saving else { return }
        saving = true
        let flag = CancelFlag()
        cancelSaveFlag = flag
        let kind = format == .wav ? "WAV" : "CSV"
        statusText = "正在保存 \(kind)…"
        updateControls()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                try rec.save(to: url, format: format, progress: { p in
                    DispatchQueue.main.async {
                        guard let self = self, self.saving, self.cancelSaveFlag === flag else { return }
                        self.statusText = "正在保存 \(kind)    ·    全部 \(rec.count) 路    ·    \(p)%"
                    }
                }, cancelled: { flag.isCancelled })
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.saving = false
                if self.cancelSaveFlag === flag { self.cancelSaveFlag = nil }
                switch result {
                case .success:
                    self.unsaved = false
                    self.statusText = "已保存    \(url.path)"
                case .failure(let error):
                    if error is CancellationError || flag.isCancelled {
                        self.statusText = "已取消保存，录音仍可重新导出。"
                    } else {
                        self.statusText = "保存失败，可重新选择位置。\(error.localizedDescription)"
                    }
                }
                self.updateControls()
            }
        }
    }

    // MARK: Confirmation / close

    private func confirmDiscard(_ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "当前录音尚未保存。确定要丢弃录音并\(action)吗？"
        alert.informativeText = ""
        alert.alertStyle = .warning
        alert.addButton(withTitle: "丢弃并\(action)")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func requestClose() -> Bool {
        if importing {
            cancelImportFlag?.cancel()
            return false
        }
        if saving {
            cancelSaveFlag?.cancel()
            return false
        }
        if running {
            if !stopping { stopRecording(reason: "已请求停止，录制结束后可保存或关闭窗口。") }
            statusText = "已请求停止，录制结束后可保存或关闭窗口。"
            return false
        }
        if stopping {
            statusText = "正在整理波形，请稍候关闭窗口。"
            return false
        }
        if unsaved && !confirmDiscard("关闭窗口") { return false }
        shutdown()
        return true
    }

    func windowClosed() {
        shutdown()
    }

    private func shutdown() {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        timer = nil
        cancelImportFlag?.cancel()
        cancelSaveFlag?.cancel()
        if let session = model?.inputSession, session.recorder.active === take {
            session.recorder.active = nil
        }
        take?.terminate()
        model?.recorderRunning = false
    }
}
