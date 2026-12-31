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
        #expect {
            try recognizer.hasSuspectedClipping(imageData: Data())
        } throws: { ($0 as? WUSTFailure)?.code == .invalidImage }
    }

    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CardQualityProtocol.self]
        return URLSession(configuration: config)
    }

    @Test func firstImageGoesDirectlyToModel() async throws {
        let url = try #require(Bundle.module.url(forResource: "clipped", withExtension: "png", subdirectory: "CampusCardCaptcha"))
        let image = try Data(contentsOf: url)
        let session = session()
        defer { session.invalidateAndCancel() }
        CardQualityProtocol.reset(image: image)
        let challenge = try await CampusCardLogin.challenge(session: session)
        #expect(challenge.imageData == image)
        let code = try await challenge.recognizedCaptcha()
        #expect(code.count == 4)
        #expect(CardQualityProtocol.paths == ["/server/home/imgCode"])

        // Stop at the mock preparation endpoint, before any password submission.
        await #expect {
            try await challenge.login(account: "fixture", password: "012345")
        } throws: { ($0 as? WUSTFailure)?.reason == .http(503) }
        #expect(CardQualityProtocol.paths == ["/server/home/imgCode", "/server/auth/getEncrypt"])
    }

    @Test func challengeStopsOnCancellationOrRequestFailure() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        CardQualityProtocol.reset(image: nil)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CampusCardLogin.challenge(session: session)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(CardQualityProtocol.paths.isEmpty)
        await #expect(throws: CampusCardError.httpStatus(503)) {
            try await CampusCardLogin.challenge(session: session)
        }
        #expect(CardQualityProtocol.paths == ["/server/home/imgCode"])
    }
}

private final class CardQualityProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var image: Data?
    nonisolated(unsafe) private static var requests: [String] = []
    static func reset(image: Data?) {
        lock.withLock {
            self.image = image
            requests = []
        }
    }
    static var paths: [String] { lock.withLock { requests } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let data = Self.lock.withLock {
            Self.requests.append(url.path)
            return Self.requests.count == 1 && url.path == "/server/home/imgCode" ? Self.image : nil
        }
        let response = HTTPURLResponse(url: url, statusCode: data == nil ? 503 : 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let data { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
