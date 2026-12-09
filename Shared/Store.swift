import Darwin
import Foundation
import SwiftUI
import UIKit

enum TileSize: String, Codable, CaseIterable {
    case small, medium, large, lockCircle, lockRectangle

    var title: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .lockCircle: return "Circle"
        case .lockRectangle: return "Rectangle"
        }
    }

    var isLockScreen: Bool { self == .lockCircle || self == .lockRectangle }

    /// Reference iPhone widget proportions. WidgetKit supplies the final dimensions.
    var ratio: CGFloat {
        switch self {
        case .small, .lockCircle: return 1
        case .medium: return 338 / 158.0
        case .large: return 338 / 354.0
        case .lockRectangle: return 160 / 72.0
        }
    }
}

enum FrameStyle: String, Codable, CaseIterable {
    case edge, disc, pill, strip, softSquare

    static let defaultStripHeight = 0.48
    static let stripHeightRange = 0.28...0.75

    var title: String {
        switch self {
        case .edge: return "Edge to edge"
        case .disc: return "Circle"
        case .pill: return "Pill"
        case .strip: return "Strip"
        case .softSquare: return "Soft square"
        }
    }

    static func options(for size: TileSize) -> [FrameStyle] {
        switch size {
        case .small, .large: return [.edge, .disc]
        case .medium, .lockRectangle: return [.edge, .pill, .strip]
        case .lockCircle: return [.edge, .softSquare]
        }
    }

    func resolved(for size: TileSize) -> FrameStyle {
        Self.options(for: size).contains(self) ? self : .edge
    }

    /// Returns the centered photo area inside the system-assigned widget slot.
    func aperture(in slot: CGSize, size: TileSize, stripHeight: Double) -> CGSize {
        guard slot.width.isFinite, slot.width > 0, slot.height.isFinite, slot.height > 0 else { return .zero }
        let side = min(slot.width, slot.height)
        switch resolved(for: size) {
        case .disc:
            return CGSize(width: side, height: side)
        case .softSquare:
            let inscribed = side / CGFloat(2).squareRoot()
            return CGSize(width: inscribed, height: inscribed)
        case .strip:
            let range = Self.stripHeightRange
            let height = stripHeight.isFinite ? min(range.upperBound, max(range.lowerBound, stripHeight)) : Self.defaultStripHeight
            return CGSize(width: slot.width, height: slot.height * CGFloat(height))
        case .edge where size == .lockCircle:
            return CGSize(width: side, height: side)
        case .edge, .pill:
            return slot
        }
    }

    func mask(size: TileSize, aperture: CGSize) -> AnyShape {
        let side = min(aperture.width, aperture.height)
        switch resolved(for: size) {
        case .disc:
            return AnyShape(Circle())
        case .pill:
            return AnyShape(Capsule())
        case .strip:
            return AnyShape(RoundedRectangle(cornerRadius: side * 0.10, style: .continuous))
        case .softSquare:
            return AnyShape(RoundedRectangle(cornerRadius: side * 0.18, style: .continuous))
        case .edge:
            switch size {
            case .lockCircle: return AnyShape(Circle())
            case .lockRectangle: return AnyShape(Rectangle())
            case .small, .medium, .large:
                let radius = side * (size == .large ? 0.065 : 0.14)
                return AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            }
        }
    }
}

struct Piece: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var size: TileSize
    var zoom: Double
    var panX: Double
    var panY: Double
    var frameIndex: Int
    var isGIF: Bool
    var frameStyle: FrameStyle? = nil
    var stripHeight: Double? = nil
}

struct MotionClip {
    let images: [UIImage]
    let starts: [Double]
    let duration: Double
}

private enum ClipKind: CaseIterable {
    case tap, loop

    var frameLimit: Int { self == .tap ? 8 : 16 }
    var durationLimit: Double { self == .tap ? 1.5 : 2 }
}

private struct EncodedClip: Codable {
    private typealias Frame = (index: Int, start: Double)

    let images: [Data]
    let starts: [Double]
    let duration: Double

    private static let maximumPixel = 320

