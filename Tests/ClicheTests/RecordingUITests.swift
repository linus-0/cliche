import AVFoundation
import Foundation
import Testing
@testable import Cliche

// Lancement et suivi d'un enregistrement : ce qui se calcule sans écran ni appareil.

@Test func horlogeDuPupitre() {
    #expect(formatClock(0) == "0:00")
    #expect(formatClock(7.9) == "0:07")
    #expect(formatClock(75) == "1:15")
    #expect(formatClock(600) == "10:00")
    #expect(formatClock(3723) == "1:02:03")
    #expect(formatClock(-3) == "0:00")
    #expect(formatClock(.nan) == "0:00")
}

@Test func zoneAjusteeParUnPrereglage() {
    let screen = CGSize(width: 1512, height: 982)
    let rect = CGRect(x: 100, y: 100, width: 800, height: 500) // centre : (500 ; 350)

    // Taille exacte, centrée au même endroit, ramenée dans l'écran.
    #expect(AreaPreset.size(1280, 720).applied(to: rect, in: screen) == CGRect(x: 0, y: 0, width: 1280, height: 720))
    // Trop grande pour cet écran : réduite, en gardant ses proportions.
    #expect(!AreaPreset.size(1920, 1080).fits(in: screen))
    let reduced = AreaPreset.size(1920, 1080).applied(to: rect, in: screen)
    #expect(reduced.width == 1512 && abs(reduced.width / reduced.height - 16.0 / 9) < 0.01)
    #expect(reduced.minX >= 0 && reduced.minY >= 0 && reduced.maxX <= 1512 && reduced.maxY <= 982)
    // Proportions : même largeur, hauteur recalculée.
    #expect(AreaPreset.ratio(1, 1).applied(to: rect, in: screen) == CGRect(x: 100, y: 0, width: 800, height: 800))
    #expect(AreaPreset.ratio(16, 9).applied(to: rect, in: screen) == CGRect(x: 100, y: 125, width: 800, height: 450))
    let tall = AreaPreset.ratio(9, 16).applied(to: rect, in: screen)
    #expect(tall.height == 982 && abs(tall.width / tall.height - 9.0 / 16) < 0.01)
    #expect(AreaPreset.wholeScreen.applied(to: rect, in: screen) == CGRect(origin: .zero, size: screen))
    // Seules les tailles qui tiennent dans l'écran sont proposées.
    #expect(AreaPreset.sizes.filter { $0.fits(in: screen) }.map(\.title) == ["1280 × 720"])
    #expect(AreaPreset.sizes.filter { $0.fits(in: CGSize(width: 2560, height: 1440)) }.count == 3)
    #expect(AreaPreset.ratio(4, 3).title == "4:3")
}

@Test func poigneesDeLaZone() {
    let rect = CGRect(x: 100, y: 100, width: 400, height: 300)
    #expect(CropMath.handle(at: CGPoint(x: 103, y: 96), on: rect, reach: 9) == .topLeft)
    #expect(CropMath.handle(at: CGPoint(x: 300, y: 405), on: rect, reach: 9) == .bottom)
    #expect(CropMath.handle(at: CGPoint(x: 505, y: 250), on: rect, reach: 9) == .right)
    #expect(CropMath.handle(at: CGPoint(x: 300, y: 250), on: rect, reach: 9) == nil)

    // Une zone d'enregistrement ne descend pas sous 64 points de côté.
    let screen = CGSize(width: 1000, height: 800)
    let narrow = CropMath.resized(rect, handle: .right, by: CGSize(width: -1000, height: 0), in: screen, minimumSide: 64)
    #expect(narrow == CGRect(x: 100, y: 100, width: 64, height: 300))
    let short = CropMath.resized(rect, handle: .top, by: CGSize(width: 0, height: 1000), in: screen, minimumSide: 64)
    #expect(short == CGRect(x: 100, y: 336, width: 400, height: 64))
    // Le recadrage d'image garde son minimum de 16.
    #expect(CropMath.resized(rect, handle: .right, by: CGSize(width: -1000, height: 0), in: screen).width == 16)
    #expect(CropMath.traced(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 20, y: 20), in: screen, minimumSide: 64).size
            == CGSize(width: 64, height: 64))
}

