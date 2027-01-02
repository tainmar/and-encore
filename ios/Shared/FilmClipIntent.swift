import AndEncoreKit
import AppIntents

/// What the button on the Lock Screen, in Control Center and on the Action button does. iOS decides what opens:
/// the camera in `LockedCamera` while the phone is locked, the app otherwise, and only there does this run.
/// The type has to be part of all three: app, widgets and locked camera.
@available(iOS 18, *)
struct FilmClipIntent: CameraCaptureIntent {
    /// All that the locked camera gets to know. iOS allows 4 KB.
    typealias AppContext = [CameraTrack]
    static let contextSize = 3000

    static let title: LocalizedStringResource = "Take a clip"
    static let description = IntentDescription("Opens the & encore camera, even on a locked phone.")

    /// Set by the app.
    @MainActor static var openCamera: () -> Void = {}

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.openCamera()
        return .result()
    }
}