    static func make(_ kind: ClipKind, from source: FrameSource, startingAt index: Int) throws -> EncodedClip? {
        guard source.isGIF, source.count > 1 else { return nil }
        let first = min(max(index, 0), source.count - 1)
        let limit = kind == .tap ? min(150, source.count) : min(1024, source.count)
        var frames: [Frame] = []
        var elapsed = 0.0
        for step in 0..<limit {
            if kind == .tap, elapsed >= kind.durationLimit - 0.000_001 { break }
            // For very long loops, measure representative holds from equally
            // spaced buckets across the entire GIF. Ordinary GIFs use exact delays.
            let span = kind == .tap ? limit : source.count
            let offset = boundary(step, count: span - 1, buckets: limit - 1)
            let next = step + 1 == limit ? span : boundary(step + 1, count: span - 1, buckets: limit - 1)
            let toEnd = source.count - first
            let frame = offset < toEnd ? first + offset : offset - toEnd
            frames.append((frame, elapsed))
            elapsed += source.duration(at: frame) * Double(next - offset)
            if kind == .tap { elapsed = min(kind.durationLimit, elapsed) }
        }
        guard frames.count > 1 else { return nil }
        if frames.count > kind.frameLimit {
            // Pick the frame visible at each sample time, retaining both ends.
            var sampled: [Frame] = []
            var cursor = 0
            for step in 0..<kind.frameLimit {
                let target = Double(step) * elapsed / Double(kind.frameLimit - 1)
                while cursor + 1 < frames.count, frames[cursor + 1].start <= target { cursor += 1 }
                if sampled.last?.index != frames[cursor].index { sampled.append(frames[cursor]) }
            }
            frames = sampled
        }
        let images = try frames.map { candidate -> Data in
            guard let png = source.image(at: candidate.index, maxPixel: maximumPixel)?.pngData() else {
                throw MediaError.unreadableFrame
            }
            return png
        }
        let starts = frames.map { kind == .loop ? ($0.start / elapsed) * kind.durationLimit : $0.start }
        return EncodedClip(images: images, starts: starts, duration: kind == .loop ? kind.durationLimit : elapsed)
    }

    private static func boundary(_ step: Int, count: Int, buckets: Int) -> Int {
        // Distribute the remainder without multiplying a large source count by step.
        step * (count / buckets) + (step * (count % buckets)) / buckets
    }

    func decode(_ kind: ClipKind) -> MotionClip? {
        guard (2...kind.frameLimit).contains(images.count),
              starts.count == images.count, starts.first == 0, duration.isFinite,
              duration > 0, duration <= kind.durationLimit,
              kind != .loop || duration == kind.durationLimit,
              starts.last.map({ $0 < duration }) == true,
              zip(starts, starts.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        let decoded = images.compactMap { (try? FrameSource(data: $0))?.image(at: 0, maxPixel: Self.maximumPixel) }
        guard decoded.count == images.count else { return nil }
        return MotionClip(images: decoded, starts: starts, duration: duration)
    }
}

private enum LibraryError: LocalizedError {
    case unavailableGroup
    case missingOriginal
    case encodePoster

    var errorDescription: String? {
        switch self {
        case .unavailableGroup:
            return "Shared storage is unavailable. Check that the app and widget are signed with the same App Group."
        case .missingOriginal:
            return "The original file is missing. Import the photo or GIF again."
        case .encodePoster:
            return "The widget image couldn’t be saved."
        }
    }
}

enum Vault {
    // Each record points to immutable versions of its original and selected frame.
    // Replacing the record atomically commits both files and the editor settings.
    private struct Record: Codable {
        var piece: Piece
        var original: UUID
        var poster: UUID
        var rotation: [UUID]?
        var created: Date
        var motion: MotionRecord?
        var motionGeneration: UInt64?
        var loop: MotionRecord?

        subscript(kind: ClipKind) -> MotionRecord? {
            get { kind == .tap ? motion : loop }
            set {
                if kind == .tap { motion = newValue } else { loop = newValue }
            }
        }
    }

