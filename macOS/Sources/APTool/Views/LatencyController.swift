import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import APToolCore

struct LatencyResultEntry {
    var row: LatencyRow
    var match: LatencyMatch?
}

@MainActor
final class LatencyController: ObservableObject {
    weak var model: AppModel?
    private(set) var log: LatencyLog
    private(set) var saveError = false
    var onReadyToClose: (() -> Void)?

    @Published private(set) var devices: [LatencyDevice] = []
    @Published private(set) var groupCount = 1
    @Published private(set) var selectedGroup = 0

    // Current group settings
    @Published private(set) var outUID = ""
    @Published private(set) var outChannel = 0
    @Published private(set) var outRate = 0
    @Published private(set) var outFrames = 0
    @Published private(set) var inUID = ""
    @Published private(set) var inChannel = 0
    @Published private(set) var inRate = 0
    @Published private(set) var inFrames = 0

    @Published private(set) var repeats = 1
    @Published private(set) var level = -6
    @Published private(set) var waitText = "20"
    @Published private(set) var busy = false
    @Published private(set) var statusText = "开始后关闭常规信号输出。测试结束会尝试恢复原采样率和缓冲区，信号输出保持关闭。"
    @Published private(set) var meterText = ""
    @Published private(set) var resultRows: [LatencyRow] = []
    @Published private(set) var lastMatch: LatencyMatch?
    @Published private(set) var history: [LatencyRow] = []

    private var choices: [LatencyChoice] = []
    private var outRateSel: [Int] = []
    private var outFramesSel: [Int] = []
    private var inRateSel: [Int] = []
    private var inFramesSel: [Int] = []
    private var resultsByGroup: [Int: [LatencyResultEntry]] = [:]
    private var loading = false
    private var cancelRequested = false
    private var closeAfterStop = false

    static let repeatChoices = [1, 3, 5, 10]
    static let levelChoices: [Int] = (0..<15).map { -48 + 3 * $0 }

    init(model: AppModel) {
        self.model = model
        devices = AudioDevices.list().map { LatencyDevice(info: $0) }
        var loaded = LatencyLog.load()
        if loaded.count < 1 || loaded.count > 10 { loaded = LatencyLog() }
        log = loaded
        history = log.rows
        waitText = String(log.wait)
        groupCount = log.count
        choices = log.choices
        if choices.isEmpty || (choices[0].output.isEmpty && choices[0].input.isEmpty) {
            var out = !model.outputUID.isEmpty ? model.outputUID : (!model.inputUID.isEmpty ? model.inputUID : "")
            var input = !model.inputUID.isEmpty ? model.inputUID : out
            if out.isEmpty || input.isEmpty {
                if let duplex = devices.first(where: { !$0.outputs.isEmpty && !$0.inputs.isEmpty }) {
                    out = duplex.uid
                    input = duplex.uid
                } else {
                    if out.isEmpty { out = devices.first(where: { !$0.outputs.isEmpty })?.uid ?? "" }
                    if input.isEmpty { input = devices.first(where: { !$0.inputs.isEmpty })?.uid ?? "" }
                }
            }
            choices = [LatencyChoice(output: out, outIndex: 0, input: input, inIndex: 0)]
        }
        ensureChoices()
        for i in 0..<groupCount { initGroupDefaults(i) }
        loading = true
        loadGroup(0, restoreFields: true)
        loading = false
        saveLog(silent: true)
    }

    // MARK: Device helpers

