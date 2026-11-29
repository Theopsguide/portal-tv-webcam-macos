import AppKit
import ServiceManagement

final class Launcher: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 480, height: 200),
        styleMask: [.titled, .closable, .miniaturizable],
        backing: .buffered, defer: false)
    private let status = NSTextField(wrappingLabelWithString:
        "Connect the powered Portal TV with a USB-C data cable, then click Start.")
    private lazy var start = NSButton(title: "Start", target: self, action: #selector(startCamera))
    private lazy var stop = NSButton(title: "Stop", target: self, action: #selector(stopCamera))
    private lazy var settings = NSButton(title: "Camera Settings…", target: self, action: #selector(showSettings))
    private lazy var autoStart = NSButton(checkboxWithTitle: "Start on USB connection", target: self, action: #selector(toggleAutoStart))
    private lazy var openAtLogin = NSButton(checkboxWithTitle: "Open at login", target: self, action: #selector(toggleLogin))
    private let controls = CameraControls()
    private lazy var statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private lazy var menuStatus = NSMenuItem(title: "Camera stopped", action: nil, keyEquivalent: "")
    private lazy var menuStart = menuItem("Start Camera", #selector(startCamera))
    private lazy var menuStop = menuItem("Stop Camera", #selector(stopCamera))
    private lazy var menuSettings = menuItem("Camera Settings…", #selector(showSettings))
    private var usbPolicy = USBStartPolicy()
    private var monitor: Timer?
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
        let buttons = NSStackView(views: [settings, stop, start])
        let preferences = NSStackView(views: [autoStart, openAtLogin])
        preferences.spacing = 16
        buttons.spacing = 10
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
            preferences.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -18),
            status.bottomAnchor.constraint(lessThanOrEqualTo: preferences.topAnchor, constant: -12)
        ])
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        window.title = "Portal Webcam \(version)"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        autoStart.state = UserDefaults.standard.bool(forKey: "StartOnUSB") ? .on : .off
        openAtLogin.state = SMAppService.mainApp.status == .enabled ? .on : .off
        setupMenu()
        showControls()

        if CommandLine.arguments.contains("--test-pattern") {
            launch("test")
        } else {
            monitor = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.checkUSB() }
            checkUSB()
        }
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func setupMenu() {
        statusItem.button?.image = NSImage(systemSymbolName: "video", accessibilityDescription: "Portal Webcam")
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in [menuStatus, .separator(), menuStart, menuStop, menuSettings, menuItem("Open Portal Webcam", #selector(showControls)),
                     .separator(), menuItem("Quit Portal Webcam", #selector(quit))] { menu.addItem(item) }
        statusItem.menu = menu
        updateMenu()
    }

    private func updateMenu() {
        menuStart.isEnabled = start.isEnabled
        menuStop.isEnabled = stop.isEnabled
        menuSettings.isEnabled = settings.isEnabled
        if settings.isEnabled { menuStatus.title = "Camera live" }
        else if runner != nil { menuStatus.title = "Camera starting or stopping" }
        else { menuStatus.title = "Camera stopped" }
        statusItem.button?.image = NSImage(systemSymbolName: settings.isEnabled ? "video.fill" : "video", accessibilityDescription: "Portal Webcam")
    }

    @objc private func showControls() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleAutoStart() {
        UserDefaults.standard.set(autoStart.state == .on, forKey: "StartOnUSB")
        usbPolicy.reconsider()
        checkUSB()
    }

    @objc private func toggleLogin() {
        do {
            if openAtLogin.state == .on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval {
                status.stringValue = "Allow Portal Webcam as a login item in System Settings."
            }
        } catch {
            openAtLogin.state = SMAppService.mainApp.status == .enabled ? .on : .off
            status.stringValue = "Could not change the login item. \(error.localizedDescription)"
        }
    }

    private func checkUSB() {
        if usbPolicy.update(connected: USBPortal.connected, enabled: autoStart.state == .on,
                            idle: runner == nil && !quitting) { startCamera() }
    }

    @objc private func startCamera() {
        launch("start")
    }

    @objc private func showSettings() {
        showControls()
        controls.show(in: window)
    }

    private func receive(_ message: String) {
        if message.hasPrefix("CAMERA_CONTROL ") {
            let fields = message.split(separator: " ")
            if fields.count == 3, let port = UInt16(fields[1]),
               fields[2].range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil {
                controls.attach(port: port, token: String(fields[2]))
                settings.isEnabled = true
                updateMenu()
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
        updateMenu()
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
            updateMenu()
            status.stringValue = "Could not start the Portal Webcam helper."
        }
    }

    @objc private func stopCamera() {
        guard let runner, runner.isRunning else { return }
        status.stringValue = "Stopping…"
        stop.isEnabled = false
        settings.isEnabled = false
        controls.detach()
        updateMenu()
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
        start.isEnabled = true
        if !stop.isEnabled {
            status.stringValue = "Camera stopped."
        } else if status.stringValue == "Starting…" {
            status.stringValue = "The camera helper stopped during startup."
        }
        stop.isEnabled = false
        updateMenu()
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        window.orderOut(nil)
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showControls()
        return true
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
        let obsBundleID = "com.obsproject.obs-studio"
        let arguments = CommandLine.arguments
        if arguments.count == 2, arguments[1] == "--obs-pid" {
            guard let obs = NSRunningApplication.runningApplications(withBundleIdentifier: obsBundleID).first,
                  !obs.isTerminated else { exit(1) }
            print(obs.processIdentifier)
            exit(0)
        }
        if arguments.count == 3, ["--quit-owned-obs", "--hide-owned-obs"].contains(arguments[1]) {
            guard let pid = Int32(arguments[2]), let obs = NSRunningApplication(processIdentifier: pid),
                  obs.bundleIdentifier == obsBundleID else { exit(1) }
            exit((arguments[1] == "--quit-owned-obs" ? obs.terminate() : obs.hide()) ? 0 : 1)
        }
        let app = NSApplication.shared
        let launcher = Launcher()
        app.setActivationPolicy(.regular)
        app.delegate = launcher
        app.run()
    }
}