    // Missing metadata identifies older saves; a prepared GIF with no short
    // sequence has metadata with a nil file and needs no future migration.
    private struct MotionRecord: Codable {
        let file: UUID?
    }

    static func list() throws -> [Piece] {
        try withLibrary(exclusive: false) { root in
            let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            let records = try entries.filter { $0.pathExtension == "json" }.map(readRecord(at:))
            return records.sorted {
                if $0.created == $1.created { return $0.piece.id.uuidString < $1.piece.id.uuidString }
                return $0.created > $1.created
            }.map(\.piece)
        }
    }

    static func save(_ piece: Piece, media: Data?) throws {
        try withLibrary(exclusive: true) { root in
            let fileManager = FileManager.default
            let destination = recordURL(for: piece.id, in: root)
            let existing = fileManager.fileExists(atPath: destination.path) ? try readRecord(at: destination) : nil
            let original = media == nil ? existing?.original : UUID()
            guard let original else { throw LibraryError.missingOriginal }
            var savedPiece = piece
            var newFiles: [URL] = []

            do {
                if let media {
                    let url = blobURL(for: original, in: root)
                    try media.write(to: url, options: .atomic)
                    newFiles.append(url)
                }

                let poster: UUID
                var rotation = media == nil ? existing?.rotation : nil
                var source: FrameSource?
                if let existing, media == nil, existing.piece.frameIndex == piece.frameIndex,
                   rotation != nil,
                   fileManager.fileExists(atPath: blobURL(for: existing.poster, in: root).path) {
                    poster = existing.poster
                    savedPiece.isGIF = existing.piece.isGIF
                } else {
                    let bytes = try media ?? Data(contentsOf: blobURL(for: original, in: root), options: .mappedIfSafe)
                    let frames = try FrameSource(data: bytes)
                    source = frames
                    let index = min(max(0, piece.frameIndex), frames.count - 1)
                    guard let frame = frames.image(at: index, maxPixel: 1792) else { throw MediaError.unreadableFrame }
                    guard let encoded = frame.pngData() else { throw LibraryError.encodePoster }
                    poster = UUID()
                    let url = blobURL(for: poster, in: root)
                    try encoded.write(to: url, options: .atomic)
                    newFiles.append(url)
                    savedPiece.frameIndex = index
                    savedPiece.isGIF = frames.isGIF
                    if rotation == nil {
                        rotation = try writeRotation(frames, in: root, newFiles: &newFiles)
                    }
                }

                let sameFrame = media == nil && existing?.piece.frameIndex == savedPiece.frameIndex
                var record = Record(piece: savedPiece, original: original, poster: poster,
                                    rotation: rotation, created: existing?.created ?? Date(),
                                    motion: sameFrame ? existing?.motion : nil,
                                    motionGeneration: existing?.motionGeneration,
                                    loop: sameFrame ? existing?.loop : nil)
                let missing = missingClips(record, in: root)
                if !missing.isEmpty {
                    if source == nil {
                        let bytes = try? Data(contentsOf: blobURL(for: original, in: root), options: .mappedIfSafe)
                        source = bytes.flatMap { try? FrameSource(data: $0) }
                    }
                    if let source {
                        for kind in missing {
                            // Each playback mode is optional; a cache failure
                            // must not discard the selected poster or other clips.
                            record[kind] = try? writeMotion(EncodedClip.make(kind, from: source, startingAt: savedPiece.frameIndex),
                                                            in: root, newFiles: &newFiles)
                        }
                    }
                }
                try JSONEncoder().encode(record).write(to: destination, options: .atomic)

                if let existing {
                    if original != existing.original { try? fileManager.removeItem(at: blobURL(for: existing.original, in: root)) }
                    if poster != existing.poster { try? fileManager.removeItem(at: blobURL(for: existing.poster, in: root)) }
                    for id in existing.rotation ?? [] where rotation?.contains(id) != true {
                        try? fileManager.removeItem(at: blobURL(for: id, in: root))
                    }
                    for kind in ClipKind.allCases {
                        if let old = existing[kind]?.file, old != record[kind]?.file {
                            try? fileManager.removeItem(at: blobURL(for: old, in: root))
                        }
                    }
                }
            } catch {
                for url in newFiles { try? fileManager.removeItem(at: url) }
                throw error
            }
        }
    }

