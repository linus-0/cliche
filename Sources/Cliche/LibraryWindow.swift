import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Fenêtre « Captures et enregistrements » : l'historique des captures (rouvrables avec leurs
// annotations) et tous les enregistrements d'écran (vignette, durée, poids), pour les rouvrir,
// les renommer ou les supprimer sans passer par le Finder.

enum LibraryTab: String, CaseIterable, Identifiable {
    case captures, recordings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .captures: return "Captures"
        case .recordings: return "Enregistrements"
        }
    }
}

/// Onglet affiché : choisi par le menu qui ouvre la fenêtre, puis par l'utilisateur.
final class LibraryTabSelection: ObservableObject {
    @Published var selection = LibraryTab.recordings
}

struct RecordingEntry: Identifiable, Equatable {
    let folder: URL
    let info: RecordingInfo?
    /// Poids sur le disque, en octets.
    let size: Int64

    var id: String { folder.path }
    var name: String { folder.lastPathComponent }
}

final class RecordingLibrary: ObservableObject {
    @Published private(set) var entries: [RecordingEntry] = []
    @Published private(set) var thumbnails: [String: CGImage] = [:]
    private var loading: Set<String> = []

    var totalSize: Int64 { entries.reduce(0) { $0 + $1.size } }

    func reload() {
        let folders = RecordingStore.recent(limit: .max)
        entries = folders.map { folder in
            RecordingEntry(folder: folder, info: try? RecordingStore.load(folder: folder).info,
                           size: RecordingStore.size(of: folder))
        }
        let known = Set(entries.map(\.id))
        thumbnails = thumbnails.filter { known.contains($0.key) }
        for entry in entries { loadThumbnail(for: entry) }
    }

    /// Met l'enregistrement à la corbeille (il peut en être ressorti).
    func trash(_ entry: RecordingEntry) throws {
        try FileManager.default.trashItem(at: entry.folder, resultingItemURL: nil)
        reload()
    }

    func rename(_ entry: RecordingEntry, to newName: String) throws {
        let cleaned = Self.cleanedName(newName)
        guard !cleaned.isEmpty, cleaned != entry.name else { return }
        let target = entry.folder.deletingLastPathComponent().appendingPathComponent(cleaned, isDirectory: true)
        try FileManager.default.moveItem(at: entry.folder, to: target)
        reload()
    }

    /// Nom de dossier acceptable : sans « / » ni « : », sans point au début.
    static func cleanedName(_ name: String) -> String {
        var cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return String(cleaned.prefix(120))
    }

    /// Vignette gardée dans le dossier de l'enregistrement : elle n'est fabriquée qu'une fois.
    private func loadThumbnail(for entry: RecordingEntry) {
        guard thumbnails[entry.id] == nil, !loading.contains(entry.id) else { return }
        loading.insert(entry.id)
        let folder = entry.folder
        let id = entry.id
        Task.detached(priority: .utility) { [weak self] in
            let image = await RecordingLibrary.thumbnail(in: folder)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.loading.remove(id)
                if let image { self.thumbnails[id] = image }
            }
        }
    }

    private static func thumbnail(in folder: URL) async -> CGImage? {
        let cached = folder.appendingPathComponent(RecordingFiles.thumbnail)
        if let source = CGImageSourceCreateWithURL(cached as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return image
        }
        let asset = AVURLAsset(url: folder.appendingPathComponent(RecordingFiles.video))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 400)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite else { return nil }
        // Un peu après le début : la toute première image est souvent celle du compte à rebours qui s'efface.
        let time = CMTime(seconds: min(1, max(0, duration / 2)), preferredTimescale: 600)
        guard let image = try? await generator.image(at: time).image else { return nil }
        if let destination = CGImageDestinationCreateWithURL(cached as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            CGImageDestinationFinalize(destination)
        }
        return image
    }
}

enum LibraryFormat {
    /// « 128 Mo », « 1,4 Go ».
    static func size(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.zeroPadsFractionDigits = false
        return formatter.string(fromByteCount: bytes)
    }

    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "d MMM yyyy 'à' HH'h'mm"
        return formatter.string(from: date)
    }
}

