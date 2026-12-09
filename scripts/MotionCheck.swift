// Run on the iOS Simulator with scripts/check-motion.sh.
import AppIntents
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import WidgetKit

private struct Failure: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

private func require(_ condition: Bool, _ reason: String) throws {
    if !condition { throw Failure(reason) }
}

// Eleven distinct, solid-color frames with unequal delays. Each source frame is
// larger than the motion cache's pixel bound, and the whole GIF exceeds 1.5s.
private func fixture() throws -> Data {
    let bytes = NSMutableData()
    guard let writer = CGImageDestinationCreateWithData(bytes as CFMutableData, UTType.gif.identifier as CFString, 11, nil),
          let surface = CGContext(data: nil, width: 480, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw Failure("Could not create the GIF fixture")
    }
    for index in 0..<11 {
        surface.setFillColor(red: CGFloat((index * 73) % 255) / 255,
                             green: CGFloat((index * 139) % 255) / 255,
                             blue: CGFloat((index * 41) % 255) / 255, alpha: 1)
        surface.fill(CGRect(x: 0, y: 0, width: 480, height: 240))
        guard let image = surface.makeImage() else { throw Failure("Missing generated frame") }
        let delay = Double(12 + 4 * (index % 4)) / 100
        let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
        CGImageDestinationAddImage(writer, image, properties as CFDictionary)
    }
    try require(CGImageDestinationFinalize(writer), "Could not encode GIF")
    return bytes as Data
}

private func rgb(_ image: UIImage?) throws -> Int {
    guard let cg = image?.cgImage else { throw Failure("Missing bitmap") }
    var pixel = [UInt8](repeating: 0, count: 4)
    try pixel.withUnsafeMutableBytes { bytes in
        guard let surface = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                      bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure("Could not sample a frame")
        }
        surface.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return Int(pixel[0]) << 16 | Int(pixel[1]) << 8 | Int(pixel[2])
}

private func sameColor(_ lhs: Int, _ rhs: Int) -> Bool {
    // A PNG color-space round trip can shift a component by a rounding unit.
    [0, 8, 16].allSatisfy { shift in
        abs(((lhs >> shift) & 255) - ((rhs >> shift) & 255)) <= 3
    }
}

@main
private enum MotionCheck {
    @MainActor
    static func main() async {
        do {
            try await check()
            print("Passed simulator GIF timing, distinct pixels, cache bounds, intent and timeline checks.")
        } catch {
            FileHandle.standardError.write(Data("Motion check failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    @MainActor
    private static func check() async throws {
        let data = try fixture()
        let source = try FrameSource(data: data)
        try require(source.count == 11 && source.isGIF, "Fixture did not decode as 11 frames")
        let colors = try (0..<source.count).map { try rgb(source.image(at: $0, maxPixel: 320)) }
        try require(Set(colors).count == source.count, "Fixture contains repeated colors")

        let piece = Piece(id: UUID(), name: "Motion check", size: .medium, zoom: 1, panX: 0,
                          panY: 0, frameIndex: 2, isGIF: true)
        try Vault.save(piece, media: data)
        defer { try? Vault.delete(piece.id) }
        guard let clip = Vault.motionClip(piece.id) else { throw Failure("Missing motion cache") }
        try require((2...8).contains(clip.images.count) && clip.starts.count == clip.images.count,
                    "Wrong cache frame count")
        try require(clip.starts.first == 0 && abs(clip.duration - 1.5) < 0.0001,
                    "Wrong motion interval")
        try require(zip(clip.starts, clip.starts.dropFirst()).allSatisfy { $0 < $1 },
                    "Frame times must increase")
        let sampledColors = try clip.images.map { try rgb($0) }
        try require(Set(sampledColors).count == sampledColors.count, "Motion cache repeats a frame")
        try require(sameColor(sampledColors[0], colors[piece.frameIndex]), "Clip starts on the wrong poster")
        for (image, start) in zip(clip.images, clip.starts) {
            try require(max(image.size.width, image.size.height) <= 320 && start < clip.duration,
                        "Motion frame exceeds its pixel or time limit")
            var index = piece.frameIndex
            var boundary = source.duration(at: index)
            while start + 0.00001 >= boundary {
                index = (index + 1) % source.count
                boundary += source.duration(at: index)
            }
            try require(sameColor(try rgb(image), colors[index]), "Wrong source frame at \(start)s")
        }

        var configuration = ChooseFrameIntent()
        configuration.frame = SavedFrame(piece)
        let provider = FrameProvider()
        func entries() -> [FrameEntry] { provider.timeline(for: configuration, family: .systemMedium).entries }
        try require(configuration.automaticLoop, "New GIF widgets should loop without a tap")
        let automaticEntries = entries()
        guard automaticEntries.count == 1, let loop = automaticEntries[0].loop else {
            throw Failure("Expected a complete loop in one widget entry")
        }
        try require(loop.images.count == source.count && loop.starts.count == source.count,
                    "The 11-frame GIF lost frames during conversion")
        try require(loop.duration == 2 && loop.starts.first == 0, "Unexpected loop duration")
        let total = (0..<source.count).reduce(0.0) { $0 + source.duration(at: $1) }
        var elapsed = 0.0
        for (slot, image) in loop.images.enumerated() {
            let index = (piece.frameIndex + slot) % source.count
            try require(sameColor(try rgb(image), colors[index]), "Loop frame order changed")
            try require(abs(loop.starts[slot] - 2 * elapsed / total) < 0.0001, "Unequal GIF frame timing lost")
            elapsed += source.duration(at: index)
        }

        configuration.automaticLoop = false
        try require(configuration.tapForMotion, "New GIF widgets should enable tap for motion")
        guard let ready = entries().first else { throw Failure("Missing widget timeline") }
        try require(ready.motion?.images.count == clip.images.count && !ready.phase, "Missing initial motion entry")
        try require(sameColor(try rgb(ready.image), colors[piece.frameIndex]), "Wrong widget poster")
        for expectedPhase in [true, false] {
            _ = try await PlayFrameMotionIntent(id: piece.id).perform()
            try require(Vault.motionPhase(piece.id) == expectedPhase && entries().first?.phase == expectedPhase,
                        "Replay did not update the stored and published phase")
        }
        configuration.slideshow = true
        let slideshow = entries()
        try require(slideshow.count > 1 && slideshow.allSatisfy { $0.motion != nil },
                    "GIF motion and slideshow should work together")

        configuration.tapForMotion = false
        try require(entries().allSatisfy { $0.motion == nil }, "Motion stayed loaded after opting out")

        var still = piece
        still.id = UUID()
        still.isGIF = false
        still.frameIndex = 0
        guard let png = clip.images.first?.pngData() else { throw Failure("Missing still fixture") }
        try Vault.save(still, media: png)
        defer { try? Vault.delete(still.id) }
        configuration.frame = SavedFrame(still)
        configuration.tapForMotion = true
        configuration.automaticLoop = true
        let stillEntries = entries()
        try require(stillEntries.count == 1 && stillEntries[0].loop == nil && stillEntries[0].motion == nil && stillEntries[0].image != nil,
                    "A photograph should publish one static entry")
    }
}
