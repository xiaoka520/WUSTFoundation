import Foundation
import CoreML
import CoreGraphics
import ImageIO

public enum CampusCardCaptchaRecognitionError: Error, Sendable, Equatable {
    case invalidImage, modelUnavailable, invalidModel, invalidOutput
}

/// A CNN prediction, not confirmation that the server accepts this challenge.
public struct CampusCardCaptchaRecognition: Sendable {
    public let code: String
}

/// Predicts four characters from the original CampusCard RGB 120x40 image.
/// Uses per-image RGB-frequency contrast preprocessing and a planar Float32 input. Run off the main thread.
public struct CampusCardCaptchaRecognizer: Sendable {
    private static let store = CampusCardCaptchaModelStore()
    public init() {}

    public func recognize(imageData: Data) throws -> CampusCardCaptchaRecognition {
        let tensor = try Self.makeInput(imageData: imageData)
        let provider = try MLDictionaryFeatureProvider(dictionary: ["pixels": MLFeatureValue(multiArray: tensor)])
        return CampusCardCaptchaRecognition(code: try Self.store.predict(provider))
    }

    static func makeInput(imageData: Data) throws -> MLMultiArray {
        try Task.checkCancellation()
        guard !imageData.isEmpty, imageData.count <= 1_000_000,
              let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == 120,
              properties[kCGImagePropertyPixelHeight] as? Int == 40,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CampusCardCaptchaRecognitionError.invalidImage
        }
        // Decode original pixels before counting exact RGB frequencies.
        var pixels = [UInt8](repeating: 0, count: 120 * 40 * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 120, height: 40,
                bitsPerComponent: 8, bytesPerRow: 120 * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 40))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 120, height: 40))
            return true
        }
        guard rendered else { throw CampusCardCaptchaRecognitionError.invalidImage }
        let tensor = try MLMultiArray(shape: [1, 3, 40, 120], dataType: .float32)
        let values = tensor.dataPointer.assumingMemoryBound(to: Float.self)
        var frequencies: [Int: Int] = [:]
        for pixel in 0..<(120 * 40) {
            let i = pixel * 4
            let color = Int(pixels[i]) << 16 | Int(pixels[i + 1]) << 8 | Int(pixels[i + 2])
            frequencies[color, default: 0] += 1
        }
        for pixel in 0..<(120 * 40) {
            let i = pixel * 4
            let color = Int(pixels[i]) << 16 | Int(pixels[i + 1]) << 8 | Int(pixels[i + 2])
            let keep = color != 0xffffff && frequencies[color, default: 0] >= 26
            for channel in 0..<3 {
                let ink = (255 - Float(pixels[i + channel])) / 255
                values[channel * 120 * 40 + pixel] = keep ? 0.55 + 0.45 * ink : 0
            }
        }
        return tensor
    }

    static func decode(_ logits: MLMultiArray, alphabet: [Character]) throws -> String {
        guard alphabet.count == 33, logits.shape.map(\.intValue) == [1, 4, 33] else {
            throw CampusCardCaptchaRecognitionError.invalidOutput
        }
        var code = ""
        for position in 0..<4 {
            var best = 0
            var bestScore = -Double.infinity
            for character in alphabet.indices {
                // Indexed access respects MLMultiArray strides; do not assume a flat layout.
                let score = logits[[0, NSNumber(value: position), NSNumber(value: character)]].doubleValue
                guard score.isFinite else { throw CampusCardCaptchaRecognitionError.invalidOutput }
                if score > bestScore { best = character; bestScore = score }
            }
            code.append(alphabet[best])
        }
        return code
    }
}

/// The lock protects both lazy model loading and inference across concurrent callers.
private final class CampusCardCaptchaModelStore: @unchecked Sendable {
    private let lock = NSLock()
    private var compiledURL: URL?
    private var automatic: MLModel?
    private var cpu: MLModel?
    private let expectedAlphabet = "23456789abcdefghijklmnpqrstuvwxyz"

    func predict(_ input: MLFeatureProvider) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        try Task.checkCancellation()
        let model = try load(cpuOnly: false)
        let output: MLFeatureProvider
        do { output = try model.prediction(from: input) }
        catch {
            try Task.checkCancellation()
            // One CPU retry for a runtime execution failure; never fall back to unrelated OCR.
            output = try load(cpuOnly: true).prediction(from: input)
        }
        try Task.checkCancellation()
        guard let logits = output.featureValue(for: "logits")?.multiArrayValue,
              let metadata = model.modelDescription.metadata[.creatorDefinedKey] as? [String: String],
              let alphabet = metadata["alphabet"] else { throw CampusCardCaptchaRecognitionError.invalidOutput }
        return try CampusCardCaptchaRecognizer.decode(logits, alphabet: Array(alphabet))
    }

    private func load(cpuOnly: Bool) throws -> MLModel {
        if let cached = cpuOnly ? cpu : automatic { return cached }
        let url: URL
        if let compiledURL { url = compiledURL }
        else if let bundled = Bundle.module.url(forResource: "CampusCardCaptcha", withExtension: "mlmodelc") {
            compiledURL = bundled
            url = bundled
        } else if let package = Bundle.module.url(forResource: "CampusCardCaptcha", withExtension: "mlpackage") {
            let compiled = try MLModel.compileModel(at: package)
            compiledURL = compiled
            url = compiled
        } else { throw CampusCardCaptchaRecognitionError.modelUnavailable }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = cpuOnly ? .cpuOnly : .all
        let model = try MLModel(contentsOf: url, configuration: configuration)
        let description = model.modelDescription
        guard let metadata = description.metadata[.creatorDefinedKey] as? [String: String],
              metadata["alphabet"] == expectedAlphabet,
              metadata["checkpoint_sha256"] == "0aa4edaafbfafcb1e46bd3827f5b8fd1e38e5eff380e7c3d3a7046594e1d01ca",
              metadata["preprocessing"] == "RGB 120x40. Per-image RGB frequency >=26 and nonwhite: 0.55+0.45*(255-x)/255, otherwise 0. NCHW float32.",
              let image = description.inputDescriptionsByName["pixels"], image.type == .multiArray,
              image.multiArrayConstraint?.shape.map(\.intValue) == [1, 3, 40, 120],
              image.multiArrayConstraint?.dataType == .float32,
              let output = description.outputDescriptionsByName["logits"], output.type == .multiArray,
              output.multiArrayConstraint?.shape.map(\.intValue) == [1, 4, 33] else {
            throw CampusCardCaptchaRecognitionError.invalidModel
        }
        if cpuOnly { cpu = model } else { automatic = model }
        return model
    }
}