struct LibraryView: View {
    @ObservedObject var library: RecordingLibrary
    @ObservedObject var history: CaptureHistory
    @ObservedObject var settings: AppSettings
    @ObservedObject var tab: LibraryTabSelection
    /// Ouvre l'enregistrement dans l'éditeur.
    let onOpen: (URL) -> Void
    /// Rouvre une capture de l'historique.
    let onOpenCapture: (String) -> Void
    /// Vrai si l'enregistrement est ouvert dans un éditeur : on ne le renomme ni ne le supprime alors.
    let isOpen: (URL) -> Bool
    let isCaptureOpen: (String) -> Bool
    let onOpenSettings: () -> Void

    @State private var renaming: RecordingEntry?
    @State private var newName = ""
    @State private var deleting: RecordingEntry?
    @State private var errorMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            Picker("Affichage", selection: $tab.selection) {
                ForEach(LibraryTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 300)
            .padding(.top, 12)
            if tab.selection == .captures {
                CapturesGrid(history: history, settings: settings, onOpen: onOpenCapture, isOpen: isCaptureOpen,
                             onOpenSettings: onOpenSettings)
            } else {
                recordings
            }
        }
        .frame(minWidth: 560, minHeight: 380)
        .onAppear { library.reload() }
        .alert("Renommer l'enregistrement", isPresented: renamingBinding) {
            TextField("Nom", text: $newName)
            Button("Renommer") { commitRename() }
            Button("Annuler", role: .cancel) { renaming = nil }
        }
        .alert("Supprimer « \(deleting?.name ?? "") » ?", isPresented: deletingBinding) {
            Button("Mettre à la corbeille", role: .destructive) { commitDelete() }
            Button("Annuler", role: .cancel) { deleting = nil }
        } message: {
            Text("La vidéo brute, le suivi de la souris et le montage partent à la corbeille. Les vidéos que tu as déjà exportées ne sont pas touchées.")
        }
        .alert("Impossible", isPresented: errorBinding) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var recordings: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if library.entries.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(library.entries) { entry in
                            RecordingCard(entry: entry, thumbnail: library.thumbnails[entry.id],
                                          onOpen: { onOpen(entry.folder) },
                                          onReveal: { NSWorkspace.shared.activateFileViewerSelecting([entry.folder]) },
                                          onRename: { beginRenaming(entry) },
                                          onDelete: { beginDeleting(entry) })
                        }
                    }
                    .padding(18)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(library.entries.count == 1 ? "1 enregistrement" : "\(library.entries.count) enregistrements")
                    .font(.headline)
                Text("\(LibraryFormat.size(library.totalSize)) sur le disque · "
                     + (settings.retentionDays == 0 ? "gardés jusqu'à ce que tu les supprimes"
                                                    : "mis à la corbeille après \(settings.retentionDays) jours"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Nettoyage automatique…", action: onOpenSettings)
            Button {
                let folder = RecordingStore.baseFolder
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            } label: {
                Label("Ouvrir le dossier", systemImage: "folder")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "film.stack")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text("Aucun enregistrement")
                .font(.title3.weight(.medium))
            Text("Lance un enregistrement d'écran depuis l'icône de la barre des menus : il apparaîtra ici.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Renommer / supprimer

    private var renamingBinding: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var deletingBinding: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func refuseIfOpen(_ entry: RecordingEntry) -> Bool {
        guard isOpen(entry.folder) else { return false }
        errorMessage = "« \(entry.name) » est ouvert dans un éditeur. Ferme d'abord sa fenêtre."
        return true
    }

    private func beginRenaming(_ entry: RecordingEntry) {
        guard !refuseIfOpen(entry) else { return }
        newName = entry.name
        renaming = entry
    }

    private func beginDeleting(_ entry: RecordingEntry) {
        guard !refuseIfOpen(entry) else { return }
        deleting = entry
    }

    private func commitRename() {
        guard let entry = renaming else { return }
        renaming = nil
        do {
            try library.rename(entry, to: newName)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func commitDelete() {
        guard let entry = deleting else { return }
        deleting = nil
        do {
            try library.trash(entry)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct RecordingCard: View {
    let entry: RecordingEntry
    let thumbnail: CGImage?
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "film")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                }
                if isHovered {
                    Color.black.opacity(0.28)
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(.white)
                }
            }
            .aspectRatio(16.0 / 10, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .onHover { isHovered = $0 }
            .help("Ouvrir dans l'éditeur")

            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Menu {
                    Button("Ouvrir", action: onOpen)
                    Button("Afficher dans le Finder", action: onReveal)
                    Button("Renommer…", action: onRename)
                    Divider()
                    Button("Mettre à la corbeille…", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .contextMenu {
            Button("Ouvrir", action: onOpen)
            Button("Afficher dans le Finder", action: onReveal)
            Button("Renommer…", action: onRename)
            Divider()
            Button("Mettre à la corbeille…", role: .destructive, action: onDelete)
        }
    }

    /// « 17 nov. 2026 à 14h03 · 0:42,0 · 128 Mo »
    private var details: String {
        var parts: [String] = []
        if let info = entry.info {
            parts.append(LibraryFormat.date(info.createdAt))
            parts.append(formatTime(info.duration))
        }
        parts.append(LibraryFormat.size(entry.size))
        return parts.joined(separator: " · ")
    }
}

// MARK: - Historique des captures

private struct CapturesGrid: View {
    @ObservedObject var history: CaptureHistory
    @ObservedObject var settings: AppSettings
    let onOpen: (String) -> Void
    let isOpen: (String) -> Bool
    let onOpenSettings: () -> Void

    @State private var confirmsClearing = false

    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(history.entries.count == 1 ? "1 capture" : "\(history.entries.count) captures")
                        .font(.headline)
                    Text(settings.historyLimit == 0
                         ? "L'historique est désactivé : les captures ne sont pas gardées."
                         : "Les \(settings.historyLimit) dernières sont gardées sur ce Mac, avec leurs annotations.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Réglages de l'historique…", action: onOpenSettings)
                Button("Vider…", role: .destructive) { confirmsClearing = true }
                    .disabled(history.entries.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            if history.entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.stack")
                        .font(.system(size: 40))
                        .foregroundStyle(.tertiary)
                    Text("Aucune capture")
                        .font(.title3.weight(.medium))
                    Text("Chaque capture est gardée ici avec ses annotations : tu peux la rouvrir pour corriger un texte ou changer le fond.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(history.entries) { entry in
                            CaptureCard(entry: entry, thumbnail: history.thumbnail(entry.id),
                                        onOpen: { onOpen(entry.id) },
                                        onDelete: {
                                            // Une capture ouverte reste dans l'historique : son éditeur continue d'y écrire.
                                            if !isOpen(entry.id) { history.remove(entry.id) }
                                        })
                        }
                    }
                    .padding(18)
                }
            }
        }
        .onAppear { history.reload() }
        .alert("Vider l'historique des captures ?", isPresented: $confirmsClearing) {
            Button("Vider", role: .destructive) {
                for entry in history.entries where !isOpen(entry.id) { history.remove(entry.id) }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Les captures gardées et leurs annotations sont supprimées. Les images que tu as déjà enregistrées ou collées ailleurs ne sont pas touchées.")
        }
    }
}

private struct CaptureCard: View {
    let entry: HistoryEntry
    let thumbnail: CGImage?
    let onOpen: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .padding(6)
                } else {
                    Image(systemName: "photo")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                }
                if isHovered {
                    Color.black.opacity(0.22)
                    Image(systemName: "pencil.circle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(.white)
                }
            }
            .aspectRatio(16.0 / 10, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .onHover { isHovered = $0 }
            .help("Rouvrir cette capture dans l'éditeur")

            HStack {
                Text(HistoryFormat.date(entry.createdAt))
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button(action: onDelete) { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Retirer de l'historique")
            }
        }
        .contextMenu {
            Button("Rouvrir", action: onOpen)
            Button("Retirer de l'historique", role: .destructive, action: onDelete)
        }
    }
}
