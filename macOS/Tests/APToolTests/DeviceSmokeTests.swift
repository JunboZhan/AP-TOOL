import XCTest
@testable import APToolCore

final class DeviceSmokeTests: XCTestCase {
    private var enabled: Bool {
        ProcessInfo.processInfo.environment["APTOOL_AUDIO_TEST"] == "1"
    }

    func testListDevicesAndOutputSessionCallback() throws {
        guard enabled else { throw XCTSkip("Set APTOOL_AUDIO_TEST=1 to run hardware smoke tests") }
        let devices = AudioDevices.list()
        for d in devices {
            print("DEVICE \(d.name) uid=\(d.uid) in=\(d.inputChannels.count) out=\(d.outputChannels.count) rate=\(d.currentRate) buf=\(d.currentBuffer) rates=\(d.rates) sizes=\(d.bufferSizes) reportIn=\(String(describing: d.inputReport)) reportOut=\(String(describing: d.outputReport)) fmt=\(d.inputFormat.rawValue)/\(d.outputFormat.rawValue)")
        }
        guard let device = devices.first(where: { $0.hasOutput && $0.name.contains("扬声器") })
                ?? devices.first(where: { $0.hasOutput }) else {
            throw XCTSkip("No output device")
        }
        let session = try AudioSession(uid: device.uid)
        print("SESSION \(session.descriptions) in=\(session.inputCount) out=\(session.outputCount) rates=\(session.rates) sizes=\(session.sizes)")
        // Run with silent output (no tone). The device must invoke our IOProc.
        let start = session.lastCallbackSeconds
        Thread.sleep(forTimeInterval: 0.6)
        let end = session.lastCallbackSeconds
        print("CALLBACK advance=\(end - start)")
        XCTAssertGreaterThan(end, start, "IOProc never ran")
        XCTAssertFalse(session.isInterrupted)
        session.dispose()
    }

    func testInputCaptureAndGeneratorOnDevice() throws {
        guard enabled else { throw XCTSkip("Set APTOOL_AUDIO_TEST=1 to run hardware smoke tests") }
        let devices = AudioDevices.list()
        guard let device = devices.first(where: { $0.hasInput }) else { throw XCTSkip("No input device") }
        let session = try AudioSession(uid: device.uid)
        let capture = Capture(channel: 0, rate: session.rate, format: .float32)
        session.setCaptures([capture])
        // Silent (disabled) tone keeps the output path active without emitting sound.
        session.tone = Tone(channels: session.outputCount > 0 ? [0] : [], hertz: 1000, db: -20, enabled: false)
        Thread.sleep(forTimeInterval: 1.0)
        print("INPUT \(device.name) end=\(capture.end) interrupted=\(session.isInterrupted)")
        XCTAssertGreaterThan(capture.end, Int64(session.rate * 0.3))
        if let reading = capture.read(levelOnly: true) {
            print("READING level=\(reading.level) peak=\(reading.peak) clipped=\(reading.clipped)")
        }
        session.setCaptures(nil)
        session.tone = nil
        session.dispose()
    }
}
