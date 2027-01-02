import AndEncoreKit
import SwiftUI

@main
struct AndEncoreApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    @ViewBuilder
    private var content: some View {
        if model.isSignedIn {
            HomeView()
        } else {
            OnboardingView(milestones: model.milestones)
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if #available(iOS 18, *), ProcessInfo.processInfo.arguments.contains("-locked-camera") {
                    LockedCaptureView(clips: LockScreenClips.testFolder)
                } else {
                    content
                }
                #else
                content
                #endif
            }
            .font(.text)
            .environment(model)
            .onAppear { delegate.model = model }
            // Universal Links (https://and-encore.procrastination.land/join/...) and and-encore://join/...
            .onOpenURL { url in
                // The widget for iOS 17, see `FilmClipWidget`.
                if url.scheme == "and-encore" && url.host() == "camera" {
                    model.openSuggestedCamera()
                } else if let code = InviteCode(url: url) {
                    model.pendingInvite = code
                }
            }
            .onChange(of: model.cameraTracks, initial: true) { model.offerCameras() }
            .task { await LockScreenClips.watch { await model.collectLockScreenClips() } }
            .onChange(of: model.lastError) { _, message in
                guard let message else { return }
                model.lastError = nil
                Task { await ErrorAlert.show(message) }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await model.checkReminderPermission() }
            Task {
                // Before the sync, which then has them...
                await model.collectLockScreenClips()
                await model.sync()
            }
        }
    }
}
