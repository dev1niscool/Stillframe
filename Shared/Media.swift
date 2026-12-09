import ImageIO
import UIKit
import UniformTypeIdentifiers

enum MediaError: LocalizedError {
    case unsupportedImage
    case unreadableFrame

    var errorDescription: String? {
        switch self {
        case .unsupportedImage: return "This file couldn’t be opened as a photo or GIF."
        case .unreadableFrame: return "This frame couldn’t be read. Try another frame or file."
        }
    }
}

/// Keeps the compressed source around and decodes individual frames on demand.
struct FrameSource {
    private let source: CGImageSource
    let count: Int
    let isGIF: Bool

    init(data: Data) throws {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetCount(source) > 0 else {
            throw MediaError.unsupportedImage
        }
        self.source = source
        self.isGIF = (CGImageSourceGetType(source) as String?) == UTType.gif.identifier
        self.count = isGIF ? CGImageSourceGetCount(source) : 1
    }

    func image(at index: Int, maxPixel: Int) -> UIImage? {
        guard (0..<count).contains(index), maxPixel > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: bitmap)
    }

    func duration(at index: Int) -> Double {
        guard isGIF, (0..<count).contains(index),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] else {
            return 0.1
        }
        let delay = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)
            ?? (gif[kCGImagePropertyGIFDelayTime] as? NSNumber)
        guard let seconds = delay?.doubleValue, seconds.isFinite, seconds >= 0.011 else { return 0.1 }
        return seconds
    }
}

/// The pan fractions express how far the image has moved toward either edge.
/// This preserves the composition across Home Screen and editor canvas sizes.
struct CropLayout {
    static func dimensions(image: CGSize, canvas: CGSize, zoom: Double) -> CGSize {
        guard image.width > 0, image.height > 0, canvas.width > 0, canvas.height > 0 else {
            return .zero
        }
        let fill = max(canvas.width / image.width, canvas.height / image.height)
        let scale = fill * CGFloat(zoom.isFinite ? max(zoom, 1) : 1)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    static func offset(display: CGSize, canvas: CGSize, panX: Double, panY: Double) -> CGSize {
        let x = CGFloat(panX.isFinite ? min(1, max(-1, panX)) : 0)
        let y = CGFloat(panY.isFinite ? min(1, max(-1, panY)) : 0)
        return CGSize(width: max(0, display.width - canvas.width) * x / 2,
                      height: max(0, display.height - canvas.height) * y / 2)
    }
}
