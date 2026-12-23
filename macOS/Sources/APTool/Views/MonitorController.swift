import Foundation
import SwiftUI
import APToolCore

enum MonitorKind {
    case scope, fft
}

struct MonitorChannelRow: Identifiable {
    let id: Int          // physical channel number
    let rowIndex: Int    // index in the main capture array (colour / trace index)
    let channel: Int
    let format: String
    var peak: Double?
}

final class MonitorController: ObservableObject {
    let kind: MonitorKind
    weak var model: AppModel?
    let plot = TracePlotHandle()

    // FFT settings
    @Published private(set) var fftAIndex = 7
    @Published private(set) var fftBIndex = 0
    @Published private(set) var fftCIndex = 0
    @Published private(set) var fftUnitIndex = 0
    // Scope settings
    @Published private(set) var scopeAIndex = 0
    @Published private(set) var scopeBIndex = 0
    @Published private(set) var scopeCIndex = 6
    // Shared
    @Published private(set) var paused = false
    @Published private(set) var hidden: Set<Int> = []
    @Published private(set) var channels: [MonitorChannelRow] = []
    @Published private(set) var infoText = "显示 0 / 0 路"
    @Published private(set) var channelTitle = "输入通道"
    @Published private(set) var stateText = ""
    @Published var interpolate = true {
        didSet { plot.interpolate = interpolate }
    }

    static let fftSizes = ["256", "512", "1K", "2K", "4K", "8K", "16K", "32K", "64K", "128K"]
    static let fftAxes = ["20–20k", "对数全频", "线性全频"]

    private var worker: MonitorData?
    private var lastFrame: Frame?
    private var busy = false
    private var timer: Timer?
    private var closed = false
    private var lastSignature: [ObjectIdentifier] = []
    private var lastRate: Double = 0

    init(kind: MonitorKind, model: AppModel) {
        self.kind = kind
        self.model = model
        let interval = kind == .fft ? 0.18 : 0.09
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refreshChannels(forceReset: true)
    }

    deinit {
        timer?.invalidate()
    }

    func stop() {
        closed = true
        timer?.invalidate()
        timer = nil
        worker = nil
    }

    var title: String { kind == .fft ? "FFT Spectrum Monitor" : "Scope Monitor" }
    var badge: String { kind == .fft ? "FFT" : "Scope" }
    var floatMode: Bool {
        kind == .fft ? fftUnitIndex == 1 : scopeBIndex == 4
    }

    // MARK: Settings changes

    func chooseFFTLength(_ index: Int) {
        if index != fftAIndex { fftAIndex = index; resetPlot() }
    }
    func chooseFFTWindow(_ index: Int) {
        if index != fftBIndex { fftBIndex = index; resetPlot() }
    }
    func chooseFFTAxis(_ index: Int) {
        if index != fftCIndex { fftCIndex = index; resetPlot() }
    }
    func chooseFFTUnit(_ index: Int) {
        if index != fftUnitIndex {
            fftUnitIndex = index
            relabel()
        }
    }
    func chooseScopeTimeUnit(_ index: Int) {
        if index != scopeAIndex {
            scopeAIndex = index
            relabel()
        }
    }
    func chooseScopeAmplitudeUnit(_ index: Int) {
        if index != scopeBIndex {
            scopeBIndex = index
            relabel()
        }
    }
    func chooseScopeDuration(_ index: Int) {
        if index != scopeCIndex { scopeCIndex = index; resetPlot() }
    }

    /// Redraws retained data with new labels without resetting the view or leaving pause.
    private func relabel() {
        updateInfoLabels()
        if let frame = lastFrame {
            present(frame)
        }
    }

    func togglePause() {
        paused.toggle()
    }

    func resetView() {
        plot.resetView()
    }

    func toggleChannel(_ channel: Int) {
        if hidden.contains(channel) { hidden.remove(channel) } else { hidden.insert(channel) }
        resetPlot()
    }

    func showAll() {
        hidden.removeAll()
        resetPlot()
    }

    func hideAll() {
        hidden = Set(channels.map { $0.channel })
        resetPlot()
    }

    // MARK: Channel list

