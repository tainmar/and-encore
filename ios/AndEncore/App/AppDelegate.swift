import AndEncoreKit
import Sentry
import UIKit
import UserNotifications

/// Push plumbing SwiftUI doesn't expose: device token registration, background (silent) pushes,
/// and showing alerts while the app is open.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// `UIApplication.shared.delegate` is SwiftUI's own, which only passes calls on to this one.
    private(set) static weak var current: AppDelegate?

    weak var model: AppModel? {
        didSet { openRequestedCamera() }
    }
    /// A tap can start the app, before there is a model to tell.
    private var request: CameraRequest?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Self.current = self
        startCrashReporting()
        Theme.applyToBars()
        UNUserNotificationCenter.current().delegate = self
        // Silent pushes need no permission prompt, so register even before reminders are allowed...
        application.registerForRemoteNotifications()
        if #available(iOS 18, *) {
            FilmClipIntent.openCamera = { [weak self] in self?.openCamera(.suggested) }
        }
        return true
    }

    /// SwiftUI passes on everything a scene gets, except the shortcuts on the app's icon.
    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let shortcut = options.shortcutItem { openCamera(CameraShortcuts.request(of: shortcut)) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    /// Crashes and hangs only: no screenshots, no view hierarchy, no PII. Clips never leave in a
    /// report. Off unless the build carries a DSN.
    private func startCrashReporting() {
        guard let dsn = Config.sentryDSN else { return }
        SentrySDK.start { options in
            options.dsn = dsn
            options.sendDefaultPii = false
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            options.tracesSampleRate = 0.1
            #if DEBUG
            options.environment = "development"
            #else
            options.environment = "production"
            #endif
        }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in await model?.didRegisterForPush(deviceToken: deviceToken) }
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        guard let event = PushEvent(userInfo: userInfo) else { return .noData }
        await model?.handle(event)
        return .newData
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    /// A reminder opens the camera, not a screen with a camera button.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if let track = NotificationScheduler.track(of: response.notification) { openCamera(.track(track)) }
    }

    func openCamera(_ new: CameraRequest) {
        request = new
        openRequestedCamera()
    }

    private func openRequestedCamera() {
        guard let model, let request else { return }
        self.request = nil
        switch request {
        case .track(let id): model.openCamera(for: id)
        case .suggested: model.openSuggestedCamera()
        }
    }
}

/// Which camera someone asked for from outside the app.
enum CameraRequest {
    case track(UUID), suggested
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(
        _ scene: UIWindowScene, performActionFor shortcut: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void
    ) {
        AppDelegate.current?.openCamera(CameraShortcuts.request(of: shortcut))
        completionHandler(true)
    }
}
