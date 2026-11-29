import AppKit

final class CameraControls: NSObject, URLSessionTaskDelegate {
    private struct Snapshot: Decodable {
        let values: [String: Int]
        let exposureMin: Int
        let exposureMax: Int
        let exposureStep: Double
        let whiteBalanceModes: [Int]
        let autoFramingSupported: Bool

        func supports(_ name: String, value: Int) -> Bool {
            switch name {
            case "zoom": return (100...200).contains(value)
            case "brightness", "contrast": return (60...140).contains(value)
            case "mirror": return value == 0 || value == 1
            case "exposure": return exposureMin < exposureMax && value >= exposureMin && value <= exposureMax
            case "whiteBalance": return whiteBalanceModes.count > 1 && whiteBalanceModes.contains(value)
            case "autoFrame": return autoFramingSupported && (value == 0 || value == 1)
            default: return false
            }
        }
    }

    private static let defaults = ["zoom": 100, "brightness": 100, "contrast": 100, "mirror": 0,
                                   "exposure": 0, "whiteBalance": 1, "autoFrame": 1]
    private static let whiteBalanceNames = [1: "Auto", 2: "Incandescent", 3: "Fluorescent",
                                            4: "Warm fluorescent", 5: "Daylight", 6: "Cloudy daylight",
                                            7: "Twilight", 8: "Shade"]
    private let preferencesKey = "PortalCameraSettings"
    private var endpoint: (port: UInt16, token: String)?
    private var generation = UUID()
    private var snapshot: Snapshot?
    private var panel: NSWindow?
    private var sliders: [String: NSSlider] = [:]
    private var values: [String: NSTextField] = [:]
    private let note = NSTextField(wrappingLabelWithString: "Reading camera controls…")
    private let whiteBalance = NSPopUpButton(frame: .zero, pullsDown: false)
    private var busy = false
    private var message = ""

