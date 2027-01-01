import Foundation
#if os(watchOS)
enum QRCodeImage {
    static func payloads(in data: Data) throws -> [String] {
        throw CocoaError(.featureUnsupported)
    }
}
#else
import ImageIO
#if targetEnvironment(simulator)
import CoreImage
#else
import Vision
#endif

/// Common image decoding only. Each caller decides which payloads are valid
/// and when ambiguity must be rejected. Never log a decoded string.
enum QRCodeImage {
    static func payloads(in data: Data) throws -> [String] {
        guard (1...20_000_000).contains(data.count),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...16_384).contains(width), (1...16_384).contains(height),
              width * height <= 64_000_000 else { throw CocoaError(.fileReadCorruptFile) }

        // The compressed byte count alone does not bound the pixel buffer.
        // Decode the actual image, never an unrelated embedded preview.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), 4_096)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        #if targetEnvironment(simulator)
        // Some Simulator runtimes cannot create a Vision inference context.
        let context = CIContext(options: [.useSoftwareRenderer: true])
        guard let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: context,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else {
            throw CocoaError(.featureUnsupported)
        }
        return detector.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #else
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.compactMap(\.payloadStringValue) ?? []
        #endif
    }
}
#endif
