import AndEncoreKit
import UIKit

/// Ways to the camera from outside the app: a long press on the icon, and the button on the Lock Screen.
@MainActor
enum CameraShortcuts {
    /// iOS shows four at most.
    private static let limit = 4

    static func offer(_ tracks: [CameraTrack]) {
        UIApplication.shared.shortcutItems = tracks.mostRecent(limit).map { track in
            UIApplicationShortcutItem(
                type: "film-clip",
                // With a single track, its name says nothing: "Me" was only ever our guess...
                localizedTitle: tracks.count == 1 ? "Take a clip" : track.name,
                localizedSubtitle: tracks.count == 1 ? nil : "Take a clip",
                icon: UIApplicationShortcutIcon(systemImageName: "camera.fill"),
                userInfo: ["track": track.id.uuidString as NSString]
            )
        }
        if #available(iOS 18, *) {
            let context = tracks.fitting(FilmClipIntent.contextSize)
            Task { try? await FilmClipIntent.updateAppContext(context) }
        }
    }

    static func request(of shortcut: UIApplicationShortcutItem) -> CameraRequest {
        (shortcut.userInfo?["track"] as? String).flatMap(UUID.init(uuidString:)).map { .track($0) } ?? .suggested
    }
}
