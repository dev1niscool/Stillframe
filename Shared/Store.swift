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
                if let existing, media == nil, existing.piece.frameIndex == piece.frameIndex,
                   rotation != nil,
                   fileManager.fileExists(atPath: blobURL(for: existing.poster, in: root).path) {
                    poster = existing.poster
                    savedPiece.isGIF = existing.piece.isGIF
                } else {
                    let bytes = try media ?? Data(contentsOf: blobURL(for: original, in: root), options: .mappedIfSafe)
                    let frames = try FrameSource(data: bytes)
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

                let record = Record(piece: savedPiece, original: original, poster: poster,
                                    rotation: rotation, created: existing?.created ?? Date())
                try JSONEncoder().encode(record).write(to: destination, options: .atomic)

                if let existing {
                    if original != existing.original { try? fileManager.removeItem(at: blobURL(for: existing.original, in: root)) }
                    if poster != existing.poster { try? fileManager.removeItem(at: blobURL(for: existing.poster, in: root)) }
                    for id in existing.rotation ?? [] where rotation?.contains(id) != true {
                        try? fileManager.removeItem(at: blobURL(for: id, in: root))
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
        guard let group = Bundle.main.object(forInfoDictionaryKey: "StillframeGroup") as? String,
              let container = manager.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw LibraryError.unavailableGroup
        }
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
