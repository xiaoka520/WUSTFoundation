#if os(macOS) || os(iOS)
import Testing
@testable import WUSTFoundation

struct ZhihuishuAutomaticCaptchaTests {
    @MainActor @Test func cancelledAttemptDoesNotStartChallengeOrReturnValidation() async {
        let runner = ZhihuishuAutomaticCaptcha()
        let task = Task { try await runner.solve() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(runner.stage == .loading)
    }
}
#endif
