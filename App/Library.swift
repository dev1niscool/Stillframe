import SwiftUI
import PhotosUI
import CoreTransferable
import UniformTypeIdentifiers
import WidgetKit
import UIKit

@main
struct StillframeApp: App {
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .preferredColorScheme(.dark)
                .tint(LibraryInk.gold)
        }
    }
}

private enum LibraryInk {
    static let background = Color(red: 0.075, green: 0.079, blue: 0.075)
    static let panel = Color(red: 0.126, green: 0.134, blue: 0.122)
    static let ink = Color(red: 0.958, green: 0.943, blue: 0.902)
    static let muted = Color(red: 0.712, green: 0.715, blue: 0.665)
    static let gold = Color(red: 0.957, green: 0.730, blue: 0.341)
    static let line = Color.white.opacity(0.13)
}

private struct EditorRequest: Identifiable {
    let id = UUID()
    let piece: Piece
    let media: Data?
}

private enum ImportProblem: LocalizedError {
    case tooLarge, unavailable

    var errorDescription: String? {
        switch self {
        case .tooLarge: return "Choose a file that is 32 MiB or smaller."
        case .unavailable: return "Stillframe couldn’t read this image. Try importing the original from Files."
        }
    }
}

// Photos can vend a temporary file. Read it while the transfer's URL is valid.
private struct ImportedPhoto: Transferable, Sendable {
    static let byteLimit = 32 * 1_024 * 1_024
    let bytes: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { incoming in
            try ImportedPhoto(file: incoming.file)
        }
    }

    static func readDocument(at url: URL) throws -> ImportedPhoto {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var result: Result<ImportedPhoto, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &error) { file in
            result = Result { try ImportedPhoto(file: file) }
        }
        if let error { throw error }
        guard let result else { throw ImportProblem.unavailable }
        return try result.get()
    }

    init(file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size <= UInt64(Self.byteLimit) else { throw ImportProblem.tooLarge }
        try handle.seek(toOffset: 0)
        guard let bytes = try handle.read(upToCount: Self.byteLimit + 1), !bytes.isEmpty else {
            throw ImportProblem.unavailable
        }
        guard bytes.count <= Self.byteLimit else { throw ImportProblem.tooLarge }
        self.bytes = bytes
    }
}

@MainActor
private struct LibraryView: View {
    @State private var pieces: [Piece] = []
    @State private var revision = UUID()
    @State private var draft: EditorRequest?
    @State private var selection: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showHelp = false
    @State private var importing = false
    @State private var loading = true
    @State private var checkedMotion = Set<UUID>()
    @State private var pendingDelete: Piece?
    @State private var issue: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ZStack {
            LibraryInk.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    masthead
                    Rectangle().fill(LibraryInk.line).frame(height: 1)
                        .padding(.top, 14)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("Your frames")
                            .font(.system(.largeTitle, design: .serif, weight: .medium))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if !pieces.isEmpty {
                            Text("\(pieces.count.formatted())")
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(LibraryInk.muted)
                                .accessibilityLabel("\(pieces.count) saved frames")
                        }
                    }
                    .padding(.top, 30)
                    .padding(.bottom, 19)

