import Foundation
import SwiftUI
import APToolCore

/// One recorded input channel of THD+N samples over time.
struct ThdSeries {
    let channel: Int        // physical channel number (0-based)
    let row: Int            // colour index
    let name: String        // CoreAudio channel name
    var times: [Double] = []
    var values: [Double] = []   // THD+N in dB (20*log10(ratio)); NaN = no clear fundamental, -inf = zero residual
}

/// Formatters shared by the THD+N trend window and its plot.
enum ThdFormat {
    /// Converts an analyzer reading to THD+N in dB relative to the AC RMS.
    static func db(from reading: Reading?) -> Double {
        guard let reading = reading, reading.ratio.isFinite else { return .nan }
        if reading.ratio <= 0 { return -.infinity }
        return 20 * log10(reading.ratio)
    }

    static func unitValue(_ db: Double, unit: String) -> Double {
        switch unit {
        case "%": return pow(10, 2 + db / 20)
        case "ppm": return pow(10, 6 + db / 20)
        default: return db
        }
    }

    /// Value with unit for readouts, e.g. "0.00123 %", "12.30 ppm", "-92.45 dB".
    static func valueText(_ db: Double, unit: String) -> String {
        if db.isNaN { return "—" }
        if db == -.infinity {
            switch unit {
            case "%": return "0.00000 %"
            case "ppm": return "0.00 ppm"
            default: return "−∞ dB"
            }
        }
        if !db.isFinite { return "—" }
        switch unit {
        case "%":
            return MeterMath.format(unitValue(db, unit: "%"), unit: "%") + " %"
        case "ppm":
            return MeterMath.format(unitValue(db, unit: "ppm"), unit: "ppm") + " ppm"
        default:
            let text = String(format: "%.2f", db)
            return (db > 0.004 ? "+" + text : text) + " dB"
        }
    }

    /// Axis tick label without unit; the unit is shown in the plot title.
    static func axisLabel(_ db: Double, unit: String, step: Double) -> String {
        guard db.isFinite else { return "" }
        switch unit {
        case "%":
            return String(format: "%g", unitValue(db, unit: "%"))
        case "ppm":
            return String(format: "%.0f", unitValue(db, unit: "ppm"))
        default:
            let decimals = step >= 1 ? 0 : (step >= 0.1 ? 1 : 2)
            return String(format: "%.\(decimals)f", db)
        }
    }

    static func duration(_ seconds: Double) -> String {
        if !seconds.isFinite || seconds <= 0 { return "00:00.0" }
        let tenths = Int((seconds * 10).rounded())
        let fraction = tenths % 10
        let total = tenths / 10
        let s = total % 60
        let m = (total / 60) % 60
        let h = total / 3600
        if h > 0 { return String(format: "%02d:%02d:%02d.%d", h, m, s, fraction) }
        return String(format: "%02d:%02d.%d", m, s, fraction)
    }
}

final class ThdRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var series: [ThdSeries] = []
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var stopReason = ""
    @Published private(set) var revision = 0
    @Published private(set) var sessionID = 0
    @Published var hiddenChannels: Set<Int> = []

    private var startDate: Date?

    var startTime: Date? { startDate }
    var channelIDs: [Int] { series.map { $0.channel } }
    var sampleCount: Int { series.first?.times.count ?? 0 }
    var hasData: Bool { sampleCount > 0 }

    func start(channels: [(id: Int, row: Int, name: String)]) {
        series = channels.map { ThdSeries(channel: $0.id, row: $0.row, name: $0.name) }
        hiddenChannels = hiddenChannels.filter { id in channels.contains { $0.id == id } }
        elapsed = 0
        stopReason = ""
        startDate = Date()
        isRecording = true
        sessionID += 1
        revision += 1
    }

    func append(time: Double, values: [Double]) {
        guard isRecording, values.count == series.count, !series.isEmpty else { return }
        let t = max(0, time)
        for i in series.indices {
            series[i].times.append(t)
            series[i].values.append(values[i])
        }
        elapsed = max(elapsed, t)
        revision += 1
    }

    func stop(reason: String = "") {
        guard isRecording else { return }
        isRecording = false
        stopReason = reason
        if let startDate = startDate {
            elapsed = max(elapsed, Date().timeIntervalSince(startDate))
        }
        revision += 1
    }

    func clear() {
        guard !isRecording else { return }
        series = []
        elapsed = 0
        stopReason = ""
        startDate = nil
        sessionID += 1
        revision += 1
    }

    func isVisible(_ channel: Int) -> Bool { !hiddenChannels.contains(channel) }

    func toggleVisible(_ channel: Int) {
        if hiddenChannels.contains(channel) {
            hiddenChannels.remove(channel)
        } else {
            hiddenChannels.insert(channel)
        }
        revision += 1
    }

    func showAll() {
        hiddenChannels.removeAll()
        revision += 1
    }

    func hideAll() {
        hiddenChannels = Set(series.map { $0.channel })
        revision += 1
    }

    func latestValue(_ index: Int) -> Double {
        guard index >= 0, index < series.count, let value = series[index].values.last else { return .nan }
        return value
    }

    var visibleCount: Int {
        series.filter { !hiddenChannels.contains($0.channel) }.count
    }
}
