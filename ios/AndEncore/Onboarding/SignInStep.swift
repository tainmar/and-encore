import AuthenticationServices
import SwiftUI

struct SignInStep: View {
    enum Reason {
        case firstClip, returning, invited
    }

    let reason: Reason
    let back: (() -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var clip: UIImage?
    @State private var isSigningIn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let back {
                Button(action: back) { HeaderIcon(systemName: "arrow.left") }
                    .accessibilityLabel("Back")
                    .padding(.leading, 8)
            }
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.poster)
                    .textCase(.lowercase)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Text(message).font(.text)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)
            button
                .padding(.horizontal, 24)
                .padding(.top, 24)
                .padding(.bottom, 24)
        }
        .foregroundStyle(Color.ink)
        .background(Color.paper)
        .task { if reason == .firstClip { clip = await model.firstClip() } }
    }

    @ViewBuilder
    private var picture: some View {
        if let clip {
            Image(uiImage: clip).resizable().scaledToFit()
                .overlay(alignment: .topLeading) {
                    Circle().fill(Color.lensBlue).frame(width: 64).offset(x: -24, y: -24)
                }
                .overlay(alignment: .bottomTrailing) {
                    Triangle().fill(Color.playYellow).frame(width: 60, height: 66).offset(x: 26, y: 18)
                }
                .background { Rectangle().fill(Color.frameRed).offset(x: 12, y: 12) }
        } else {
            Mark().frame(maxWidth: 260)
        }
    }

    private var title: LocalizedStringKey {
        switch reason {
        case .firstClip: clip == nil ? "Make it\nlast" : "Day one,\ndone"
        case .returning: "Welcome\nback"
        case .invited: "You’re\ninvited"
        }
    }

    private var message: LocalizedStringKey {
        switch reason {
        case .firstClip: "Sign in so your clips are still here on your next phone. They go to your own private iCloud. Our server only keeps the list: which days, and where the eyes are."
        case .returning: "Sign in with the Apple account you used before to find your clips again."
        case .invited: "Sign in to see the track and add your clips to it."
        }
    }

    private var button: some View {
        SignInWithAppleButton(.continue) { request in
            request.requestedScopes = [.fullName, .email]
        } onCompletion: { result in
            guard case .success(let authorization) = result,
                  let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let token = String(data: tokenData, encoding: .utf8)
            else { return }
            isSigningIn = true
            Task {
                await model.signIn(identityToken: token, name: credential.fullName?.formatted())
                isSigningIn = false
            }
        }
        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
        .id(colorScheme) // It keeps its first style otherwise.
        .frame(height: 56)
        // Apple's button has round corners; the same colour behind them makes it square like the others.
        .background(colorScheme == .dark ? .white : .black)
        .opacity(isSigningIn ? 0.35 : 1)
        .disabled(isSigningIn)
    }
}
