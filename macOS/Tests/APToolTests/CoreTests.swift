import XCTest
@testable import APToolCore

final class CoreTests: XCTestCase {
    func testAnalyzerSine() {
        let rate = 44100.0
        let analyzer = Analyzer(sampleRate: rate, format: .float64)
        let n = analyzer.size
        var x = [Double](repeating: 0, count: n)
        for i in 0..<n {
            x[i] = 0.5 * sin(2 * .pi * 1000 * Double(i) / rate)
        }
        let r = analyzer.measure(x)
        // Full-scale sine defines 0 dBFS, so a 0.5-amplitude sine reads -6.02 dBFS.
        XCTAssertEqual(r.level, -6.0206, accuracy: 0.05)
        XCTAssertEqual(r.frequency, 1000.0, accuracy: 0.05)
        XCTAssertLessThan(r.ratio, 1e-5)
        XCTAssertFalse(r.clipped)
        XCTAssertNil(r.sineEstimate)
    }

    func testAnalyzerSquareTHD() {
        let rate = 48000.0
        let analyzer = Analyzer(sampleRate: rate)
        let n = analyzer.size
        var x = [Double](repeating: 0, count: n)
        for i in 0..<n {
            x[i] = sin(2 * .pi * 1000 * Double(i) / rate) >= 0 ? 0.5 : -0.5
        }
        let r = analyzer.measure(x)
        XCTAssertEqual(r.frequency, 1000.0, accuracy: 0.5)
        // Square residual after removing the fundamental: sqrt(1 - 8/pi^2) = 0.4352 of total RMS.
        XCTAssertEqual(r.ratio, 0.4352, accuracy: 0.02)
        XCTAssertEqual(r.level, -3.0103, accuracy: 0.1)
    }