    func device(uid: String) -> LatencyDevice? { devices.first { $0.uid == uid } }
    func deviceName(uid: String) -> String {
        uid.isEmpty ? AppModel.placeholder : (device(uid: uid)?.name ?? uid)
    }
    var outputDevices: [String] { devices.filter { !$0.outputs.isEmpty }.map { $0.uid } }
    var inputDevices: [String] { devices.filter { !$0.inputs.isEmpty }.map { $0.uid } }
    var outputOptions: [String] {
        var list = [""] + outputDevices
        if !outUID.isEmpty && !list.contains(outUID) { list.append(outUID) }
        return list
    }
    var inputOptions: [String] {
        var list = [""] + inputDevices
        if !inUID.isEmpty && !list.contains(inUID) { list.append(inUID) }
        return list
    }
    var outChannelOptions: [Int] {
        let count = device(uid: outUID)?.outputs.count ?? 0
        return Array(0..<max(1, count))
    }
    var inChannelOptions: [Int] {
        let count = device(uid: inUID)?.inputs.count ?? 0
        return Array(0..<max(1, count))
    }
    var outRateOptions: [Int] { device(uid: outUID)?.rates ?? [] }
    var outFrameOptions: [Int] { device(uid: outUID)?.sizes ?? [] }
    var inRateOptions: [Int] { device(uid: inUID)?.rates ?? [] }
    var inFrameOptions: [Int] { device(uid: inUID)?.sizes ?? [] }
    func outChannelLabel(_ index: Int) -> String {
        let labels = device(uid: outUID)?.outputs ?? []
        return index < labels.count ? labels[index] : "—"
    }
    func inChannelLabel(_ index: Int) -> String {
        let labels = device(uid: inUID)?.inputs ?? []
        return index < labels.count ? labels[index] : "—"
    }

    private func ensureChoices() {
        while choices.count < groupCount {
            let last = choices.last ?? LatencyChoice()
            let outCount = self.device(uid: last.output)?.outputs.count ?? 1
            let inCount = self.device(uid: last.input)?.inputs.count ?? 1
            choices.append(LatencyChoice(output: last.output,
                                         outIndex: outCount > 0 ? (last.outIndex + 1) % outCount : 0,
                                         input: last.input,
                                         inIndex: inCount > 0 ? (last.inIndex + 1) % inCount : 0))
        }
        while outRateSel.count < groupCount { outRateSel.append(0) }
        while outFramesSel.count < groupCount { outFramesSel.append(0) }
        while inRateSel.count < groupCount { inRateSel.append(0) }
        while inFramesSel.count < groupCount { inFramesSel.append(0) }
    }

    private func initGroupDefaults(_ index: Int) {
        let c = choices[index]
        if let d = device(uid: c.output) {
            if outRateSel[index] == 0 || !d.rates.contains(outRateSel[index]) { outRateSel[index] = d.rate }
            if outFramesSel[index] == 0 || !d.sizes.contains(outFramesSel[index]) { outFramesSel[index] = d.frames }
            if c.outIndex < 0 || c.outIndex >= d.outputs.count {
                choices[index].outIndex = 0
            }
        }
        if let d = device(uid: c.input) {
            if inRateSel[index] == 0 || !d.rates.contains(inRateSel[index]) { inRateSel[index] = d.rate }
            if inFramesSel[index] == 0 || !d.sizes.contains(inFramesSel[index]) { inFramesSel[index] = d.frames }
            if c.inIndex < 0 || c.inIndex >= d.inputs.count {
                choices[index].inIndex = 0
            }
        }
    }

    private func saveCurrentToGroup() {
        guard selectedGroup >= 0 && selectedGroup < groupCount, !loading else { return }
        choices[selectedGroup] = LatencyChoice(output: outUID, outIndex: outChannel, input: inUID,
                                               inIndex: inChannel, outLabel: outChannelLabel(outChannel),
                                               inLabel: inChannelLabel(inChannel))
        outRateSel[selectedGroup] = outRate
        outFramesSel[selectedGroup] = outFrames
        inRateSel[selectedGroup] = inRate
        inFramesSel[selectedGroup] = inFrames
    }

    private func loadGroup(_ index: Int, restoreFields: Bool = true) {
        guard index >= 0 && index < groupCount else { return }
        selectedGroup = index
        let c = choices[index]
        outUID = c.output
        inUID = c.input
        if let d = device(uid: outUID) {
            outChannel = min(max(c.outIndex, 0), max(0, d.outputs.count - 1))
            outRate = outRateSel[index] != 0 ? outRateSel[index] : d.rate
            outFrames = outFramesSel[index] != 0 ? outFramesSel[index] : d.frames
            if !d.rates.contains(outRate) { outRate = d.rate }
            if !d.sizes.contains(outFrames) { outFrames = d.frames }
        } else {
            outChannel = max(0, c.outIndex)
            outRate = outRateSel[index]
            outFrames = outFramesSel[index]
        }
        if let d = device(uid: inUID) {
            inChannel = min(max(c.inIndex, 0), max(0, d.inputs.count - 1))
            inRate = inRateSel[index] != 0 ? inRateSel[index] : d.rate
            inFrames = inFramesSel[index] != 0 ? inFramesSel[index] : d.frames
            if !d.rates.contains(inRate) { inRate = d.rate }
            if !d.sizes.contains(inFrames) { inFrames = d.frames }
        } else {
            inChannel = max(0, c.inIndex)
            inRate = inRateSel[index]
            inFrames = inFramesSel[index]
        }
    }