@Test func fenetresProposeesALEnregistrement() {
    func entry(_ number: Int, pid: Int, layer: Int = 0, alpha: Double = 1,
               x: Double, y: Double, width: Double, height: Double, owner: String = "Safari") -> [String: Any] {
        [kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
         kCGWindowAlpha as String: alpha, kCGWindowOwnerName as String: owner,
         kCGWindowBounds as String: ["X": x, "Y": y, "Width": width, "Height": height]]
    }
    // De la plus en avant à la plus en arrière, comme macOS les donne.
    let list = [
        entry(1, pid: 500, layer: 25, x: 0, y: 0, width: 1512, height: 24, owner: "Barre des menus"),
        entry(2, pid: 77, x: 0, y: 0, width: 1512, height: 982, owner: "Cliché"),
        entry(3, pid: 500, x: 200, y: 100, width: 800, height: 600),
        entry(4, pid: 501, x: 100, y: 50, width: 1200, height: 800, owner: "Notes"),
        entry(5, pid: 502, alpha: 0, x: 0, y: 0, width: 500, height: 500),
        entry(6, pid: 503, x: 10, y: 10, width: 40, height: 40)
    ]
    // Restent les vraies fenêtres : ni la barre des menus, ni celles de Cliché, ni l'invisible, ni la minuscule.
    let windows = WindowFinder.windows(from: list, excludingProcess: 77)
    #expect(windows.map(\.id) == [3, 4])
    #expect(windows.first?.frame == CGRect(x: 200, y: 100, width: 800, height: 600))
    #expect(windows.first?.owner == "Safari")
    // Sous la souris : la fenêtre la plus en avant.
    #expect(WindowFinder.window(at: CGPoint(x: 300, y: 300), in: windows)?.id == 3)
    #expect(WindowFinder.window(at: CGPoint(x: 150, y: 300), in: windows)?.id == 4)
    #expect(WindowFinder.window(at: CGPoint(x: 1400, y: 900), in: windows) == nil)
    // Une fenêtre qui n'existe pas (ou plus).
    #expect(WindowFinder.frame(of: 4_000_000_000) == nil)
}

@Test func niveauDuMicro() {
    #expect(MediaCapture.level(fromDecibels: -160) == 0)
    #expect(MediaCapture.level(fromDecibels: 0) == 1)
    #expect(MediaCapture.level(fromDecibels: 6) == 1)
    #expect(abs(MediaCapture.level(fromDecibels: -25) - 0.5) < 0.001)
    #expect(MediaCapture.level(fromDecibels: -.infinity) == 0)
}

@Test func appareilsEtCaptureSansAppareil() throws {
    // Sur une machine sans micro ni caméra, les listes sont vides, rien ne plante.
    let microphones = MediaDevices.microphones()
    let cameras = MediaDevices.cameras()
    #expect(Set(microphones.map(\.uniqueID)).count == microphones.count)
    #expect(Set(cameras.map(\.uniqueID)).count == cameras.count)

    let capture = try MediaCapture(microphone: nil, camera: nil)
    #expect(!capture.hasMicrophone && !capture.hasCamera)
    #expect(capture.microphoneLevel == 0)
    capture.attach(microphone: nil, camera: nil)
    capture.detach()
    #expect(MediaPermission.settingsURL(.audio)?.absoluteString.contains("Privacy_Microphone") == true)
    #expect(MediaPermission.settingsURL(.video)?.absoluteString.contains("Privacy_Camera") == true)
}

@Test func ongletsDeLInspecteurSelonLEnregistrement() {
    #expect(RecordingInspectorTab.available(hasSound: false, hasCamera: false) == [.zooms, .cursor, .frame])
    #expect(RecordingInspectorTab.available(hasSound: true, hasCamera: false) == [.zooms, .cursor, .frame, .media])
    #expect(RecordingInspectorTab.available(hasSound: false, hasCamera: true).last == .media)
    // Vidéo importée : pas de souris suivie, donc pas d'onglet « Curseur ».
    #expect(RecordingInspectorTab.available(hasCursor: false, hasSound: true, hasCamera: false) == [.zooms, .frame, .media])
    #expect(RecordingInspectorTab.available(hasCursor: false, hasSound: false, hasCamera: false) == [.zooms, .frame])
    #expect(RecordingInspectorTab.mediaTitle(hasSound: true, hasCamera: false) == "Son")
    #expect(RecordingInspectorTab.mediaTitle(hasSound: false, hasCamera: true) == "Caméra")
    #expect(RecordingInspectorTab.mediaTitle(hasSound: true, hasCamera: true) == "Médias")
}

@Test func optionsDEnregistrementRetenues() {
    let name = "cliche-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }

    let settings = AppSettings(defaults: defaults)
    // Au départ : l'écran seul.
    #expect(settings.recordingOptions == RecordingOptions())
    #expect(!settings.recordingOptions.wantsMedia)
    #expect(settings.lastRecordingArea == nil)

    settings.recordMicrophone = true
    settings.recordSystemAudio = true
    settings.microphoneID = "micro-usb"
    settings.lastRecordingArea = CGRect(x: 10, y: 20, width: 640, height: 360)
    let reloaded = AppSettings(defaults: defaults)
    #expect(reloaded.recordingOptions == RecordingOptions(systemAudio: true, microphone: true, microphoneID: "micro-usb"))
    #expect(reloaded.recordingOptions.wantsMedia)
    #expect(reloaded.lastRecordingArea == CGRect(x: 10, y: 20, width: 640, height: 360))

    settings.recordCamera = true
    settings.recordMicrophone = false
    settings.cameraID = "webcam"
    settings.microphoneID = nil
    settings.lastRecordingArea = nil
    let again = AppSettings(defaults: defaults)
    #expect(again.recordingOptions == RecordingOptions(systemAudio: true, camera: true, cameraID: "webcam"))
    #expect(again.lastRecordingArea == nil)
}