    static func delete(_ id: UUID) throws {
        try withLibrary(exclusive: true) { root in
            let fileManager = FileManager.default
            let url = recordURL(for: id, in: root)
            guard fileManager.fileExists(atPath: url.path) else { return }
            let record = try readRecord(at: url)
            try fileManager.removeItem(at: url)
            try? fileManager.removeItem(at: blobURL(for: record.original, in: root))
            try? fileManager.removeItem(at: blobURL(for: record.poster, in: root))
            for id in record.rotation ?? [] { try? fileManager.removeItem(at: blobURL(for: id, in: root)) }
            for kind in ClipKind.allCases {
                if let id = record[kind]?.file { try? fileManager.removeItem(at: blobURL(for: id, in: root)) }
            }
        }
    }

    static func data(_ id: UUID) throws -> Data {
        try withLibrary(exclusive: false) { root in
            let record = try readRecord(at: recordURL(for: id, in: root))
            return try Data(contentsOf: blobURL(for: record.original, in: root), options: .mappedIfSafe)
        }
    }

    static func poster(_ id: UUID, maxPixel: Int) -> UIImage? {
        guard let bytes = try? withLibrary(exclusive: false, { root in
            let record = try readRecord(at: recordURL(for: id, in: root))
            return try Data(contentsOf: blobURL(for: record.poster, in: root), options: .mappedIfSafe)
        }) else { return nil }
        return (try? FrameSource(data: bytes))?.image(at: 0, maxPixel: maxPixel)
    }

    static func rotationFrames(_ id: UUID) -> [UIImage] {
        let frames: [Data]? = try? withLibrary(exclusive: false) { root in
            let record = try readRecord(at: recordURL(for: id, in: root))
            return (record.rotation ?? []).prefix(4).compactMap { id in
                try? Data(contentsOf: blobURL(for: id, in: root), options: .mappedIfSafe)
            }
        }
        return (frames ?? []).compactMap { (try? FrameSource(data: $0))?.image(at: 0, maxPixel: 720) }
    }

    static func motionClip(_ id: UUID) -> MotionClip? { cachedClip(.tap, id: id) }

    static func loopClip(_ id: UUID) -> MotionClip? { cachedClip(.loop, id: id) }

    private static func cachedClip(_ kind: ClipKind, id: UUID) -> MotionClip? {
        let bytes: Data? = try? withLibrary(exclusive: false) { root -> Data? in
            let record = try readRecord(at: recordURL(for: id, in: root))
            guard let file = record[kind]?.file else { return nil }
            return try Data(contentsOf: blobURL(for: file, in: root), options: .mappedIfSafe)
        }
        guard let bytes, let clip = try? PropertyListDecoder().decode(EncodedClip.self, from: bytes) else { return nil }
        return clip.decode(kind)
    }

    static func motionPhase(_ id: UUID) -> Bool {
        (try? withLibrary(exclusive: false) { root in
            let record = try readRecord(at: recordURL(for: id, in: root))
            return (record.motionGeneration ?? 0) % 2 == 1
        }) ?? false
    }

    static func toggleMotion(_ id: UUID) throws {
        try withLibrary(exclusive: true) { root in
            let url = recordURL(for: id, in: root)
            var record = try readRecord(at: url)
            guard record.piece.isGIF, record.motion?.file != nil else { return }
            record.motionGeneration = (record.motionGeneration ?? 0) &+ 1
            try JSONEncoder().encode(record).write(to: url, options: .atomic)
        }
    }

