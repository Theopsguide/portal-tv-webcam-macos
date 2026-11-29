import CoreMediaIO
import CoreVideo
import Foundation
import Security

private enum CameraError: Error {
    case invalidFormat, producerUnavailable
}

private final class FrameBridge {
    let queue = DispatchQueue(label: "portalwebcam.frames")
    private var sourceTimer: DispatchSourceTimer?
    private var sinkTimer: DispatchSourceTimer?
    private var sourceUsers = 0
    private var producer: CMIOExtensionClient?
    private var readerGeneration = 0
    private var consuming = false
    private var frame: CVPixelBuffer?
    private var lastFrame: UInt64 = 0
    private lazy var black: CVPixelBuffer? = {
        guard let pool = NativeFormat.pool(), let pixel = NativeFormat.pixel(in: pool) else { return nil }
        CVPixelBufferLockBaseAddress(pixel, [])
        if let bytes = CVPixelBufferGetBaseAddress(pixel) { memset(bytes, 0, CVPixelBufferGetDataSize(pixel)) }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        return pixel
    }()
    weak var output: CMIOExtensionStream?
    weak var input: CMIOExtensionStream?

    func authorizeProducer(_ client: CMIOExtensionClient) -> Bool {
        guard let team = Bundle.main.object(forInfoDictionaryKey: "PortalSigningTeam") as? String,
              team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil,
              let host = Bundle.main.object(forInfoDictionaryKey: "PortalHostBundleID") as? String,
              host.range(of: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+$", options: .regularExpression) != nil else { return false }
        var code: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: client.pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        let expression = "identifier \"\(host)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return false }
        return queue.sync {
            guard producer == nil || producer?.clientID == client.clientID else { return false }
            producer = client
            return true
        }
    }

    func startSource() {
        queue.sync {
            sourceUsers += 1
            guard sourceTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .nanoseconds(33_333_333), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.sendLatest() }
            sourceTimer = timer
            timer.resume()
        }
    }

    func stopSource() {
        queue.sync {
            sourceUsers = max(0, sourceUsers - 1)
            if sourceUsers == 0 {
                sourceTimer?.cancel()
                sourceTimer = nil
            }
        }
    }

    func startSink() throws {
        try queue.sync {
            guard producer != nil else { throw CameraError.producerUnavailable }
            guard sinkTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(15), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.readNext() }
            sinkTimer = timer
            timer.resume()
        }
    }

    func stopSink(client: UUID? = nil) {
        queue.sync {
            if let client, producer?.clientID != client { return }
            sinkTimer?.cancel()
            sinkTimer = nil
            producer = nil
            readerGeneration += 1
            consuming = false
            frame = nil
            lastFrame = 0
        }
    }

    private func readNext() {
        guard !consuming, let producer, let input else { return }
        consuming = true
        let generation = readerGeneration
        input.consumeSampleBuffer(from: producer) { [weak self] sample, sequence, _, more, error in
            guard let self else { return }
            self.queue.async {
                guard self.readerGeneration == generation else { return }
                self.consuming = false
                if error == nil, let sample, let pixel = sample.imageBuffer,
                   CVPixelBufferGetWidth(pixel) == NativeFormat.width,
                   CVPixelBufferGetHeight(pixel) == NativeFormat.height,
                   CVPixelBufferGetPixelFormatType(pixel) == NativeFormat.pixelFormat {
                    self.frame = pixel
                    self.lastFrame = DispatchTime.now().uptimeNanoseconds
                    input.notifyScheduledOutputChanged(.init(sequenceNumber: sequence, hostTimeInNanoseconds: self.lastFrame))
                }
                if more && error == nil { self.readNext() }
            }
        }
    }

    private func sendLatest() {
        let now = DispatchTime.now().uptimeNanoseconds
        let pixel = now - lastFrame < 800_000_000 ? (frame ?? black) : black
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        guard let pixel, let sample = NativeFormat.sample(pixel, at: time) else { return }
        let nanoseconds = time.convertScale(1_000_000_000, method: .default).value
        output?.send(sample, discontinuity: [], hostTimeInNanoseconds: UInt64(max(0, nanoseconds)))
    }
}

