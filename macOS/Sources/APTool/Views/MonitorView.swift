import SwiftUI
import APToolCore

struct MonitorView: View {
    @ObservedObject var controller: MonitorController
    @State private var hoverChannel: Int?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 0) {
                TracePlotContainer(handle: controller.plot)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(Theme.border).frame(width: 1)
                sidebar
                    .frame(width: 182)
            }
        }
        .background(Theme.background)
        .foregroundColor(Theme.text)
        .frame(minWidth: 980, minHeight: 540)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text(controller.badge)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(Theme.aqua)
                .frame(width: 48, height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.switchOn))
            if controller.kind == .fft {
                toolbarLabel("FFT Length")
                DarkMenuPicker(options: Array(0..<10), label: { MonitorController.fftSizes[$0] },
                               selection: Binding(get: { controller.fftAIndex }, set: { controller.chooseFFTLength($0) }),
                               width: 74, height: 30)
                toolbarLabel("Window")
                DarkMenuPicker(options: Array(0..<Spectrum.windows.count), label: { Spectrum.windows[$0] },
                               selection: Binding(get: { controller.fftBIndex }, set: { controller.chooseFFTWindow($0) }),
                               width: 196, height: 30)
                toolbarLabel("频率轴")
                DarkMenuPicker(options: Array(0..<3), label: { MonitorController.fftAxes[$0] },
                               selection: Binding(get: { controller.fftCIndex }, set: { controller.chooseFFTAxis($0) }),
                               width: 96, height: 30)
                Spacer(minLength: 6)
                toolbarLabel("幅度单位")
                DarkMenuPicker(options: [0, 1], label: { $0 == 0 ? "dBFS" : "Float" },
                               selection: Binding(get: { controller.fftUnitIndex }, set: { controller.chooseFFTUnit($0) }),
                               width: 86, height: 30)
            } else {
                toolbarLabel("时间单位")
                DarkMenuPicker(options: Array(0..<MonitorData.times.count), label: { MonitorData.times[$0] },
                               selection: Binding(get: { controller.scopeAIndex }, set: { controller.chooseScopeTimeUnit($0) }),
                               width: 86, height: 30)
                toolbarLabel("幅度单位")
                DarkMenuPicker(options: Array(0..<MonitorData.units.count), label: { MonitorData.units[$0] },
                               selection: Binding(get: { controller.scopeBIndex }, set: { controller.chooseScopeAmplitudeUnit($0) }),
                               width: 86, height: 30)
                toolbarLabel("时间跨度")
                let label: (Int) -> String = { idx in
                    let value = MonitorData.durations[idx]
                    return "\(Format.plain(value)) ms"
                }
                DarkMenuPicker(options: Array(0..<MonitorData.durations.count), label: label,
                               selection: Binding(get: { controller.scopeCIndex }, set: { controller.chooseScopeDuration($0) }),
                               width: 86, height: 30)
                Spacer(minLength: 6)
                Button {
                    controller.interpolate.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: controller.interpolate ? "checkmark.square.fill" : "square")
                            .font(.system(size: 13))
                            .foregroundColor(controller.interpolate ? Theme.aqua : Theme.dim)
                        Text("波形插值")
                            .font(.system(size: 12))
                            .foregroundColor(Color(hex: "#E0E9F7"))
                    }
                }
                .buttonStyle(.plain)
                .help("加窗 sinc 带限插值；每个横向像素超过两个采样点时绘制峰谷")
            }
            Button("恢复视图") { controller.resetView() }
                .buttonStyle(CompactButtonStyle())
            Button(controller.paused ? "继续" : "暂停") { controller.togglePause() }
                .buttonStyle(PrimaryButtonStyle(prominent: controller.paused))
                .frame(width: 58)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(Theme.header)
    }

    private func toolbarLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(Theme.dim)
            .fixedSize()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(controller.channelTitle)
                .font(.system(size: 12))
                .foregroundColor(Theme.dim)
                .padding(.horizontal, 10)
                .padding(.top, 12)
                .padding(.bottom, 6)
                .help(controller.floatMode
                      ? (controller.kind == .fft ? "所选频率范围内最高谱线的线性幅度" : "当前时间跨度内原始采样值的绝对峰值，不含插值")
                      : "")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(controller.channels) { row in
                        channelRow(row)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 6) {
                Button("全显") { controller.showAll() }
                    .buttonStyle(CompactButtonStyle())
                Button("全隐") { controller.hideAll() }
                    .buttonStyle(CompactButtonStyle())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Rectangle().fill(Theme.border).frame(height: 1)
            Text(controller.infoText)
                .font(.system(size: 12))
                .foregroundColor(Theme.dim)
                .lineLimit(2)
                .padding(.horizontal, 10)
                .padding(.top, 8)
            Text(controller.stateText)
                .font(.system(size: 11))
                .foregroundColor(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 10)
        }
        .background(Theme.panel)
    }

    private func channelRow(_ row: MonitorChannelRow) -> some View {
        let visible = !controller.hidden.contains(row.channel)
        let color = Color.palette(row.rowIndex)
        return Button {
            controller.toggleChannel(row.channel)
        } label: {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: visible ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundColor(visible ? color : Theme.dim.opacity(0.6))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("CH \(row.channel + 1)")
                        .font(.system(size: 13))
                        .foregroundColor(visible ? color : Theme.dim.opacity(0.65))
                    if controller.floatMode, let peak = row.peak {
                        Text(Format.amplitude(peak, unit: "Float"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Theme.dim)
                            .lineLimit(1)
                            .help(String(format: "%.17g", peak))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(visible ? Color.white.opacity(0.025) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("CH \(row.channel + 1)   ·   CoreAudio \(row.format)")
    }
}
