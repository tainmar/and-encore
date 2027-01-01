import UIKit

extension UIApplication {
    var activeWindow: UIWindow? {
        connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    /// Back to the app's own screen. One that is just opening or closing has to finish first.
    func closeSheets() async {
        for _ in 0..<20 {
            guard let root = activeWindow?.rootViewController, let sheet = root.presentedViewController else { return }
            if !sheet.isBeingPresented && !sheet.isBeingDismissed { root.dismiss(animated: false) }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}

/// Keeps the screen on during long work, which iOS would otherwise suspend. Uses can overlap.
@MainActor
enum ScreenAwake {
    private static var uses = 0 {
        didSet { UIApplication.shared.isIdleTimerDisabled = uses > 0 }
    }

    static func during<T>(_ work: () async throws -> T) async rethrows -> T {
        uses += 1
        defer { uses -= 1 }
        return try await work()
    }
}

/// Asks iOS for the extra half minute or so it gives an app that someone leaves in the middle of something.
/// Without it, a clip stops going up within seconds of that.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        // iOS closes an app that doesn't give the time back...
        id = UIApplication.shared.beginBackgroundTask { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

@MainActor
enum ErrorAlert {
    /// Shown above whatever is open: a SwiftUI alert on the root view stays hidden behind a sheet.
    static func show(_ message: String) async {
        guard var top = UIApplication.shared.activeWindow?.rootViewController else { return }
        while let next = top.presentedViewController {
            if next.isBeingPresented || next.isBeingDismissed {
                try? await Task.sleep(for: .milliseconds(100))
            } else {
                top = next
            }
        }
        if (top as? UIAlertController)?.message == message { return }
        let alert = UIAlertController(title: "Something went wrong", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top.present(alert, animated: true)
    }
}
