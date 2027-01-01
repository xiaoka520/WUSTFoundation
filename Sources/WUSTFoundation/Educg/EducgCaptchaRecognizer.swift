import Foundation
import CoreML
import CoreGraphics
import ImageIO
/// 希冀登录验证码的图片或识别结果异常。
public enum EducgCaptchaRecognitionError: LocalizedError, Sendable, Equatable {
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
#if !os(watchOS)
import WUSTCaptchaResources
/// 希冀验证码识别结果，仍需服务端核验。
public struct EducgCaptchaRecognition: Sendable {
    /// 识别出的验证码，仅供当前登录尝试使用。
    public let code: String
}
/// 在本机读取希冀验证码图片。
public struct EducgCaptchaRecognizer: Sendable {
    private static let store = EducgCaptchaModelStore()
    /// 创建面向希冀登录页面的本机图像识别器。
    public init() {}
    /// 从当前登录步骤取得的图片中识别验证码，结果仍需服务端确认。
    public func recognize(imageData: Data) throws -> EducgCaptchaRecognition {
        do { return try recognizeCore(imageData: imageData) }
        catch { throw WUSTOperation.educgLogin.outward(error) }
    }

    func recognizeCore(imageData: Data) throws -> EducgCaptchaRecognition {
        try Task.checkCancellation()
        guard !imageData.isEmpty, imageData.count <= 1_000_000,
              let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == 130,
              properties[kCGImagePropertyPixelHeight] as? Int == 48,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw EducgCaptchaRecognitionError.invalidImage
        }
        var pixels = [UInt8](repeating: 0, count: 130 * 48 * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 130, height: 48,
                bitsPerComponent: 8, bytesPerRow: 130 * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 130, height: 48))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 130, height: 48))
            return true
        }
        guard rendered else { throw EducgCaptchaRecognitionError.invalidImage }
        let tensor = try MLMultiArray(shape: [1, 3, 48, 130], dataType: .float32)
        let values = tensor.dataPointer.assumingMemoryBound(to: Float.self)
        for channel in 0..<3 {
            for pixel in 0..<(130 * 48) {
                values[channel * 130 * 48 + pixel] = (255 - Float(pixels[pixel * 4 + channel])) / 255
            }
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(multiArray: tensor)])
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
                let score = logits[[0, NSNumber(value: position), NSNumber(value: character)]].doubleValue
                guard score.isFinite else { throw EducgCaptchaRecognitionError.invalidOutput }
                if score > bestScore { best = character; bestScore = score }
            }
            code.append(alphabet[best])
        }
        return code
    }
}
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
        else if let bundled = CaptchaResources.bundle.url(forResource: "EducgCaptcha", withExtension: "mlmodelc") {
            compiledURL = bundled
            url = bundled
        } else if let package = CaptchaResources.bundle.url(forResource: "EducgCaptcha", withExtension: "mlpackage") {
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
              let image = description.inputDescriptionsByName["image"], image.type == .multiArray,
              image.multiArrayConstraint?.shape.map(\.intValue) == [1, 3, 48, 130],
              image.multiArrayConstraint?.dataType == .float32,
              let output = description.outputDescriptionsByName["logits"], output.type == .multiArray,
              output.multiArrayConstraint?.shape.map(\.intValue) == [1, 5, 31] else {
            throw EducgCaptchaRecognitionError.invalidModel
        }
        if cpuOnly { cpu = model } else { automatic = model }
        return model
    }
}
#endif
