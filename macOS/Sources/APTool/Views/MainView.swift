import SwiftUI
import AppKit
import UniformTypeIdentifiers
import APToolCore

struct MainView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var windows = WindowManager.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(alignment: .top, spacing: 18) {
                setupPanel
                    .frame(width: 388)
                outputPanel
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            footer
        }
        .background(Theme.background)
        .foregroundColor(Theme.text)
        .frame(minWidth: 1000, minHeight: 700)
        .disabled(false)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.aqua)
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(Color(hex: "#112831"))
                }
                .frame(width: 36, height: 36)
                Text("AP Tool")
                    .font(.system(size: 23, weight: .bold))
                    .foregroundColor(Theme.text)
                    .padding(.leading, 13)
                    .padding(.trailing, 17)
                Rectangle().fill(Color(hex: "#384558")).frame(width: 1, height: 20)
                Text("CoreAudio 音频测试")
                    .font(.system(size: 15))
                    .foregroundColor(Theme.dim)
                    .padding(.leading, 17)
            }
            Spacer()
            Text("已识别 \(model.devices.count) 个 CoreAudio 设备")
                .font(.system(size: 13))
                .foregroundColor(Theme.dim)
                .padding(.trailing, 18)
            Button {
                model.refreshDevices()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color(hex: "#DAE6F5"))
                    Text("刷新设备")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .help("重新扫描设备列表，保留当前连接")
            .disabled(model.latencyBusy)
        }
        .padding(.horizontal, 24)
        .frame(height: 62)
        .background(Theme.header)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }

    // MARK: - Left setup panel

    private var inputDeviceOptions: [String] {
        [""] + model.inputDevices.map { $0.uid } + (model.inputUID.isEmpty || model.inputDevices.contains(where: { $0.uid == model.inputUID }) ? [] : [model.inputUID])
    }

    private var outputDeviceOptions: [String] {
        [""] + model.outputDevices.map { $0.uid } + (model.outputUID.isEmpty || model.outputDevices.contains(where: { $0.uid == model.outputUID }) ? [] : [model.outputUID])
    }

    private var setupPanel: some View {
        PanelBox(padding: EdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 18)) {
            VStack(spacing: 0) {
                inputSection
                Rectangle().fill(Theme.divider).frame(height: 1).padding(.vertical, 2)
                outputSection
                Rectangle().fill(Theme.divider).frame(height: 1).padding(.vertical, 2)
                signalSection
                powerButton
                    .padding(.top, 4)
                monitorSwitches
                    .padding(.top, 5)
            }
            .disabled(model.latencyBusy)
        }
        .frame(maxHeight: .infinity)
    }

    private var inputSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Image(systemName: "arrow.right.to.line")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.aqua)
                Text("音频输入")
                    .font(.system(size: 16, weight: .semibold))
                    .padding(.leading, 10)
                Spacer()
                Button {
                    WindowManager.shared.openRecorder(model: model)
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Theme.coral).frame(width: 8, height: 8)
                        Text(model.recorderRunning ? "录制中" : "录制").font(.system(size: 12))
                    }
                }
                .buttonStyle(CompactButtonStyle())
                .help("打开多通道录制窗口")
                .padding(.trailing, 7)
                Button("驱动面板") {
                    model.openDriverPanel()
                }
                .buttonStyle(CompactButtonStyle())
                .help("打开“音频 MIDI 设置”配置设备")
            }
            .frame(height: 30)

            labeledRow("驱动") {
                DarkMenuPicker(options: inputDeviceOptions, label: { model.deviceName(uid: $0) },
                               selection: Binding(get: { model.inputUID }, set: { model.selectInput($0) }),
                               width: 294)
            }
            labeledRow("通道") {
                ChannelPickerView(names: model.inputChannelNames, selected: model.inputChannels,
                                  enabled: model.inputSessionExists,
                                  onChange: { model.setInputChannels($0) })
                    .frame(width: 294)
            }
            labeledRow("采样率") {
                HStack(spacing: 4) {
                    DarkMenuPicker(options: model.inputRates.isEmpty ? [0] : model.inputRates,
                                   label: { model.inputRates.isEmpty ? "—" : "\($0) Hz" },
                                   selection: Binding(get: { model.inputRate }, set: { model.setInputRate($0) }),
                                   width: 140)
                        .disabled(model.inputRates.count <= 1)
                    Text("缓冲区")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.dim)
                        .frame(width: 52)
                    DarkMenuPicker(options: model.inputSizes.isEmpty ? [0] : model.inputSizes,
                                   label: { model.inputSizes.isEmpty ? "—" : "\($0) 帧" },
                                   selection: Binding(get: { model.inputBuffer }, set: { model.setInputBuffer($0) }),
                                   width: 90)
                        .disabled(model.inputSizes.count <= 1)
                }
                .frame(width: 294, alignment: .leading)
            }
        }
    }

    private var outputSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Image(systemName: "arrow.up.line.horizontal.below.rectangle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.aqua)
                Text("音频输出")
                    .font(.system(size: 16, weight: .semibold))
                    .padding(.leading, 10)
                Spacer()
                Button("往返延迟") {
                    WindowManager.shared.openLatency(model: model)
                }
                .buttonStyle(CompactButtonStyle())
                .foregroundColor(Theme.aqua)
                .help("测试输出到输入的往返延迟")
                .padding(.trailing, 7)
                Button("驱动面板") {
                    model.openDriverPanel()
                }
                .buttonStyle(CompactButtonStyle())
                .help("打开“音频 MIDI 设置”配置设备")
            }
            .frame(height: 30)

            labeledRow("驱动") {
                DarkMenuPicker(options: outputDeviceOptions, label: { model.deviceName(uid: $0) },
                               selection: Binding(get: { model.outputUID }, set: { model.selectOutput($0) }),
                               width: 294)
            }
            labeledRow("通道") {
                ChannelPickerView(names: model.outputChannelNames, selected: model.outputChannels,
                                  enabled: model.outputSessionExists,
                                  onChange: { model.setOutputChannels($0) })
                    .frame(width: 294)
            }
            labeledRow("采样率") {
                HStack(spacing: 4) {
                    DarkMenuPicker(options: model.outputRates.isEmpty ? [0] : model.outputRates,
                                   label: { model.outputRates.isEmpty ? "—" : "\($0) Hz" },
                                   selection: Binding(get: { model.outputRate }, set: { model.setOutputRate($0) }),
                                   width: 140)
                        .disabled(model.outputRates.count <= 1)
                    Text("缓冲区")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.dim)
                        .frame(width: 52)
                    DarkMenuPicker(options: model.outputSizes.isEmpty ? [0] : model.outputSizes,
                                   label: { model.outputSizes.isEmpty ? "—" : "\($0) 帧" },
                                   selection: Binding(get: { model.outputBuffer }, set: { model.setOutputBuffer($0) }),
                                   width: 90)
                        .disabled(model.outputSizes.count <= 1)
                }
                .frame(width: 294, alignment: .leading)
            }
        }
    }

    private func labeledRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0) {
            Text(label)
                .font(.system(size: 13))
                .foregroundColor(Theme.dim)
                .frame(width: 57, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .frame(height: 35)
    }

    private var signalSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("信号")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 57, alignment: .leading)
                let modeNames = ["正弦波", "方波", "噪声", "恒定值 (十六进制)", "加载音频文件"]
                DarkMenuPicker(options: Array(0..<5), label: { modeNames[$0] },
                               selection: Binding(get: { model.signalMode.rawValue },
                                                  set: { model.setMode(Signal(rawValue: $0) ?? .sine) }),
                               width: 185)
                Spacer(minLength: 6)
                if model.outputChannels.count > 1 && model.signalMode != .constant {
                    let target = (model.visibleOutputChannels.first ?? 0) + 1
                    Button {
                        model.setSync(!model.syncChannels)
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(model.syncChannels ? Theme.aqua : Color(hex: "#708198"))
                                .frame(width: 7, height: 7)
                            Text("同步 CH\(target)")
                                .font(.system(size: 12))
                                .foregroundColor(model.syncChannels ? Theme.aqua : Color(hex: "#E0E9F7"))
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 5).fill(model.syncChannels ? Theme.switchOn : Theme.button))
                    }
                    .buttonStyle(.plain)
                    .help("开启后，其余已选通道跟随首路的电平、频率和文件增益。关闭后可分开调节。")
                }
            }
            .frame(height: 32)

            editor
                .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var editor: some View {
        if model.signalMode == .constant {
            ConstantEditor(model: model)
                .frame(maxHeight: .infinity, alignment: .center)
        } else {
            VStack(spacing: 0) {
                if model.signalMode == .file {
                    HStack(spacing: 8) {
                        Text(model.clipTitle)
                            .font(.system(size: 13))
                            .foregroundColor(Theme.text)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(model.clipTooltip)
                        Spacer(minLength: 0)
                        Button("加载文件") { chooseClip() }
                            .buttonStyle(CompactButtonStyle())
                            .disabled(model.clipLoading)
                    }
                    .frame(height: 30)
                }
                HStack(spacing: 0) {
                    Text("通道").font(.system(size: 12)).foregroundColor(Theme.dim).frame(width: 57, alignment: .leading)
                    Text(model.signalMode == .file ? "增益 (dB)" : "电平 (dBFS)")
                        .font(.system(size: 12)).foregroundColor(Theme.dim)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 2)
                    if model.signalMode == .sine || model.signalMode == .square {
                        Text("频率 (Hz)").font(.system(size: 12)).foregroundColor(Theme.dim)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 5)
                    }
                }
                .frame(height: 24)
                .padding(.trailing, 13)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        ForEach(model.visibleOutputChannels, id: \.self) { channel in
                            editorRow(channel)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func editorRow(_ channel: Int) -> some View {
        let frequency = model.signalMode == .sine || model.signalMode == .square
        return HStack(spacing: 0) {
            Text(model.outputChannels.isEmpty ? "默认" : "CH \(channel + 1)")
                .font(.system(size: 13))
                .foregroundColor(model.linked ? Theme.aqua : Theme.dim)
                .frame(width: 57, alignment: .leading)
                .help("滚动列表浏览其他通道")
            let primary: EditorParameter = model.signalMode == .file ? .fileGain : .level
            NumberField(model: model, channel: channel, parameter: primary)
                .frame(maxWidth: .infinity)
            if frequency {
                NumberField(model: model, channel: channel, parameter: .frequency)
                    .frame(maxWidth: .infinity)
                    .padding(.leading, 5)
            }
        }
        .frame(height: 30)
        .padding(.trailing, 8)
    }

    private var powerButton: some View {
        Button {
            model.togglePower(!model.power)
        } label: {
            HStack(spacing: 0) {
                Text("信号输出")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(hex: "#F0F4FA"))
                Spacer()
                Text(model.power ? "开启" : "关闭")
                    .font(.system(size: 13))
                    .foregroundColor(model.power ? Theme.aqua : Color(hex: "#B7C5D6"))
                    .padding(.trailing, 10)
                ZStack(alignment: model.power ? .trailing : .leading) {
                    Capsule()
                        .fill(model.power ? Color(hex: "#169E87") : Color(hex: "#576980"))
                        .frame(width: 40, height: 22)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 16, height: 16)
                        .padding(3)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 6).fill(model.power ? Color(hex: "#174441") : Color(hex: "#283446")))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var monitorSwitches: some View {
        HStack(spacing: 8) {
            monitorSwitch("Scope Monitor", on: windows.scopeOpen) {
                windows.toggleMonitor(.scope, model: model)
            }
            monitorSwitch("FFT Spectrum Monitor", on: windows.fftOpen) {
                windows.toggleMonitor(.fft, model: model)
            }
        }
        .frame(height: 35)
    }

    private func monitorSwitch(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            monitorSwitchLabel(title, on: on)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 35)
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? Theme.switchOn : Theme.button))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func monitorSwitchLabel(_ title: String, on: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(on ? Theme.aqua : Color(hex: "#708198"))
                .frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(on ? Theme.aqua : Color(hex: "#E0E9F7"))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Right output panel

    private var outputPanel: some View {
        PanelBox(padding: EdgeInsets(top: 15, leading: 18, bottom: 8, trailing: 18)) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    HStack(spacing: 0) {
                        metricTab("电平", .level)
                        metricTab("THD+N", .thd)
                        metricTab("频率", .frequency)
                    }
                    Spacer(minLength: 6)
                    if model.metric == .thd {
                        ThdRecordControls(model: model, recorder: model.thdRecorder)
                            .padding(.trailing, 10)
                    }
                    Text("单位")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.dim)
                        .padding(.trailing, 10)
                    let units: [String] = model.metric == .thd ? ["%", "ppm", "dB"] : [model.displayUnitLabel]
                    DarkMenuPicker(options: units, label: { $0 },
                                   selection: Binding(get: { model.displayUnitLabel },
                                                      set: { model.thdUnit = $0 }),
                                   width: 85, height: 34)
                        .disabled(model.metric != .thd)
                        .opacity(model.metric != .thd ? 0.65 : 1)
                }
                .frame(height: 44)

                HStack(spacing: 0) {
                    Text(metricTitle)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.dim)
                    Spacer()
                    Text(model.sourceName)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.dim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 320, alignment: .trailing)
                        .help(model.sourceTooltip)
                }
                .frame(height: 44)

                MeterView(channels: model.inputChannels, readings: model.readings,
                          unit: model.displayUnitLabel, floating: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var metricTitle: String {
        switch model.metric {
        case .level: return "输入电平   ·   RMS"
        case .thd: return "失真加噪声   ·   THD+N"
        case .frequency: return "基波频率   ·   Hz"
        }
    }

    private func metricTab(_ title: String, _ metric: MeterMetric) -> some View {
        Button {
            model.metric = metric
        } label: {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(model.metric == metric ? Theme.aqua : Theme.dim)
                .padding(.horizontal, 17)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 6).fill(model.metric == metric ? Theme.switchOn : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 0) {
            Text(model.statusText)
                .font(.system(size: 13))
                .foregroundColor(model.statusIsError ? Theme.orange : Theme.dim)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(model.statusText)
            Spacer(minLength: 12)
            Text("CoreAudio   /   macOS")
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(Theme.dim)
                .padding(.leading, 12)
        }
        .padding(.horizontal, 24)
        .frame(height: 36)
        .background(Theme.header)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func chooseClip() {
        let panel = NSOpenPanel()
        panel.title = "加载音频文件"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio]
        panel.allowsOtherFileTypes = true
        if panel.runModal() == .OK, let url = panel.url {
            model.loadClip(url: url)
        }
    }
}

