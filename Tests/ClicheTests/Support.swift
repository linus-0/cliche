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

/// Image vidéo (BGRA) pour les tests : `picture` si on en donne une, sinon un gris uni de valeur `gray`.
func makePixelBuffer(width: Int, height: Int, picture: CGImage? = nil, gray: UInt8 = 128) throws -> CVPixelBuffer {
    var created: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &created)
    guard let buffer = created else { throw VideoError.noFrame }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw VideoError.noFrame }
    if let picture {
        let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        guard let ctx else { throw VideoError.noFrame }
        ctx.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Comme les images de ScreenCaptureKit : couleurs sRGB, et c'est écrit dessus.
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: CGColorSpace.sRGB)!, .shouldPropagate)
    } else {
        memset(base, Int32(gray), CVPixelBufferGetBytesPerRow(buffer) * height)
    }
    return buffer
}

/// Morceau de son pour les tests : une note pure de `frequency` Hz, d'amplitude 0,4 (mono 44,1 kHz par défaut).
/// Les `count` mesures commencent à la mesure n° `start` (donc à l'instant start / sampleRate secondes).
func makeTone(frequency: Double, start: Int, count: Int, sampleRate: Double = 44_100, channels: Int = 1) throws -> CMSampleBuffer {
    let frameBytes = UInt32(4 * channels)
    var description = AudioStreamBasicDescription(
        mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: frameBytes, mFramesPerPacket: 1, mBytesPerFrame: frameBytes,
        mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil,
                                   magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    // Canaux entrelacés : la même note sur chacun.
    var samples: [Float] = []
    samples.reserveCapacity(count * channels)
    for index in 0..<count {
        let value = Float(sin(2 * Double.pi * frequency * Double(start + index) / sampleRate) * 0.4)
        for _ in 0..<channels { samples.append(value) }
    }
    let byteCount = samples.count * MemoryLayout<Float>.size
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
                                       blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                       dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    guard let format, let block else { throw VideoError.noFrame }
    samples.withUnsafeBytes { bytes in
        _ = CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: byteCount)
    }
    var sample: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: count,
        presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(sampleRate)),
        packetDescriptions: nil, sampleBufferOut: &sample)
    guard let sample else { throw VideoError.noFrame }
    return sample
}

/// Écrit une courte vidéo H.264 pour les tests.
/// - Parameters:
///   - picture: image montrée pendant toute la vidéo (nil : gris de plus en plus clair).
///   - transform: orientation de la piste (vidéo de téléphone tenu debout…).
///   - tones: une piste son par élément, avec une note pure de cette fréquence (Hz).
func makeMovie(at url: URL, width: Int = 320, height: Int = 200, frames: Int = 30, fps: Int = 30,
               picture: CGImage? = nil, transform: CGAffineTransform = .identity, tones: [Double] = []) async throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    var settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height
    ]
    if picture != nil {
        // Mêmes réglages de couleur que les enregistrements de Cliché.
        settings[AVVideoColorPropertiesKey] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
        ]
        settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: 4_000_000]
    }
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.transform = transform
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height
    ])
    writer.add(input)
    let audioInputs = tones.map { _ in
        AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ])
    }
    audioInputs.forEach { writer.add($0) }
    if !tones.isEmpty {
        // Comme pendant un vrai enregistrement : chaque piste avance sans attendre les autres.
        input.expectsMediaDataInRealTime = true
        audioInputs.forEach { $0.expectsMediaDataInRealTime = true }
    }
    guard writer.startWriting() else { throw writer.error ?? VideoError.noFrame }
    writer.startSession(atSourceTime: .zero)

    /// Ajouter une image ou du son à une piste qui n'est pas prête lève une exception : on attend, puis on renonce.
    func waitUntilReady(_ input: AVAssetWriterInput) async throws {
        var waited = 0
        while !input.isReadyForMoreMediaData {
            guard waited < 2000 else { throw VideoError.exportFailed("l'écriture de la vidéo de test n'avance plus") }
            try await Task.sleep(nanoseconds: 2_000_000)
            waited += 1
        }
    }
    let samplesPerFrame = 44_100 / fps
    for index in 0..<frames {
        try await waitUntilReady(input)
        let buffer = try makePixelBuffer(width: width, height: height, picture: picture,
                                         gray: UInt8(40 + (index * 6) % 200))
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) else {
            throw writer.error ?? VideoError.noFrame
        }
        // Le son est écrit au fil des images, comme pendant un vrai enregistrement.
        for (track, frequency) in tones.enumerated() {
            try await waitUntilReady(audioInputs[track])
            let tone = try makeTone(frequency: frequency, start: index * samplesPerFrame, count: samplesPerFrame)
            guard audioInputs[track].append(tone) else { throw writer.error ?? VideoError.noFrame }
        }
    }
    input.markAsFinished()
    audioInputs.forEach { $0.markAsFinished() }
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