    private func refreshChannels(forceReset: Bool = false) {
        guard let model = model else { return }
        let caps = model.captures
        let signature = caps.map { ObjectIdentifier($0) }
        let rate = caps.first?.rate ?? Double(model.inputRate)
        if !forceReset && signature == lastSignature && rate == lastRate { return }
        lastSignature = signature
        lastRate = rate
        channels = caps.enumerated().map { index, cap in
            MonitorChannelRow(id: cap.channel, rowIndex: index, channel: cap.channel,
                              format: cap.format.rawValue, peak: nil)
        }
        hidden = hidden.filter { channel in channels.contains { $0.channel == channel } }
        resetPlot()
    }

    private func updateInfoLabels() {
        let total = channels.count
        let visible = channels.filter { !hidden.contains($0.channel) }.count
        let show = floatMode
        channelTitle = show ? (kind == .fft ? "通道 · 频谱峰值" : "通道 · 采样峰值") : "输入通道"
        infoText = (show ? "Float32    ·    " : "") + "显示 \(visible) / \(total) 路"
        if !show {
            for i in channels.indices { channels[i].peak = nil }
        }
    }

    private func resetPlot() {
        guard let model = model else { return }
        worker = nil
        lastFrame = nil
        updateInfoLabels()
        let total = channels.count
        let visible = channels.filter { !hidden.contains($0.channel) }.count
        if total == 0 {
            stateText = ""
            plot.present(frame: nil, prompt: "请在主窗口选择输入设备和通道")
            return
        }
        if visible == 0 {
            stateText = ""
            plot.present(frame: nil, prompt: "已隐藏全部通道")
            return
        }
        let rate = model.captures.first?.rate ?? Double(max(1, model.inputRate))
        if kind == .fft {
            let data = MonitorData(fft: true, rate: rate, a: fftAIndex, b: fftBIndex, c: fftCIndex)
            worker = data
            let approximate = fftBIndex == 0
            stateText = (approximate ? "AP-Equiripple（近似）    ·    " : "") +
                "\(Format.plain(rate / 1000)) kHz     ·     \(data.size) 点     ·     分辨率 \(String(format: "%.3f", rate / Double(data.size))) Hz"
            plot.present(frame: nil, prompt: "等待 \(data.size) 个采样点…")
        } else {
            let data = MonitorData(fft: false, rate: rate, a: scopeAIndex, b: scopeBIndex, c: scopeCIndex)
            worker = data
            stateText = "\(Format.plain(rate / 1000)) kHz     ·     \(data.size) 采样点     ·     首个可见通道上升沿触发"
            plot.present(frame: nil, prompt: "等待 \(data.size) 个采样点…")
        }
        paused = false
        plot.resetView()
        updateInfoLabels()
    }

    // MARK: Frame loop

    private func tick() {
        guard !closed else { return }
        refreshChannels()
        guard let model = model, let worker = worker, !paused, !busy else { return }
        let caps = model.captures
        guard !caps.isEmpty else { return }
        var visible: [MonitorChannel] = []
        for row in channels where !hidden.contains(row.channel) {
            if row.rowIndex < caps.count {
                visible.append(MonitorChannel(source: caps[row.rowIndex], index: row.rowIndex))
            }
        }
        if visible.isEmpty { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let frame = worker.read(visible)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                guard !self.closed, !self.paused, self.worker === worker else { return }
                if let frame = frame { self.present(frame) }
            }
        }
    }

    private func present(_ frame: Frame) {
        var range = frame.range
        if kind == .fft {
            range.yUnit = fftUnitIndex == 0 ? "dBFS" : "Float"
        } else {
            range.xUnit = MonitorData.times[scopeAIndex]
            range.yUnit = MonitorData.units[scopeBIndex]
        }
        lastFrame = frame
        let adjusted = Frame(range: range, lines: frame.lines, maxAmplitude: frame.maxAmplitude)
        plot.present(frame: adjusted, prompt: "")
        let show = floatMode
        var peaks: [Int: Double] = [:]
        if show {
            for line in frame.lines { peaks[line.index] = line.peak }
        }
        for i in channels.indices {
            let row = channels[i]
            channels[i].peak = (show && !hidden.contains(row.channel)) ? peaks[row.rowIndex] : nil
        }
    }
}