// MARK: - Compact button style

struct CompactButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12))
            .foregroundColor(Color(hex: "#E0E9F7"))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(configuration.isPressed ? Color(hex: "#435775") : Theme.button))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
    }
}

// MARK: - Editor fields

struct StepButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(Theme.text.opacity(configuration.isPressed ? 0.6 : 1))
            .frame(width: 22, height: 26)
            .contentShape(Rectangle())
    }
}

struct NumberField: View {
    @ObservedObject var model: AppModel
    let channel: Int
    let parameter: EditorParameter
    @State private var text = ""
    @FocusState private var focused: Bool

    private var currentText: String { model.valueText(for: channel, parameter: parameter) }

    var body: some View {
        HStack(spacing: 0) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 15, design: .monospaced))
                .foregroundColor(Theme.text)
                .padding(.leading, 6)
                .focused($focused)
                .onSubmit { commit() }
                .onChange(of: focused) { _, now in if !now { commit() } }
                .onKeyPress(.escape) {
                    text = currentText
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    model.adjustBy(channel: channel, parameter: parameter, delta: 1)
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    model.adjustBy(channel: channel, parameter: parameter, delta: -1)
                    return .handled
                }
            Button("−") {
                model.adjustBy(channel: channel, parameter: parameter,
                               delta: parameter == .frequency ? -10 : -1)
            }
            .buttonStyle(StepButtonStyle())
            .help(parameter == .frequency ? "−10 Hz" : "−1 dB")
            Button("+") {
                model.adjustBy(channel: channel, parameter: parameter,
                               delta: parameter == .frequency ? 10 : 1)
            }
            .buttonStyle(StepButtonStyle())
            .help(parameter == .frequency ? "+10 Hz" : "+1 dB")
        }
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(focused ? Theme.aqua : Theme.fieldBorder, lineWidth: 1))
        .onAppear { text = currentText }
        .onChange(of: currentText) { _, newValue in text = newValue }
        .help(parameter == .frequency ? "上下键微调 1 Hz，回车或移开焦点生效，Esc 恢复" : "上下键微调 1 dB，回车或移开焦点生效，Esc 恢复")
    }

    private func commit() {
        if !model.commitValue(channel: channel, parameter: parameter, text: text) {
            text = currentText
        } else {
            text = currentText
        }
    }
}