    // MARK: User changes

    func setOutDevice(_ uid: String) {
        guard !busy else { return }
        saveCurrentToGroup()
        outUID = uid
        if let d = device(uid: uid) {
            outChannel = 0
            outRate = d.rate
            outFrames = d.frames
            if inUID.isEmpty && !d.inputs.isEmpty {
                inUID = uid
                inChannel = 0
                inRate = d.rate
                inFrames = d.frames
            }
        } else {
            outChannel = 0
            outRate = 0
            outFrames = 0
        }
        saveCurrentToGroup()
        saveLog()
        resetResults()
    }

    func setInDevice(_ uid: String) {
        guard !busy else { return }
        saveCurrentToGroup()
        inUID = uid
        if let d = device(uid: uid) {
            inChannel = 0
            inRate = d.rate
            inFrames = d.frames
            if outUID.isEmpty && !d.outputs.isEmpty {
                outUID = uid
                outChannel = 0
                outRate = d.rate
                outFrames = d.frames
            }
        } else {
            inChannel = 0
            inRate = 0
            inFrames = 0
        }
        saveCurrentToGroup()
        saveLog()
        resetResults()
    }

    func setOutChannel(_ value: Int) {
        guard !busy else { return }
        outChannel = value
        saveCurrentToGroup()
        saveLog()
        resetResults()
    }

    func setInChannel(_ value: Int) {
        guard !busy else { return }
        inChannel = value
        saveCurrentToGroup()
        saveLog()
        resetResults()
    }

    func setOutRate(_ value: Int) {
        guard !busy else { return }
        outRate = value
        saveCurrentToGroup()
    }

    func setOutFrames(_ value: Int) {
        guard !busy else { return }
        outFrames = value
        saveCurrentToGroup()
    }

    func setInRate(_ value: Int) {
        guard !busy else { return }
        inRate = value
        saveCurrentToGroup()
    }

    func setInFrames(_ value: Int) {
        guard !busy else { return }
        inFrames = value
        saveCurrentToGroup()
    }

    func setRepeats(_ value: Int) {
        guard !busy else { return }
        repeats = value
        resetResults()
    }

    func setLevel(_ value: Int) {
        guard !busy else { return }
        level = value
        resetResults()
    }

    func setWaitText(_ text: String) {
        waitText = text.filter { $0.isNumber }
    }

    func setGroupCount(_ count: Int) {
        guard !busy else { return }
        saveCurrentToGroup()
        let clamped = min(max(count, 1), 10)
        groupCount = clamped
        log.count = clamped
        ensureChoices()
        for i in 0..<clamped { initGroupDefaults(i) }
        loadGroup(min(selectedGroup, clamped - 1))
        resetResults()
        saveLog()
    }

    func selectGroup(_ index: Int) {
        guard !busy, index >= 0 && index < groupCount, index != selectedGroup else { return }
        saveCurrentToGroup()
        loadGroup(index)
        resetResults()
    }

    func refreshDevices() {
        guard !busy else { return }
        devices = AudioDevices.list().map { LatencyDevice(info: $0) }
        for i in 0..<groupCount { initGroupDefaults(i) }
        loadGroup(selectedGroup)
        resetResults()
        statusText = "已刷新设备列表"
    }

    private func resetResults() {
        resultsByGroup.removeAll()
        resultRows = []
        lastMatch = nil
    }

    // MARK: Log

    private func saveLog(silent: Bool = false) {
        if let wait = Int(waitText), wait >= 0 { log.wait = wait }
        log.count = groupCount
        log.choices = Array(choices.prefix(groupCount))
        log.rows = history
        do {
            try log.save()
        } catch {
            saveError = true
            if !silent { statusText = "无法保存本地记录，请导出 CSV" }
        }
    }