    private lazy var mirror = NSButton(checkboxWithTitle: "Mirror video sent to calls", target: self, action: #selector(changeToggle(_:)))
    private lazy var autoFrame = NSButton(checkboxWithTitle: "Follow faces automatically", target: self, action: #selector(changeToggle(_:)))
    private lazy var reset = NSButton(title: "Reset to Defaults", target: self, action: #selector(resetSettings))
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        config.timeoutIntervalForRequest = 2
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func attach(port: UInt16, token: String) {
        detach()
        endpoint = (port, token)
        refresh(restore: true)
    }

    func detach() {
        generation = UUID()
        endpoint = nil
        snapshot = nil
        busy = false
        message = ""
        if let panel, let parent = panel.sheetParent { parent.endSheet(panel) }
    }

    func show(in parent: NSWindow) {
        guard endpoint != nil else { return }
        if panel == nil { panel = makePanel() }
        guard let panel, panel.sheetParent == nil else { return }
        updateView()
        parent.beginSheet(panel)
        if snapshot == nil && !busy { refresh(restore: true) }
    }

    private func makePanel() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 510, height: 350),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Camera Settings"
        window.isReleasedWhenClosed = false
        guard let content = window.contentView else { return window }
        let title = NSTextField(labelWithString: "Camera Settings")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        mirror.identifier = NSUserInterfaceItemIdentifier("mirror")
        autoFrame.identifier = NSUserInterfaceItemIdentifier("autoFrame")
        whiteBalance.target = self
        whiteBalance.action = #selector(changeWhiteBalance)
        whiteBalance.setAccessibilityLabel("White balance")
        let done = NSButton(title: "Done", target: self, action: #selector(closePanel))
        done.keyEquivalent = "\r"
        note.maximumNumberOfLines = 3
        note.textColor = .secondaryLabelColor

        let controls = NSStackView(views: [title, heading("Video sent to calls"),
            sliderRow("Digital zoom", name: "zoom", min: 100, max: 200),
            sliderRow("Brightness", name: "brightness", min: 60, max: 140),
            sliderRow("Contrast", name: "contrast", min: 60, max: 140), mirror,
            heading("Portal camera"), sliderRow("Exposure", name: "exposure", min: 0, max: 1),
            NSStackView(views: [rowLabel("White balance"), whiteBalance]), autoFrame, note])
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 7
        controls.setCustomSpacing(14, after: title)
        controls.setCustomSpacing(15, after: mirror)
        let buttons = NSStackView(views: [reset, done])
        for view in [controls, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            controls.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            controls.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            controls.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            note.widthAnchor.constraint(lessThanOrEqualTo: controls.widthAnchor),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: controls.bottomAnchor, constant: 10),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
        return window
    }

    private func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    private func rowLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.widthAnchor.constraint(equalToConstant: 100).isActive = true
        return label
    }

    private func sliderRow(_ title: String, name: String, min: Int, max: Int) -> NSStackView {
        let slider = NSSlider(value: Double(Self.defaults[name] ?? min), minValue: Double(min),
                              maxValue: Double(max), target: self, action: #selector(changeSlider(_:)))
        slider.identifier = NSUserInterfaceItemIdentifier(name)
        slider.setAccessibilityLabel(title)
        slider.isContinuous = false
        slider.widthAnchor.constraint(equalToConstant: 225).isActive = true
        let readout = NSTextField(labelWithString: "")
        readout.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        sliders[name] = slider
        values[name] = readout
        return NSStackView(views: [rowLabel(title), slider, readout])
    }

    private func updateView() {
        guard panel != nil else { return }
        let ready = snapshot != nil && !busy
        for (name, slider) in sliders {
            let number = snapshot?.values[name] ?? Self.defaults[name] ?? 0
            let available = snapshot?.supports(name, value: number) == true
            if name == "exposure", let snapshot, available {
                slider.minValue = Double(snapshot.exposureMin)
                slider.maxValue = Double(snapshot.exposureMax)
            }
            slider.integerValue = number
            slider.isEnabled = ready && available
            switch name {
            case "zoom": values[name]?.stringValue = String(format: "%.2f×", Double(number) / 100)
            case "exposure":
                values[name]?.stringValue = available
                    ? String(format: "%+.2f EV", Double(number) * (snapshot?.exposureStep ?? 0)) : "Unavailable"
            default: values[name]?.stringValue = "\(number)%"
            }
        }
        mirror.state = snapshot?.values["mirror"] == 1 ? .on : .off
        mirror.isEnabled = ready
        autoFrame.state = snapshot?.autoFramingSupported == true && snapshot?.values["autoFrame"] == 1 ? .on : .off
        autoFrame.isEnabled = ready && snapshot?.autoFramingSupported == true
        autoFrame.title = snapshot?.autoFramingSupported == true ? "Follow faces automatically" : "Face tracking unavailable on this Portal"
        whiteBalance.removeAllItems()
        if let snapshot {
            for mode in snapshot.whiteBalanceModes {
                guard let title = Self.whiteBalanceNames[mode] else { continue }
                whiteBalance.addItem(withTitle: title)
                whiteBalance.lastItem?.tag = mode
            }
            whiteBalance.selectItem(withTag: snapshot.values["whiteBalance"] ?? 1)
        }
        whiteBalance.isEnabled = ready && (snapshot?.whiteBalanceModes.count ?? 0) > 1
        reset.isEnabled = ready
        note.stringValue = message
    }

    @objc private func closePanel() {
        if let panel, let parent = panel.sheetParent { parent.endSheet(panel) }
    }

    @objc private func changeSlider(_ sender: NSSlider) {
        if let name = sender.identifier?.rawValue { apply([name: Int(sender.doubleValue.rounded())], save: true) }
    }

    @objc private func changeToggle(_ sender: NSButton) {
        if let name = sender.identifier?.rawValue { apply([name: sender.state == .on ? 1 : 0], save: true) }
    }

    @objc private func changeWhiteBalance() { apply(["whiteBalance": whiteBalance.selectedTag()], save: true) }
    @objc private func resetSettings() { apply(Self.defaults, save: true) }

    private func refresh(restore: Bool) {
        busy = true
        message = "Reading camera controls…"
        updateView()
        request { [weak self] result in
            guard let self else { return }
            self.busy = false
            if let result {
                self.snapshot = result
                self.message = ""
                self.updateView()
                if restore {
                    let stored = UserDefaults.standard.dictionary(forKey: self.preferencesKey) as? [String: Int] ?? [:]
                    self.apply(stored, save: false)
                }
            } else {
                self.message = "Camera settings are unavailable. Close this panel and try again."
                self.updateView()
            }
        }
    }

    private func apply(_ changes: [String: Int], save: Bool) {
        guard !busy, let snapshot else { return }
        let selected = changes.filter { snapshot.supports($0.key, value: $0.value) && snapshot.values[$0.key] != $0.value }
        guard !selected.isEmpty else { updateView(); return }
        busy = true
        message = "Applying settings…"
        updateView()
        applyNext(Array(selected), save: save, failed: false)
    }

    private func applyNext(_ remaining: [(key: String, value: Int)], save: Bool, failed: Bool) {
        guard let item = remaining.first else {
            busy = false
            message = failed ? "The Portal rejected a setting. Review the current values and try again." : ""
            updateView()
            return
        }
        request(setting: item) { [weak self] result in
            guard let self else { return }
            if let result {
                self.snapshot = result
                if save {
                    var stored = UserDefaults.standard.dictionary(forKey: self.preferencesKey) as? [String: Int] ?? [:]
                    stored[item.key] = result.values[item.key]
                    UserDefaults.standard.set(stored, forKey: self.preferencesKey)
                }
            }
            self.applyNext(Array(remaining.dropFirst()), save: save, failed: failed || result == nil)
        }
    }

    private func request(setting: (key: String, value: Int)? = nil, completion: @escaping (Snapshot?) -> Void) {
        guard let endpoint else { completion(nil); return }
        let path = setting.map { "/controls/\($0.key)/\($0.value)" } ?? "/controls"
        guard let url = URL(string: "http://127.0.0.1:\(endpoint.port)\(path)") else { completion(nil); return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
        request.httpMethod = setting == nil ? "GET" : "PUT"
        let id = generation
        session.dataTask(with: request) { [weak self] data, response, _ in
            let result = (response as? HTTPURLResponse)?.statusCode == 200
                ? data.flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) } : nil
            DispatchQueue.main.async {
                guard self?.generation == id else { return }
                completion(result)
            }
        }.resume()
    }
}
