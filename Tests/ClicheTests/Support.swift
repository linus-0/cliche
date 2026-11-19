import AppKit
import AVFoundation
@testable import Cliche

/// Image unie, avec éventuellement des zones d'une autre couleur.
/// Les rectangles sont en pixels, origine en haut à gauche.
func makeImage(width: Int, height: Int,
               fill: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
               patches: [(CGRect, CGColor)] = []) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    ctx.setFillColor(fill)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for (rect, color) in patches {
        ctx.clear(rect)
        ctx.setFillColor(color)
        ctx.fill(rect)
    }
    return ctx.makeImage()!
}

/// Composantes RGBA (0…255) du pixel (x, y), origine en haut à gauche.
func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4)
    let ctx = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    return bytes
}

let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)

/// Écrit une courte vidéo H.264 (images grises de plus en plus claires) pour les tests.
func makeMovie(at url: URL, width: Int = 320, height: Int = 200, frames: Int = 30, fps: Int = 30) async throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? VideoError.noFrame }
    writer.startSession(atSourceTime: .zero)
    for index in 0..<frames {
        var waited = 0
        while !input.isReadyForMoreMediaData, waited < 2000 {
            try await Task.sleep(nanoseconds: 2_000_000)
            waited += 1
        }
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &created)
        guard let buffer = created else { throw VideoError.noFrame }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, Int32(40 + (index * 6) % 200), CVPixelBufferGetBytesPerRow(buffer) * height)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) else {
            throw writer.error ?? VideoError.noFrame
        }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(fps)))
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? VideoError.noFrame }
}

/// Dossier temporaire propre à un test.
func temporaryFolder(_ prefix: String = "cliche-test") throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
