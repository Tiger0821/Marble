import AppKit
import SongPickCore

/// Calls `action` when both ⌘ keys are held down together (`CommandChord`), in any app. Watches
/// only the modifier keys; in other apps macOS lets it see them only with Accessibility allowed.
@MainActor
final class CommandChordMonitor {
    private var chord = CommandChord()
    private var monitors: [Any] = []
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
        let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let flags = e.modifierFlags.rawValue
            MainActor.assumeIsolated { self?.changed(flags) }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let flags = e.modifierFlags.rawValue
            MainActor.assumeIsolated { self?.changed(flags) }
            return e
        }
        monitors = [global, local].compactMap { $0 }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func changed(_ flags: UInt) {
        if chord.update(flags) { action() }
    }
}
