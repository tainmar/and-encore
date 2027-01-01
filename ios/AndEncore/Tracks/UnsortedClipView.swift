import AndEncoreKit
import SwiftUI

/// For a clip whose track isn't known, or is gone. Closing it asks again next time.
struct UnsortedClipView: View {
    let clip: LooseClip
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?
    @State private var isBusy = false
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Whose clip is this?").font(.heading).textCase(.lowercase).accessibilityAddTraits(.isHeader)
                Text("Taken \(clip.capturedAt.formatted(date: .abbreviated, time: .shortened)).").font(.text)
                Color.ink.opacity(0.12)
                    .aspectRatio(3 / 4, contentMode: .fit)
                    .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
                    .clipped()
                    .frame(maxHeight: 320)
                    .accessibilityHidden(true)
                ForEach(model.tracks) { track in
                    Button(track.name) { sort(into: track) }.buttonStyle(.block)
                }
                Button("Delete clip") { confirmDelete = true }.buttonStyle(.block(.ink.opacity(0.12), text: .ink))
            }
            .disabled(isBusy)
            .padding(24)
        }
        .foregroundStyle(Color.ink)
        .background(Color.paper)
        .task { image = model.image(of: clip) }
        .confirmationDialog("Delete this clip?", isPresented: $confirmDelete) {
            Button("Delete clip", role: .destructive) { sort(into: nil) }
        } message: {
            Text("It isn't in any track, so & encore can't bring it back.")
        }
    }

    private func sort(into track: Track?) {
        isBusy = true
        Task {
            await model.sort(clip, into: track)
            isBusy = false // Still here if it failed.
        }
    }
}
