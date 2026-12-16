import Foundation
import CoreML
import CoreGraphics
import ImageIO
import Testing
@testable import WUSTFoundation

struct EducgCaptchaRecognizerTests {
    private let alphabet = Array("23456789abcdefghjkmnpqrstuvwxyz")

    @Test func bundledModelRecognizesOriginalReferenceWithoutDoubleNormalization() throws {
        let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "png", subdirectory: "EducgCaptcha"))
        let data = try Data(contentsOf: url)
        let result = try EducgCaptchaRecognizer().recognize(imageData: data)
        #expect(result.code == "hbnsy")
        // A second call exercises reuse of the packaged model rather than recompilation per image.
        #expect(try EducgCaptchaRecognizer().recognize(imageData: data).code == result.code)
    }

    @Test func concurrentCallersCanShareTheCachedModel() async throws {
        let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "png", subdirectory: "EducgCaptcha"))
        let bytes = try Data(contentsOf: url)
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<3 {
                group.addTask { try EducgCaptchaRecognizer().recognize(imageData: bytes).code }
            }
            for try await code in group { #expect(code == "hbnsy") }
        }
    }

    @Test func decoderUsesPositionAndAlphabetOrder() throws {
        let logits = try MLMultiArray(shape: [1, 5, 31], dataType: .float32)
        for i in 0..<logits.count { logits[i] = -5 }
        let expected = "2az9y"
        for (position, character) in expected.enumerated() {
            let index = try #require(alphabet.firstIndex(of: character))
            logits[[0, NSNumber(value: position), NSNumber(value: index)]] = 5
        }
        #expect(try EducgCaptchaRecognizer.decode(logits, alphabet: alphabet) == expected)
    }

    @Test func malformedAndNonfiniteOutputsAreRejected() throws {
        let invalid = try MLMultiArray(shape: [1, 31, 5], dataType: .float32)
        #expect(throws: EducgCaptchaRecognitionError.invalidOutput) {
            try EducgCaptchaRecognizer.decode(invalid, alphabet: alphabet)
        }
        let logits = try MLMultiArray(shape: [1, 5, 31], dataType: .float32)
        for i in 0..<logits.count { logits[i] = 0 }
        logits[17] = NSNumber(value: Double.nan)
        #expect(throws: EducgCaptchaRecognitionError.invalidOutput) {
            try EducgCaptchaRecognizer.decode(logits, alphabet: alphabet)
        }
    }

    @Test func rejectsInvalidAndWrongSizedImagesInsteadOfResizing() throws {
        #expect(throws: EducgCaptchaRecognitionError.invalidImage) {
            try EducgCaptchaRecognizer().recognize(imageData: Data("not an image".utf8))
        }
        let context = try #require(CGContext(data: nil, width: 260, height: 96, bitsPerComponent: 8,
            bytesPerRow: 260 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        #expect(throws: EducgCaptchaRecognitionError.invalidImage) {
            try EducgCaptchaRecognizer().recognize(imageData: data as Data)
        }
    }
}
