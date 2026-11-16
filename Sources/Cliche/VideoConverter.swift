import AppKit

/// macOS ne lit pas certains formats (MKV, WebM, AVI…). Cliché les convertit en MP4 avec ffmpeg
/// (installé via Homebrew) avant de les ouvrir.
enum VideoConverter {
    /// Extensions que le moteur vidéo de macOS ne sait pas ouvrir.
    static let unsupportedExtensions: Set<String> = ["mkv", "webm", "avi", "flv", "wmv", "ogv", "ts", "mts", "m2ts"]

    static func needsConversion(_ url: URL) -> Bool {
        unsupportedExtensions.contains(url.pathExtension.lowercased())
    }

    static var ffmpegPath: String? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Convertit puis charge la vidéo. Essaie d'abord un simple changement de conteneur (instantané),
    /// puis un réencodage H.264 si macOS ne sait toujours pas lire le résultat.
    static func convertAndLoad(_ url: URL) async throws -> (VideoSource, CGImage) {
        guard let ffmpeg = ffmpegPath else {
            throw VideoError.unsupportedFormat(url.pathExtension.lowercased())
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Cliché-conversions", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = url.deletingPathExtension().lastPathComponent
        let output = folder.appendingPathComponent("\(base)-\(UUID().uuidString.prefix(6)).mp4")

        let panel = await ConversionPanel.show(fileName: url.lastPathComponent)
        defer { Task { @MainActor in panel.close() } }

        // 1. Changement de conteneur sans réencodage (MKV H.264/AAC d'OBS : quelques secondes).
        let remux = ["-y", "-hide_banner", "-loglevel", "error", "-i", url.path,
                     "-map", "0:v:0", "-map", "0:a:0?", "-c", "copy",
                     "-movflags", "+faststart", output.path]
        if (try? await run(ffmpeg, remux)) != nil,
           let loaded = try? await VideoSource.load(url: output) {
            loaded.0.displayName = url.lastPathComponent
            return loaded
        }

        // 2. Réencodage (VP9, AV1, Opus… ou HEVC mal étiqueté).
        await MainActor.run { panel.setMessage("Réencodage en MP4… (peut prendre un moment)") }
        let encode = ["-y", "-hide_banner", "-loglevel", "error", "-i", url.path,
                      "-map", "0:v:0", "-map", "0:a:0?",
                      "-c:v", "libx264", "-preset", "veryfast", "-crf", "16", "-pix_fmt", "yuv420p",
                      "-c:a", "aac", "-b:a", "192k",
                      "-movflags", "+faststart", output.path]
        try await run(ffmpeg, encode)
        let loaded = try await VideoSource.load(url: output)
        loaded.0.displayName = url.lastPathComponent
        return loaded
    }

    private static func run(_ executable: String, _ arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let errorPipe = Pipe()
            process.standardError = errorPipe
            process.standardOutput = FileHandle.nullDevice
            process.terminationHandler = { finished in
                let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
                if finished.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    let message = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    continuation.resume(throwing: VideoError.exportFailed("ffmpeg : \(message.suffix(300))"))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

/// Petite fenêtre « Conversion en cours ».
@MainActor
final class ConversionPanel {
    private let panel: NSPanel
    private let label: NSTextField

    static func show(fileName: String) -> ConversionPanel {
        let p = ConversionPanel(fileName: fileName)
        NSApp.activate(ignoringOtherApps: true)
        p.panel.center()
        p.panel.makeKeyAndOrderFront(nil)
        return p
    }

    private init(fileName: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 96),
                        styleMask: [.titled],
                        backing: .buffered,
                        defer: false)
        panel.title = "Conversion de « \(fileName) »"
        panel.isReleasedWhenClosed = false
        panel.level = .floating

        let spinner = NSProgressIndicator(frame: NSRect(x: 24, y: 34, width: 28, height: 28))
        spinner.style = .spinning
        spinner.startAnimation(nil)

        label = NSTextField(wrappingLabelWithString: "Conversion en MP4…")
        label.frame = NSRect(x: 64, y: 28, width: 296, height: 40)

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 96))
        content.addSubview(spinner)
        content.addSubview(label)
        panel.contentView = content
    }

    func setMessage(_ text: String) {
        label.stringValue = text
    }

    func close() {
        panel.close()
    }
}
