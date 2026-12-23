import AppKit
import SwiftUI
import APToolCore

/// Renders each window offscreen to PNG for layout verification (`APTool --snapshot`).
@MainActor
enum SnapshotRunner {
    private static let dir = "/tmp/aptool-snapshots"

    static func render<V: View>(_ view: V, size: CGSize, to name: String) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: "\(dir)/\(name)"))
        window.orderOut(nil)
        print("snapshot -> \(dir)/\(name) \(Int(rep.pixelsWide))x\(Int(rep.pixelsHigh))")
    }

    static func renderView(_ view: NSView, size: CGSize, to name: String) {
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: "\(dir)/\(name)"))
        window.orderOut(nil)
        print("snapshot-view -> \(dir)/\(name) \(Int(rep.pixelsWide))x\(Int(rep.pixelsHigh))")
    }

    static func selfTest() {
        print("SELFTEST begin")
        let model = AppModel()
        model.refreshDevices()
        guard let dev = model.devices.first(where: { $0.name.contains("Volt") && $0.hasInput && $0.hasOutput })
                ?? model.devices.first(where: { $0.hasInput && $0.hasOutput }) else {
            print("SELFTEST SKIP: no duplex device")
            return
        }
        print("SELFTEST device:", dev.name, dev.currentRate, dev.currentBuffer, dev.inputChannels.count, dev.outputChannels.count)
        model.selectInput(dev.uid)
        print("SELFTEST input:", model.statusText, "|", model.sourceName, "| channels", model.inputChannels)
        guard model.inputSessionExists, !model.inputChannels.isEmpty else {
            print("SELFTEST FAIL: input session not opened")
            return
        }
        model.selectOutput(dev.uid)
        print("SELFTEST output:", model.statusText, "| channels", model.outputChannels, "| rates", model.outputRates.count, "sizes", model.outputSizes.count)
        print("SELFTEST input names:", model.inputChannelNames.prefix(4).joined(separator: " | "))
        print("SELFTEST output names:", model.outputChannelNames.prefix(4).joined(separator: " | "))
        guard model.outputSessionExists, !model.outputChannels.isEmpty else {
            print("SELFTEST FAIL: output session not opened")
            return
        }
        model.setInputChannels([0, 1])
        model.setOutputChannels([0, 1])
        print("SELFTEST selected in", model.inputChannels, "out", model.outputChannels)
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        print("SELFTEST readings:", model.readings.map { r -> String in
            guard let r = r else { return "nil" }
            return String(format: "%.2f dBFS @ %.1f Hz ratio %.4g peak %.4g", r.level, r.frequency, r.ratio, r.peak)
        })
        model.metric = .thd
        model.thdUnit = "dB"
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        print("SELFTEST thd reading:", model.displayUnitLabel, model.readings.first.flatMap { $0 }?.level as Any)

        // Signal path: -120 dBFS is practically inaudible; verify output remains active and status updates.
        model.setMode(.sine)
        model.setSync(true)
        model.storeValue(channel: 0, parameter: .level, value: -120)
        model.togglePower(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        print("SELFTEST power:", model.power, "|", model.statusText, "| tone", model.outputSession != nil)
        model.togglePower(false)
        model.setSync(false)
        model.setMode(.constant)
        _ = model.commitConstant("C0000000")
        _ = model.commitConstant("xyz")
        model.setMode(.sine)

        // THD+N trend recording.
        model.metric = .thd
        model.thdUnit = "dB"
        let thdStarted = model.startThdRecording()
        print("SELFTEST thd start:", thdStarted, "recording", model.thdRecorder.isRecording, "can", model.canRecordThd)
        RunLoop.main.run(until: Date().addingTimeInterval(0.85))
        model.metric = .level
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        model.stopThdRecording()
        print("SELFTEST thd stop:", model.thdRecorder.isRecording, "series", model.thdRecorder.series.count, "samples", model.thdRecorder.sampleCount, String(format: "elapsed %.2f", model.thdRecorder.elapsed))

        // Scopes.
        let scope = MonitorController(kind: .scope, model: model)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        print("SELFTEST scope:", scope.stateText, "|", scope.infoText, "| channels", scope.channels.count)
        scope.stop()
        let fft = MonitorController(kind: .fft, model: model)
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        print("SELFTEST fft:", fft.stateText, "|", fft.infoText)
        fft.stop()

        // Live multi-channel recording window flow.
        let recorder = RecordingController(model: model)
        recorder.setSelectedChannels([0, 1])
        recorder.toggleRecord()
        print("SELFTEST record start:", recorder.running, recorder.recordTitle, recorder.statusText)
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        recorder.toggleRecord()
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        print("SELFTEST record stop:", recorder.running, recorder.hasWaveform, "channels", recorder.channels.count, recorder.statusText, recorder.durationText, recorder.rangeLabel)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("aptool-selftest-\(UUID().uuidString).wav")
        recorder.saveTo(url: tmp, format: .wav)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        print("SELFTEST record save:", recorder.statusText, FileManager.default.fileExists(atPath: tmp.path))
        try? FileManager.default.removeItem(at: tmp)
        recorder.windowClosed()

        // Latency window construction (does not start a loopback test).
        let latency = LatencyController(model: model)
        print("SELFTEST latency defaults:", latency.deviceName(uid: latency.outUID), latency.outChannelLabel(latency.outChannel), latency.outRate, latency.outFrames, "in", latency.inRate, latency.inFrames)
        _ = latency.requestClose()
        model.disposeAll()
        print("SELFTEST DONE")
    }

    static func run() {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.arguments.contains("--selftest") {
            selfTest()
            return
        }
        let model = AppModel()
        render(MainView(model: model), size: CGSize(width: 1180, height: 820), to: "main.png")
        let scope = MonitorController(kind: .scope, model: model)
        render(MonitorView(controller: scope), size: CGSize(width: 1220, height: 700), to: "scope.png")
        scope.stop()
        let fft = MonitorController(kind: .fft, model: model)
        render(MonitorView(controller: fft), size: CGSize(width: 1280, height: 720), to: "fft.png")
        fft.stop()
        let recording = RecordingController(model: model)
        render(RecordingView(controller: recording), size: CGSize(width: 1120, height: 740), to: "recording.png")
        recording.windowClosed()
        let latency = LatencyController(model: model)
        render(LatencyView(controller: latency), size: CGSize(width: 1320, height: 840), to: "latency.png")
        if ProcessInfo.processInfo.arguments.contains("--snapshot-demo") {
            renderDemo(model: model)
        }
        model.disposeAll()
    }

    static func renderDemo(model: AppModel) {
        // Meter with synthetic readings.
        let readings: [Reading?] = [
            Reading(level: -6.0206, frequency: 1000, ratio: 0.00012, clipped: false, peak: 0.5, sineEstimate: nil),
            Reading(level: -20.0, frequency: 999.8, ratio: 0.00134, clipped: false, peak: 0.1, sineEstimate: nil),
            Reading(level: 6.0206, frequency: 1000, ratio: 0.0, clipped: false, peak: 2.0, sineEstimate: nil),
            Reading(level: 1.942, frequency: 1000, ratio: 0.45, clipped: true, peak: 1.0, sineEstimate: 6.02),
            Reading(level: -80.0, frequency: .nan, ratio: .nan, clipped: false, peak: 0.0001, sineEstimate: nil)
        ]
        let meter = MeterView(channels: [0, 2, 5, 8, 11], readings: readings, unit: "dBFS", floating: true)
            .frame(width: 760, height: 520)
            .background(Color(hex: "#1A2330"))
        render(AnyView(meter), size: CGSize(width: 760, height: 520), to: "meter.png")

        // Scope plot with a 1 kHz sine.
        let size = 144
        let pad = ScopeInterpolation.padding
        let scopeView = TracePlotNSView()
        scopeView.interpolate = true
        var samples = [Double](repeating: 0, count: 2 * size + 1 + 2 * pad)
        let origin = pad + size / 2
        for i in 0..<samples.count {
            samples[i] = 0.5 * sin(2 * .pi * Double(i - origin) / 48.0)
        }
        let scopeRange = PlotRange(rate: 48000, fft: false, minX: 0, maxX: Double(size), log: false, xUnit: "ms", yUnit: "FS")
        let scopeFrame = Frame(range: scopeRange, lines: [Trace(index: 0, samples: samples, origin: Double(origin), peak: 0.5)],
                               maxAmplitude: 0.5)
        scopeView.update(frame: scopeFrame, prompt: "")
        renderView(scopeView, size: CGSize(width: 1000, height: 600), to: "scope-demo.png")

        // FFT plot with 1 kHz fundamental and harmonics.
        let fftSize = 16384
        let bins = fftSize / 2 + 1
        var spectrum = [Double](repeating: 1e-7, count: bins)
        for (freq, amp) in [(1000.0, 1.0), (2000.0, 0.01), (3000.0, 0.003), (5000.0, 0.001), (20000.0, 0.0001)] {
            let center = freq * Double(fftSize) / 48000.0
            let lo = max(0, Int(center) - 6), hi = min(bins - 1, Int(center) + 6)
            for i in lo...hi {
                let d = Double(i) - center
                spectrum[i] = max(spectrum[i], amp * exp(-(d * d) / 0.8))
            }
        }
        let fftRange = PlotRange(rate: 48000, fft: true, minX: 20, maxX: 20000, log: true, xUnit: "Hz", yUnit: "dBFS", dbDepth: 180)
        let fftFrame = Frame(range: fftRange,
                             lines: [
                                Trace(index: 0, samples: spectrum, origin: 0, peak: 1.0),
                                Trace(index: 1, samples: spectrum.map { $0 * 0.1 }, origin: 0, peak: 0.1)
                             ],
                             maxAmplitude: 1.0)
        let fftView = TracePlotNSView()
        fftView.update(frame: fftFrame, prompt: "")
        renderView(fftView, size: CGSize(width: 1000, height: 600), to: "fft-demo.png")

        // Recording waveform with two channels.
        let rate = 48000
        let frames = 4800
        let rec = Recording(device: "Volt 876", rate: rate, channels: [1, 3], formats: [.float32, .float32], imported: true)
        var ch0 = [Double](repeating: 0, count: frames)
        var ch1 = [Double](repeating: 0, count: frames)
        for i in 0..<frames {
            ch0[i] = 0.5 * sin(2 * .pi * 1000 * Double(i) / Double(rate))
            ch1[i] = 0.25 * sin(2 * .pi * 1000 * Double(i) / Double(rate) + .pi / 3)
        }
        rec.push([ch0, ch1])
        rec.finalize()
        let recView = RecordingPlotNSView()
        recView.amplitudeUnit = "FS"
        recView.showRecording(rec)
        renderView(recView, size: CGSize(width: 1050, height: 600), to: "recording-demo.png")
        recView.resetAmplitude()
        recView.reset()
        renderView(recView, size: CGSize(width: 1050, height: 600), to: "recording-full.png")

        // THD+N trend window with synthetic data, plus the main window on the THD+N page.
        let demoRec = ThdRecorder()
        demoRec.start(channels: [
            (id: 0, row: 0, name: "01    MIC/LINE/HI-Z 1"),
            (id: 1, row: 1, name: "02    MIC/LINE/HI-Z 2"),
            (id: 2, row: 2, name: "03    MIC/LINE 3")
        ])
        for i in 0...120 {
            let t = Double(i) * 0.15
            let a = -94 + 5 * sin(t * 0.9) + Double(i % 7) * 0.12
            let b = -82 + 3 * sin(t * 0.45 + 0.8) + Double(i % 5) * 0.08
            let c = -106 + 4 * cos(t * 0.6)
            demoRec.append(time: t, values: [a, b, c])
        }
        demoRec.stop()
        model.thdUnit = "dB"
        render(ThdTrendView(recorder: demoRec, model: model), size: CGSize(width: 1120, height: 680), to: "thd-trend.png")
        model.thdUnit = "%"
        render(ThdTrendView(recorder: demoRec, model: model), size: CGSize(width: 1120, height: 680), to: "thd-trend-percent.png")
        model.thdUnit = "ppm"
        render(ThdTrendView(recorder: demoRec, model: model), size: CGSize(width: 1120, height: 680), to: "thd-trend-ppm.png")
        model.thdUnit = "dB"
        model.metric = .thd
        render(MainView(model: model), size: CGSize(width: 1180, height: 820), to: "main-thd.png")
        model.metric = .level

        let hoverView = ThdTrendPlotNSView()
        hoverView.update(recorder: demoRec, unit: "dB")
        hoverView.showHoverForSnapshot(NSPoint(x: 520, y: 260))
        renderView(hoverView, size: CGSize(width: 900, height: 480), to: "thd-hover.png")

        // Latency curve.
        let reference = LatencyDsp.probe(rate: 48000, commonRate: 48000, code: nil, level: 0)
        let start = 24000
        var audio = [Double](repeating: 0, count: start + 48000 + reference.count + 1000)
        for (i, v) in reference.enumerated() { audio[start + 240 + i] = 0.5 * v }
        if let match = try? LatencyDsp.analyze(audio: audio, start: start, rate: 48000, reference: reference) {
            render(AnyView(LatencyCurveView(match: match).frame(width: 340, height: 150).background(Color(hex: "#1A2330"))),
                   size: CGSize(width: 340, height: 150), to: "latency-curve.png")
        }
    }
}