                    if loading {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 70)
                    } else if pieces.isEmpty {
                        sampleCard
                        importMenu
                            .padding(.top, 22)
                        Text("Choose a photo or GIF from Photos or Files.")
                            .font(.footnote)
                            .foregroundStyle(LibraryInk.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 10)
                    } else {
                        importMenu
                        let columns = Array(repeating: GridItem(.flexible(), spacing: 14),
                                            count: typeSize.isAccessibilitySize ? 1 : 2)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                            ForEach(pieces) { piece in
                                frameCard(piece)
                            }
                        }
                        .padding(.top, 24)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .disabled(importing)
            if importing {
                Color.black.opacity(0.4).ignoresSafeArea()
                ProgressView("Opening media…")
                    .padding(22)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .foregroundStyle(LibraryInk.ink)
        .task {
            refresh()
            await prepareSavedGIFs()
        }
        .photosPicker(isPresented: $showPhotos, selection: $selection, matching: .images,
                      preferredItemEncoding: .current)
        .onChange(of: selection) { _, item in
            guard let item else { return }
            Task { await importPhoto(item) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                Task { await importFile(url) }
            case .failure(let error):
                report(error)
            }
        }
        .fullScreenCover(item: $draft) { request in
            Editor(piece: request.piece, media: request.media) {
                refresh()
                draft = nil
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showHelp) { WidgetGuide() }
        .confirmationDialog("Delete this frame?", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible, presenting: pendingDelete) { piece in
            Button("Delete frame", role: .destructive) { remove(piece) }
            Button("Cancel", role: .cancel) {}
        } message: { piece in
            Text("Widgets using “\(piece.name)” will need another frame.")
        }
        .alert("Stillframe", isPresented: Binding(
            get: { issue != nil },
            set: { if !$0 { issue = nil } }
        )) {
            Button("OK") { issue = nil }
        } message: {
            Text(issue ?? "")
        }
        .onOpenURL { url in
            guard url.scheme == "stillframe", url.host == "piece",
                  let id = UUID(uuidString: url.lastPathComponent) else { return }
            refresh()
            if let piece = pieces.first(where: { $0.id == id }) {
                showHelp = false
                draft = EditorRequest(piece: piece, media: nil)
            } else if issue == nil {
                issue = "This frame is no longer in your library. Open the widget’s settings to choose another frame."
            }
        }
    }

    private var masthead: some View {
        HStack(spacing: 10) {
            Image(systemName: "viewfinder")
                .font(.title3.weight(.semibold))
                .foregroundStyle(LibraryInk.gold)
                .accessibilityHidden(true)
            Text("STILLFRAME")
                .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                .tracking(2)
            Spacer()
            Button { showHelp = true } label: {
                Image(systemName: "questionmark.circle")
                    .font(.title3)
                    .foregroundStyle(LibraryInk.muted)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("How to add a widget")
        }
    }

    private var sampleCard: some View {
        Button(action: openSample) {
            VStack(alignment: .leading, spacing: 0) {
                Color.black
                    .aspectRatio(1.75, contentMode: .fit)
                    .overlay {
                        Image("Darkroom")
                            .resizable()
                            .scaledToFill()
                            .accessibilityHidden(true)
                    }
                    .clipped()
                    .overlay {
                        ViewfinderCorners().stroke(Color.white.opacity(0.72), lineWidth: 1)
                            .padding(14)
                    }
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Sample photograph")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(LibraryInk.gold)
                        Text("Try this frame")
                            .font(.system(.title2, design: .serif))
                            .foregroundStyle(LibraryInk.ink)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.title3)
                        .foregroundStyle(LibraryInk.gold)
                }
                .padding(18)
                .background(LibraryInk.panel)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(LibraryInk.line, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Try the sample photograph in the editor")
    }

    private var importMenu: some View {
        Menu {
            Button { showPhotos = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
            Button { showFiles = true } label: { Label("Files", systemImage: "folder") }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "plus")
                Text("Import photo or GIF")
            }
            .font(.headline)
            .foregroundStyle(LibraryInk.background)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(LibraryInk.gold, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .accessibilityHint("Choose Photos or Files")
    }

    private func frameCard(_ piece: Piece) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                draft = EditorRequest(piece: piece, media: nil)
            } label: {
                LibraryThumbnail(piece: piece, revision: revision)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit \(piece.name)")
            HStack(alignment: .center, spacing: 2) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(piece.name)
                        .font(.headline)
                        .lineLimit(2)
                    Text("\(piece.size.title) · \(piece.isGIF ? "GIF" : "Photo")")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(LibraryInk.muted)
                }
                Spacer(minLength: 0)
                Menu {
                    Button { draft = EditorRequest(piece: piece, media: nil) } label: {
                        Label("Edit frame", systemImage: "slider.horizontal.3")
                    }
                    Button(role: .destructive) { pendingDelete = piece } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 44, height: 44)
                        .foregroundStyle(LibraryInk.muted)
                }
                .accessibilityLabel("Options for \(piece.name)")
            }
        }
    }

    private func openSample() {
        guard let bytes = UIImage(named: "Darkroom")?.jpegData(compressionQuality: 0.9) else {
            issue = ImportProblem.unavailable.localizedDescription
            return
        }
        startDraft(bytes, name: "Darkroom")
    }

    private func importPhoto(_ item: PhotosPickerItem) async {
        importing = true
        defer { importing = false; selection = nil }
        do {
            guard let transfer = try await item.loadTransferable(type: ImportedPhoto.self) else {
                throw ImportProblem.unavailable
            }
            startDraft(transfer.bytes, name: nil)
        } catch { report(error) }
    }

    private func importFile(_ url: URL) async {
        importing = true
        defer { importing = false }
        do {
            let photo = try await Task.detached(priority: .userInitiated) {
                try ImportedPhoto.readDocument(at: url)
            }.value
            startDraft(photo.bytes, name: url.deletingPathExtension().lastPathComponent)
        } catch { report(error) }
    }

    private func startDraft(_ bytes: Data, name: String?) {
        do {
            let source = try FrameSource(data: bytes)
            let isGIF = source.isGIF
            let suggested = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = suggested.flatMap { $0.isEmpty ? nil : $0 } ?? (isGIF ? "My GIF" : "My photo")
            let piece = Piece(id: UUID(), name: title, size: .medium, zoom: 1, panX: 0,
                              panY: 0, frameIndex: 0, isGIF: isGIF)
            draft = EditorRequest(piece: piece, media: bytes)
        } catch { report(error) }
    }

    private func refresh() {
        defer { loading = false }
        do {
            pieces = try Vault.list()
            revision = UUID()
        } catch { report(error) }
    }

    private func prepareSavedGIFs() async {
        let pending = pieces.filter { $0.isGIF && !checkedMotion.contains($0.id) }
        guard !pending.isEmpty else { return }

        var needsReload = false
        var failedNames: [String] = []
        var checked = Set<UUID>()
        defer {
            checkedMotion.formUnion(checked)
            if needsReload { WidgetCenter.shared.reloadTimelines(ofKind: "StillframeWidget") }
        }

        for piece in pending {
            guard !Task.isCancelled else { return }
            do {
                if try await Self.prepareMotion(for: piece.id) { needsReload = true }
                checked.insert(piece.id)
            } catch is CancellationError {
                return
            } catch {
                failedNames.append(piece.name)
            }
        }
        guard !Task.isCancelled, !failedNames.isEmpty, issue == nil else { return }
        let names = failedNames.prefix(3).joined(separator: ", ")
        let remaining = failedNames.count > 3 ? " and \(failedNames.count - 3) more" : ""
        issue = "Widget playback couldn’t be prepared for \(names)\(remaining). Reopen Stillframe to retry."
    }

    // In this Swift 5 project a nonisolated async function runs on the generic executor.
    // Keep image decoding off the view's main actor and retain the parent task's cancellation.
    private nonisolated static func prepareMotion(for id: UUID) async throws -> Bool {
        try Task.checkCancellation()
        return try Vault.prepareMotion(id)
    }

    private func remove(_ piece: Piece) {
        do {
            try Vault.delete(piece.id)
            WidgetCenter.shared.reloadAllTimelines()
            refresh()
        } catch { report(error) }
    }

    private func report(_ error: Error) {
        let underlying = error as NSError
        if error is CancellationError ||
            (underlying.domain == NSCocoaErrorDomain && underlying.code == NSUserCancelledError) {
            return
        }
        issue = error.localizedDescription
    }
}

