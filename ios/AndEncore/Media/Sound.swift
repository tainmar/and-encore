import AVFoundation

/// What the app does to other sound on the phone. Opening it must never stop someone's music.
enum Sound {
    /// Clips play without sound, next to whatever is on.
    case quiet
    /// A film with its sound on, also when the phone is on silent.
    case film
    /// Recording, while music goes on.
    case camera

    static func set(_ sound: Sound) {
        let session = AVAudioSession.sharedInstance()
        switch sound {
        case .quiet: try? session.setCategory(.ambient)
        case .film: try? session.setCategory(.playback, mode: .moviePlayback)
        case .camera: try? session.setCategory(.playAndRecord, mode: .videoRecording, options: [.mixWithOthers, .defaultToSpeaker])
        }
    }
}
