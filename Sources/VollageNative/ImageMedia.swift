import AVFoundation
import ImageIO
import CoreGraphics

// Turns a still image or GIF into a short looping MP4, so every video feature
// (effects, scenes, projects, recording) works on it without special cases.
nonisolated enum ImageMedia {
    static let extensions = Set(["png", "jpg", "jpeg", "heic", "gif"])
    static let pngSeconds = 10
    static let framesPerSecond = 30
    static let longestSide = 2560
    static func isImage(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    // Read the source pixels. The playback copy can be smaller and has even dimensions.
    static func pngCanvasSize(_ url: URL) -> CGSize? {
        guard url.pathExtension.lowercased() == "png",
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let rotated = (5...8).contains(info[kCGImagePropertyOrientation] as? Int ?? 1)
        let scale = min(1, DocumentState.maximumCanvasSide / Double(max(width, height)))
        return CGSize(width: max(1, (Double(rotated ? height : width) * scale).rounded()),
                      height: max(1, (Double(rotated ? width : height) * scale).rounded()))
    }

    struct Frame { var image: CGImage; var centiseconds: Int }

    static func frames(from url: URL) throws -> [Frame] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw VollageError.message("Cannot read image: \(url.lastPathComponent)")
        }
        let count = min(CGImageSourceGetCount(source), 1000)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard width > 0, height > 0 else { throw VollageError.message("Invalid image dimensions: \(url.lastPathComponent)") }
        // Never enlarge; shrink only very large pictures. The thumbnail call also applies EXIF rotation.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(longestSide, max(width, height)),
        ]
        var result: [Frame] = []
        for index in 0..<count {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { continue }
            var delay = 10
            if let frameProperties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
               let gif = frameProperties[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                let seconds = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
                    ?? (gif[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue ?? 0.1
                // Browsers treat a zero or one-hundredth delay as one-tenth of a second.
                delay = seconds < 0.02 ? 10 : Int((seconds * 100).rounded())
            }
            result.append(Frame(image: image, centiseconds: delay))
        }
        guard !result.isEmpty else { throw VollageError.message("Cannot decode image: \(url.lastPathComponent)") }
        return result
    }

    static func convert(_ url: URL, to output: URL) async throws {
        let frames = try frames(from: url)
        let width = max(2, frames[0].image.width & ~1), height = max(2, frames[0].image.height & ~1)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: width * height * 3, AVVideoMaxKeyFrameIntervalKey: 30, AVVideoExpectedSourceFrameRateKey: framesPerSecond],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw VollageError.message("Cannot encode \(url.lastPathComponent).") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? VollageError.message("Cannot start image conversion.") }
        writer.startSession(atSourceTime: .zero)

        func buffer(_ image: CGImage) throws -> CVPixelBuffer {
            var made: CVPixelBuffer?
            guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &made) == kCVReturnSuccess, let pixel = made else {
                throw VollageError.message("Out of memory while converting \(url.lastPathComponent).")
            }
            CVPixelBufferLockBaseAddress(pixel, [])
            defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
                throw VollageError.message("Cannot draw \(url.lastPathComponent).")
            }
            // Transparent areas become black; H.264 has no alpha channel.
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let scale = min(Double(width) / Double(image.width), Double(height) / Double(image.height))
            let drawn = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: (Double(width) - drawn.width) / 2, y: (Double(height) - drawn.height) / 2, width: drawn.width, height: drawn.height))
            return pixel
        }
        func append(_ pixel: CVPixelBuffer, at time: CMTime) async throws {
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw writer.error ?? VollageError.message("Image conversion failed.") }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard adaptor.append(pixel, withPresentationTime: time) else { throw writer.error ?? VollageError.message("Image conversion failed.") }
        }

        let end: CMTime
        if frames.count == 1 {
            let stillSeconds = url.pathExtension.lowercased() == "png" ? pngSeconds : 5
            let pixel = try buffer(frames[0].image)
            for index in 0..<(stillSeconds * framesPerSecond) { try await append(pixel, at: CMTime(value: Int64(index), timescale: Int32(framesPerSecond))) }
            end = CMTime(value: Int64(stillSeconds * framesPerSecond), timescale: Int32(framesPerSecond))
        } else {
            var centiseconds = 0
            for frame in frames {
                try await append(try buffer(frame.image), at: CMTime(value: Int64(centiseconds), timescale: 100))
                centiseconds += frame.centiseconds
            }
            end = CMTime(value: Int64(centiseconds), timescale: 100)
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? VollageError.message("Image conversion failed.") }
    }
}
