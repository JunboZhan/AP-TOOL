# AP Tool · macOS

AP Tool 的 macOS 版本，使用系统自带的 CoreAudio 直接访问音频设备，界面采用与 Windows 版一致的深色布局，覆盖主测量窗口、Scope / FFT 监视窗口、多通道录制窗口和往返延迟窗口。

已随工程构建好应用包：[dist/APTool.app](dist/APTool.app)，可直接双击启动。首次访问音频输入时，macOS 会请求麦克风权限（`系统设置 → 隐私与安全性 → 麦克风`），请允许 AP Tool。

---

## 功能概览

### 1. 主窗口

- **音频输入 / 音频输出** 分别选择设备（CoreAudio 设备列表，不要求厂商驱动，实测 Universal Audio Volt 876 可直接使用）。
- 输入、输出点击「通道」可多选 1 至 16 路；通道号与设备物理通道一致。同一设备同时作为输入和输出时自动共享一个数据流。
- 通道名读取自 CoreAudio 的逐通道元素名（`kAudioObjectPropertyElementName`），例如 Volt 876 会显示 `MIC/LINE/HI-Z 1`、`SPDIF L`、`LOOPBACK L`、`MON L`、`ADAT 1` 等设备实际名称；设备未提供名称或只返回裸数字时回退为 `Input n` / `Output n`。
- 采样率和缓冲区列表来自设备当前支持的范围，切换后回读设备实际值；共用设备的输入/输出设置同步更新。
- 左右声道/多路设备支持分别设置：
  - 信号源：正弦波、方波、噪声、恒定值（1–8 位十六进制，直接输出 32 位补码）、音频文件（循环播放，支持系统可解码的 WAV / AIFF / MP3 / M4A / FLAC 等）。
  - 每路电平（−120 至 0 dBFS，文件模式为增益）、频率（20 Hz 至当前采样率允许的上限）。
  - 「同步 CHn」可将首路的电平、频率和文件增益联动到其余已选通道，再次点击解除。
  - 信号输出开关每次启动默认关闭；输出通道清空时会自动关闭输出。
- 右侧测量页面：
  - **电平**：去直流、Blackman-Harris 加权窗 RMS，满幅正弦为 0 dBFS；浮点输入可显示超过 0 dBFS（如 +6 dBFS）；支持削波（满幅平台）检测和稳定单音的削波前正弦估算。
  - **THD+N**：先 FFT 找主峰，再用连续频率正弦拟合求残差；单位可切换 %、ppm、dB。
  - **频率**：正弦拟合估计基波频率（Hz）。
  - 约每 200 ms 更新一次，每路独立分析，最多 16 路；输入电平/THD+N/频率使用约 0.3–0.6 s 的分析窗（FFT 长度为不小于 0.30 × 采样率的 2 的幂）。
- **THD+N 趋势录制**：在 THD+N 页面右上角点击「录制 THD+N」即可开始录制（同时打开「THD+N 趋势」窗口），或在趋势窗口内点击「开始录制/停止录制」。程序按约 200 ms 的测量节拍记录每个已选输入通道的 THD+N，横轴为时间（秒），纵轴为 THD+N，可在 % / ppm / dB 之间切换（与主窗口 THD+N 单位一致，切换只改显示不影响已记录数据）。
  - 趋势窗口支持自动纵轴与 1-2-5 对数刻度（如 % 轴上的 0.001、0.002、0.005、0.01）、自动跟随最新时间；滚轮缩放 X/Y（Ctrl 仅缩放 Y），按住左键拖动平移，双击或「恢复视图」复位；悬停显示该时刻各通道数值；右侧列出各通道最新值与完整 CoreAudio 通道名，可单独显示/隐藏通道；显示录制时长、采样点数和停止原因；停止后可「清除」重新开始。
  - 录制在更换输入设备、输入通道、采样率/缓冲区，开始往返延迟测试，或关闭趋势窗口时自动停止并保留已记录曲线；下一次「开始录制」会清空上一段曲线。曲线数据保存在内存中，关闭趋势窗口后仍保留到下一次录制或清除。
  - 底部的状态栏在录制期间显示「THD+N 录制中」。
- 底部状态栏显示当前操作状态或错误信息；设备数据流中断超过约 2.5 秒会提示重新选择设备。

