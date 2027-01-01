import AndEncoreKit
import Foundation
import LockedCameraCapture

/// Clips the locked camera took. iOS moves each session's folder to the app some time after the camera closes,
/// and keeps it until the app says that it is done with it.
enum LockScreenClips {
    #if DEBUG
    /// Stands in for a session's folder in the UI tests, because the simulator never opens the locked camera.
    static let testFolder = LooseClips(in: .temporaryDirectory.appending(path: "lock-screen"))
    #endif

    /// Runs `collect` for every folder that arrives while the app is open.
    static func watch(_ collect: () async -> Void) async {
        guard #available(iOS 18, *) else { return }
        for await update in LockedCameraCaptureManager.shared.sessionContentUpdates {
            if case .removed = update { continue }
            await collect()
        }
    }

    /// Asks for all folders each time: developers report that iOS doesn't announce every one.
    static func collect(into loose: LooseClips) async -> [LooseClip] {
        guard #available(iOS 18, *) else { return [] }
        var found: [LooseClip] = []
        #if DEBUG
        found += (try? loose.take(from: testFolder)) ?? []
        #endif
        for folder in LockedCameraCaptureManager.shared.sessionContentURLs {
            // On a failure the folder stays, for the next time the app opens...
            guard let clips = try? loose.take(from: LooseClips(in: folder)) else { continue }
            found += clips
            try? await LockedCameraCaptureManager.shared.invalidateSessionContent(at: folder)
        }
        return found
    }
}
