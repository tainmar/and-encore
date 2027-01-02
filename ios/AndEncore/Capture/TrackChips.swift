import AndEncoreKit
import SwiftUI

/// Whose clip it is, on the camera. All names are in sight, so switching is one tap.
struct TrackChips: View {
    let tracks: [CameraTrack]
    let selected: UUID?
    let select: (CameraTrack) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tracks) { track in
                        let isSelected = track.id == selected
                        Button { select(track) } label: {
                            HStack(spacing: 6) {
                                if track.isTaken(at: .now) { Image(systemName: "checkmark").font(.system(size: 13, weight: .black)) }
                                Text(track.name).font(.small).lineLimit(1)
                            }
                            .foregroundStyle(isSelected ? Color.coal : .chalk)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(isSelected ? Color.chalk : .clear)
                            .overlay { Rectangle().strokeBorder(Color.chalk, lineWidth: 2) }
                        }
                        .buttonStyle(.tile)
                        .accessibilityLabel(track.name)
                        .accessibilityValue(track.isTaken(at: .now) ? "Taken today" : "")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .id(track.id)
                    }
                }
                .padding(.horizontal, 20)
            }
            .onAppear { proxy.scrollTo(selected) }
        }
    }
}