### 2. Scope Monitor（波形监视）

- 时间跨度 0.1 ms 至 200 ms，时间单位 ms / s / 采样点；幅度单位 FS、%FS、Hex、Int32、Float。
- 以首个可见通道最近的上升过零点对齐，保留其余通道的相位关系；右侧显示各通道采样峰值（Float 模式下显示）。
- 「波形插值」默认开启，使用加窗 sinc 带限插值重建波形；每个横向像素超过两个采样点时自动改为峰谷包络显示。
- 滚轮以鼠标位置为中心缩放 X/Y，Ctrl + 滚轮仅缩放 Y；按住左键拖动平移；双击绘图区或点击「恢复视图」复位；可暂停/继续。
- 通道可单独勾选显示/隐藏，或「全显 / 全隐」；隐藏通道不影响采集与测量。

### 3. FFT Spectrum Monitor（频谱监视）

- FFT 长度 256 至 128K 点（256 × 2ⁿ）。
- 窗函数：AP-Equiripple（按 APx500 4.5 手册描述的近似实现）、Blackman-Harris 3-term / 4-term、Dolph-Chebyshev 150 / 200 / 250 dB、Flat Top、Hann、None、Hamming、Blackman。
- 频率轴：20 Hz–20 kHz 对数、20 Hz–奈奎斯特频率对数（横轴自动适应采样率）、全频线性。
- 幅度单位：dBFS 或 Float 线性单边幅度；Float 模式下载波峰值显示在右侧通道列表。
- 支持与 Scope 相同的缩放、平移、暂停、通道隐藏和恢复视图操作。

### 4. 多通道录制

- 从主窗口「录音」按钮打开录制窗口；默认沿用主窗口已选输入通道，也可在窗口右侧单独勾选 1 至 16 路（最多 16 路）。
- 点击「开始录制」实时采集所选通道（Float32）；录制时长、数据量实时显示；关闭信号输出不会中断录制。
- 停止录制后显示叠加波形：
  - 自动寻找稳定周期并显示约 6.5 个周期；双击波形可在点击位置重新检测周期。
  - 滚轮缩放（默认同时缩放 X/Y；Ctrl + 滚轮仅缩放幅度 Y；Shift + 滚轮仅缩放时间 X）；左键拖动平移；底部时间滑块平移时间轴。
  - 「幅度复位」保持当前时间段只恢复纵轴；「完整波形」恢复整段视图。
  - X 轴单位：自动 / ms / s / 采样点；Y 轴单位：FS / %FS / Hex / Int32 / Float。
  - 右侧显示通道列表及采样峰值，可单独显示/隐藏通道。
- 保存格式：
  - **WAV 音频**：32 位浮点多声道 WAV，保留原采样率；通道编号非默认顺序时写入 `apCH` 块，与 Windows 版格式兼容。
  - **CSV · 十进制** / **CSV · 十六进制**：同 Windows 版列结构（`Sample,Time_s,CH{n}_{格式}`）。本机录制输入为 Float32，列如 `CH1_Float32`；十六进制列输出 8 位 IEEE 754 位模式。导入的整数 WAV 导出 CSV 时会按原整数位宽输出采样值。
- 导入文件：
  - 点击「导入文件」或直接把单个 `.wav` / `.csv` 拖入窗口；导入过程可取消。
  - WAV 支持 1–16 声道 16/24/32 位 PCM、32/64 位浮点；支持 `apCH` 通道映射块。
  - CSV 支持本工具导出的十进制/十六进制格式，从表头恢复物理通道号和格式，从时间列还原采样率。
  - 当前录音未保存时，开始新录制、导入或关闭窗口前会提示确认。
- 录音数据保存在内存中，容量上限按 WAV 约 4 GiB 计算（与 Windows 版的单文件上限一致）；保存时在目标目录写入临时文件再替换，可取消。

### 5. 往返延迟