private struct ViewfinderCorners: Shape {
    func path(in rect: CGRect) -> Path {
        var marks = Path()
        let length = min(14, min(rect.width, rect.height) / 4)
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                let dx = x == rect.minX ? length : -length
                let dy = y == rect.minY ? length : -length
                marks.move(to: CGPoint(x: x + dx, y: y))
                marks.addLine(to: CGPoint(x: x, y: y))
                marks.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        return marks
    }
}

private struct LibraryThumbnail: View {
    let piece: Piece
    let revision: UUID
    @State private var poster: UIImage?

    var body: some View {
        LibraryInk.panel.aspectRatio(1, contentMode: .fit)
            .overlay {
                GeometryReader { bounds in
                    let inset: CGFloat = piece.size.isLockScreen ? 12 : 0
                    let available = bounds.frame(in: .local).insetBy(dx: inset, dy: inset).size
                    let width = min(available.width, available.height * piece.size.ratio)
                    let height = width / piece.size.ratio
                    let canvas = CGSize(width: width, height: height)
                    let style = (piece.frameStyle ?? .edge).resolved(for: piece.size)
                    let aperture = style.aperture(in: canvas, size: piece.size, stripHeight: piece.stripHeight ?? FrameStyle.defaultStripHeight)
                    Group {
                        if let poster {
                            let display = CropLayout.dimensions(image: poster.size, canvas: aperture, zoom: piece.zoom)
                            let offset = CropLayout.offset(display: display, canvas: aperture, panX: piece.panX, panY: piece.panY)
                            Image(uiImage: poster).resizable()
                                .frame(width: display.width, height: display.height)
                                .position(x: aperture.width / 2 + offset.width, y: aperture.height / 2 + offset.height)
                        } else {
                            Image(systemName: "photo").foregroundStyle(LibraryInk.muted)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(width: aperture.width, height: aperture.height)
                    .clipShape(style.mask(size: piece.size, aperture: aperture))
                    .saturation(piece.size.isLockScreen ? 0 : 1)
                    .frame(width: width, height: height)
                    .background {
                        if piece.size.isLockScreen { Color.clear }
                        else { style == .edge ? Color.black : Color(white: 0.12) }
                    }
                    .clipShape(FrameStyle.edge.mask(size: piece.size, aperture: canvas))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .task(id: revision) {
                let id = piece.id
                let result = await Task.detached(priority: .utility) {
                    Vault.poster(id, maxPixel: 600)
                }.value
                if !Task.isCancelled { poster = result }
            }
    }
}

private struct WidgetGuide: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Image(systemName: "square.grid.2x2")
                        .font(.title2)
                        .foregroundStyle(LibraryInk.gold)
                    Spacer()
                    Button("Done") { dismiss() }
                        .foregroundStyle(LibraryInk.gold)
                }
                Text("Add a widget")
                    .font(.system(.largeTitle, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                step("Save your frame", "Import a photo or GIF. Choose the widget size and image shape, then drag and pinch to compose it. For a strip, adjust its height before saving.")
                step("Home Screen", "Touch and hold the Home Screen. Tap + or Edit → Add Widget and search for Stillframe. Swipe to Small, Medium or Large, then tap Add Widget. Touch and hold the placed widget and choose Edit Widget to select your frame.")
                step("Lock Screen", "Touch and hold the unlocked Lock Screen, tap Customize, then Lock Screen. Tap the widget area below the clock, choose Stillframe and add the circle or rectangle. Close the gallery and tap the placed widget to select your frame. Tap Done to save. iOS adjusts the tint to your Lock Screen.")
                step("Match the shape to the slot", "On the Home Screen, use Small or Large for a circle and Medium for a pill or strip. On the Lock Screen, place a soft square in the circle slot and a pill or strip in the rectangle slot. Choose the same size you used in the editor.")
                Divider()
                step("Loop a GIF", "Loop GIF automatically is on by default. While the display is awake, the widget repeats up to 16 GIF frames in a two-second loop. Reduce Motion and the dimmed Always-On display show your selected still.")
                step("Change playback", "Turn off Loop GIF automatically in Edit Widget to play an excerpt by tapping. Or turn on Slow GIF slideshow to cycle through up to four stills as iOS refreshes the widget. Play the full GIF in the editor.")
                Text("After updating, open your library once to prepare saved GIFs for automatic loops.")
                    .font(.footnote)
                    .foregroundStyle(LibraryInk.muted)
            }
            .padding(26)
        }
        .frame(maxWidth: .infinity)
        .background(LibraryInk.background)
        .foregroundStyle(LibraryInk.ink)
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private func step(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            Text(detail).font(.body).foregroundStyle(LibraryInk.muted)
        }
        .accessibilityElement(children: .combine)
    }
}
