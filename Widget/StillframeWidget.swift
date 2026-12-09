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

    @Parameter(title: "Loop GIF automatically", default: true)
    var automaticLoop: Bool

    @Parameter(title: "Slow GIF slideshow", default: false)
    var slideshow: Bool

    @Parameter(title: "Tap for motion", default: true)
    var tapForMotion: Bool
}

struct PlayFrameMotionIntent: AppIntent {
    static var title: LocalizedStringResource = "Play GIF preview"
    static var isDiscoverable: Bool = false
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Frame ID")
    var frameID: String

    init() {}

    init(id: UUID) {
        frameID = id.uuidString
    }

    func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString: frameID) else { throw CocoaError(.fileReadInvalidFileName) }
        try Vault.toggleMotion(id)
        // WidgetKit requests a fresh timeline for the tapped widget when this intent returns.
        return .result()
    }
}

struct FrameEntry: TimelineEntry {
    let date: Date
    let piece: Piece?
    let image: UIImage?
    let caption: String
    var loop: MotionClip? = nil
    var motion: MotionClip? = nil
    var phase = false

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
        timeline(for: configuration, family: context.family)
    }

    func timeline(for configuration: ChooseFrameIntent, family: WidgetFamily) -> Timeline<FrameEntry> {
        var entry = load(configuration, family: family)
        if configuration.automaticLoop, let piece = entry.piece, piece.isGIF,
           entry.image != nil, let loop = Vault.loopClip(piece.id) {
            entry.loop = loop
            // The host updates timer masks between timeline entries. Re-anchor occasionally
            // to keep the formatted timer short, including after time-zone or clock changes.
            return Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(6 * 3600)))
        }
        if configuration.tapForMotion, let piece = entry.piece, piece.isGIF, entry.image != nil {
            entry.motion = Vault.motionClip(piece.id)
            entry.phase = Vault.motionPhase(piece.id)
        }
        if configuration.slideshow, let piece = entry.piece, piece.isGIF, entry.image != nil {
            let samples = Vault.rotationFrames(piece.id)
            if !samples.isEmpty {
                let interval: TimeInterval = 15 * 60
                var entries = [entry]
                for image in samples {
                    let date = entry.date.addingTimeInterval(Double(entries.count) * interval)
                    entries.append(FrameEntry(date: date, piece: piece, image: image, caption: "",
                                              motion: entry.motion, phase: entry.phase))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    let entry: FrameEntry

    private var style: FrameStyle {
        (entry.piece?.frameStyle ?? .edge).resolved(for: family.tileSize)
    }

    private var canPlay: Bool {
        entry.motion != nil && !reduceMotion && !isLuminanceReduced
    }

    var body: some View {
        Group {
            if canPlay, let piece = entry.piece {
                Button(intent: PlayFrameMotionIntent(id: piece.id)) {
                    artwork.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: piece.name))
                .accessibilityHint("Plays a short GIF preview.")
            } else {
                artwork
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: entry.image == nil ? entry.caption : entry.piece?.name ?? entry.caption))
            }
        }
        .containerBackground(for: .widget) {
            if family.tileSize.isLockScreen {
                Color.clear
            } else {
                style == .edge ? Color.black : Color(white: 0.12)
            }
        }
        .widgetURL(canPlay ? nil : entry.piece.flatMap { URL(string: "stillframe://piece/\($0.id.uuidString)") })
    }

    private var artwork: some View {
        GeometryReader { geometry in
            if let image = entry.image {
                let canvas = geometry.size
                let size = family.tileSize
                let aperture = style.aperture(in: canvas, size: size,
                                              stripHeight: entry.piece?.stripHeight ?? FrameStyle.defaultStripHeight)
                // Home Screen edge-to-edge photos inherit the system's exact corner radius.
                let mask = style == .edge && !size.isLockScreen
                    ? AnyShape(Rectangle())
                    : style.mask(size: size, aperture: aperture)
                layers(poster: image, aperture: aperture)
                    .clipShape(mask)
                    .position(x: canvas.width / 2, y: canvas.height / 2)
            } else {
                Color.clear
            }
        }
        .clipped()
    }

    @ViewBuilder
    private func layers(poster: UIImage, aperture: CGSize) -> some View {
        if let loop = entry.loop, !reduceMotion, !isLuminanceReduced {
            loopLayers(loop, aperture: aperture)
        } else if canPlay, let clip = entry.motion {
            ZStack {
                // Two complementary gates keep the poster visible in both settled states.
                // Hide it during the preview so transparent GIF pixels show the background.
                cropped(poster, aperture: aperture).mask {
                    ZStack {
                        posterGate(visible: !entry.phase, duration: clip.duration)
                        posterGate(visible: entry.phase, duration: clip.duration)
                    }
                }
                ForEach(clip.images.indices, id: \.self) { index in
                    let start = clip.starts[index]
                    let end = index + 1 < clip.starts.count ? clip.starts[index + 1] : clip.duration
                    cropped(clip.images[index], aperture: aperture)
                        .mask {
                            // The wide band crosses once during this sample's time slot.
                            // Its endpoints differ on every tap, in either direction.
                            // Only the narrow leading/trailing edges briefly wipe the image.
                            Rectangle()
                                .scaleEffect(x: 15, y: 1)
                                .offset(x: (entry.phase ? 8 : -8) * aperture.width)
                                .animation(.linear(duration: end - start).delay(start), value: entry.phase)
                        }
                }
            }
            .id(entry.piece?.id)
        } else {
            cropped(poster, aperture: aperture)
        }
    }

    private func loopLayers(_ clip: MotionClip, aperture: CGSize) -> some View {
        ZStack {
            ForEach(clip.images.indices, id: \.self) { index in
                let start = clip.starts[index]
                let end = index + 1 < clip.starts.count ? clip.starts[index + 1] : clip.duration
                cropped(clip.images[index], aperture: aperture)
                    .mask { clockWindow(start: start, end: end) }
            }
        }
        .frame(width: aperture.width, height: aperture.height)
        .clipped()
    }

    // Each clock gate opens for one second of the two-second cycle. One
    // starts at the frame boundary; the other closes at the next boundary.
    // Their intersection (short hold) or union (long hold) isolates exactly
    // this frame. Transparent GIF pixels therefore reveal the widget surface.
    @ViewBuilder
    private func clockWindow(start: Double, end: Double) -> some View {
        let opening = clockGate(start: start)
        let closing = clockGate(start: end - 1)
        if end - start > 1 {
            ZStack {
                opening
                closing
            }
        } else {
            opening.mask { closing }
        }
    }

    private func clockGate(start: Double) -> some View {
        GeometryReader { proxy in
            let side = max(1, max(proxy.size.width, proxy.size.height))
            let anchor = entry.date.addingTimeInterval(-60 + start)
            Text(anchor, style: .timer)
                .font(.custom("TimerMask-Regular", fixedSize: side))
                .foregroundStyle(.white)
                .frame(width: side * 9, height: side, alignment: .trailing)
                .multilineTextAlignment(.trailing)
                .offset(x: -side * 8)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.layoutDirection, .leftToRight)
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private func posterGate(visible: Bool, duration: Double) -> some View {
        Rectangle()
            .opacity(visible ? 1 : 0)
            .animation(.linear(duration: 0.016).delay(visible ? max(0, duration - 0.016) : 0), value: entry.phase)
    }

    private func cropped(_ image: UIImage, aperture: CGSize) -> some View {
        let display = CropLayout.dimensions(image: image.size, canvas: aperture, zoom: entry.piece?.zoom ?? 1)
        let offset = CropLayout.offset(display: display, canvas: aperture,
                                       panX: entry.piece?.panX ?? 0, panY: entry.piece?.panY ?? 0)
        return photo(image)
            .contentTransition(.identity)
            .frame(width: display.width, height: display.height)
            .offset(offset)
            .frame(width: aperture.width, height: aperture.height)
            .clipped()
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

#if !STILLFRAME_SIMULATOR_CHECK
@main
#endif
struct StillframeWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "StillframeWidget", intent: ChooseFrameIntent.self, provider: FrameProvider()) { entry in
            StillframeWidgetView(entry: entry)
        }
        .configurationDisplayName("Stillframe")
        .description("Show a photo or a hands-free GIF loop. Turn off automatic looping to use tap previews or a slow slideshow.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}
