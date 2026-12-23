# AP Tool · Windows / macOS

本仓库包含同一款音频测试工具的两个平台实现：

| 目录 | 平台 | 音频接口 | 状态 |
| --- | --- | --- | --- |
| [`Windows/`](Windows/) | Windows x64 | ASIO（NAudio），WPF 界面 | 原工程，整体移入该目录，代码未改动 |
| [`macOS/`](macOS/) | macOS 14+ | CoreAudio，SwiftUI + AppKit | 新建，功能对应 Windows 版 |

## 启动

- Windows：双击 `Windows/dist/APTool.exe`（说明见 [`Windows/README.md`](Windows/README.md)）。
- macOS：双击 `macOS/dist/APTool.app`，或执行：

  ```bash
  cd macOS
  ./build.sh release
  open dist/APTool.app
  ```

## 说明

- Windows 工程的文件现在都在 `Windows/` 下，原 README 中的相对路径（例如 `dist/APTool.exe`、`driver/APVoltASIO.dll`、`tests/Verify.csproj`）请以 `Windows/` 为当前目录理解，例如 `Windows/dist/APTool.exe`。
- macOS 版的详细功能、与 Windows 版的差异、构建与测试方法见 [`macOS/README.md`](macOS/README.md)。
- 两个平台均默认关闭信号输出；开始测试前请先确认接线并调低监听音量。
