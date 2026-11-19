import CoreGraphics
import Foundation
import Vision

/// Lecture du texte d'une capture (reconnaissance de texte de macOS, sur le Mac, sans Internet).
enum TextRecognition {
    /// Un morceau de texte reconnu et sa place dans l'image (repère de Vision : 0…1, origine en bas à gauche).
    struct Fragment: Equatable {
        var text: String
        var box: CGRect
    }

    /// Texte de l'image, remis dans l'ordre de lecture.
    static func text(in image: CGImage) async throws -> String {
        let fragments: [Fragment] = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.recognitionLanguages = ["fr-FR", "en-US"]
                do {
                    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                    let found = (request.results ?? []).compactMap { observation -> Fragment? in
                        guard let best = observation.topCandidates(1).first else { return nil }
                        return Fragment(text: best.string, box: observation.boundingBox)
                    }
                    continuation.resume(returning: found)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        return layout(fragments)
    }

    /// Range les morceaux en lignes, de haut en bas, et de gauche à droite dans chaque ligne.
    /// Deux morceaux sont sur la même ligne quand leurs milieux sont à moins d'une demi-hauteur l'un de l'autre.
    static func layout(_ fragments: [Fragment]) -> String {
        let ordered = fragments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.box.midY > $1.box.midY }
        var rows: [[Fragment]] = []
        for fragment in ordered {
            if let reference = rows.last?.first,
               abs(reference.box.midY - fragment.box.midY) < max(reference.box.height, fragment.box.height) * 0.5 {
                rows[rows.count - 1].append(fragment)
            } else {
                rows.append([fragment])
            }
        }
        return rows
            .map { row in row.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: "  ") }
            .joined(separator: "\n")
    }
}
