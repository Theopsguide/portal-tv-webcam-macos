import AppKit
import CoreImage
import CoreMediaIO
import IOKit

final class PortalSink: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let work = DispatchQueue(label: "portalwebcam.usb-relay")
    private let context = CIContext()
    private let pool = NativeFormat.pool()
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var device: CMIODeviceID = 0
    private var stream: CMIOStreamID = 0
    private var bufferQueue: CMSimpleQueue?
    private var preview: ((CMSampleBuffer) -> Void)?
    private var generation = UUID()
    private var active = false
    private var started = false
    private var lastSequence: String?
    private var lastFrameAt = DispatchTime.now()
    private lazy var urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 1
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static var usbConnected: Bool {
        guard let matching = IOServiceMatching("IOUSBHostDevice") else { return false }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        while case let candidate = IOIteratorNext(iterator), candidate != 0 {
            let vendorValue = IORegistryEntryCreateCFProperty(candidate, "idVendor" as CFString, kCFAllocatorDefault, 0)
            let productValue = IORegistryEntryCreateCFProperty(candidate, "USB Product Name" as CFString, kCFAllocatorDefault, 0)
            let manufacturer = vendorValue?.takeRetainedValue() as? NSNumber
            let product = productValue?.takeRetainedValue() as? String
            IOObjectRelease(candidate)
            if manufacturer?.intValue == 11974 && product?.localizedCaseInsensitiveContains("Portal") == true { return true }
        }
        return false
    }

    static var available: Bool { findDevice() != nil }

    private static func findDevice() -> (CMIODeviceID, CMIOStreamID)? {
        let devices = objectIDs(from: CMIOObjectID(kCMIOObjectSystemObject),
                                selector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        for device in devices {
            var address = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceUID),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var uid: Unmanaged<CFString>?
            var used: UInt32 = 0
            if CMIOObjectGetPropertyData(device, &address, 0, nil,
                                         UInt32(MemoryLayout.size(ofValue: uid)), &used, &uid) == noErr,
               let uid, UUID(uuidString: uid.takeRetainedValue() as String) == NativeFormat.deviceID,
               let sink = objectIDs(from: device, selector: CMIOObjectPropertySelector(kCMIODevicePropertyStreams),
                                    scope: CMIOObjectPropertyScope(kCMIODevicePropertyScopeOutput)).first {
                return (device, sink)
            }
        }
        return nil
    }

    private static func objectIDs(from object: CMIOObjectID, selector: CMIOObjectPropertySelector,
                                  scope: CMIOObjectPropertyScope = CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal)) -> [CMIOObjectID] {
        var address = CMIOObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr,
              size > 0, size <= 16384 else { return [] }
        var used: UInt32 = 0
        var results = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.stride)
        let status = results.withUnsafeMutableBytes { bytes in
            CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, bytes.baseAddress)
        }
        return status == noErr ? Array(results.prefix(Int(used) / MemoryLayout<CMIOObjectID>.stride)) : []
    }

    func start(port: UInt16, token: String, preview: ((CMSampleBuffer) -> Void)?, readiness: @escaping (Bool) -> Void) {
        work.async {
            self.stopOnQueue()
            guard let url = URL(string: "http://127.0.0.1:\(port)/frame.jpg") else {
                DispatchQueue.main.async { readiness(false) }
                return
            }
            if let preview {
                self.preview = preview
            } else if !self.connectCamera() {
                DispatchQueue.main.async { readiness(false) }
                return
            }
            self.active = true
            self.lastSequence = nil
            self.lastFrameAt = .now()
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            self.fetch(request, generation: self.generation, readiness: readiness)
        }
    }

    func stop() { work.async { self.stopOnQueue() } }

    private func connectCamera() -> Bool {
        guard let (device, stream) = Self.findDevice() else { return false }
        var retained: Unmanaged<CMSimpleQueue>?
        guard CMIOStreamCopyBufferQueue(stream, nil, nil, &retained) == noErr, let retained else { return false }
        let queue = retained.takeRetainedValue()
        guard CMIODeviceStartStream(device, stream) == noErr else { return false }
        self.device = device
        self.stream = stream
        bufferQueue = queue
        return true
    }

    private func stopOnQueue() {
        generation = UUID()
        if active && stream != 0 { CMIODeviceStopStream(device, stream) }
        stream = 0
        bufferQueue = nil
        preview = nil
        active = false
        started = false
    }

    private func fetch(_ request: URLRequest, generation id: UUID, readiness: @escaping (Bool) -> Void) {
        guard active, id == generation else { return }
        urlSession.dataTask(with: request) { [weak self] data, response, _ in
            guard let self else { return }
            self.work.async { [self] in
                guard self.active, id == self.generation else { return }
                if let data, let http = response as? HTTPURLResponse, http.statusCode == 200,
                   let sequence = http.value(forHTTPHeaderField: "X-Frame-Sequence"),
                   sequence != self.lastSequence, self.enqueue(data) {
                    self.lastSequence = sequence
                    self.lastFrameAt = .now()
                    if !self.started {
                        self.started = true
                        DispatchQueue.main.async { readiness(true) }
                    }
                }
                if DispatchTime.now().uptimeNanoseconds - self.lastFrameAt.uptimeNanoseconds > 4_000_000_000 {
                    self.stopOnQueue()
                    DispatchQueue.main.async { readiness(false) }
                    return
                }
                self.work.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
                    self?.fetch(request, generation: id, readiness: readiness)
                }
            }
        }.resume()
    }

    private func enqueue(_ jpeg: Data) -> Bool {
        if let bufferQueue, CMSimpleQueueGetCount(bufferQueue) >= CMSimpleQueueGetCapacity(bufferQueue) { return false }
        guard jpeg.count <= 1_048_576, preview != nil || bufferQueue != nil,
              let image = CIImage(data: jpeg), image.extent.width == CGFloat(NativeFormat.width),
              image.extent.height == CGFloat(NativeFormat.height),
              let pool, let pixel = NativeFormat.pixel(in: pool) else { return false }
        let preferences = UserDefaults.standard.dictionary(forKey: "PortalCameraSettings") as? [String: Int] ?? [:]
        let scale = CGFloat(clamp(preferences["zoom"], lower: 100, upper: 200)) / 100
        let horizontal = preferences["mirror"] == 1 ? -scale : scale
        let bounds = CGRect(x: 0, y: 0, width: NativeFormat.width, height: NativeFormat.height)
        let translated = image.transformed(by: CGAffineTransform(a: horizontal, b: 0, c: 0, d: scale,
                                                                   tx: bounds.midX - image.extent.midX * horizontal,
                                                                   ty: bounds.midY - image.extent.midY * scale))
        let brightness = CGFloat(clamp(preferences["brightness"], lower: 60, upper: 140)) / 100
        let contrast = CGFloat(clamp(preferences["contrast"], lower: 60, upper: 140)) / 100
        let output = translated.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: log2(brightness)])
            .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: contrast])
            .cropped(to: bounds)
        context.render(output, to: pixel, bounds: bounds, colorSpace: colorSpace)
        guard let sample = NativeFormat.sample(pixel, at: CMClockGetTime(CMClockGetHostTimeClock())) else { return false }
        if let preview {
            DispatchQueue.main.async { preview(sample) }
            return true
        }
        guard let bufferQueue else { return false }
        let retained = Unmanaged.passRetained(sample)
        if CMSimpleQueueEnqueue(bufferQueue, element: retained.toOpaque()) == noErr { return true }
        retained.release()
        return false
    }

    private func clamp(_ value: Int?, lower: Int, upper: Int) -> Int {
        Swift.min(upper, Swift.max(lower, value ?? 100))
    }
}