    /// Builds a cache for a legacy GIF. Importing and cropping can proceed
    /// during the decode; commit only if the original and frame still match.
    @discardableResult
    static func prepareMotion(_ id: UUID) throws -> Bool {
        let pending: (Record, Data, [ClipKind])? = try withLibrary(exclusive: false) { root in
            let url = recordURL(for: id, in: root)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let record = try readRecord(at: url)
            let missing = missingClips(record, in: root)
            guard !missing.isEmpty else { return nil }
            let bytes = try Data(contentsOf: blobURL(for: record.original, in: root), options: .mappedIfSafe)
            return (record, bytes, missing)
        }
        guard let (before, data, missing) = pending else { return false }
        let source = try FrameSource(data: data)
        var installed = false
        var failure: Error?
        for kind in missing {
            do {
                let clip = try EncodedClip.make(kind, from: source, startingAt: before.piece.frameIndex)
                let ready = try withLibrary(exclusive: true) { root in
                    let url = recordURL(for: id, in: root)
                    guard FileManager.default.fileExists(atPath: url.path) else { return false }
                    var record = try readRecord(at: url)
                    guard record.original == before.original, record.piece.frameIndex == before.piece.frameIndex,
                          missingClips(record, in: root).contains(kind) else { return false }
                    var staged: [URL] = []
                    record[kind] = try writeMotion(clip, in: root, newFiles: &staged)
                    do {
                        try JSONEncoder().encode(record).write(to: url, options: .atomic)
                    } catch {
                        for url in staged { try? FileManager.default.removeItem(at: url) }
                        throw error
                    }
                    return record[kind]?.file != nil
                }
                installed = installed || ready
            } catch {
                failure = error
            }
        }
        if !installed, let failure { throw failure }
        return installed
    }

    private static func missingClips(_ record: Record, in root: URL) -> [ClipKind] {
        guard record.piece.isGIF else { return [] }
        return ClipKind.allCases.filter { kind in
            guard let cache = record[kind] else { return true }
            guard let id = cache.file else { return false }
            return !FileManager.default.fileExists(atPath: blobURL(for: id, in: root).path)
        }
    }

    private static func writeMotion(_ clip: EncodedClip?, in root: URL, newFiles: inout [URL]) throws -> MotionRecord {
        guard let clip else { return MotionRecord(file: nil) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let id = UUID()
        let url = blobURL(for: id, in: root)
        try encoder.encode(clip).write(to: url, options: .atomic)
        newFiles.append(url)
        return MotionRecord(file: id)
    }

    private static func writeRotation(_ source: FrameSource, in root: URL, newFiles: inout [URL]) throws -> [UUID] {
        guard source.isGIF, source.count > 1 else { return [] }
        let samples = min(4, source.count)
        var ids: [UUID] = []
        for slot in 0..<samples {
            let index = Int((Double(slot) * Double(source.count - 1) / Double(samples - 1)).rounded())
            guard let bytes = source.image(at: index, maxPixel: 720)?.pngData() else { continue }
            let id = UUID()
            let url = blobURL(for: id, in: root)
            try bytes.write(to: url, options: .atomic)
            newFiles.append(url)
            ids.append(id)
        }
        return ids
    }

    private static func recordURL(for id: UUID, in root: URL) -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    private static func blobURL(for id: UUID, in root: URL) -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathExtension("media")
    }

    private static func readRecord(at url: URL) throws -> Record {
        try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
    }

    private static func withLibrary<T>(exclusive: Bool, _ body: (URL) throws -> T) throws -> T {
        let manager = FileManager.default
        #if STILLFRAME_SIMULATOR_CHECK
        let container = manager.temporaryDirectory.appendingPathComponent("Stillframe-SimulatorCheck-\(ProcessInfo.processInfo.processIdentifier)")
        #else
        guard let group = Bundle.main.object(forInfoDictionaryKey: "StillframeGroup") as? String,
              let container = manager.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw LibraryError.unavailableGroup
        }
        #endif
        let root = container.appendingPathComponent("Stillframe", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ])
        let descriptor = Darwin.open(root.appendingPathComponent(".library-lock").path, O_RDWR | O_CREAT, mode_t(0o600))
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(descriptor) }
        let operation = exclusive ? LOCK_EX : LOCK_SH
        while flock(descriptor, operation) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        // Closing the file descriptor also releases the process-shared advisory lock.
        return try body(root)
    }
}
