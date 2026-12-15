import AppKit

/// Distinct system sounds for dictation start vs stop.
final class SoundFeedback {
    var enabled = true
    var startSoundName = "Tink"
    var stopSoundName = "Pop"
    private var cache: [String: NSSound] = [:]

    func apply(enabled: Bool, start: String, stop: String) {
        self.enabled = enabled
        startSoundName = start
        stopSoundName = stop
    }

    func playStart() { play(startSoundName) }
    func playStop() { play(stopSoundName) }
    func playError() { play("Basso") }

    private func play(_ name: String) {
        guard enabled else { return }
        let sound: NSSound?
        if let cached = cache[name] {
            sound = cached
        } else {
            sound = NSSound(named: NSSound.Name(name))
            cache[name] = sound
        }
        guard let sound else { return }
        sound.stop()
        sound.play()
    }
}