struct ConstantEditor: View {
    @ObservedObject var model: AppModel
    @State private var text = "00000000"
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                Text("数值")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.dim)
                    .frame(width: 57, alignment: .leading)
                HStack(spacing: 0) {
                    Text("0x")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.dim)
                        .padding(.leading, 10)
                    TextField("00000000", text: $text)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16, design: .monospaced))
                        .foregroundColor(Theme.text)
                        .focused($focused)
                        .onSubmit { commit() }
                        .onChange(of: focused) { _, now in if !now { commit() } }
                        .onKeyPress(.escape) {
                            text = model.constantText
                            return .handled
                        }
                    Text("32-bit HEX")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.dim)
                        .padding(.trailing, 12)
                }
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(focused ? Theme.aqua : Theme.fieldBorder, lineWidth: 1))
            }
            Text("直接输出补码，注意直流电平及监听音量。")
                .font(.system(size: 13))
                .foregroundColor(Theme.dim)
                .padding(.leading, 57)
        }
        .padding(.horizontal, 4)
        .onAppear { text = model.constantText }
        .onChange(of: model.constantText) { _, newValue in text = newValue }
    }

    private func commit() {
        if !model.commitConstant(text) { text = model.constantText }
    }
}

extension AppModel {
    var inputSessionExists: Bool { inputSession != nil }
    var outputSessionExists: Bool { outputSession != nil }
}
