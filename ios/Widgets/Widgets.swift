import SwiftUI
import WidgetKit

/// From iOS 18 on, a button that takes a clip without unlocking. Before that, iOS has no such thing: there it
/// is a widget that opens the camera in the app, after Face ID.
@main
enum Widgets {
    static func main() {
        if #available(iOS 18, *) { ControlBundle.main() } else { WidgetsBeforeControls.main() }
    }
}

@available(iOS 18, *)
struct ControlBundle: WidgetBundle {
    var body: some Widget { FilmClipControl() }
}

@available(iOS 18, *)
struct FilmClipControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "land.procrastination.and-encore.film-clip") {
            ControlWidgetButton(action: FilmClipIntent()) {
                Label("Take a clip", systemImage: "camera.fill")
            }
        }
        .displayName("Take a clip")
        .description("Opens the & encore camera, even on a locked phone.")
    }
}

struct WidgetsBeforeControls: WidgetBundle {
    var body: some Widget { FilmClipWidget() }
}

struct FilmClipWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "land.procrastination.and-encore.film-clip-widget", provider: Provider()) { _ in
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "camera.fill").font(.title2)
            }
            .accessibilityElement()
            .accessibilityLabel("Take a clip")
            .containerBackground(.clear, for: .widget)
            .widgetURL(URL(string: "and-encore://camera"))
        }
        .configurationDisplayName("Take a clip")
        .description("Opens the & encore camera.")
        .supportedFamilies([.accessoryCircular])
    }

    struct Entry: TimelineEntry { let date: Date }

    /// It never changes.
    struct Provider: TimelineProvider {
        func placeholder(in context: Context) -> Entry { Entry(date: .now) }
        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now)) }
        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            completion(Timeline(entries: [Entry(date: .now)], policy: .never))
        }
    }
}
