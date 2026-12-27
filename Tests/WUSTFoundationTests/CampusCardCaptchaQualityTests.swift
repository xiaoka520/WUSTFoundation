import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import WUSTFoundation

@Suite(.serialized)
struct CampusCardCaptchaQualityTests {
    private static func png(_ rectangles: [(Int, Int, Int, Int)]) throws -> Data {
        var bytes = [UInt8](repeating: 255, count: 120 * 40 * 4)
        for (x, y, w, h) in rectangles {
            for row in y..<(y + h) {
                for column in x..<(x + w) {
                    let index = (row * 120 + column) * 4
                    bytes[index] = 40; bytes[index + 1] = 80; bytes[index + 2] = 130
                }
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(width: 120, height: 40, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 480, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test func catchesAnyImageEdgeWithoutRejectingNoiseOrASinglePixelTip() throws {
        let recognizer = CampusCardCaptchaRecognizer()
        let clipped = try #require(Bundle.module.url(forResource: "clipped", withExtension: "png", subdirectory: "CampusCardCaptcha"))
        let intact = try #require(Bundle.module.url(forResource: "reference", withExtension: "png", subdirectory: "CampusCardCaptcha"))
        #expect(try recognizer.hasSuspectedClipping(imageData: Data(contentsOf: clipped)))
        #expect(try !recognizer.hasSuspectedClipping(imageData: Data(contentsOf: intact)))
        for name in ["minor-bottom", "fragmented-stroke", "minor-side"] {
            let url = try #require(Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "CampusCardCaptcha"))
            #expect(try !recognizer.hasSuspectedClipping(imageData: Data(contentsOf: url)))
        }
        let peers = [(45, 6, 14, 24), (70, 6, 14, 24), (95, 6, 14, 24)]
        for bounds in [(20, 0, 10, 12), (20, 28, 10, 12), (0, 10, 8, 20), (112, 8, 8, 18)] {
            #expect(try recognizer.hasSuspectedClipping(imageData: Self.png([bounds] + peers)))
        }
        // A complete flat cap, rounded cap or thin upright may meet an image edge.
        #expect(try !recognizer.hasSuspectedClipping(imageData: Self.png([(20, 0, 10, 20)])))
        #expect(try !recognizer.hasSuspectedClipping(imageData: Self.png([(0, 8, 3, 24)] + peers)))
        let roundedCap = [(24, 0, 4, 1), (22, 1, 8, 1), (21, 2, 10, 1), (20, 3, 12, 9)]
        #expect(try !recognizer.hasSuspectedClipping(imageData: Self.png(roundedCap + peers)))
        #expect(try !recognizer.hasSuspectedClipping(imageData: Self.png([(20, 3, 10, 20)])))
        #expect(try !recognizer.hasSuspectedClipping(imageData: Self.png([(0, 0, 120, 1), (20, 3, 10, 20)])))
        #expect(try !recognizer.hasSuspectedClipping(imageData: Self.png([(20, 2, 8, 18), (23, 0, 1, 2)])))
        #expect(throws: CampusCardCaptchaRecognitionError.invalidImage) {
            try recognizer.hasSuspectedClipping(imageData: Data())
        }
    }

    @Test func refreshHasNoDiscardLimitAndStopsOnCancellationOrRequestError() async throws {
        let badURL = try #require(Bundle.module.url(forResource: "clipped", withExtension: "png", subdirectory: "CampusCardCaptcha"))
        let bad = try Data(contentsOf: badURL)
        let good = try Self.png([(20, 3, 10, 20)])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CardQualityProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        CardQualityProtocol.configure(bad: bad, good: good, rejected: 6)
        let result = try await CampusCardLogin.readableChallenge(session: session)
        #expect(result.imageData == good)
        #expect(CardQualityProtocol.requestCount == 7)
        #expect(Set(CardQualityProtocol.identifiers).count == 7)

        CardQualityProtocol.configure(bad: bad, good: good, rejected: .max)
        let task = Task { try await CampusCardLogin.readableChallenge(session: session) }
        for _ in 0..<2_000 {
            if CardQualityProtocol.requestCount >= 2 { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(CardQualityProtocol.requestCount >= 2)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let stopped = CardQualityProtocol.requestCount
        try await Task.sleep(nanoseconds: 350_000_000)
        #expect(CardQualityProtocol.requestCount == stopped)

        CardQualityProtocol.configure(bad: bad, good: good, rejected: 6, status: 503)
        await #expect(throws: CampusCardError.httpStatus(503)) {
            try await CampusCardLogin.readableChallenge(session: session)
        }
        #expect(CardQualityProtocol.requestCount == 1)
    }
}

private final class CardQualityProtocol: URLProtocol, @unchecked Sendable {
    private struct State {
        var bad = Data(), good = Data()
        var remaining = 0, status = 200
        var ids: [String] = []
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()
    static func configure(bad: Data, good: Data, rejected: Int, status: Int = 200) {
        lock.lock(); defer { lock.unlock() }
        state = State(bad: bad, good: good, remaining: rejected, status: status)
    }
    static var identifiers: [String] {
        lock.lock(); defer { lock.unlock() }; return state.ids
    }
    static var requestCount: Int { identifiers.count }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/server/home/imgCode")
        Self.lock.lock()
        Self.state.ids.append(request.url?.query ?? "")
        let data = Self.state.remaining > 0 ? Self.state.bad : Self.state.good
        if Self.state.remaining > 0 { Self.state.remaining -= 1 }
        let status = Self.state.status
        Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
