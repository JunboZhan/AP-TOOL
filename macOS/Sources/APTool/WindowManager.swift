import Foundation
import SwiftUI
import AppKit
import APToolCore

@MainActor
final class WindowManager: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = WindowManager()

    @Published private(set) var scopeOpen = false
    @Published private(set) var fftOpen = false
    @Published private(set) var recordingOpen = false
    @Published private(set) var latencyOpen = false
    @Published private(set) var thdTrendOpen = false

    private var scopeWindow: NSWindow?
    private var scopeController: MonitorController?
    private var fftWindow: NSWindow?
    private var fftController: MonitorController?
    private var recordingWindow: NSWindow?
    private var recordingController: RecordingController?
    private var latencyWindow: NSWindow?
    private var latencyController: LatencyController?
    private var thdWindow: NSWindow?
    private weak var thdModel: AppModel?

    private override init() {
        super.init()
    }

    private func makeWindow(title: String, size: NSSize, minSize: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = title
        window.minSize = minSize
        window.backgroundColor = NSColor(hex: "#10151E")
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.delegate = self
        return window
    }

    private func place(_ window: NSWindow, horizontal: CGFloat, vertical: CGFloat) {
        guard let screen = NSScreen.main else { window.center(); return }
        let visible = screen.visibleFrame
        let size = window.frame.size
        let x = visible.minX + max(0, (visible.width - size.width) * horizontal)
        let y = visible.minY + max(0, (visible.height - size.height) * vertical)
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: Monitors

    func toggleMonitor(_ kind: MonitorKind, model: AppModel) {
        if kind == .scope {
            if let window = scopeWindow {
                window.close()
            } else {
                let controller = MonitorController(kind: .scope, model: model)
                let window = makeWindow(title: "Scope Monitor", size: NSSize(width: 1220, height: 700),
                                        minSize: NSSize(width: 960, height: 520))
                window.contentView = NSHostingView(rootView: MonitorView(controller: controller))
                window.setContentSize(NSSize(width: 1220, height: 700))
                place(window, horizontal: 0.22, vertical: 0.25)
                scopeController = controller
                scopeWindow = window
                scopeOpen = true
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        } else {
            if let window = fftWindow {
                window.close()
            } else {
                let controller = MonitorController(kind: .fft, model: model)
                let window = makeWindow(title: "FFT Spectrum Monitor", size: NSSize(width: 1280, height: 720),
                                        minSize: NSSize(width: 1000, height: 540))
                window.contentView = NSHostingView(rootView: MonitorView(controller: controller))
                window.setContentSize(NSSize(width: 1280, height: 720))
                place(window, horizontal: 0.78, vertical: 0.75)
                fftController = controller
                fftWindow = window
                fftOpen = true
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    // MARK: Recording

    func openRecorder(model: AppModel) {
        if let window = recordingWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = RecordingController(model: model)
        let window = makeWindow(title: "多通道录制", size: NSSize(width: 1120, height: 740),
                                minSize: NSSize(width: 960, height: 620))
        window.contentView = NSHostingView(rootView: RecordingView(controller: controller))
        window.setContentSize(NSSize(width: 1120, height: 740))
        window.center()
        recordingController = controller
        recordingWindow = window
        recordingOpen = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Latency

    func openLatency(model: AppModel) {
        if let window = latencyWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = LatencyController(model: model)
        let window = makeWindow(title: "往返延迟", size: NSSize(width: 1320, height: 840),
                                minSize: NSSize(width: 1180, height: 760))
        window.contentView = NSHostingView(rootView: LatencyView(controller: controller))
        window.setContentSize(NSSize(width: 1320, height: 840))
        window.center()
        controller.onReadyToClose = { [weak self, weak window] in
            window?.close()
            _ = self
        }
        latencyController = controller
        latencyWindow = window
        latencyOpen = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: THD+N trend

    func openThdTrend(model: AppModel) {
        if let window = thdWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = makeWindow(title: "THD+N 趋势", size: NSSize(width: 1120, height: 680),
                                minSize: NSSize(width: 920, height: 560))
        window.contentView = NSHostingView(rootView: ThdTrendView(recorder: model.thdRecorder, model: model))
        window.setContentSize(NSSize(width: 1120, height: 680))
        window.center()
        thdWindow = window
        thdModel = model
        thdTrendOpen = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Delegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === recordingWindow {
            return recordingController?.requestClose() ?? true
        }
        if sender === latencyWindow {
            return latencyController?.requestClose() ?? true
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === scopeWindow {
            scopeController?.stop()
            scopeController = nil
            scopeWindow = nil
            scopeOpen = false
        } else if window === fftWindow {
            fftController?.stop()
            fftController = nil
            fftWindow = nil
            fftOpen = false
        } else if window === recordingWindow {
            recordingController?.windowClosed()
            recordingController = nil
            recordingWindow = nil
            recordingOpen = false
        } else if window === latencyWindow {
            latencyController = nil
            latencyWindow = nil
            latencyOpen = false
        } else if window === thdWindow {
            thdModel?.stopThdRecording(reason: "趋势窗口已关闭，录制已停止。")
            thdWindow = nil
            thdModel = nil
            thdTrendOpen = false
        }
    }

    func closeAuxiliaryWindows() {
        scopeWindow?.delegate = nil
        fftWindow?.delegate = nil
        recordingWindow?.delegate = nil
        latencyWindow?.delegate = nil
        thdWindow?.delegate = nil
        scopeWindow?.close()
        fftWindow?.close()
        recordingWindow?.close()
        latencyWindow?.close()
        thdWindow?.close()
    }
}
