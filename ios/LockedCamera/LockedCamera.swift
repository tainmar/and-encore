import AndEncoreKit
import ExtensionKit
import LockedCameraCapture
import SwiftUI

/// The camera iOS opens from the Lock Screen while the phone is locked. It runs apart from the app: no network,
/// no storage of the app's, no earlier clips. It knows the tracks from `FilmClipIntent.appContext`, and leaves
/// its clips in the session's folder, where the app picks them up the next time it is open.
@main
struct LockedCamera: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            LockedCaptureView(clips: LooseClips(in: session.sessionContentURL))
        }
    }
}
