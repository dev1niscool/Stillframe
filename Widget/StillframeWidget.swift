import AppIntents
import SwiftUI
import UIKit
import WidgetKit

private extension WidgetFamily {
    var tileSize: TileSize {
        switch self {
        case .systemMedium: return .medium
        case .systemLarge: return .large
        case .accessoryCircular: return .lockCircle
        case .accessoryRectangular: return .lockRectangle
        default: return .small
        }
    }
}

struct SavedFrame: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Saved frame")
    static var defaultQuery = SavedFrameQuery()

    let id: UUID
    let name: String
    let sizeName: String

    init(_ piece: Piece) {
        id = piece.id
        name = piece.name
        sizeName = piece.size.title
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
    static var description = IntentDescription("Display a saved composition on your Home Screen or Lock Screen.")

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

    static var sample: FrameEntry {
        let image = Bundle.main.url(forResource: "darkroom", withExtension: "jpg")
            .flatMap { UIImage(contentsOfFile: $0.path) }
        return FrameEntry(date: .now, piece: nil, image: image, caption: "Example photo")
    }
}

struct FrameProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> FrameEntry { .sample }

    func snapshot(for configuration: ChooseFrameIntent, in context: Context) async -> FrameEntry {
        let entry = load(configuration, family: context.family)
        if context.isPreview && entry.image == nil {
            let sample = FrameEntry.sample
            if sample.image != nil { return sample }
        }
        return entry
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
            selected = pieces.first { $0.size == family.tileSize } ?? pieces.first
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
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: FrameEntry

    private var style: FrameStyle {
        (entry.piece?.frameStyle ?? .edge).resolved(for: family.tileSize)
    }

    var body: some View {
        GeometryReader { geometry in
            if let image = entry.image {
                let canvas = geometry.size
                let size = family.tileSize
                let aperture = style.aperture(in: canvas, size: size,
                                              stripHeight: entry.piece?.stripHeight ?? FrameStyle.defaultStripHeight)
                let display = CropLayout.dimensions(image: image.size, canvas: aperture, zoom: entry.piece?.zoom ?? 1)
                let offset = CropLayout.offset(display: display, canvas: aperture,
                                               panX: entry.piece?.panX ?? 0, panY: entry.piece?.panY ?? 0)
                // Home Screen edge-to-edge photos inherit the system's exact corner radius.
                let mask = style == .edge && !size.isLockScreen
                    ? AnyShape(Rectangle())
                    : style.mask(size: size, aperture: aperture)
                photo(image)
                    .frame(width: display.width, height: display.height)
                    .offset(offset)
                    .frame(width: aperture.width, height: aperture.height)
                    .clipShape(mask)
                    .position(x: canvas.width / 2, y: canvas.height / 2)
            } else {
                Color.clear
            }
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: entry.image == nil ? entry.caption : entry.piece?.name ?? entry.caption))
        .containerBackground(for: .widget) {
            if family.tileSize.isLockScreen {
                Color.clear
            } else {
                style == .edge ? Color.black : Color(white: 0.12)
            }
        }
        .widgetURL(entry.piece.flatMap { URL(string: "stillframe://piece/\($0.id.uuidString)") })
    }

    @ViewBuilder
    private func photo(_ image: UIImage) -> some View {
        let photo = Image(uiImage: image).resizable()
        if #available(iOS 18.0, *), renderingMode == .accented {
            photo.widgetAccentedRenderingMode(.accentedDesaturated)
        } else {
            // WidgetKit maps photographic luminance to the Lock Screen's vibrant treatment.
            photo
        }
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
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}
