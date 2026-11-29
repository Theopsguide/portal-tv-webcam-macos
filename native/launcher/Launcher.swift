import AppKit
import AVFoundation
import ServiceManagement
import SystemExtensions

final class Launcher: NSObject, NSApplicationDelegate, NSWindowDelegate, OSSystemExtensionRequestDelegate {
    private var extensionID: String { (Bundle.main.bundleIdentifier ?? "io.github.theopsguide.portalwebcam") + ".camera" }
    private let previewOnly = Bundle.main.object(forInfoDictionaryKey: "PortalSigningTeam") as? String == "UNSIGNED"
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 530, height: 208),
        styleMask: [.titled, .closable, .miniaturizable],
        backing: .buffered, defer: false)
    private let status = NSTextField(wrappingLabelWithString:
        "Add Portal Camera to macOS, then connect the Portal TV over USB-C.")
    private lazy var start = NSButton(title: "Start", target: self, action: #selector(startCamera))
    private lazy var stop = NSButton(title: "Stop", target: self, action: #selector(stopCamera))
    private lazy var settings = NSButton(title: "Camera Settings…", target: self, action: #selector(showSettings))
    private let controls = CameraControls()
    private let sink = PortalSink()
    private let previewLayer = AVSampleBufferDisplayLayer()
    private var previewWindow: NSWindow?
    private lazy var install = NSButton(title: "Add Portal Camera…", target: self, action: #selector(installCamera))
    private lazy var auto = NSButton(checkboxWithTitle: "Start camera on USB connection", target: self, action: #selector(toggleAuto))
    private lazy var atLogin = NSButton(checkboxWithTitle: "Open at login", target: self, action: #selector(toggleAtLogin))
    private var lastUSB = false
    private var autoPending = false
    private var usbMonitor: Timer?
    private var runner: Process?
    private var output: Pipe?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let appMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        appMenu.addItem(appMenuItem)
        let commands = NSMenu()
        commands.addItem(withTitle: "Quit Portal Webcam", action: #selector(NSApplication.terminate(_:)),
                         keyEquivalent: "q")
        appMenuItem.submenu = commands
        NSApp.mainMenu = appMenu

        status.maximumNumberOfLines = 4
        status.font = .systemFont(ofSize: 14)
        let buttons = NSStackView(views: [install, settings, stop, start])
        let preferences = NSStackView(views: [auto, atLogin])
        buttons.spacing = 10
        preferences.spacing = 22
        start.keyEquivalent = "\r"
        stop.isEnabled = false
        settings.isEnabled = false

        status.translatesAutoresizingMaskIntoConstraints = false
        buttons.translatesAutoresizingMaskIntoConstraints = false
        preferences.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window.contentView else { return }
        content.addSubview(status)
        content.addSubview(buttons)
        content.addSubview(preferences)
        NSLayoutConstraint.activate([
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            status.topAnchor.constraint(equalTo: content.topAnchor, constant: 30),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -23),
            preferences.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            preferences.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -21),
            status.bottomAnchor.constraint(lessThanOrEqualTo: preferences.topAnchor, constant: -12)
        ])
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        window.title = "Portal Camera \(version)"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        if previewOnly {
            status.stringValue = "Unsigned development build. Preview checks the USB feed locally. Signing is required to add the macOS camera."
            start.title = "Preview"
            install.isEnabled = false
            auto.isEnabled = false
            atLogin.isEnabled = false
        } else {
            auto.state = UserDefaults.standard.bool(forKey: "StartOnUSB") ? .on : .off
            atLogin.state = SMAppService.mainApp.status == .enabled ? .on : .off
            usbMonitor = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.checkUSB() }
            checkUSB()
        }
    }

    @objc private func startCamera() {
        guard previewOnly || PortalSink.available else {
            status.stringValue = "Add Portal Camera and approve it in System Settings before starting."
            return
        }
        launch("native")
    }

    @objc private func installCamera() {
        guard !previewOnly else { return }
        install.isEnabled = false
        status.stringValue = "Requesting macOS camera extension activation…"
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: extensionID, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        status.stringValue = "Approve Portal Camera in System Settings → General → Login Items & Extensions → Camera Extensions."
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        install.isEnabled = true
        status.stringValue = result == .willCompleteAfterReboot ? "Restart your Mac to enable Portal Camera."
            : "Portal Camera is installed. Connect the Portal over USB-C and click Start."
        lastUSB = false
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        install.isEnabled = true
        status.stringValue = "macOS could not add Portal Camera. \(error.localizedDescription)"
    }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension replacement: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        existing.bundleVersion == replacement.bundleVersion ? .cancel : .replace
    }

    @objc private func toggleAuto() {
        UserDefaults.standard.set(auto.state == .on, forKey: "StartOnUSB")
        lastUSB = false
        checkUSB()
    }

    @objc private func toggleAtLogin() {
        do {
            if atLogin.state == .on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval {
                status.stringValue = "Allow Portal Camera as a login item in System Settings."
            }
        } catch {
            atLogin.state = SMAppService.mainApp.status == .enabled ? .on : .off
            status.stringValue = "Could not change the login item. \(error.localizedDescription)"
        }
    }

    private func checkUSB() {
        let connected = PortalSink.usbConnected
        if !connected { autoPending = false }
        if connected && !lastUSB && auto.state == .on { autoPending = true }
        defer { lastUSB = connected }
        if connected && autoPending && auto.state == .on && runner == nil {
            autoPending = false
            startCamera()
        }
    }

    @objc private func showSettings() { controls.show(in: window) }

    private func drawPreview(_ sample: CMSampleBuffer) {
        guard stop.isEnabled else { return }
        if previewWindow == nil {
            let preview = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                                   styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
            preview.title = "Portal USB Preview"
            preview.center()
            preview.contentView?.wantsLayer = true
            preview.contentView?.layer = previewLayer
            previewLayer.videoGravity = .resizeAspect
            previewWindow = preview
            preview.orderFront(nil)
        }
        if #available(macOS 14, *) {
            previewLayer.sampleBufferRenderer.enqueue(sample)
        } else {
            previewLayer.enqueue(sample)
        }
    }

    private func clearPreview() {
        previewLayer.flushAndRemoveImage()
        previewWindow?.orderOut(nil)
        previewWindow = nil
    }

    private func receive(_ message: String) {
        if message.hasPrefix("CAMERA_CONTROL ") {
            let fields = message.split(separator: " ")
            if fields.count == 3, let port = UInt16(fields[1]),
               fields[2].range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil {
                let token = String(fields[2])
                let process = runner
                let preview: ((CMSampleBuffer) -> Void)? = previewOnly ? { [weak self] in self?.drawPreview($0) } : nil
                sink.start(port: port, token: token, preview: preview) { [weak self] live in
                    guard let self, let process, self.runner === process, self.stop.isEnabled else { return }
                    if live {
                        self.status.stringValue = self.previewOnly ? "Live USB preview. The unsigned build publishes video inside this app."
                            : "Portal video is live. Select Portal Camera and your Mac microphone."
                        self.controls.attach(port: port, token: token)
                        self.settings.isEnabled = true
                    } else {
                        self.controls.detach()
                        self.settings.isEnabled = false
                        self.status.stringValue = "The native camera lost the feed. Check the Portal, then click Start."
                        process.terminate()
                    }
                }
            }
            return
        }
        status.stringValue = message
    }

    private func launch(_ mode: String) {
        guard runner == nil, let resources = Bundle.main.resourceURL else { return }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = resources.appendingPathComponent("PortalSession")
        process.arguments = [mode, String(ProcessInfo.processInfo.processIdentifier)]
        process.standardOutput = pipe
        // Keep internal diagnostics out of the status line.
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            DispatchQueue.main.async { self?.finished(process) }
        }

        runner = process
        output = pipe
        status.stringValue = "Starting…"
        start.isEnabled = false
        stop.isEnabled = true
        // Stream status lines. Read in a background queue so split UTF-8 and EOF
        // are handled by the line decoder instead of by pipe read boundaries.
        let fd = pipe.fileHandleForReading.fileDescriptor
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let stream = fdopen(dup(fd), "r") else { return }
            defer { fclose(stream) }
            var line: UnsafeMutablePointer<CChar>?
            var capacity = 0
            defer { free(line) }
            while getline(&line, &capacity, stream) > 0, let line {
                let message = String(cString: line).trimmingCharacters(in: .newlines)
                DispatchQueue.main.async { [weak self] in
                    if self?.runner === process, self?.stop.isEnabled == true {
                        self?.receive(message)
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in self?.finished(process, outputClosed: true) }
        }
        do {
            try process.run()
            pipe.fileHandleForWriting.closeFile()
        } catch {
            pipe.fileHandleForWriting.closeFile()
            runner = nil
            output = nil
            start.isEnabled = true
            stop.isEnabled = false
            status.stringValue = "Could not start the Portal Webcam helper."
        }
    }

    @objc private func stopCamera() {
        guard let runner, runner.isRunning else { return }
        status.stringValue = "Stopping…"
        stop.isEnabled = false
        settings.isEnabled = false
        controls.detach()
        sink.stop()
        if previewOnly { clearPreview() }
        runner.terminate()
    }

    private var closedOutput = false

    private func finished(_ process: Process, outputClosed: Bool = false) {
        guard runner === process else { return }
        closedOutput = closedOutput || outputClosed
        guard closedOutput, !process.isRunning else { return }
        closedOutput = false
        runner = nil
        output = nil
        settings.isEnabled = false
        controls.detach()
        sink.stop()
        if previewOnly { clearPreview() }
        start.isEnabled = true
        if !stop.isEnabled {
            status.stringValue = "Camera stopped."
        } else if status.stringValue == "Starting…" {
            status.stringValue = "The camera helper stopped during startup."
        }
        stop.isEnabled = false
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard runner != nil else { return .terminateNow }
        quitting = true
        stopCamera()
        return .terminateLater
    }
}

@main enum PortalWebcamApp {
    static func main() {
        let app = NSApplication.shared
        let launcher = Launcher()
        app.setActivationPolicy(.regular)
        app.delegate = launcher
        app.run()
    }
}
