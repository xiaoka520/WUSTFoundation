import Foundation
import CoreGraphics
/// 生活设备登录验证码图片或识别结果无效。
public enum UtilityCaptchaRecognitionError: LocalizedError, Sendable {
    /// 无法读取图形验证码，请刷新重试。
    case invalidImage
    /// 未能自动识别图形验证码，请刷新或手动输入。
    case unreadable
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidImage: "无法读取图形验证码，请刷新重试。"
        case .unreadable: "未能自动识别图形验证码，请刷新或手动输入。"
        }
    }
}
#if !os(watchOS)
import CoreImage
import ImageIO
import Vision
/// 读取生活设备登录页中的图片验证码。
public struct UtilityCaptchaRecognizer: Sendable {
    /// 创建用于识别生活设备登录图片验证码的本机组件。
    public init() {}
    /// 从当前登录步骤取得的图片中识别验证码，结果仍需服务端确认。
    public func recognize(imageData: Data) async throws -> String {
        do { return try await recognizeCore(imageData: imageData) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }

    func recognizeCore(imageData: Data) async throws -> String {
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let image = try Self.preprocessedImage(imageData)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image).perform([request])
            try Task.checkCancellation()
            let text = (request.results ?? []).compactMap {
                $0.topCandidates(1).first?.string
            }.joined().filter { !$0.isWhitespace }
            guard text.utf8.count == 5, text.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw UtilityCaptchaRecognitionError.unreadable
            }
            return text
        }
        return try await withTaskCancellationHandler {
            let result = try await work.value
            try Task.checkCancellation()
            return result
        } onCancel: { work.cancel() }
    }
    static func preprocessedImage(_ data: Data) throws -> CGImage {
        guard !data.isEmpty, data.count <= 1_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == 120,
              properties[kCGImagePropertyPixelHeight] as? Int == 40,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw UtilityCaptchaRecognitionError.invalidImage
        }
        var rgba = [UInt8](repeating: 255, count: 120 * 40 * 4)
        let rendered = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 120, height: 40,
                bitsPerComponent: 8, bytesPerRow: 120 * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 40))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 120, height: 40))
            return true
        }
        guard rendered else { throw UtilityCaptchaRecognitionError.invalidImage }
        func color(_ pixel: Int) -> Int {
            let i = pixel * 4
            return Int(rgba[i]) << 16 | Int(rgba[i + 1]) << 8 | Int(rgba[i + 2])
        }
        var counts: [Int: Int] = [:]
        for pixel in 0..<4800 { counts[color(pixel), default: 0] += 1 }
        let background = counts.max { $0.value < $1.value }!.key
        var gray = [UInt8](repeating: 255, count: 4800)
        for y in 0..<40 {
            for x in 0..<120 {
                let rgb = color(y * 120 + x)
                let value: UInt8 = rgb != background && counts[rgb, default: 0] >= 100 ? 0 : 255
                gray[y * 120 + x] = value
            }
        }
        guard let provider = CGDataProvider(data: Data(gray) as CFData),
              let cleaned = CGImage(width: 120, height: 40, bitsPerComponent: 8, bitsPerPixel: 8,
                bytesPerRow: 120, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw UtilityCaptchaRecognitionError.invalidImage
        }
        let enlarged = CIImage(cgImage: cleaned).transformed(by: .init(scaleX: 4, y: 4))
        guard let output = CIContext().createCGImage(enlarged, from: enlarged.extent) else {
            throw UtilityCaptchaRecognitionError.invalidImage
        }
        return output
    }
}
#endif
