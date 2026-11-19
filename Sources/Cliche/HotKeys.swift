import Carbon
import Foundation

/// Raccourcis clavier globaux (actifs même quand l'app est en arrière-plan),
/// via l'API Carbon RegisterEventHotKey : aucune autorisation d'accessibilité n'est nécessaire.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private struct Registration {
        let id: UInt32
        let keyCode: UInt32
        let modifiers: UInt32
        let handler: () -> Void
        /// nil tant que le raccourci n'est pas actif (centre suspendu).
        var ref: EventHotKeyRef?
    }

    private var registrations: [Registration] = []
    private var eventHandlerRef: EventHandlerRef?
    private var nextID: UInt32 = 1
    /// Vrai pendant la saisie d'un nouveau raccourci dans les Réglages.
    private(set) var isSuspended = false

    private init() {}

    /// - Parameters:
    ///   - keyCode: code de touche physique (ex. `kVK_ANSI_1`).
    ///   - modifiers: combinaison de `cmdKey`, `shiftKey`, `optionKey`, `controlKey`.
    /// - Returns: faux si macOS refuse le raccourci (déjà pris par une autre app).
    @discardableResult
    func register(keyCode: Int, modifiers: Int, handler: @escaping () -> Void) -> Bool {
        installHandlerIfNeeded()
        let id = nextID
        nextID += 1
        var registration = Registration(id: id, keyCode: UInt32(keyCode), modifiers: UInt32(modifiers),
                                        handler: handler, ref: nil)
        if !isSuspended {
            guard let ref = activate(registration) else { return false }
            registration.ref = ref
        }
        registrations.append(registration)
        return true
    }

    /// Retire tous les raccourcis (avant d'enregistrer ceux des nouveaux réglages).
    func unregisterAll() {
        for registration in registrations {
            if let ref = registration.ref { UnregisterEventHotKey(ref) }
        }
        registrations.removeAll()
    }

    /// Met les raccourcis en sommeil : pendant qu'on tape une nouvelle combinaison dans les Réglages,
    /// elle doit être notée, pas déclencher une capture.
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        for index in registrations.indices {
            if let ref = registrations[index].ref { UnregisterEventHotKey(ref) }
            registrations[index].ref = nil
        }
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        for index in registrations.indices {
            registrations[index].ref = activate(registrations[index])
        }
    }

    private func activate(_ registration: Registration) -> EventHotKeyRef? {
        let hotKeyID = EventHotKeyID(signature: OSType(0x434C_4943), id: registration.id) // 'CLIC'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(registration.keyCode, registration.modifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else { return nil }
        return ref
    }

    fileprivate func fire(_ id: UInt32) {
        registrations.first { $0.id == id }?.handler()
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            guard status == noErr else { return status }
            let id = hotKeyID.id
            DispatchQueue.main.async { HotKeyCenter.shared.fire(id) }
            return noErr
        }, 1, &spec, nil, &eventHandlerRef)
    }
}