- 主窗口「往返延迟」按钮打开。支持并行测 1–10 组，每组独立选择输出/回传输入设备、通道、采样率和缓冲区。
- 常规信号输出在测试开始前自动关闭，测试结束后保持关闭；测试期间的设备采样率/缓冲区如被改动，结束后会尝试恢复原设置。
- 手动测量可选 1、3、5、10 次和 −48 至 −6 dBFS 测试电平（步进 3 dB）；
- 自动测试按每组两端共同支持的常用采样率（8000–384000 Hz 中两端均支持的档位）从低到高各测一次，同档并行；可设置切换后的等待时间（非负整数毫秒，默认 20）。
- 测试信号：单一输出发送 40 ms 线性扫频；多组并行或同设备多路发送 112 ms 编码信号（黄金比例伪随机的二相编码，不同组使用不同编码）。
- 回传分析：FFT 互相关，在 0–1000 ms 范围内搜索可靠匹配峰；显示归一化互相关曲线、峰值/底噪 dBFS、相关系数和提示（削波、回传弱、底噪偏高、多峰、反相回传等）。
- 结果包含：往返毫秒、输入采样点、设备报告延迟估算（CoreAudio 设备延迟 + 流延迟 + 安全偏移，按各自采样率换算成毫秒后相加）、报告总计、偏差、模式（同设备实测 / 跨设备估算）、质量指标。
- 测量记录保存到 `~/Library/Application Support/APTool/latency.json`（最近 500 条，含组配置和等待时间）；支持导出 CSV（UTF-8 BOM、带完整路由和质量指标），「清除记录」需确认并保留测试设置与已导出文件。

---

## 与 Windows 版的对应关系与差异

| 项目 | Windows 版 | macOS 版 |
| --- | --- | --- |
| 音频接口 | ASIO，支持 32/64 位浮点和整数位宽 | CoreAudio，IOProc 原生 Float32 输入/输出；其余格式用于 WAV/CSV 导入导出 |
| Volt 设备 | 使用已安装驱动或附带 `APVoltASIO.dll` | 直接使用 macOS 系统驱动，无需额外安装（已在 Volt 876 上验证） |
| 驱动面板 | 打开 ASIO 驱动控制面板 | 打开系统「音频 MIDI 设置」（Audio MIDI Setup） |
| 主窗口测量 | 电平（dBFS）、THD+N（%/ppm/dB）、频率（Hz） | 相同口径与显示 |
| 编辑每路参数 | 文本框 + 滚轮 / Shift 细调 / Alt 滚轮翻通道 | 文本框 + `+/−` 按钮（频率 ±10 Hz，电平/增益 ±1 dB）+ 上下方向键（±1）；回车或移开焦点生效，Esc 恢复。macOS 数字输入框未实现逐格滚轮，缩放滚轮用于两张波形/频谱图 |
| 监视窗口 | Scope + FFT，支持缩放/平移/暂停/通道隐藏 | 相同；FFT 窗函数、单位、触发方式一致 |
| 多通道录制 | ASIO 原始位宽写临时文件，导出 WAV / CSV | CoreAudio Float32 存内存；WAV 32 位浮点、CSV 十进制/十六进制；导入 WAV/CSV、自动周期、缩放/平移、单位切换、拖入文件均支持 |
| 录音容量 | 单段约 4 GiB WAV | 相同的 4 GiB WAV 容量上限（按内存保存，超大录音请注意可用内存） |
| 往返延迟 | ASIO 报告延迟来自驱动；同设备按采样点位置差；跨设备用回调时钟估算 | 相同算法；报告延迟使用 CoreAudio 的 device latency + stream latency + safety offset 换算，显示为「报告」估算值；跨设备同样用回调时钟估算 |
| 设备自动重连 | 自动重连并恢复输出通道 | 未实现自动重连；数据流中断时状态栏提示，请重新选择设备或刷新设备列表 |
| 音频文件解码 | NAudio + Windows Media Foundation | AVFoundation（系统支持格式） |

其它说明：

- 满幅正弦定义为 0 dBFS；去直流，全带宽，不施加计权或 20 kHz 低通；显式超过满幅的浮点数据按实际幅度计并提示削波。
- 延迟测试需要物理回环接线或设备内部 Loopback 路由；软件不会把发生器数据直接当作输入读数。
- 自动采样率测试若设备拒绝某个采样率，该组记为「未测」，结束时恢复测试前设置。

---

## 构建

要求：macOS 14 及以上、Xcode 命令行工具（Swift 6 工具链）。不依赖第三方 Swift 包。