private final class CameraStream: NSObject, CMIOExtensionStreamSource {
    let formats: [CMIOExtensionStreamFormat]
    let availableProperties: Set<CMIOExtensionProperty> = [.streamActiveFormatIndex, .streamFrameDuration]
    private let direction: CMIOExtensionStream.Direction
    private let bridge: FrameBridge
    lazy var stream = CMIOExtensionStream(
        localizedName: direction == .source ? "Portal video" : "Portal video input",
        streamID: direction == .source ? NativeFormat.sourceID : NativeFormat.sinkID,
        direction: direction, clockType: .hostTime, source: self)

    init(direction: CMIOExtensionStream.Direction, bridge: FrameBridge, description: CMFormatDescription) {
        self.direction = direction
        self.bridge = bridge
        self.formats = [.init(formatDescription: description, maxFrameDuration: NativeFormat.duration,
                              minFrameDuration: NativeFormat.duration, validFrameDurations: nil)]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let result = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { result.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { result.frameDuration = NativeFormat.duration }
        return result
    }

    func setStreamProperties(_ properties: CMIOExtensionStreamProperties) throws {
        if let index = properties.activeFormatIndex, index != 0 { throw CameraError.invalidFormat }
        if let duration = properties.frameDuration, duration != NativeFormat.duration { throw CameraError.invalidFormat }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        direction == .source || bridge.authorizeProducer(client)
    }

    func startStream() throws {
        if direction == .source { bridge.startSource() }
        else { try bridge.startSink() }
    }

    func stopStream() throws {
        if direction == .source { bridge.stopSource() }
        else { bridge.stopSink() }
    }
}

private final class CameraDevice: NSObject, CMIOExtensionDeviceSource {
    let availableProperties: Set<CMIOExtensionProperty> = [.deviceModel]
    lazy var device = CMIOExtensionDevice(localizedName: NativeFormat.cameraName, deviceID: NativeFormat.deviceID,
                                           legacyDeviceID: nil, source: self)
    private var streams: [CameraStream] = []

    func configure(bridge: FrameBridge) throws {
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: NativeFormat.pixelFormat,
                                       width: Int32(NativeFormat.width), height: Int32(NativeFormat.height),
                                       extensions: nil, formatDescriptionOut: &description)
        guard let description else { throw CameraError.invalidFormat }
        let source = CameraStream(direction: .source, bridge: bridge, description: description)
        let sink = CameraStream(direction: .sink, bridge: bridge, description: description)
        try device.addStream(source.stream)
        try device.addStream(sink.stream)
        bridge.output = source.stream
        bridge.input = sink.stream
        streams = [source, sink]
    }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let result = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceModel) { result.model = "Portal TV over USB" }
        return result
    }

    func setDeviceProperties(_ properties: CMIOExtensionDeviceProperties) throws {}
}

private final class CameraProvider: NSObject, CMIOExtensionProviderSource {
    let availableProperties: Set<CMIOExtensionProperty> = [.providerManufacturer]
    let bridge = FrameBridge()
    let camera = CameraDevice()
    lazy var provider = CMIOExtensionProvider(source: self, clientQueue: nil)

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) { bridge.stopSink(client: client.clientID) }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let result = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { result.manufacturer = "Portal TV Webcam for macOS" }
        return result
    }

    func setProviderProperties(_ properties: CMIOExtensionProviderProperties) throws {}
}

private let cameraProvider = CameraProvider()
try cameraProvider.camera.configure(bridge: cameraProvider.bridge)
try cameraProvider.provider.addDevice(cameraProvider.camera.device)
CMIOExtensionProvider.startService(provider: cameraProvider.provider)
dispatchMain()
