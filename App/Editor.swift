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
    @State private var showFineAdjustment = false
    @State private var lastHomeSize = TileSize.small
    @State private var lastLockSize = TileSize.lockCircle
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
                    silhouetteControl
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
                let width = max(0, min(geometry.size.width - 28, (geometry.size.height - 28) * ratio))
                let height = width / ratio
                let slot = CGSize(width: width, height: height)
                let aperture = style.aperture(in: slot, size: piece.size, stripHeight: stripHeight)
                let slotShape = FrameStyle.edge.mask(size: piece.size, aperture: slot)
                ZStack {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(Color(white: 0.16))
                    if let frame {
                        ZStack {
                            if !piece.size.isLockScreen {
                                slotShape.fill(Color(white: 31.0 / 255.0))
                                    .accessibilityHidden(true)
                            }
                            CropCanvas(frame: frame, size: piece.size, style: style, zoom: $piece.zoom,
                                       panX: $piece.panX, panY: $piece.panY, maxZoom: maxZoom)
                                .frame(width: aperture.width, height: aperture.height)
                        }
                        .frame(width: width, height: height)
                        .clipShape(slotShape)
                    } else if previewFailed {
                        Label("Preview unavailable", systemImage: "photo")
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
            }
            .frame(height: previewHeight)
            Text(piece.size.isLockScreen ? "Drag or pinch to crop · Lock Screen tint varies" : "Drag to position · Pinch to zoom")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var previewHeight: CGFloat {
        switch piece.size {
        case .small: return 200
        case .medium: return 208
        case .large: return 320
        case .lockCircle: return 160
        case .lockRectangle: return 166
        }
    }

    private var sizeControl: some View {
        VStack(alignment: .leading, spacing: 9) {
            caption("Placement")
            Picker("Placement", selection: Binding(get: { piece.size.isLockScreen }, set: { lockScreen in
                if piece.size.isLockScreen { lastLockSize = piece.size } else { lastHomeSize = piece.size }
                selectSize(lockScreen ? lastLockSize : lastHomeSize)
            })) {
                Text("Home Screen").tag(false)
                Text("Lock Screen").tag(true)
            }
            .pickerStyle(.segmented)

            HStack(spacing: 6) {
                ForEach(TileSize.allCases.filter { $0.isLockScreen == piece.size.isLockScreen }, id: \.self) { size in
                    let selected = size == piece.size
                    Button {
                        selectSize(size)
                    } label: {
                        VStack(spacing: 7) {
                            widgetGlyph(size)
                            Text(size.title).font(.subheadline.weight(.medium))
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

    private func widgetGlyph(_ size: TileSize) -> some View {
        ZStack {
            if size == .lockCircle {
                Circle().stroke(lineWidth: 1.5).frame(width: 16, height: 16)
            } else {
                RoundedRectangle(cornerRadius: size.isLockScreen ? 1 : 2)
                    .stroke(lineWidth: 1.5)
                    .frame(width: size == .small ? 13 : 23, height: size == .large ? 21 : 12)
            }
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }

    private var style: FrameStyle { (piece.frameStyle ?? .edge).resolved(for: piece.size) }

    private var stripHeight: Double {
        let value = piece.stripHeight ?? FrameStyle.defaultStripHeight
        let range = FrameStyle.stripHeightRange
        return value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : FrameStyle.defaultStripHeight
    }

    private func selectSize(_ size: TileSize) {
        let newStyle = style.resolved(for: size)
        piece.size = size
        piece.frameStyle = newStyle
    }

    private var silhouetteControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            caption("Silhouette")
            HStack(spacing: 6) {
                ForEach(FrameStyle.options(for: piece.size), id: \.self) { choice in
                    let selected = choice == style
                    Button {
                        piece.frameStyle = choice
                    } label: {
                        VStack(spacing: 5) {
                            silhouetteGlyph(choice)
                            Text(choice.title).font(.footnote.weight(.medium))
                        }
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? marigold : paper)
                        .background(selected ? marigold.opacity(0.09) : .white.opacity(0.045),
                                    in: RoundedRectangle(cornerRadius: 9))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(selected ? marigold.opacity(0.8) : .white.opacity(0.10))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.title + " silhouette")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if style == .strip {
                HStack {
                    Text("Strip height").font(.footnote)
                    Slider(value: Binding(get: { stripHeight }, set: { piece.stripHeight = $0 }),
                           in: FrameStyle.stripHeightRange, step: 0.01)
                        .accessibilityLabel("Strip height")
                        .accessibilityValue(stripHeight.formatted(.percent))
                    Text(stripHeight.formatted(.percent))
                        .font(.system(.caption, design: .monospaced))
                        .frame(minWidth: 36, alignment: .trailing)
                }
            }
        }
    }

    private func silhouetteGlyph(_ choice: FrameStyle) -> some View {
        let slot = CGSize(width: 16 * piece.size.ratio, height: 16)
        let aperture = choice.aperture(in: slot, size: piece.size, stripHeight: stripHeight)
        return choice.mask(size: piece.size, aperture: aperture)
            .fill()
            .frame(width: aperture.width, height: aperture.height)
            .frame(width: slot.width, height: slot.height)
            .accessibilityHidden(true)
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
            if let frame {
                DisclosureGroup("Fine adjustment", isExpanded: $showFineAdjustment) {
                    let slot = CGSize(width: piece.size.ratio * 100, height: 100)
                    let reference = style.aperture(in: slot, size: piece.size, stripHeight: stripHeight)
                    let display = CropLayout.dimensions(image: frame.size, canvas: reference, zoom: piece.zoom)
                    adjustment("Horizontal", value: $piece.panX, available: display.width > reference.width + 0.01)
                    adjustment("Vertical", value: $piece.panY, available: display.height > reference.height + 0.01)
                }
                .font(.subheadline)
                .padding(.top, 10)
            }
        }
    }

    private func adjustment(_ axis: String, value: Binding<Double>, available: Bool) -> some View {
        HStack {
            Text(axis)
                .font(.footnote)
                .frame(width: 76, alignment: .leading)
            Slider(value: value, in: -1...1, step: 0.01)
                .disabled(!available)
                .accessibilityLabel(axis + " position")
            Text((available ? value.wrappedValue : 0).formatted(.percent.precision(.fractionLength(0))))
                .font(.system(.caption, design: .monospaced))
                .frame(width: 44, alignment: .trailing)
        }
    }

    private func playbackControl(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                caption("Widget frame")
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
                .accessibilityLabel(playing ? "Pause and select this frame" : "Play full GIF")
                Slider(value: Binding(get: { Double(playing ? playhead : piece.frameIndex) },
                                      set: { value in
                                          playing = false
                                          piece.frameIndex = Int(value.rounded())
                                      }), in: 0...Double(count - 1), step: 1)
                    .accessibilityLabel("Widget frame")
                    .accessibilityValue("\((playing ? playhead : piece.frameIndex) + 1) of \(count)")
            }
            Text("Tap Play here to watch the full GIF. Pause or drag the slider to choose your widget’s still frame. When you tap to animate the widget, playback starts at that frame and runs for up to 1.5 seconds when iOS allows.")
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
        result.frameStyle = style
        result.stripHeight = stripHeight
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
    let size: TileSize
    let style: FrameStyle
    @Binding var zoom: Double
    @Binding var panX: Double
    @Binding var panY: Double
    let maxZoom: Double
    @State private var interacting = false

    var body: some View {
        GeometryReader { proxy in
            let canvas = proxy.size
            let maskShape = style.mask(size: size, aperture: canvas)
            let display = CropLayout.dimensions(image: frame.size, canvas: canvas, zoom: zoom)
            let offset = CropLayout.offset(display: display, canvas: canvas, panX: panX, panY: panY)
            ZStack {
                Color.black
                Image(uiImage: frame)
                    .resizable()
                    .saturation(size.isLockScreen ? 0 : 1)
                    .frame(width: display.width, height: display.height)
                    .position(x: canvas.width / 2 + offset.width, y: canvas.height / 2 + offset.height)
                if interacting {
                    Path { path in
                        for factor: CGFloat in [1.0 / 3.0, 2.0 / 3.0] {
                            path.move(to: CGPoint(x: factor * canvas.width, y: 0))
                            path.addLine(to: CGPoint(x: factor * canvas.width, y: canvas.height))
                            path.move(to: CGPoint(x: 0, y: factor * canvas.height))
                            path.addLine(to: CGPoint(x: canvas.width, y: factor * canvas.height))
                        }
                    }
                    .stroke(.white.opacity(0.65), lineWidth: 0.7)
                }
                CropGestureSurface { from, to, magnification in
                    adjust(from: from, to: to, magnification: magnification, canvas: canvas)
                } onActivity: { active in
                    interacting = active
                }
            }
            .frame(width: canvas.width, height: canvas.height)
            .clipShape(maskShape)
            .contentShape(maskShape)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Widget crop")
            .accessibilityHint("Use actions to move the image.")
            .accessibilityAction(named: "Move left") { panX = max(-1, panX - 0.05) }
            .accessibilityAction(named: "Move right") { panX = min(1, panX + 0.05) }
            .accessibilityAction(named: "Move up") { panY = max(-1, panY - 0.05) }
            .accessibilityAction(named: "Move down") { panY = min(1, panY + 0.05) }
        }
    }

    private func adjust(from: CGPoint, to: CGPoint, magnification: CGFloat, canvas: CGSize) {
        let display = CropLayout.dimensions(image: frame.size, canvas: canvas, zoom: zoom)
        let offset = CropLayout.offset(display: display, canvas: canvas, panX: panX, panY: panY)
        let newZoom = min(maxZoom, max(1, zoom * Double(magnification)))
        let factor = CGFloat(newZoom / zoom)
        let scaled = CropLayout.dimensions(image: frame.size, canvas: canvas, zoom: newZoom)

        // Keep the source pixel under the initial touch beneath the moving touch.
        func position(_ start: CGFloat, _ end: CGFloat, _ center: CGFloat,
                      _ oldOffset: CGFloat, _ newDimension: CGFloat) -> Double {
            let limit = max(0, newDimension / 2 - center)
            guard limit > 0.0001 else { return 0 }
            let target = end - center - (start - center - oldOffset) * factor
            return Double(min(1, max(-1, target / limit)))
        }
        let newX = position(from.x, to.x, canvas.width / 2, offset.width, scaled.width)
        let newY = position(from.y, to.y, canvas.height / 2, offset.height, scaled.height)
        zoom = newZoom
        panX = newX
        panY = newY
    }
}

/// UIKit supplies the moving pinch centroid as well as incremental scale.
private struct CropGestureSurface: UIViewRepresentable {
    var onChange: (CGPoint, CGPoint, CGFloat) -> Void
    var onActivity: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isMultipleTouchEnabled = true
        let coordinator = context.coordinator
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.drag(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch(_:)))
        for gesture in [pan as UIGestureRecognizer, pinch] {
            gesture.delegate = coordinator
            view.addGestureRecognizer(gesture)
        }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.surface = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var surface: CropGestureSurface
        private var lastPinchPoint: CGPoint?
        private var dragging = false

        init(_ surface: CropGestureSurface) { self.surface = surface }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            gestureRecognizer.view === other.view
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView, let view = gestureRecognizer.view else { return false }
            return other === scroll.panGestureRecognizer && view.isDescendant(of: scroll)
        }

        @objc func drag(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                dragging = true
                if lastPinchPoint == nil {
                    let distance = gesture.translation(in: gesture.view)
                    surface.onChange(.zero, distance, 1)
                }
                gesture.setTranslation(.zero, in: gesture.view)
            default:
                dragging = false
            }
            surface.onActivity(dragging || lastPinchPoint != nil)
        }

        @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                guard gesture.numberOfTouches >= 2 else { return }
                let point = gesture.location(in: gesture.view)
                surface.onChange(lastPinchPoint ?? point, point, gesture.scale)
                lastPinchPoint = point
                gesture.scale = 1
            default:
                lastPinchPoint = nil
            }
            surface.onActivity(dragging || lastPinchPoint != nil)
        }
    }
}