```bash
cd macOS
./build.sh release      # 构建并生成 dist/APTool.app
open dist/APTool.app
```

也可以直接：

```bash
swift build -c release
swift run -c release APTool
```

`build.sh` 会执行 `swift build -c release --disable-sandbox`，把可执行文件复制到 `dist/APTool.app/Contents/MacOS/APTool`，写入 `Info.plist`（含麦克风用途说明）并做本机临时签名。分发到其它 Mac 时建议使用自己的开发者证书签名和公证。

## 测试与验证

```bash
cd macOS

# 单元测试（合成信号、FFT/窗函数、录制导入导出、延迟 DSP/模拟回环、监视数据、周期检测等）
swift test --disable-sandbox

# 可选：真实音频设备冒烟测试（打开设备并运行 IOProc、静音采集；首次可能请求麦克风权限）
APTOOL_AUDIO_TEST=1 swift test --disable-sandbox --filter DeviceSmokeTests

# 可选：应用层硬件自检（选择双工设备、测量 2 路、运行振荡器 -120 dBFS、测试 Scope/FFT 数据管线、实时录制并保存 WAV）
./dist/APTool.app/Contents/MacOS/APTool --selftest

# 可选：离屏渲染各窗口和示意图到 /tmp/aptool-snapshots
./dist/APTool.app/Contents/MacOS/APTool --snapshot --snapshot-demo
```

本次实现时在本机（Apple Silicon Mac，设备含 Universal Audio Volt 876、内置麦克风/扬声器、LarkAudioDevice）验证结果：

- `swift test`：18 个核心单元测试全部通过（Analyzer 正弦/方波/削波估算、Generator、Spectrum 全部窗函数、Scope 插值、MonitorData Scope/FFT、LatencyDsp 扫频/编码/反相、LatencyRound 模拟回环收发、LatencyLog 持久化/CSV、录音 WAV/CSV 往返与整数 WAV 导入、Clip 解码、周期视图）。
- 离屏快照 `--snapshot-demo` 另验证了 THD+N 趋势窗口在 dB、%、ppm 三种纵轴单位下的坐标刻度、曲线绘制与悬停读数框。
- `DeviceSmokeTests`：Volt 876 输入流采集 1 秒收到 51200 个采样点并得到读数；内置扬声器输出流 IOProc 回调正常。
- `--selftest`：选择 Volt 876 输入/输出、2 路采集与电平读数、THD+N 单位切换、THD+N 趋势录制（2 路、约 1.15 秒、6 个采样点，运行中切换主页面仍继续记录）、-120 dBFS 静音测试输出、Scope/FFT 控制器、实时 2 路录制约 0.9 秒并保存 WAV 均成功。
- 往返延迟的收发与相关分析通过模拟回环单元测试验证；实际声学/数字回环延迟需按现场接线测试。

## 目录结构

```
macOS/
  Package.swift                 SwiftPM 工程（APToolCore 库 + APTool 可执行程序 + 测试）
  build.sh                      构建 .app 脚本
  dist/APTool.app               已构建的应用包
  Sources/
    APToolCore/                 音频引擎与 DSP（无 UI 依赖）
      DSP.swift                 FFT、Analyzer、Spectrum 窗函数、Scope 插值、MonitorData
      Signal.swift              Clip（AVFoundation 解码）、Generator、SignalPath
      Recording.swift           Capture 环形缓冲、Recording 存取、WAV/CSV 导入导出
      CoreAudio.swift           CoreAudio 设备枚举与双工 IOProc 会话
      Latency.swift             延迟测试信号、互相关分析、收发流、结果与记录
      PeriodicView.swift        录制波形稳定周期检测与幅度适配
    APTool/                     界面与状态
      APToolApp.swift, WindowManager.swift, SnapshotRunner.swift
      AppModel.swift            主窗口状态与设备/信号协调
      ThdRecorder.swift         THD+N 趋势录制数据、单位换算与格式化
      Theme.swift              主题、调色板与控件样式
      Views/                    MainView / ChannelPickerView / MeterView / Monitor* / Recording* / Latency* / ThdTrendView / PlotViews
  Tests/APToolTests/            单元测试、硬件冒烟测试
```