    var historyTitle: String { "测量记录   ·   \(history.count) / 500" }

    // MARK: Routes

    private func buildRoutes() throws -> [LatencyRoute] {
        var routes: [LatencyRoute] = []
        for i in 0..<groupCount {
            let c = choices[i]
            guard let oInfo = device(uid: c.output), !c.output.isEmpty else {
                throw AudioEngineError.message("请确认第 \(i + 1) 组的输出设备")
            }
            guard let iInfo = device(uid: c.input), !c.input.isEmpty else {
                throw AudioEngineError.message("请确认第 \(i + 1) 组的回传输入设备")
            }
            guard c.outIndex >= 0 && c.outIndex < oInfo.outputs.count else {
                throw AudioEngineError.message("请确认第 \(i + 1) 组的输出通道")
            }
            guard c.inIndex >= 0 && c.inIndex < iInfo.inputs.count else {
                throw AudioEngineError.message("请确认第 \(i + 1) 组的输入通道")
            }
            var od = oInfo, id = iInfo
            od.rate = outRateSel[i] != 0 ? outRateSel[i] : oInfo.rate
            od.frames = outFramesSel[i] != 0 ? outFramesSel[i] : oInfo.frames
            id.rate = inRateSel[i] != 0 ? inRateSel[i] : iInfo.rate
            id.frames = inFramesSel[i] != 0 ? inFramesSel[i] : iInfo.frames
            routes.append(LatencyRoute(group: i + 1,
                                       out: LatencyPort(device: od, channel: c.outIndex, input: false),
                                       input: LatencyPort(device: id, channel: c.inIndex, input: true)))
        }
        return routes
    }

    // MARK: Measurement

