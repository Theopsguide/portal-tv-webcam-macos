import CoreMedia
import CoreVideo
import Foundation

enum NativeFormat {
    static let cameraName = "Portal Camera"
    static let deviceID = UUID(uuidString: "b4604658-7e69-4bd9-ad22-840ab776664e")!
    static let sourceID = UUID(uuidString: "b6d9eca6-7104-4da8-814c-02fabe5f3249")!
    static let sinkID = UUID(uuidString: "1d863628-5be3-444c-aad5-5425f98fc9ea")!
    static let width = 1280
    static let height = 720
    static let duration = CMTime(value: 1, timescale: 30)
    static let pixelFormat = kCVPixelFormatType_32BGRA

    static func pool() -> CVPixelBufferPool? {
        var pool: CVPixelBufferPool?
        let attributes: [String: Any] = [
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        return pool
    }

    static func pixel(in pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var pixel: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel)
        return pixel
    }

    static func sample(_ pixel: CVPixelBuffer, at time: CMTime) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel,
                                                           formatDescriptionOut: &format) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel, formatDescription: format,
                                                sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }
}
