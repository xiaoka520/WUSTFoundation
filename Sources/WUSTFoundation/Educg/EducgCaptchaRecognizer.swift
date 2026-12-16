import Foundation
import CoreML
import CoreGraphics
import CoreVideo
import ImageIO

public enum EducgCaptchaRecognitionError: Error, Sendable, Equatable {
    case invalidImage, modelUnavailable, invalidModel, invalidOutput
}

/// A CNN prediction, not confirmation that the server accepts this challenge.
public struct EducgCaptchaRecognition: Sendable {
    public let code: String
}

/// Predicts five characters from the original Educg RGB 130x48 image.
/// Model preprocessing is embedded. Run this synchronous API off the main thread.
public struct EducgCaptchaRecognizer: Sendable {
    private static let store = EducgCaptchaModelStore()
    public init() {}

    public func recognize(imageData: Data) throws -> EducgCaptchaRecognition {
        try Task.checkCancellation()
        guard !imageData.isEmpty, imageData.count <= 1_000_000,
              let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == 130,
              properties[kCGImagePropertyPixelHeight] as? Int == 48,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw EducgCaptchaRecognitionError.invalidImage
        }
        let value = try MLFeatureValue(cgImage: image, pixelsWide: 130, pixelsHigh: 48,
                                      pixelFormatType: kCVPixelFormatType_32BGRA, options: nil)
        let provider = try MLDictionaryFeatureProvider(dictionary: ["image": value])
        return EducgCaptchaRecognition(code: try Self.store.predict(provider))
    }

    static func decode(_ logits: MLMultiArray, alphabet: [Character]) throws -> String {
        guard alphabet.count == 31, logits.shape.map(\.intValue) == [1, 5, 31] else {
            throw EducgCaptchaRecognitionError.invalidOutput
        }
        var code = ""
        for position in 0..<5 {
            var best = 0
            var bestScore = -Double.infinity
            for character in alphabet.indices {
                // Indexed access respects MLMultiArray strides; do not assume a flat layout.
                let score = logits[[0, NSNumber(value: position), NSNumber(value: character)]].doubleValue
                guard score.isFinite else { throw EducgCaptchaRecognitionError.invalidOutput }
                if score > bestScore { best = character; bestScore = score }
            }
            code.append(alphabet[best])
        }
        return code
    }
}

/// The lock protects both lazy model loading and inference across concurrent callers.
private final class EducgCaptchaModelStore: @unchecked Sendable {
    private let lock = NSLock()
    private var compiledURL: URL?
    private var automatic: MLModel?
    private var cpu: MLModel?
    private let expectedAlphabet = "23456789abcdefghjkmnpqrstuvwxyz"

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
              let alphabet = metadata["alphabet"] else { throw EducgCaptchaRecognitionError.invalidOutput }
        return try EducgCaptchaRecognizer.decode(logits, alphabet: Array(alphabet))
    }

    private func load(cpuOnly: Bool) throws -> MLModel {
        if let cached = cpuOnly ? cpu : automatic { return cached }
        let url: URL
        if let compiledURL { url = compiledURL }
        else if let bundled = Bundle.module.url(forResource: "EducgCaptcha", withExtension: "mlmodelc") {
            compiledURL = bundled
            url = bundled
        } else if let package = Bundle.module.url(forResource: "EducgCaptcha", withExtension: "mlpackage") {
            let compiled = try MLModel.compileModel(at: package)
            compiledURL = compiled
            url = compiled
        } else { throw EducgCaptchaRecognitionError.modelUnavailable }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = cpuOnly ? .cpuOnly : .all
        let model = try MLModel(contentsOf: url, configuration: configuration)
        let description = model.modelDescription
        guard let metadata = description.metadata[.creatorDefinedKey] as? [String: String],
              metadata["alphabet"] == expectedAlphabet,
              let image = description.inputDescriptionsByName["image"], image.type == .image,
              image.imageConstraint?.pixelsWide == 130, image.imageConstraint?.pixelsHigh == 48,
              let output = description.outputDescriptionsByName["logits"], output.type == .multiArray,
              output.multiArrayConstraint?.shape.map(\.intValue) == [1, 5, 31] else {
            throw EducgCaptchaRecognitionError.invalidModel
        }
        if cpuOnly { cpu = model } else { automatic = model }
        return model
    }
}