    func start(auto: Bool) async {
        guard !busy, let model = model else { return }
        if model.recorderRunning {
            statusText = "请先停止录制，再开始往返延迟测试。"
            return
        }
        model.stopThdRecording(reason: "往返延迟测试已开始，录制已停止。")
        let wait: Int
        let plan: [[LatencyRoute]]
        do {
            if auto {
                guard let w = Int(waitText), w >= 0 else {
                    throw AudioEngineError.message("切换后等待需为非负整数毫秒")
                }
                wait = w
            } else {
                wait = 0
            }
            saveCurrentToGroup()
            let routes = try buildRoutes()
            plan = try LatencyRoute.plan(routes, auto: auto)
        } catch {
            statusText = error.localizedDescription
            return
        }
        busy = true
        cancelRequested = false
        closeAfterStop = false
        model.togglePower(false)
        model.latencyBusy = true
        resultsByGroup.removeAll()
        resultRows = []
        lastMatch = nil
        meterText = ""
        saveLog()

        let involved = Array(Set(plan.flatMap { $0.flatMap { [$0.out.device.uid, $0.input.device.uid] } }))
        var originals: [String: LatencyDevice] = [:]
        for uid in involved {
            if let d = model.currentLatencyDevice(uid: uid) { originals[uid] = d }
        }
        let batch = UUID().uuidString
        var total = 0, valid = 0
        var fatal: String? = nil

        outer: for (j, step) in plan.enumerated() {
            if cancelRequested { break }
            let title = auto ? "自动测试  \(j + 1) / \(plan.count)   ·   \(step[0].input.device.rate) Hz" : "手动测量"
            statusText = title + "   ·   正在确认设备"
            var stepDevices: [String: LatencyDevice] = [:]
            for route in step {
                stepDevices[route.out.device.uid] = route.out.device
                stepDevices[route.input.device.uid] = route.input.device
            }
            var errors: [String: String] = [:]
            var current: [String: LatencyDevice] = [:]
            for (uid, target) in stepDevices {
                if cancelRequested { break }
                do {
                    let session = try model.configureDeviceForLatency(uid: uid, rate: target.rate, frames: target.frames)
                    current[uid] = LatencyDevice(session: session)
                } catch {
                    errors[uid] = error.localizedDescription
                }
            }
            if cancelRequested { break }
            if auto && wait > 0 {
                statusText = title + "   ·   等待 \(wait) ms"
                try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000)
                if cancelRequested { break }
            }
            for uid in stepDevices.keys where errors[uid] == nil {
                if let session = model.sessionForUID(uid) { current[uid] = LatencyDevice(session: session) }
            }
            var active: [LatencyRoute] = []
            var missed: [LatencyRow] = []
            for route in step {
                do {
                    guard let od = current[route.out.device.uid] else {
                        throw AudioEngineError.message(errors[route.out.device.uid] ?? "输出设备未就绪")
                    }
                    guard let id = current[route.input.device.uid] else {
                        throw AudioEngineError.message(errors[route.input.device.uid] ?? "输入设备未就绪")
                    }
                    let or = try route.out.resolve(od)
                    let ir = try route.input.resolve(id)
                    active.append(LatencyRoute(group: route.group, out: or, input: ir))
                } catch {
                    missed.append(LatencyRow.from(route: route, batch: batch, round: 1, auto: auto,
                                                  level: level, match: nil, error: "未测 · " + error.localizedDescription))
                }
            }
            if !missed.isEmpty {
                commit(rows: missed, matches: Array(repeating: nil, count: missed.count))
                total += missed.count
            }
            if active.isEmpty { continue }
            let repeatsCount = auto ? 1 : repeats
            for roundIndex in 1...repeatsCount {
                if cancelRequested { break outer }
                statusText = title + "   ·   第 \(roundIndex) / \(repeatsCount) 轮   ·   正在收发"
                let round = LatencyRound(routes: active, level: level)
                do {
                    try await capture(round: round, model: model)
                    for uid in round.streams.keys {
                        guard let session = model.sessionForUID(uid) else {
                            throw AudioEngineError.message("设备已断开")
                        }
                        let now = LatencyDevice(session: session)
                        if let was = current[uid] {
                            if now.rate != was.rate || now.frames != was.frames ||
                                now.inputs != was.inputs || now.outputs != was.outputs {
                                throw AudioEngineError.message("设备参数已变化")
                            }
                        }
                    }
                } catch {
                    if cancelRequested { break outer }
                    let rows = active.map {
                        LatencyRow.from(route: $0, batch: batch, round: roundIndex, auto: auto,
                                        level: level, match: nil, error: "中断 · " + error.localizedDescription)
                    }
                    commit(rows: rows, matches: Array(repeating: nil, count: rows.count))
                    total += rows.count
                    fatal = error.localizedDescription
                    break outer
                }
                statusText = title + "   ·   正在分析回传"
                let analyzed: [(LatencyRoute, LatencyMatch?, String?)] = await Task.detached(priority: .userInitiated) {
                    active.map { route in
                        do { return (route, try round.analyze(route), nil) }
                        catch { return (route, nil, error.localizedDescription) }
                    }
                }.value
                var rows: [LatencyRow] = []
                var matches: [LatencyMatch?] = []
                for (route, match, error) in analyzed {
                    rows.append(LatencyRow.from(route: route, batch: batch, round: roundIndex, auto: auto,
                                                level: level, match: match, error: error ?? ""))
                    matches.append(match)
                }
                commit(rows: rows, matches: matches)
                total += rows.count
                valid += rows.filter { $0.samples != nil }.count
                if cancelRequested { break outer }
            }
        }

