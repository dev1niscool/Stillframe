import AppIntents
import SwiftUI
import UIKit
import WidgetKit

struct SavedFrame: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Saved frame")
    static var defaultQuery = SavedFrameQuery()

    let id: UUID
    let name: String
    let sizeName: String

    init(_ piece: Piece) {
        id = piece.id
        name = piece.name
        sizeName = piece.size.rawValue.capitalized
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(sizeName)")
    }
}

struct SavedFrameQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [SavedFrame] {
        let pieces = try Vault.list()
        return identifiers.compactMap { id in
            pieces.first { $0.id == id }.map(SavedFrame.init)
        }
    }

    func suggestedEntities() async throws -> [SavedFrame] {
        try Vault.list().map(SavedFrame.init)
    }
}

struct ChooseFrameIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Choose a frame"
    static var description = IntentDescription("Display a saved composition on your Home Screen.")

    @Parameter(title: "Frame")
    var frame: SavedFrame?

    @Parameter(title: "Slow GIF slideshow", default: false)
    var slideshow: Bool
}

struct FrameEntry: TimelineEntry {
    let date: Date
    let piece: Piece?
    let image: UIImage?
    let caption: String

    static let sample = FrameEntry(date: .now, piece: nil, image: nil, caption: "Photo & GIF frames")
}

struct FrameProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> FrameEntry { .sample }

    func snapshot(for configuration: ChooseFrameIntent, in context: Context) async -> FrameEntry {
        let entry = load(configuration, family: context.family)
        return context.isPreview && entry.image == nil ? .sample : entry
    }

    func timeline(for configuration: ChooseFrameIntent, in context: Context) async -> Timeline<FrameEntry> {
        let entry = load(configuration, family: context.family)
        if configuration.slideshow, let piece = entry.piece, piece.isGIF, entry.image != nil {
            let samples = Vault.rotationFrames(piece.id)
            if !samples.isEmpty {
                let interval: TimeInterval = 15 * 60
                var entries = [entry]
                for image in samples {
                    let date = entry.date.addingTimeInterval(Double(entries.count) * interval)
                    entries.append(FrameEntry(date: date, piece: piece, image: image, caption: ""))
                }
                let nextCycle = entry.date.addingTimeInterval(Double(entries.count) * interval)
                return Timeline(entries: entries, policy: .after(nextCycle))
            }
        }
        // WidgetCenter reloads successful entries after the app saves or deletes a frame.
        // Recheck a missing entry in case its shared files were temporarily inaccessible.
        let policy: TimelineReloadPolicy = entry.image == nil
            ? .after(Date.now.addingTimeInterval(60 * 30))
            : .never
        return Timeline(entries: [entry], policy: policy)
    }

    private func load(_ configuration: ChooseFrameIntent, family: WidgetFamily) -> FrameEntry {
        let pieces: [Piece]
        do {
            pieces = try Vault.list()
        } catch {
            return FrameEntry(date: .now, piece: nil, image: nil, caption: "Open Stillframe to load your library.")
        }

        let selected: Piece?
        if let frame = configuration.frame {
            selected = pieces.first { $0.id == frame.id }
        } else {
            let size: TileSize
            switch family {
            case .systemMedium: size = .medium
            case .systemLarge: size = .large
            default: size = .small
            }
            selected = pieces.first { $0.size == size } ?? pieces.first
        }

        guard let piece = selected else {
            let caption = pieces.isEmpty
                ? "Add a frame in Stillframe."
                : "Edit this widget to choose a frame."
            return FrameEntry(date: .now, piece: nil, image: nil, caption: caption)
        }
        let image = Vault.poster(piece.id, maxPixel: family == .systemSmall ? 800 : 1280)
        return FrameEntry(date: .now, piece: piece, image: image, caption: "Open Stillframe to load this frame.")
    }
}

struct StillframeWidgetView: View {
    let entry: FrameEntry

    var body: some View {
        Group {
            if let piece = entry.piece, let image = entry.image {
                GeometryReader { geometry in
                    let canvas = geometry.size
                    let display = CropLayout.dimensions(image: image.size, canvas: canvas, zoom: piece.zoom)
                    let offset = CropLayout.offset(display: display, canvas: canvas, panX: piece.panX, panY: piece.panY)
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: display.width, height: display.height)
                        .position(x: canvas.width / 2 + offset.width, y: canvas.height / 2 + offset.height)
                }
                .clipped()
                .accessibilityLabel(Text(verbatim: piece.name))
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Image(systemName: "viewfinder")
                        .font(.title3)
                        .foregroundStyle(Color(red: 0.97, green: 0.73, blue: 0.34))
                    Spacer(minLength: 8)
                    Text("Stillframe")
                        .font(.system(.title2, design: .serif).italic())
                        .foregroundStyle(.white)
                    Text(verbatim: entry.caption)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .containerBackground(for: .widget) {
            Color(red: 0.105, green: 0.10, blue: 0.09)
        }
        .widgetURL(entry.piece.flatMap { URL(string: "stillframe://piece/\($0.id.uuidString)") })
    }
}

@main
struct StillframeWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "StillframeWidget", intent: ChooseFrameIntent.self, provider: FrameProvider()) { entry in
            StillframeWidgetView(entry: entry)
        }
        .configurationDisplayName("Stillframe")
        .description("Show a photo or GIF frame. Turn on Slow GIF slideshow to change frames about every 15 minutes.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}