    func testAnalyzerClippedSineEstimate() {
        let rate = 48000.0
        let analyzer = Analyzer(sampleRate: rate)
        let n = analyzer.size
        var x = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let v = 2.0 * sin(2 * .pi * 1000 * Double(i) / rate)
            x[i] = min(max(v, -1), 1)
        }
        let r = analyzer.measure(x)
        XCTAssertTrue(r.clipped)
        // Positive rail of integer-aware detector accepts exactly 1.0 as rail; clipped detection should be true.
        XCTAssertNotNil(r.sineEstimate)
        if let est = r.sineEstimate {
            XCTAssertEqual(est, 6.0206, accuracy: 0.2)
        }
    }

    func testGeneratorSineLevel() {
        let rate = 48000.0
        var generator = Generator(rate: rate)
        let analyzer = Analyzer(sampleRate: rate)
        let n = analyzer.size
        let tone = Tone(channels: [0], hertz: 1000, db: -20, enabled: true)
        var buffer = [Double](repeating: 0, count: n)
        // Skip the 5 ms gain ramp.
        var warm = [Double](repeating: 0, count: 4096)
        generator.fill(&warm, tone, 0)
        generator.fill(&buffer, tone, 0)
        let r = analyzer.measure(buffer)
        XCTAssertEqual(r.level, -20.0, accuracy: 0.05)
        XCTAssertEqual(r.frequency, 1000.0, accuracy: 0.05)
    }

    func testSpectrumAmplitudeAndWindow() {
        let size = 4096
        let bin = 100
        for window in 0..<Spectrum.windows.count {
            let spectrum = Spectrum(size: size, window: window)
            var data = [Double](repeating: 0, count: size)
            for i in 0..<size {
                data[i] = sin(2 * .pi * Double(bin) * Double(i) / Double(size))
            }
            spectrum.transform(&data, linear: true)
            XCTAssertEqual(data[bin], 1.0, accuracy: window == 0 ? 0.12 : 0.03, "window \(Spectrum.windows[window])")
            // Far leakage should be well below the main lobe for all windows except None.
            if Spectrum.windows[window] != "None" {
                XCTAssertLessThan(data[150], 0.01, "window \(Spectrum.windows[window])")
            }
        }
        // Dolph-Chebyshev 250 dB should have very low far sidelobes.
        let spec = Spectrum(size: 4096, window: 5)
        var data = [Double](repeating: 0, count: 4096)
        for i in 0..<4096 { data[i] = sin(2 * .pi * 101.5 * Double(i) / 4096) }
        spec.transform(&data, linear: false)
        let far = data[400...600].max() ?? 0
        XCTAssertLessThan(far, -200)
    }

    func testScopeInterpolation() {
        let data = (0..<1024).map { sin(2 * .pi * 0.02 * Double($0)) }
        for pos in stride(from: 300.0, through: 700.0, by: 0.37) {
            let expected = sin(2 * .pi * 0.02 * pos)
            XCTAssertEqual(ScopeInterpolation.at(data, pos), expected, accuracy: 1e-5)
        }
        XCTAssertEqual(ScopeInterpolation.at(data, 333.0), data[333], accuracy: 1e-12)
    }

    func testLatencyAnalyzeSameDevice() throws {
        let rate = 48000
        let delay = 480
        let reference = LatencyDsp.probe(rate: rate, commonRate: rate, code: nil, level: 0)
        XCTAssertEqual(reference.count, 1920)
        let start = rate / 2
        let before = rate / 8
        let n = rate + reference.count
        var audio = [Double](repeating: 0, count: start + n + 2048)
        for (i, v) in reference.enumerated() {
            audio[start + delay + i] = 0.5 * v
        }
        let match = try LatencyDsp.analyze(audio: audio, start: start, rate: rate, reference: reference)
        XCTAssertNotNil(match.samples)
        XCTAssertEqual(Double(match.samples ?? -1), Double(delay), accuracy: 1)
        XCTAssertEqual(match.peak, -6.0206, accuracy: 0.1)
        XCTAssertGreaterThan(match.quality, 0.5)
        XCTAssertTrue(match.note.isEmpty)
        XCTAssertFalse(match.curve.isEmpty)
        _ = before
    }

    func testLatencyAnalyzeInvertedAndCoded() throws {
        let rate = 48000
        let code = 2
        let reference = LatencyDsp.probe(rate: rate, commonRate: rate, code: code, level: -6)
        let delay = 240
        let start = rate / 2
        let n = rate + reference.count
        var audio = [Double](repeating: 0, count: start + n + 100)
        // Add modest noise to exercise quality handling.
        var rng: UInt32 = 12345
        for i in 0..<audio.count {
            rng = rng &* 1664525 &+ 1013904223
            let noise = (Double(rng) / 4294967296.0 - 0.5) * 2e-4
            audio[i] = noise
        }
        for (i, v) in reference.enumerated() {
            audio[start + delay + i] += -v
        }
        let match = try LatencyDsp.analyze(audio: audio, start: start, rate: rate, reference: reference)
        XCTAssertNotNil(match.samples)
        XCTAssertEqual(Double(match.samples ?? -1), Double(delay), accuracy: 1)
        XCTAssertTrue(match.note.contains("反相"), match.note)
    }

    func testLatencyRoutePlan() throws {
        let device = LatencyDevice(uid: "dev", name: "Dev", rate: 48000, frames: 512,
                                   inputs: ["in"], outputs: ["out"], rates: [44100, 48000, 96000],
                                   sizes: [256, 512], inputReport: 100, outputReport: 200)
        let route = LatencyRoute(group: 1, out: LatencyPort(device: device, channel: 0, input: false),
                                 input: LatencyPort(device: device, channel: 0, input: true))
        let manual = try LatencyRoute.plan([route], auto: false)
        XCTAssertEqual(manual.count, 1)
        let auto = try LatencyRoute.plan([route], auto: true)
        XCTAssertEqual(auto.map { $0[0].input.device.rate }, [44100, 48000, 96000])

        let row = LatencyRow.from(route: route, batch: "b", round: 1, auto: false, level: -6,
                                  match: LatencyMatch(samples: 480, peak: -6, noise: -100, quality: 0.9, note: "", curve: [], spanMs: 20))
        XCTAssertEqual(row.ms ?? 0, 10.0, accuracy: 0.001)
        XCTAssertEqual(row.outMs ?? 0, Double(200) * 1000 / 48000, accuracy: 0.001)
        XCTAssertEqual(row.inMs ?? 0, Double(100) * 1000 / 48000, accuracy: 0.001)
        XCTAssertEqual(row.total ?? 0, 300.0 * 1000 / 48000, accuracy: 0.001)
        XCTAssertEqual(row.report ?? 0, 300)
        XCTAssertEqual(row.delta ?? 0, 180)
    }

    func testRecordingWavCsvRoundTrip() throws {
        let rec = Recording(device: "UnitTest", rate: 48000, channels: [1, 3],
                            formats: [.float32, .float32], imported: true)
        let frames = 2000
        var left = [Double](repeating: 0, count: frames)
        var right = [Double](repeating: 0, count: frames)
        for i in 0..<frames {
            left[i] = 0.5 * sin(2 * .pi * 1000 * Double(i) / 48000)
            right[i] = -0.25 * cos(2 * .pi * 500 * Double(i) / 48000)
        }
        rec.push([left, right])
        rec.finalize()
        XCTAssertEqual(rec.frames, frames)
        XCTAssertEqual(rec.maximums.count, 2)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aptool-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // WAV round-trip preserves channel map and float values.
        let wav = dir.appendingPathComponent("take.wav")
        try rec.save(to: wav, format: .wav)
        let importedWav = try Recording.importFile(url: wav)
        XCTAssertEqual(importedWav.rate, 48000)
        XCTAssertEqual(importedWav.channels, [1, 3])
        XCTAssertEqual(importedWav.formats, [.float32, .float32])
        XCTAssertEqual(importedWav.frames, frames)
        let snapWav = importedWav.snapshot()
        XCTAssertEqual(snapWav[0][123], left[123], accuracy: 1e-6)
        XCTAssertEqual(snapWav[1][1999], right[1999], accuracy: 1e-6)

        // Decimal CSV round-trip.
        let csv = dir.appendingPathComponent("take_dec.csv")
        try rec.save(to: csv, format: .decimalCsv)
        let importedCsv = try Recording.importFile(url: csv)
        XCTAssertEqual(importedCsv.rate, 48000)
        XCTAssertEqual(importedCsv.channels, [1, 3])
        XCTAssertEqual(importedCsv.originalFormat, .decimalCsv)
        XCTAssertEqual(importedCsv.frames, frames)
        let snapCsv = importedCsv.snapshot()
        XCTAssertEqual(snapCsv[0][777], left[777], accuracy: 1e-6)
        XCTAssertEqual(snapCsv[1][777], right[777], accuracy: 1e-6)

        // Hex CSV round-trip preserves IEEE bit patterns exactly.
        let hexCsv = dir.appendingPathComponent("take_hex.csv")
        try rec.save(to: hexCsv, format: .hexCsv)
        let importedHex = try Recording.importFile(url: hexCsv)
        XCTAssertEqual(importedHex.originalFormat, .hexCsv)
        let snapHex = importedHex.snapshot()
        XCTAssertEqual(Float(snapHex[0][777]).bitPattern, Float(left[777]).bitPattern)
        XCTAssertEqual(Float(snapHex[1][777]).bitPattern, Float(right[777]).bitPattern)
    }

    func testRecordingIntWavImport() throws {
        // Hand-build a 2-channel, 16-bit PCM WAV with one frame (-32768, 16384).
        var data = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); u32(36 + 4); data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(2); u32(48000); u32(48000 * 4); u16(4); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(4); u16(0x8000); u16(0x4000)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("apt-tests-\(UUID().uuidString).wav")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let rec = try Recording.importFile(url: url)
        XCTAssertEqual(rec.frames, 1)
        XCTAssertEqual(rec.formats, [.int16, .int16])
        XCTAssertEqual(rec.channels, [0, 1])
        XCTAssertEqual(rec.value(channel: 0, frame: 0), -1.0, accuracy: 1e-12)
        XCTAssertEqual(rec.value(channel: 1, frame: 0), 0.5, accuracy: 1e-12)
        // Decimal CSV export of integer input should output integer sample values.
        let out = url.deletingLastPathComponent().appendingPathComponent("apt-tests-\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: out) }
        try rec.save(to: out, format: .decimalCsv)
        let text = try String(contentsOf: out, encoding: .utf8)
        XCTAssertTrue(text.contains(",CH1_Int16,CH2_Int16"))
        XCTAssertTrue(text.contains("-32768,16384"))
    }

    func testPeriodicViewFindsSine() {
        let rate = 48000
        let frames = 9600
        let rec = Recording(device: "test", rate: rate, channels: [0], formats: [.float32], imported: true)
        var x = [Double](repeating: 0, count: frames)
        for i in 0..<frames { x[i] = 0.25 * sin(2 * .pi * 1000 * Double(i) / Double(rate)) }
        rec.push([x])
        rec.finalize()
        let fit = PeriodicView.find(audio: rec, visible: [true], center: Double(frames) / 2, opening: true)
        XCTAssertNotNil(fit)
        if let fit = fit {
            let expected = 6.5 * Double(rate) / 1000.0
            XCTAssertEqual(fit.time.span, expected, accuracy: 3)
            XCTAssertEqual(fit.amplitude.span, 0.5 * 1.2, accuracy: 0.08)
            XCTAssertEqual(fit.amplitude.start + fit.amplitude.span / 2, 0, accuracy: 0.05)
        }
    }

    func testScrollFrequencyRule() {
        // Mirrors the Windows wheel detent behaviour.
        let points = [20.0, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800,
                      1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000]
        // Local copy of the rule (kept in the app target; verified here for parity).
        func scroll(_ current: Double, _ steps: Int) -> Double {
            if steps == 0 { return current }
            var next: Int
            if let idx = points.firstIndex(of: current) {
                next = idx + steps
            } else {
                var insertion = 0
                while insertion < points.count && points[insertion] < current { insertion += 1 }
                next = insertion + steps - (steps > 0 ? 1 : 0)
            }
            if steps > 0 && current >= points.last! { return current }
            return points[min(max(next, 0), points.count - 1)]
        }
        XCTAssertEqual(scroll(22, 1), 25)
        XCTAssertEqual(scroll(22, -1), 20)
        XCTAssertEqual(scroll(1000, 1), 1250)
        XCTAssertEqual(scroll(1000, -1), 800)
    }

    func testLatencyStreamRoundLoopbackSimulation() throws {
        let rate = 48000
        let frames = 512
        let device = LatencyDevice(uid: "sim", name: "Sim", rate: rate, frames: frames,
                                   inputs: ["01    Input 1"], outputs: ["01    Output 1"],
                                   rates: [48000], sizes: [512], inputReport: 200, outputReport: 100)
        let route = LatencyRoute(group: 1, out: LatencyPort(device: device, channel: 0, input: false),
                                 input: LatencyPort(device: device, channel: 0, input: true))
        let round = LatencyRound(routes: [route], level: -6)
        let stream = try XCTUnwrap(round.streams["sim"])
        XCTAssertGreaterThan(stream.start, 0)
        XCTAssertEqual(stream.received.count, 1)
        XCTAssertEqual(stream.sent.count, 1)
        let inputBuffer = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        let outputBuffer = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer {
            inputBuffer.deallocate()
            outputBuffer.deallocate()
        }
        var previous = [Float](repeating: 0, count: frames)
        inputBuffer.initialize(repeating: 0, count: frames)
        outputBuffer.initialize(repeating: 0, count: frames)
        stream.ready = true
        var step = 0
        let maxSteps = stream.length / frames + 10
        while !stream.done && step < maxSteps && !stream.broken {
            for i in 0..<frames { inputBuffer[i] = previous[i] }
            let stamp = Double(step * frames) / Double(rate)
            stream.process(inputs: [UnsafePointer(inputBuffer)], inputStrides: [1],
                           outputs: [UnsafeMutablePointer(outputBuffer)], outputStrides: [1],
                           frames: frames, stamp: stamp)
            for i in 0..<frames { previous[i] = outputBuffer[i] }
            step += 1
        }
        XCTAssertFalse(stream.broken)
        XCTAssertTrue(stream.done)
        // One block delay is introduced by feeding the previous output block back as input.
        let match = try round.analyze(route)
        XCTAssertNotNil(match.samples)
        XCTAssertEqual(Double(match.samples ?? -1), Double(frames), accuracy: 1.0)
        XCTAssertTrue(match.note.isEmpty, match.note)
    }

    func testMonitorDataScopeAndFFT() throws {
        let rate = 48000.0
        // Scope: 3 ms span, 1 kHz sine.
        let capture = Capture(channel: 0, rate: rate, format: .float64)
        let total = 20000
        var block = [Double](repeating: 0, count: total)
        for i in 0..<total { block[i] = 0.5 * sin(2 * .pi * 1000 * Double(i) / rate) }
        capture.push(block, pos: 0)
        let scope = MonitorData(fft: false, rate: rate, a: 0, b: 0, c: 6)
        XCTAssertEqual(scope.size, 144)
        let frame = try XCTUnwrap(scope.read([MonitorChannel(source: capture, index: 0)]))
        XCTAssertEqual(frame.lines.count, 1)
        XCTAssertEqual(frame.lines[0].samples.count, 2 * scope.size + 1 + 2 * ScopeInterpolation.padding)
        XCTAssertEqual(frame.range.maxX, 144)
        XCTAssertEqual(frame.lines[0].peak, 0.5, accuracy: 0.01)
        // Trigger aligns a rising zero crossing near the left padding.
        let origin = frame.lines[0].origin
        XCTAssertEqual(origin, Double(ScopeInterpolation.padding + scope.size / 2), accuracy: 2.0)

        // FFT: 16K points, 1 kHz sine near bin center.
        let specCapture = Capture(channel: 0, rate: rate, format: .float64)
        let n = 32768
        var data = [Double](repeating: 0, count: n)
        let useBin = 683 // ~1000.5 Hz at 48k / 32768
        for i in 0..<n { data[i] = sin(2 * .pi * Double(useBin) * Double(i) / Double(n)) }
        specCapture.push(data, pos: 0)
        let fft = MonitorData(fft: true, rate: rate, a: 7, b: 7, c: 0) // size 32768, Hann window
        XCTAssertEqual(fft.size, 32768)
        let spectrum = try XCTUnwrap(fft.read([MonitorChannel(source: specCapture, index: 0)]))
        XCTAssertEqual(spectrum.lines.count, 1)
        XCTAssertEqual(spectrum.lines[0].samples.count, 32768 / 2 + 1)
        let samples = spectrum.lines[0].samples
        var peakBin = 0
        for i in 1..<samples.count where samples[i] > samples[peakBin] { peakBin = i }
        XCTAssertEqual(peakBin, useBin, accuracy: 1)
        // Hann coherent gain corrected amplitude for a bin-centred sine is ~1.0.
        XCTAssertEqual(samples[useBin], 1.0, accuracy: 0.05)
    }

    func testClipLoad() throws {
        let rec = Recording(device: "test", rate: 48000, channels: [0], formats: [.float32], imported: true)
        let frames = 1000
        var values = [Double](repeating: 0, count: frames)
        for i in 0..<frames { values[i] = 0.25 * sin(2 * .pi * 1000 * Double(i) / 48000) }
        rec.push([values])
        rec.finalize()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("apt-clip-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try rec.save(to: url, format: .wav)
        let clip = try Clip.load(url: url)
        XCTAssertEqual(clip.channels, 1)
        XCTAssertEqual(clip.rate, 48000, accuracy: 0.01)
        XCTAssertEqual(clip.frames, frames)
        XCTAssertEqual(clip.sample(0, 0), 0.0, accuracy: 1e-6)
        // Linearly interpolated midpoint between samples 0 and 1.
        let a = clip.sample(0, 0), b = clip.sample(1, 0)
        XCTAssertEqual(clip.sample(0.5, 0), (a + b) / 2, accuracy: 1e-6)
    }

    func testLatencyLogPersistence() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("apt-log-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = LatencyLog()
        log.wait = 35
        log.count = 2
        log.choices = [LatencyChoice(output: "uid-out", outIndex: 1, input: "uid-in", inIndex: 2, outLabel: "out", inLabel: "in")]
        let row = LatencyRow(batch: "b", group: 1, round: 1, auto: false, cross: false,
                             output: "Dev / out", input: "Dev / in", outHz: 48000, inHz: 48000,
                             outSize: 512, inSize: 512, level: -6, samples: 480, outReport: 200,
                             inReport: 100, peak: -6, noise: -100, quality: 0.9, note: "")
        log.add([row])
        try log.save(url: url)
        let loaded = LatencyLog.load(url: url)
        XCTAssertEqual(loaded.wait, 35)
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.choices.first?.output, "uid-out")
        XCTAssertEqual(loaded.rows.count, 1)
        XCTAssertEqual(loaded.rows.first?.samples, 480)
        XCTAssertEqual(loaded.rows.first?.outHz, 48000)
    }

    func testLatencyLogCsv() {
        let log = LatencyLog()
        let row = LatencyRow(batch: "b1", group: 1, round: 1, auto: false, cross: false,
                             output: "Dev / out", input: "Dev / in", outHz: 48000, inHz: 48000,
                             outSize: 512, inSize: 512, level: -6, samples: 480, outReport: 200,
                             inReport: 100, peak: -6.0, noise: -100.0, quality: 0.9, note: "正常, \"quoted\"")
        log.add([row])
        log.add(Array(repeating: row, count: 501))
        XCTAssertEqual(log.rows.count, 500)
        let csv = log.csv()
        XCTAssertTrue(csv.hasPrefix("时间,批次,组号"))
        XCTAssertTrue(csv.contains("\"Dev / out\""))
        XCTAssertTrue(csv.contains("\"\u{6b63}\u{5e38}, \"\"quoted\"\"\""))
    }
}