        statusText = "正在恢复设备…"
        model.finishLatencyTest(originals: originals)
        busy = false
        model.latencyBusy = false
        meterText = ""
        let restoreError = model.driverError
        if cancelRequested {
            statusText = "已停止，保留已完成记录   ·   已恢复设备设置，常规输出保持关闭"
        } else if let fatal = fatal {
            statusText = "测试中断 · \(fatal)   ·   已恢复设备设置，常规输出保持关闭"
        } else {
            statusText = "测试完成   ·   有效 \(valid) / \(total)   ·   已恢复设备设置，常规输出保持关闭"
        }
        if !restoreError.isEmpty { statusText += "   ·   " + restoreError }
        if saveError { statusText += "   ·   本地记录未保存，请导出 CSV" }
        saveLog(silent: true)
        if closeAfterStop { onReadyToClose?() }
    }

    private func capture(round: LatencyRound, model: AppModel) async throws {
        let streams = round.streams
        var running = false
        let started = Date()
        do {
            for (uid, stream) in streams {
                guard let session = model.sessionForUID(uid) else {
                    throw AudioEngineError.message("设备未就绪")
                }
                session.test = stream
            }
            while true {
                try await Task.sleep(nanoseconds: 20_000_000)
                if cancelRequested { throw CancellationError() }
                var broken = false
                for (uid, stream) in streams {
                    if stream.broken { broken = true; break }
                    if let session = model.sessionForUID(uid), session.isInterrupted { broken = true; break }
                }
                if broken || Date().timeIntervalSince(started) > 14 {
                    throw AudioEngineError.message("音频流中断或超时，请检查设备和缓冲区")
                }
                if !running && streams.values.allSatisfy({ $0.armed }) {
                    for stream in streams.values { stream.ready = true }
                    running = true
                }
                let peak = streams.values.map { $0.peak }.max() ?? 0
                meterText = String(format: "输入峰值   %.1f dBFS", LatencyDsp.db(Double(peak)))
                if streams.values.allSatisfy({ $0.done }) { break }
            }
        } catch {
            for uid in streams.keys { model.sessionForUID(uid)?.test = nil }
            throw error
        }
        for uid in streams.keys { model.sessionForUID(uid)?.test = nil }
    }

    func cancel() {
        guard busy else { return }
        cancelRequested = true
        statusText = "正在停止并恢复设备…"
    }

    private func commit(rows: [LatencyRow], matches: [LatencyMatch?]) {
        for (index, row) in rows.enumerated() {
            let group = row.group
            if resultsByGroup[group] == nil || row.auto || row.round == 1 {
                resultsByGroup[group] = []
            }
            resultsByGroup[group, default: []].append(LatencyResultEntry(row: row, match: index < matches.count ? matches[index] : nil))
            if let match = index < matches.count ? matches[index] : nil, match.samples != nil {
                lastMatch = match
            }
        }
        log.add(rows)
        history = log.rows
        saveLog()
        rebuildResultRows()
    }

    private func rebuildResultRows() {
        var flat: [LatencyRow] = []
        for group in resultsByGroup.keys.sorted() {
            flat.append(contentsOf: resultsByGroup[group]!.map { $0.row })
        }
        resultRows = flat
    }

    // MARK: History actions

    func clearHistory() {
        guard !busy, !history.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "确定清除全部 \(history.count) 条延迟测量记录吗？"
        alert.informativeText = "测试设置和已导出的 CSV 文件将保留。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            let previous = history
            log.rows = []
            try log.save()
            history = []
            resultsByGroup.removeAll()
            resultRows = []
            lastMatch = nil
            saveError = false
            statusText = "已清除全部延迟测量记录"
            _ = previous
        } catch {
            log.rows = history
            statusText = "清除失败，已保留原记录。\(error.localizedDescription)"
        }
    }

    func exportCSV() {
        guard !busy, !history.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = "导出延迟记录"
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "AudioLatency-\(formatter.string(from: Date())).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.pathExtension.isEmpty { url = url.appendingPathExtension("csv") }
        do {
            var data = Data([0xEF, 0xBB, 0xBF])
            log.rows = history
            data.append(log.csv().data(using: .utf8)!)
            try data.write(to: url, options: .atomic)
            statusText = "已导出 \(url.path)"
        } catch {
            statusText = error.localizedDescription
        }
    }

    func requestClose() -> Bool {
        if busy {
            cancelRequested = true
            closeAfterStop = true
            statusText = "正在停止并恢复设备…"
            return false
        }
        saveLog(silent: true)
        return true
    }

    func rowDetail(_ r: LatencyRow) -> String {
        let outMs = LatencyRow.value(r.outMs)
        let inMs = LatencyRow.value(r.inMs)
        return "\(r.pairText)\n\(r.rateText) kHz  ·  \(r.bufferText) 帧  ·  \(r.level) dBFS  ·  \(r.mode)\n输出报告 \(outMs) ms / \(r.outReport.map(String.init) ?? "—") 点     输入报告 \(inMs) ms / \(r.inReport.map(String.init) ?? "—") 点\n\(r.status)"
    }
}
