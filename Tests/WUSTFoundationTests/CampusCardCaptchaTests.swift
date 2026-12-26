import Foundation
import CoreML
import CoreGraphics
import ImageIO
import Testing
@testable import WUSTFoundation

struct CampusCardCaptchaTests {
    @Test func bundledModelRecognizesOriginalImageAndReusesCache() throws {
        let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "png", subdirectory: "CampusCardCaptcha"))
        let data = try Data(contentsOf: url)
        let recognizer = CampusCardCaptchaRecognizer()
        #expect(try recognizer.recognize(imageData: data).code == "wsrc")
        #expect(try recognizer.recognize(imageData: data).code == "wsrc")
    }

    @Test func exactColorCountsInclude26Exclude25AndWhite() throws {
        var rgba = [UInt8](repeating: 255, count: 120 * 40 * 4)
        // These colors share red/blue but differ in green: count the complete RGB tuple.
        for pixel in 0..<51 {
            rgba[pixel * 4] = 100
            rgba[pixel * 4 + 1] = pixel < 26 ? 40 : 41
            rgba[pixel * 4 + 2] = 80
        }
        let provider = try #require(CGDataProvider(data: Data(rgba) as CFData))
        let image = try #require(CGImage(width: 120, height: 40, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 480, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let input = try CampusCardCaptchaRecognizer.makeInput(imageData: bytes as Data)
        #expect(input.shape.map(\.intValue) == [1, 3, 40, 120])
        for channel in 0..<3 {
            let original = Float([100, 40, 80][channel])
            let expected: Float = 0.55 + 0.45 * (255 - original) / 255
            #expect(abs(input[channel * 4800].floatValue - expected) < 0.000001)
            #expect(input[channel * 4800 + 25].floatValue > 0)
            #expect(input[channel * 4800 + 26].floatValue == 0)
            #expect(input[channel * 4800 + 51].floatValue == 0)
        }
        #expect(throws: CampusCardCaptchaRecognitionError.invalidImage) {
            try CampusCardCaptchaRecognizer().recognize(imageData: Data("invalid".utf8))
        }
    }

    @Test func decoderUsesFourPositionsAndRejectsMalformedOutput() throws {
        let alphabet = Array("23456789abcdefghijklmnpqrstuvwxyz")
        let logits = try MLMultiArray(shape: [1, 4, 33], dataType: .float32)
        for i in 0..<logits.count { logits[i] = -5 }
        for (position, character) in "2ilq".enumerated() {
            logits[[0, NSNumber(value: position), NSNumber(value: try #require(alphabet.firstIndex(of: character)))]] = 5
        }
        #expect(try CampusCardCaptchaRecognizer.decode(logits, alphabet: alphabet) == "2ilq")
        logits[0] = NSNumber(value: Double.nan)
        #expect(throws: CampusCardCaptchaRecognitionError.invalidOutput) {
            try CampusCardCaptchaRecognizer.decode(logits, alphabet: alphabet)
        }
        let wrong = try MLMultiArray(shape: [1, 5, 33], dataType: .float32)
        #expect(throws: CampusCardCaptchaRecognitionError.invalidOutput) {
            try CampusCardCaptchaRecognizer.decode(wrong, alphabet: alphabet)
        }
    }
}
