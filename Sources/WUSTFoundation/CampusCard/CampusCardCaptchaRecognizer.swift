import Foundation
#if os(watchOS)
import WUSTCardResources
#else
import WUSTCaptchaResources
#endif
import CoreML
import CoreGraphics
import ImageIO

/// 一卡通验证码图像或识别结果无法使用。
public enum CampusCardCaptchaRecognitionError: LocalizedError, Sendable, Equatable {
    /// 验证码图片无法读取。
    case invalidImage
    /// 验证码识别模型不可用。
    case modelUnavailable
    /// 验证码识别模型格式不兼容。
    case invalidModel
    /// 未能识别有效的验证码。
    case invalidOutput
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidImage: "验证码图片无法读取。"
        case .modelUnavailable: "验证码识别模型不可用。"
        case .invalidModel: "验证码识别模型格式不兼容。"
        case .invalidOutput: "未能识别有效的验证码。"
        }
    }
}

/// A CNN prediction, not confirmation that the server accepts this challenge.
public struct CampusCardCaptchaRecognition: Sendable {
    /// 识别出的验证码，仅供当前登录尝试使用。
    public let code: String
}

/// Predicts four characters from the original CampusCard RGB 120x40 image.
/// Uses unchanged RGB bytes in a planar Float32 input (0...255). Run off the main thread.
public struct CampusCardCaptchaRecognizer: Sendable {
    private static let store = CampusCardCaptchaModelStore()
    /// 创建处理一卡通登录验证码的本机识别器。
    public init() {}

    /// 在本机识别一卡通验证码图像。图像格式不符合要求时抛出错误。
    public func recognize(imageData: Data) throws -> CampusCardCaptchaRecognition {
        do { return try recognizeCore(imageData: imageData) }
        catch { throw WUSTOperation.cardLogin.outward(error) }
    }

    func recognizeCore(imageData: Data) throws -> CampusCardCaptchaRecognition {
        let tensor = try Self.makeInput(imageData: imageData)
        let provider = try MLDictionaryFeatureProvider(dictionary: ["rgb": MLFeatureValue(multiArray: tensor)])
        return CampusCardCaptchaRecognition(code: try Self.store.predict(provider))
    }

    /// Conservative image-only check for a substantial glyph stroke cut by any image edge.
    /// This cannot reconstruct or measure the invisible part of a character.
    public func hasSuspectedClipping(imageData: Data) throws -> Bool {
        do { return try hasSuspectedClippingCore(imageData: imageData) }
        catch { throw WUSTOperation.cardLogin.outward(error) }
    }

    func hasSuspectedClippingCore(imageData: Data) throws -> Bool {
        CampusCardCaptchaImageQuality.hasClippedStroke(try Self.rgba(imageData: imageData))
    }

    private static func rgba(imageData: Data) throws -> [UInt8] {
        try Task.checkCancellation()
        guard !imageData.isEmpty, imageData.count <= 1_000_000,
              let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == 120,
              properties[kCGImagePropertyPixelHeight] as? Int == 40,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CampusCardCaptchaRecognitionError.invalidImage
        }
        // Decode original RGB pixels without filtering, inversion, normalization, or resizing.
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
        return pixels
    }

    static func makeInput(imageData: Data) throws -> MLMultiArray {
        let pixels = try rgba(imageData: imageData)
        let tensor = try MLMultiArray(shape: [1, 3, 40, 120], dataType: .float32)
        let values = tensor.dataPointer.assumingMemoryBound(to: Float.self)
        for pixel in 0..<(120 * 40) {
            for channel in 0..<3 {
                values[channel * 120 * 40 + pixel] = Float(pixels[pixel * 4 + channel])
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
        else if let bundled = CaptchaResources.bundle.url(forResource: "CampusCardCaptcha", withExtension: "mlmodelc") {
            compiledURL = bundled
            url = bundled
        } else {
            #if os(watchOS)
            throw CampusCardCaptchaRecognitionError.modelUnavailable
            #else
            guard let package = CaptchaResources.bundle.url(forResource: "CampusCardCaptcha", withExtension: "mlpackage") else {
                throw CampusCardCaptchaRecognitionError.modelUnavailable
            }
            let compiled = try MLModel.compileModel(at: package)
            compiledURL = compiled
            url = compiled
            #endif
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = cpuOnly ? .cpuOnly : .all
        let model = try MLModel(contentsOf: url, configuration: configuration)
        let description = model.modelDescription
        guard let metadata = description.metadata[.creatorDefinedKey] as? [String: String],
              metadata["alphabet"] == expectedAlphabet,
              metadata["input"] == "RGB 120x40 NCHW float32 0..255 unchanged",
              let image = description.inputDescriptionsByName["rgb"], image.type == .multiArray,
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
