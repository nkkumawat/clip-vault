import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

public enum ImageFormat: String, CaseIterable, Sendable {
    case png, jpeg

    public var utType: UTType { self == .png ? .png : .jpeg }
    public var fileExtension: String { self == .png ? "png" : "jpg" }
    public var pasteboardType: String { utType.identifier }
    public var displayName: String { self == .png ? "PNG" : "JPEG" }
}

/// Image inspection and conversion built on ImageIO. Nothing here touches AppKit,
/// so it is safe to call from background threads.
public enum ImageTools {
    public static func dimensions(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        // EXIF orientations 5–8 are rotated a quarter turn.
        if let orientation = props[kCGImagePropertyOrientation] as? Int, orientation >= 5 { return (height, width) }
        return (width, height)
    }

    /// The format of encoded image data, or `nil` if it is not PNG or JPEG.
    public static func format(of data: Data) -> ImageFormat? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String? else { return nil }
        if type == UTType.png.identifier { return .png }
        if type == UTType.jpeg.identifier { return .jpeg }
        return nil
    }

    public static func isImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private static func encode(_ image: CGImage, as format: ImageFormat, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, format.utType.identifier as CFString, 1, nil) else { return nil }
        let options: [CFString: Any] = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] : [:]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // Going through the thumbnail API applies EXIF orientation at full size.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 100_000,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Re-encodes an image. JPEG output drops transparency (composited on white by ImageIO).
    public static func convert(_ data: Data, to format: ImageFormat, quality: Double = 0.85) -> Data? {
        guard let image = decode(data) else { return nil }
        return encode(image, as: format, quality: quality)
    }

    /// Scales an image down so its longest side is at most `maxDimension` pixels.
    public static func resize(_ data: Data, maxDimension: Int, format: ImageFormat? = nil, quality: Double = 0.85) -> Data? {
        guard maxDimension > 0, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode(image, as: format ?? ImageTools.format(of: data) ?? .png, quality: quality)
    }

    /// A JPEG at the given quality (0…1): the usual way to shrink a screenshot.
    public static func compress(_ data: Data, quality: Double = 0.6) -> Data? {
        convert(data, to: .jpeg, quality: min(max(quality, 0.05), 1))
    }

    /// A small decoded image for lists. Decodes at reduced size, so memory stays low.
    public static func thumbnail(from data: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public static func base64(_ data: Data) -> String { data.base64EncodedString() }

    public static func dataURI(_ data: Data) -> String {
        let mime = format(of: data) == .jpeg ? "image/jpeg" : "image/png"
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    public static func pdfPageCount(_ data: Data) -> Int? {
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else { return nil }
        return doc.numberOfPages
    }
}
