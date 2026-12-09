import SwiftUI
import UIKit
import WidgetKit

struct Editor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var piece: Piece
    let media: Data?
    let onSave: () -> Void

    @State private var source: FrameSource?
    @State private var frame: UIImage?
    @State private var playhead = 0
    @State private var playing = false
    @State private var isSaving = false
    @State private var previewFailed = false
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool

    private let ink = Color(red: 0.075, green: 0.079, blue: 0.075)
    private let paper = Color(red: 0.95, green: 0.93, blue: 0.87)
    private let marigold = Color(red: 0.957, green: 0.729, blue: 0.341)
    private let maxZoom = 6.0

    init(piece: Piece, media: Data?, onSave: @escaping () -> Void) {
        _piece = State(initialValue: piece)
        self.media = media
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Frame editor")
                        .font(.system(.largeTitle, design: .serif))
                        .accessibilityAddTraits(.isHeader)
                    preview
                    sizeControl
                    zoomControl
                    if let source, source.count > 1 {
                        Divider()
                        playbackControl(count: source.count)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        caption("Widget name")
                        TextField("Name your widget", text: $piece.name)
                            .textFieldStyle(.plain)
                            .padding(12)
                            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                            .focused($nameFocused)
                            .submitLabel(.done)
                            .accessibilityLabel("Widget name")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(ink)
            .toolbarBackground(ink, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(paper)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: save) {
                        if isSaving { ProgressView() } else { Text("Save").bold() }
                    }
                    .disabled(frame == nil || piece.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
            .disabled(isSaving)
        }
        .interactiveDismissDisabled(isSaving)
        .foregroundStyle(paper)
        .preferredColorScheme(.dark)
        .tint(marigold)
        .task { await load() }
        .task(id: FrameRequest(ready: source != nil, index: piece.frameIndex, playing: playing)) {
            await renderFrames()
        }
        .alert("Frame editor", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var preview: some View {
        VStack(spacing: 10) {
            GeometryReader { geometry in
                let ratio = piece.size.ratio
                let width = min(geometry.size.width - 28, (geometry.size.height - 28) * ratio)
                let height = width / ratio
                ZStack {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(Color(white: 0.12))
                    if let frame {
                        CropCanvas(frame: frame, zoom: $piece.zoom, panX: $piece.panX,
                                   panY: $piece.panY, maxZoom: maxZoom)
                            .frame(width: width, height: height)
                    } else if previewFailed {
                        Label("Preview unavailable", systemImage: "photo")
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
            }
            .frame(height: previewHeight)
            Text("Drag to position · Pinch to zoom")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var previewHeight: CGFloat {
        switch piece.size {
        case .small: return 200
        case .medium: return 208
        case .large: return 320
        }
    }

    private var sizeControl: some View {
        VStack(alignment: .leading, spacing: 9) {
            caption("Widget size")
            HStack(spacing: 6) {
                ForEach(TileSize.allCases, id: \.self) { size in
                    let selected = size == piece.size
                    Button {
                        piece.size = size
                    } label: {
                        VStack(spacing: 7) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 2)
                                    .stroke(lineWidth: 1.5)
                                    .frame(width: size == .small ? 13 : 23,
                                           height: size == .large ? 21 : 12)
                            }.frame(height: 22)
                            Text(size.rawValue.capitalized).font(.subheadline.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .foregroundStyle(selected ? marigold : paper)
                        .background(selected ? marigold.opacity(0.09) : Color.white.opacity(0.045),
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(selected ? marigold.opacity(0.8) : .white.opacity(0.10))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private var zoomControl: some View {
        VStack(spacing: 2) {
            HStack {
                caption("Zoom")
                Spacer()
                Text(piece.zoom.formatted(.number.precision(.fractionLength(1))) + "×")
                    .font(.system(.caption, design: .monospaced))
                Button("Reset") {
                    piece.zoom = 1
                    piece.panX = 0
                    piece.panY = 0
                }
                .font(.footnote.weight(.semibold))
                .frame(minHeight: 44)
                .accessibilityLabel("Reset crop")
            }
            Slider(value: $piece.zoom, in: 1...maxZoom)
                .accessibilityLabel("Crop zoom")
        }
    }

    private func playbackControl(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                caption("Home Screen frame")
                Spacer()
                Text("\((playing ? playhead : piece.frameIndex) + 1) / \(count)")
                    .font(.system(.caption, design: .monospaced))
                    .monospacedDigit()
            }
            HStack {
                Button {
                    if playing { piece.frameIndex = playhead }
                    playing.toggle()
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.07), in: Circle())
                }
                .accessibilityLabel(playing ? "Pause and select this frame" : "Play GIF")
                Slider(value: Binding(get: { Double(playing ? playhead : piece.frameIndex) },
                                      set: { value in
                                          playing = false
                                          piece.frameIndex = Int(value.rounded())
                                      }), in: 0...Double(count - 1), step: 1)
                    .accessibilityLabel("Home Screen frame")
                    .accessibilityValue("\((playing ? playhead : piece.frameIndex) + 1) of \(count)")
            }
            Text("Choose a still for your Home Screen. To cycle through frames slowly, turn on Slow GIF slideshow in Edit Widget.")
                .foregroundStyle(.secondary)
                .font(.footnote)
        }
    }

    private func caption(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(.caption, design: .monospaced).weight(.semibold))
            .tracking(1.2)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    @MainActor
    private func load() async {
        do {
            let id = piece.id
            let input = media
            let loaded = try await Task.detached(priority: .userInitiated) {
                let data = try input ?? Vault.data(id)
                return try FrameSource(data: data)
            }.value
            try Task.checkCancellation()
            piece.frameIndex = min(max(0, piece.frameIndex), loaded.count - 1)
            piece.zoom = min(maxZoom, max(1, piece.zoom))
            source = loaded
            playhead = piece.frameIndex
            playing = media != nil && loaded.count > 1 && !reduceMotion
        } catch is CancellationError {
            return
        } catch {
            previewFailed = true
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func renderFrames() async {
        guard let source else { return }
        var index = min(max(0, piece.frameIndex), source.count - 1)
        while !Task.isCancelled {
            let current = index
            let start = ProcessInfo.processInfo.systemUptime
            let (decoded, duration) = await Task.detached(priority: .userInitiated) {
                (source.image(at: current, maxPixel: 900), source.duration(at: current))
            }.value
            guard !Task.isCancelled else { return }
            guard let decoded else {
                previewFailed = true
                errorMessage = "This frame could not be read. Try another frame or image."
                frame = nil
                playing = false
                return
            }
            previewFailed = false
            frame = decoded
            playhead = current
            guard playing && source.count > 1 else { return }
            let remaining = max(0.001, duration - (ProcessInfo.processInfo.systemUptime - start))
            do {
                try await Task.sleep(for: .seconds(remaining))
            } catch { return }
            index = (current + 1) % source.count
        }
    }

    private func save() {
        nameFocused = false
        if playing {
            piece.frameIndex = playhead
            playing = false
        }
        var result = piece
        result.name = result.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedPiece = result
        let input = media
        isSaving = true
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try Vault.save(savedPiece, media: input)
                }.value
                WidgetCenter.shared.reloadAllTimelines()
                onSave()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct FrameRequest: Equatable {
    let ready: Bool
    let index: Int
    let playing: Bool
}

private struct CropCanvas: View {
    let frame: UIImage
    @Binding var zoom: Double
    @Binding var panX: Double
    @Binding var panY: Double
    let maxZoom: Double

    private struct Motion {
        var translation: CGSize = .zero
        var scale: CGFloat = 1
        var active = false
    }

    @GestureState private var motion = Motion()

    var body: some View {
        GeometryReader { proxy in
            let canvas = proxy.size
            let layout = placement(in: canvas, motion: motion)
            ZStack {
                Color.black
                Image(uiImage: frame)
                    .resizable()
                    .frame(width: layout.display.width, height: layout.display.height)
                    .position(x: canvas.width / 2 + layout.offset.width,
                              y: canvas.height / 2 + layout.offset.height)
                if motion.active {
                    Path { path in
                        for factor: CGFloat in [1.0 / 3.0, 2.0 / 3.0] {
                            path.move(to: CGPoint(x: factor * canvas.width, y: 0))
                            path.addLine(to: CGPoint(x: factor * canvas.width, y: canvas.height))
                            path.move(to: CGPoint(x: 0, y: factor * canvas.height))
                            path.addLine(to: CGPoint(x: canvas.width, y: factor * canvas.height))
                        }
                    }
                    .stroke(.white.opacity(0.65), lineWidth: 0.7)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: canvas.width, height: canvas.height)
            .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 1)
                .simultaneously(with: MagnificationGesture())
                .updating($motion) { value, state, _ in
                    state = Motion(translation: value.first?.translation ?? .zero,
                                   scale: value.second ?? 1, active: true)
                }
                .onEnded { value in
                    let final = placement(in: canvas,
                                          motion: Motion(translation: value.first?.translation ?? .zero,
                                                         scale: value.second ?? 1))
                    zoom = final.scale
                    panX = final.x
                    panY = final.y
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Widget crop")
            .accessibilityHint("Use actions to move the image.")
            .accessibilityAction(named: "Move left") { panX = max(-1, panX - 0.15) }
            .accessibilityAction(named: "Move right") { panX = min(1, panX + 0.15) }
            .accessibilityAction(named: "Move up") { panY = max(-1, panY - 0.15) }
            .accessibilityAction(named: "Move down") { panY = min(1, panY + 0.15) }
        }
    }

    private func placement(in canvas: CGSize, motion: Motion) -> (display: CGSize, offset: CGSize, scale: Double, x: Double, y: Double) {
        let scale = min(maxZoom, max(1, zoom * Double(motion.scale)))
        let display = CropLayout.dimensions(image: frame.size, canvas: canvas, zoom: scale)
        let halfWidth = max(0, (display.width - canvas.width) / 2)
        let halfHeight = max(0, (display.height - canvas.height) / 2)
        let x = halfWidth > 0 ? min(1, max(-1, panX + Double(motion.translation.width / halfWidth))) : 0
        let y = halfHeight > 0 ? min(1, max(-1, panY + Double(motion.translation.height / halfHeight))) : 0
        let offset = CropLayout.offset(display: display, canvas: canvas, panX: x, panY: y)
        return (display, offset, scale, x, y)
    }
}
