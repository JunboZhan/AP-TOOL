# Volt 1 Gen 2 浮点音频格式核查

2026-12-18，Windows x64，VID 2B5A，PID 002C。通过 USB 集线器读取配置描述符，初始化 ASIO 查询通道信息，并查询 WASAPI 端点格式。未启动音频流，未更换驱动。

## USB Audio 2.0

| 相对主机的方向 | 接口 / 备用设置 | 数据端点 | 通道数 | bmFormats | 子槽 / 有效位 |
| --- | --- | --- | --- | --- | --- |
| 录音 IN | 2 / 1 | 0x82 | 6 | 0x00000004 (IEEE_FLOAT) | 4 字节 / 32 位 |
| 播放 OUT | 1 / 1 | 0x03 | 4 | 0x00000004 (IEEE_FLOAT) | 4 字节 / 32 位 |

0x81 是播放反馈端点。音频流接口均只有一个非零备用设置。配置描述符不能证明设备内部混音后是否保留了超出 ±1 的采样值。

## 原厂驱动

Universal Audio Volt 在 44.1 kHz 下报告的 ASIO 输入 1–6 和输出 1–4 均为 Int32LSB。输入 5、6 分别是 MON L、MON R。

WASAPI 共享混音格式为双声道 44.1 kHz Float32。对当前可见的 3 个录音和 2 个播放端点，独占模式下查询 44.1、48 kHz 的 IEEE Float32 和 WAVEFORMATEXTENSIBLE Float32 均未获支持。每个方向都查询了双声道及对应的 USB 全通道数。作为对照，MON L/R 录音和播放端点均报告支持独占双声道 44.1 kHz PCM16。未查询 KS 直接访问能力。

## 原始 USB 配置描述符

左侧是十六进制偏移。播放和录音的 AS_GENERAL 描述符分别位于 007F 和 00BD，FORMAT_TYPE 描述符分别位于 008F 和 00CD。

```text
2B5A:002C configurations=1, active=1
0000  09 02 14 01 05 01 00 C0 00
0009  08 0B 00 03 01 00 20 00
0011  09 04 00 00 00 01 01 20 02
001A  09 24 01 00 02 08 53 00 01
0023  08 24 0A 29 03 07 00 0F
002B  08 24 0B 28 01 29 03 0E
0033  11 24 02 02 01 01 00 28 04 00 00 00 00 04 00 00 02
0044  0C 24 03 14 01 03 00 02 28 00 00 00
0050  11 24 02 01 01 02 00 28 06 00 00 00 00 08 00 00 00
0061  0C 24 03 16 01 01 00 01 28 00 00 02
006D  09 04 01 00 00 01 02 20 02
0076  09 04 01 01 02 01 02 20 02
007F  10 24 01 02 00 01 04 00 00 00 04 00 00 00 00 04
008F  06 24 02 01 04 20
0095  07 05 03 05 90 01 01
009C  08 25 01 00 00 02 08 00
00A4  07 05 81 11 04 00 04
00AB  09 04 02 00 00 01 02 20 02
00B4  09 04 02 01 01 01 02 20 02
00BD  10 24 01 16 00 01 04 00 00 00 06 00 00 00 00 08
00CD  06 24 02 01 04 20
00D3  07 05 82 05 58 02 01
00DA  08 25 01 00 00 02 08 00
00E2  09 04 03 00 00 FE 01 01 02
00EB  09 21 05 FA 00 00 04 10 01
00F4  09 04 04 00 02 03 00 00 02
00FD  09 21 10 01 00 01 22 F6 00
0106  07 05 84 03 40 00 01
010D  07 05 01 03 40 00 01
```

格式依据见 [USB-IF Audio Devices Rev. 2.0](https://www.usb.org/document-library/audio-devices-rev-20-and-adopters-agreement)、[微软 USB Audio 2.0 驱动文档](https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/usb-2-0-audio-drivers) 和 [IAudioClient::IsFormatSupported](https://learn.microsoft.com/en-us/windows/win32/api/audioclient/nf-audioclient-iaudioclient-isformatsupported)。