@Test func autorisationsDuMicroEtDeLaCamera() {
    #expect(Permission.allCases == [.screenRecording, .accessibility, .microphone, .camera])
    // Seul l'enregistrement de l'écran est indispensable ; le micro et la caméra s'accordent sans relancer l'app.
    #expect(Permission.allCases.filter(\.isRequired) == [.screenRecording])
    #expect(Permission.allCases.filter(\.needsRelaunch) == [.screenRecording, .accessibility])
    #expect(Permission.microphone.settingsURL?.absoluteString.contains("Privacy_Microphone") == true)
    #expect(Permission.camera.settingsURL?.absoluteString.contains("Privacy_Camera") == true)
    #expect(Permission.allCases.allSatisfy { !$0.title.isEmpty && !$0.purpose.isEmpty })
}

@Test func zoneDeLaPastilleSelonLesReglages() {
    let video = CGRect(x: 40, y: 40, width: 1280, height: 720)
    var settings = CameraSettings()
    // En bas à gauche par défaut, à 24 % du petit côté.
    var box = CameraSettings.box(settings, in: video)
    #expect(abs(box.width - 172.8) < 0.01 && box.width == box.height)
    #expect(abs(box.minX - (40 + 25.2)) < 0.01 && abs(box.maxY - (760 - 25.2)) < 0.01)
    settings.corner = .topRight
    box = CameraSettings.box(settings, in: video)
    #expect(abs(box.maxX - (1320 - 25.2)) < 0.01 && abs(box.minY - (40 + 25.2)) < 0.01)
    // La taille reste dans des limites raisonnables.
    settings.size = 5
    #expect(abs(CameraSettings.box(settings, in: video).width - 0.45 * 720) < 0.01)
    settings.size = 0
    #expect(abs(CameraSettings.box(settings, in: video).width - 0.12 * 720) < 0.01)
}

@Test func raccourciDeLaPause() {
    #expect(ShortcutAction.pauseRecording.defaultShortcut.display == "⌃⇧6")
    // Il n'est réservé que pendant un enregistrement : le reste du temps, ⌃⇧6 reste aux autres apps.
    #expect(ShortcutAction.allCases.filter(\.onlyWhileRecording) == [.pauseRecording])
    // Deux actions n'ont jamais le même raccourci d'origine.
    #expect(Set(ShortcutAction.allCases.map(\.defaultShortcut)).count == ShortcutAction.allCases.count)
    #expect(ShortcutAction.allCases.allSatisfy { !$0.title.isEmpty && !$0.symbol.isEmpty })
}

@Test func zoneDeLaDerniereFoisRameneeDansLEcran() {
    let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let right = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
    let area = CGRect(x: 1600, y: 100, width: 800, height: 450)

    // Toujours dans un écran : reprise telle quelle, sur cet écran.
    #expect(RecordingAreaMemory.proposal(for: area, screens: [main, right])?.screen == 1)
    #expect(RecordingAreaMemory.proposal(for: area, screens: [main, right])?.area == area)

    // Écran de droite débranché : même taille, poussée dans l'écran restant.
    let alone = RecordingAreaMemory.proposal(for: area, screens: [main])
    #expect(alone?.screen == 0)
    #expect(alone?.area == CGRect(x: 712, y: 100, width: 800, height: 450))

    // Écran passé à une définition plus petite : réduite à sa taille, sans en sortir.
    let big = CGRect(x: 100, y: 50, width: 1800, height: 1000)
    let shrunk = RecordingAreaMemory.proposal(for: big, screens: [main])
    #expect(shrunk?.area == CGRect(x: 0, y: 0, width: 1512, height: 982))

    // À cheval sur deux écrans : sur celui qu'elle recouvre le plus.
    let straddling = CGRect(x: 1400, y: 200, width: 600, height: 300)
    let moved = RecordingAreaMemory.proposal(for: straddling, screens: [main, right])
    #expect(moved?.screen == 1)
    #expect(moved.map { right.contains($0.area) } == true)

    // Pas d'écran, ou écran trop petit pour 64 × 64 points : rien à reproposer, on trace.
    #expect(RecordingAreaMemory.proposal(for: area, screens: []) == nil)
    #expect(RecordingAreaMemory.proposal(for: area, screens: [CGRect(x: 0, y: 0, width: 50, height: 50)]) == nil)
}
