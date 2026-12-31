import Foundation
import Testing
@testable import WUSTFoundation
struct UtilityCaptchaTests {
    @Test func recognizesPreprocessedImagesAndRejectsInvalidInput() async throws {
        let recognizer = UtilityCaptchaRecognizer()
        for code in ["93518", "13372"] {
            let url = try #require(Bundle.module.url(forResource: code, withExtension: "png",
                                                    subdirectory: "UtilityCaptcha"))
            let data = try Data(contentsOf: url)
            let processed = try UtilityCaptchaRecognizer.preprocessedImage(data)
            #expect(processed.width == 480 && processed.height == 160)
            #expect(try await recognizer.recognize(imageData: data) == code)
        }
        await #expect {
            try await recognizer.recognize(imageData: Data())
        } throws: { ($0 as? WUSTFailure)?.code == .invalidImage }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await recognizer.recognize(imageData: Data())
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
