import SwiftUI
import UniformTypeIdentifiers
import APToolCore

struct RecordingView: View {
    @ObservedObject var controller: RecordingController

    private var promptTitle: String {
        if controller.importing { return "正在导入" }
        if controller.running { return controller.stopping ? "正在整理波形" : "正在录制" }
        return controller.sourceAvailable ? "准备录制" : "录制或导入文件"
    }

    private var promptHint: String {
        if controller.importing { return "正在读取采样数据并生成波形" }
        if controller.running { return "停止后可查看叠加波形并保存 WAV 或 CSV" }
        return controller.sourceAvailable ? "点击「开始录制」，或拖入 WAV / CSV 文件"
            : "可直接拖入 WAV / CSV 文件，录制前请在主窗口选择输入设备"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 0) {
                plotArea
                Rectangle().fill(Theme.border).frame(width: 1)
                sidebar
                    .frame(width: 204)
            }
            .frame(maxHeight: .infinity)
            if controller.timelineVisible {
                timeline
                Rectangle().fill(Theme.border).frame(height: 1)
            }
            footer
        }
        .background(Theme.background)
        .foregroundColor(Theme.text)
        .frame(minWidth: 960, minHeight: 620)
        .dropDestination(for: URL.self) { urls, _ in
            guard !controller.running, !controller.saving, !controller.importing,
                  urls.count == 1, let url = urls.first else { return false }
            let ext = url.pathExtension.lowercased()
            guard ext == "wav" || ext == "csv" else { return false }
            controller.importFile(url: url)
            return true
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                controller.toggleRecord()
            } label: {
                HStack(spacing: 7) {
                    Group {
                        if controller.running {
                            RoundedRectangle(cornerRadius: 2).fill(Color(hex: "#FF788A")).frame(width: 9, height: 9)
                        } else {
                            Circle().fill(Color(hex: "#FF788A")).frame(width: 9, height: 9)
                        }
                    }
                    Text(controller.recordTitle)
                        .font(.system(size: 13, weight: .semibold))
                }
            }
            .buttonStyle(PrimaryButtonStyle(prominent: !controller.running))
            .disabled(!controller.recordEnabled)
            .keyboardShortcut(.space, modifiers: [.command])

            VStack(alignment: .leading, spacing: 2) {
                Text(controller.summary)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(controller.summaryTooltip)
                Text(controller.details)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.dim)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(controller.durationText)
                .font(.system(size: 19, weight: .medium, design: .monospaced))
                .foregroundColor(Theme.text)
                .fixedSize()
            Button(controller.importTitle) {
                controller.chooseAndImport()
            }
            .buttonStyle(CompactButtonStyle())
            .disabled(!controller.importEnabled)
            .help("导入 WAV 或 AP Tool 导出的 CSV；也可直接将文件拖入窗口")
            DarkMenuPicker(options: [0, 1, 2],
                           label: { ["WAV 音频", "CSV · 十进制", "CSV · 十六进制"][$0] },
                           selection: Binding(get: { controller.exportFormat.rawValue },
                                              set: { controller.exportFormat = RecordingFormat(rawValue: $0) ?? .wav }),
                           width: 164)
                .disabled(!controller.controlsEnabled)
            Button(controller.saveTitle) {
                controller.saveClick()
            }
            .buttonStyle(PrimaryButtonStyle(prominent: controller.saveEnabled))
            .disabled(!controller.saveEnabled && !controller.saving)
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
        .background(Theme.header)
    }

    private var plotArea: some View {
        ZStack {
            RecordingPlotContainer(handle: controller.plotHandle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !controller.hasWaveform {
                VStack(spacing: 9) {
                    Image(systemName: controller.running ? "waveform.badge.mic" : "waveform")
                        .font(.system(size: 36, weight: .light))
                        .foregroundColor(controller.running ? Color(hex: "#FF9CA8") : Theme.dim.opacity(0.7))
                    Text(promptTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Theme.text)
                    Text(promptHint)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.dim)
                }
                .padding(24)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: "#101722"))
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("录制通道")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.dim)
                ChannelPickerView(names: controller.trackNames,
                                  selected: controller.selectedChannels,
                                  enabled: controller.controlsEnabled && controller.sourceAvailable,
                                  onChange: { controller.setSelectedChannels($0) })
                    .frame(height: 30)
                if controller.sourceAvailable {
                    Text("独立于主窗口的测量通道，最多 16 路")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.dim.opacity(0.85))
                }

                Rectangle().fill(Theme.border).frame(height: 1)
                    .padding(.vertical, 2)

                HStack {
                    Text("显示通道")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.dim)
                    Spacer()
                    Text(controller.visibleCountText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Theme.dim)
                }
                if controller.channels.isEmpty {
                    Text(controller.hasWaveform ? "没有通道" : "录制或导入后显示通道")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.dim.opacity(0.8))
                        .padding(.vertical, 4)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(controller.channels) { row in
                            channelRow(row)
                        }
                    }
                }
                HStack(spacing: 6) {
                    Button("全显") { controller.showAllChannels() }
                        .buttonStyle(CompactButtonStyle())
                    Button("全隐") { controller.hideAllChannels() }
                        .buttonStyle(CompactButtonStyle())
                }
                .disabled(!controller.hasWaveform)

                Rectangle().fill(Theme.border).frame(height: 1)
                    .padding(.vertical, 2)

                Text("时间单位")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.dim)
                DarkMenuPicker(options: RecordingController.timeUnits,
                               label: { $0 },
                               selection: Binding(get: { controller.timeUnit }, set: { controller.setTimeUnit($0) }),
                               width: 170)
                    .disabled(!controller.hasWaveform)
                Text("幅度单位")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.dim)
                DarkMenuPicker(options: RecordingController.amplitudeUnits,
                               label: { $0 },
                               selection: Binding(get: { controller.amplitudeUnit }, set: { controller.setAmplitudeUnit($0) }),
                               width: 170)
                    .disabled(!controller.hasWaveform)
                HStack(spacing: 6) {
                    Button("幅度复位") { controller.resetAmplitude() }
                        .buttonStyle(CompactButtonStyle())
                    Button("完整波形") { controller.resetView() }
                        .buttonStyle(CompactButtonStyle())
                }
                .disabled(!controller.hasWaveform)
                if !controller.rangeLabel.isEmpty {
                    Text(controller.rangeLabel)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .padding(12)
        }
        .background(Theme.panel)
    }

    private func channelRow(_ row: RecordingChannelInfo) -> some View {
        let color = Color.palette(row.rowIndex)
        return Button {
            controller.toggleChannel(row.rowIndex)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: row.visible ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundColor(row.visible ? color : Theme.dim.opacity(0.6))
                Text("CH \(row.channel + 1)")
                    .font(.system(size: 13))
                    .foregroundColor(row.visible ? color : Theme.dim.opacity(0.65))
                Spacer(minLength: 2)
                Text(row.peakText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Theme.dim)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(row.visible ? Color.white.opacity(0.03) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("CH \(row.channel + 1) 采样峰值，取消勾选仅隐藏波形")
    }

    private var timeline: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 11))
                .foregroundColor(Theme.dim)
            Slider(value: Binding(get: { controller.timelineValue },
                                  set: { controller.seekTimeline($0) }),
                   in: 0...max(controller.timelineMax, 1))
                .accentColor(Theme.aqua)
        }
        .padding(.horizontal, 18)
        .frame(height: 34)
        .background(Color(hex: "#131C28"))
    }

    private var footer: some View {
        HStack(spacing: 0) {
            Text(controller.statusText)
                .font(.system(size: 12))
                .foregroundColor(Theme.dim)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(controller.statusText)
            Spacer(minLength: 8)
            Text("多通道录制")
                .font(.system(size: 11))
                .foregroundColor(Theme.dim.opacity(0.8))
        }
        .padding(.horizontal, 16)
        .frame(height: 32)
        .background(Theme.header)
    }
}
