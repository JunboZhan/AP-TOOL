import SwiftUI
import AppKit
import APToolCore

struct LatencyView: View {
    @ObservedObject var controller: LatencyController

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(Theme.border).frame(height: 1)
            VStack(spacing: 10) {
                configPanel
                statusRow
                if !controller.resultRows.isEmpty {
                    resultPanel
                }
                HStack(alignment: .top, spacing: 12) {
                    historyPanel
                    curvePanel
                        .frame(width: 310)
                }
                .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Theme.background)
        .foregroundColor(Theme.text)
        .frame(minWidth: 1180, minHeight: 760)
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Theme.aqua)
            Text("往返延迟")
                .font(.system(size: 15, weight: .semibold))
                .padding(.trailing, 4)
            topLabel("并行组数")
            DarkMenuPicker(options: Array(1...10), label: { "\($0)" },
                           selection: Binding(get: { controller.groupCount }, set: { controller.setGroupCount($0) }),
                           width: 52, height: 30)
                .disabled(controller.busy)
            if controller.groupCount > 1 {
                topLabel("当前组")
                DarkMenuPicker(options: Array(0..<controller.groupCount), label: { "第 \($0 + 1) 组" },
                               selection: Binding(get: { controller.selectedGroup }, set: { controller.selectGroup($0) }),
                               width: 78, height: 30)
                    .disabled(controller.busy)
            }
            topLabel("重复")
            DarkMenuPicker(options: LatencyController.repeatChoices, label: { "\($0) 次" },
                           selection: Binding(get: { controller.repeats }, set: { controller.setRepeats($0) }),
                           width: 66, height: 30)
                .disabled(controller.busy)
            topLabel("电平")
            DarkMenuPicker(options: LatencyController.levelChoices, label: { "\($0) dBFS" },
                           selection: Binding(get: { controller.level }, set: { controller.setLevel($0) }),
                           width: 86, height: 30)
                .disabled(controller.busy)
            topLabel("等待")
            TextField("20", text: Binding(get: { controller.waitText },
                                          set: { controller.setWaitText($0) }))
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(Theme.text)
                .multilineTextAlignment(.center)
                .frame(width: 48, height: 28)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.fieldBorder, lineWidth: 1))
                .disabled(controller.busy)
                .help("自动测试切换采样率后的额外等待，非负整数毫秒")
            Text("ms").font(.system(size: 12)).foregroundColor(Theme.dim)
            Spacer(minLength: 6)
            Button("刷新设备") {
                controller.refreshDevices()
            }
            .buttonStyle(CompactButtonStyle())
            .disabled(controller.busy)
            if controller.busy {
                Button("停止") {
                    controller.cancel()
                }
                .buttonStyle(PrimaryButtonStyle(danger: true))
            } else {
                Button("开始测量") {
                    Task { await controller.start(auto: false) }
                }
                .buttonStyle(PrimaryButtonStyle(prominent: true))
                .help("按当前设置手动测量。开始前请降低监听音量并确认回环接线")
                Button("自动测试") {
                    Task { await controller.start(auto: true) }
                }
                .buttonStyle(PrimaryButtonStyle())
                .help("每组按两端共同支持的常用采样率从低到高各测一次，同档并行")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(Theme.header)
    }

    private func topLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(Theme.dim)
            .fixedSize()
    }

    // MARK: Configuration

    private var configPanel: some View {
        PanelBox(padding: EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    Text("第 \(controller.selectedGroup + 1) 组路由")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.aqua)
                    Spacer()
                    Text("采样率与缓冲区在测试时应用并回读；测试前后自动恢复原设置")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.dim)
                }
                HStack(alignment: .top, spacing: 20) {
                    deviceColumn(input: false)
                    Rectangle().fill(Theme.border).frame(width: 1)
                        .padding(.vertical, 2)
                    deviceColumn(input: true)
                }
                .disabled(controller.busy)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func deviceColumn(input: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(input ? "回传输入" : "输出")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Theme.text)
            fieldRow("设备") {
                if input {
                    DarkMenuPicker(options: controller.inputOptions,
                                   label: { controller.deviceName(uid: $0) },
                                   selection: Binding(get: { controller.inUID },
                                                      set: { controller.setInDevice($0) }),
                                   width: 440, height: 30)
                } else {
                    DarkMenuPicker(options: controller.outputOptions,
                                   label: { controller.deviceName(uid: $0) },
                                   selection: Binding(get: { controller.outUID },
                                                      set: { controller.setOutDevice($0) }),
                                   width: 440, height: 30)
                }
            }
            fieldRow("通道") {
                if input {
                    DarkMenuPicker(options: controller.inChannelOptions,
                                   label: { controller.inChannelLabel($0) },
                                   selection: Binding(get: { controller.inChannel },
                                                      set: { controller.setInChannel($0) }),
                                   width: 440, height: 30)
                        .disabled(controller.inUID.isEmpty)
                } else {
                    DarkMenuPicker(options: controller.outChannelOptions,
                                   label: { controller.outChannelLabel($0) },
                                   selection: Binding(get: { controller.outChannel },
                                                      set: { controller.setOutChannel($0) }),
                                   width: 440, height: 30)
                        .disabled(controller.outUID.isEmpty)
                }
            }
            HStack(spacing: 6) {
                Text("采样率")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.dim)
                    .frame(width: 46, alignment: .leading)
                if input {
                    DarkMenuPicker(options: controller.inRateOptions, label: { "\($0) Hz" },
                                   selection: Binding(get: { controller.inRate }, set: { controller.setInRate($0) }),
                                   width: 122, height: 30)
                        .disabled(controller.inUID.isEmpty)
                } else {
                    DarkMenuPicker(options: controller.outRateOptions, label: { "\($0) Hz" },
                                   selection: Binding(get: { controller.outRate }, set: { controller.setOutRate($0) }),
                                   width: 122, height: 30)
                        .disabled(controller.outUID.isEmpty)
                }
                Text("缓冲区")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.dim)
                    .frame(width: 46, alignment: .trailing)
                if input {
                    DarkMenuPicker(options: controller.inFrameOptions, label: { "\($0) 帧" },
                                   selection: Binding(get: { controller.inFrames }, set: { controller.setInFrames($0) }),
                                   width: 96, height: 30)
                        .disabled(controller.inUID.isEmpty)
                } else {
                    DarkMenuPicker(options: controller.outFrameOptions, label: { "\($0) 帧" },
                                   selection: Binding(get: { controller.outFrames }, set: { controller.setOutFrames($0) }),
                                   width: 96, height: 30)
                        .disabled(controller.outUID.isEmpty)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fieldRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(Theme.dim)
                .frame(width: 46, alignment: .leading)
            content()
        }
    }

    private var statusRow: some View {
        HStack(spacing: 10) {
            Text(controller.statusText)
                .font(.system(size: 13))
                .foregroundColor(Theme.orange)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(controller.statusText)
            Spacer(minLength: 8)
            if !controller.meterText.isEmpty {
                Text(controller.meterText)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(Theme.aqua)
            }
        }
        .frame(height: 22)
    }

    // MARK: Current results

    private var resultPanel: some View {
        PanelBox(padding: EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)) {
            VStack(alignment: .leading, spacing: 4) {
                Text("本次结果")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.dim)
                resultTableHeader
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(controller.resultRows) { row in
                            resultRow(row)
                        }
                    }
                }
                .frame(maxHeight: 132)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var resultTableHeader: some View {
        HStack(spacing: 6) {
            cellText("组", width: 30, color: Theme.dim, weight: .semibold)
            cellText("轮", width: 28, color: Theme.dim, weight: .semibold)
            cellText("输出 → 输入", width: nil, color: Theme.dim, weight: .semibold)
            cellText("kHz", width: 54, color: Theme.dim, weight: .semibold)
            cellText("帧", width: 46, color: Theme.dim, weight: .semibold)
            cellText("往返 ms", width: 70, color: Theme.dim, weight: .semibold, align: .trailing)
            cellText("报告 ms", width: 68, color: Theme.dim, weight: .semibold, align: .trailing)
            cellText("偏差 ms", width: 66, color: Theme.dim, weight: .semibold, align: .trailing)
            cellText("模式", width: 102, color: Theme.dim, weight: .semibold)
            cellText("状态", width: 130, color: Theme.dim, weight: .semibold)
        }
        .frame(height: 20)
    }

    private func resultRow(_ row: LatencyRow) -> some View {
        HStack(spacing: 6) {
            cellText("\(row.group)", width: 30)
            cellText("\(row.round)", width: 28)
            Text(row.pairText)
                .font(.system(size: 12))
                .foregroundColor(Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            cellText(row.rateText, width: 54)
            cellText(row.bufferText, width: 46)
            cellText(row.resultText, width: 70, color: Theme.aqua, align: .trailing)
            cellText(row.sumText, width: 68, align: .trailing)
            cellText(row.diffText, width: 66, align: .trailing)
            cellText(row.mode, width: 102, color: Theme.dim)
            cellText(row.status, width: 130, color: row.status == "正常" ? Theme.dim : Theme.orange)
        }
        .frame(height: 24)
        .background(row.round % 2 == 0 ? Color.white.opacity(0.025) : Color.clear)
        .help(controller.rowDetail(row))
    }

    private func cellText(_ text: String, width: CGFloat?, color: Color = Theme.text,
                          weight: Font.Weight = .regular, align: Alignment = .leading) -> some View {
        Text(text)
            .font(.system(size: 12, weight: weight, design: .monospaced))
            .foregroundColor(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: width, alignment: align)
    }

    // MARK: History and curve

    private var historyPanel: some View {
        PanelBox(padding: EdgeInsets(top: 10, leading: 12, bottom: 8, trailing: 12)) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(controller.historyTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.dim)
                    Spacer()
                    Button("导出 CSV") { controller.exportCSV() }
                        .buttonStyle(CompactButtonStyle())
                        .disabled(controller.busy || controller.history.isEmpty)
                    Button("清除记录") { controller.clearHistory() }
                        .buttonStyle(CompactButtonStyle())
                        .disabled(controller.busy || controller.history.isEmpty)
                }
                HStack(spacing: 6) {
                    cellText("时间", width: 108, color: Theme.dim, weight: .semibold)
                    cellText("组", width: 28, color: Theme.dim, weight: .semibold)
                    cellText("kHz", width: 50, color: Theme.dim, weight: .semibold)
                    cellText("往返 ms", width: 68, color: Theme.dim, weight: .semibold, align: .trailing)
                    cellText("报告 ms", width: 68, color: Theme.dim, weight: .semibold, align: .trailing)
                    cellText("偏差 ms", width: 62, color: Theme.dim, weight: .semibold, align: .trailing)
                    cellText("输出 → 输入", width: nil, color: Theme.dim, weight: .semibold)
                    cellText("状态", width: 96, color: Theme.dim, weight: .semibold)
                }
                .frame(height: 18)
                Rectangle().fill(Theme.border).frame(height: 1)
                if controller.history.isEmpty {
                    Text("尚无测量记录")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.dim.opacity(0.8))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(controller.history) { row in
                                historyRow(row)
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func historyRow(_ row: LatencyRow) -> some View {
        let formatter = historyFormatter
        return HStack(spacing: 6) {
            cellText(formatter.string(from: row.time), width: 108, color: Theme.dim)
            cellText("\(row.group)", width: 28)
            cellText(row.rateText, width: 50)
            cellText(row.resultText, width: 68, color: row.samples != nil ? Theme.aqua : Theme.dim, align: .trailing)
            cellText(row.sumText, width: 68, align: .trailing)
            cellText(row.diffText, width: 62, align: .trailing)
            Text(row.pairText)
                .font(.system(size: 12))
                .foregroundColor(Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            cellText(row.status, width: 96, color: row.status == "正常" ? Theme.dim : Theme.orange)
        }
        .frame(height: 23)
        .background(Color.white.opacity(0.018))
        .help(controller.rowDetail(row))
    }

    private var historyFormatter: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }

    private var curvePanel: some View {
        PanelBox(padding: EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)) {
            VStack(alignment: .leading, spacing: 7) {
                Text("回传互相关")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.dim)
                LatencyCurveView(match: controller.lastMatch)
                    .frame(height: 128)
                if let match = controller.lastMatch {
                    let peakText = String(format: "%.1f", match.peak)
                    let noiseText = String(format: "%.1f", match.noise)
                    Text("峰值 \(peakText) dBFS   ·   底噪 \(noiseText) dBFS   ·   相关 \(String(format: "%.3f", match.quality))")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(match.note.isEmpty ? "匹配正常" : match.note)
                        .font(.system(size: 12))
                        .foregroundColor(match.note.isEmpty ? Theme.dim : Theme.orange)
                    Text(match.samples != nil ? "在 0–1000 ms 范围内搜索绝对值最大的可靠匹配峰，可识别反相回传。" : "未形成有效回传；曲线显示搜索范围。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.dim.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("测试完成后显示归一化 FFT 互相关曲线，横轴 0–1000 ms。")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Text("同一设备按收发采样点位置差测量；跨设备使用回调时钟估算，可能受调度抖动、时钟漂移和重采样影响。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.dim.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}
