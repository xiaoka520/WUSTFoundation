import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import WUSTFoundation

struct ZhihuishuEdgeCaptchaSolverTests {
    @Test func gradientMatcherFindsContrastInvertedTexture() throws {
        let challenge = try Self.challenge(inverted: true)
        #expect(throws: SliderCaptchaError.noReliableMatch) { try SliderCaptchaSolver().solve(challenge) }
        let result = try ZhihuishuEdgeCaptchaSolver().solve(challenge)
        #expect(result.pixelOffset == 90)
        #expect(result.confidence > 0.99)
    }

    @Test func gradientMatcherAlsoFindsDarkenedTexture() throws {
        let result = try ZhihuishuEdgeCaptchaSolver().solve(Self.challenge())
        #expect(result.pixelOffset == 90)
    }

    static func challenge(duplicateTarget: Bool = false, inverted: Bool = false) throws -> SliderCaptcha {
        let width = 240, height = 80, pieceWidth = 40, offset = 90
        var background = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                var value = UInt32(truncatingIfNeeded: x * 73856093 ^ y * 19349663)
                value ^= value >> 13
                value &*= 1274126177
                let index = (y * width + x) * 4
                background[index] = UInt8(truncatingIfNeeded: value)
                background[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
                background[index + 2] = UInt8(truncatingIfNeeded: value >> 16)
            }
        }
        var piece = [UInt8](repeating: 0, count: pieceWidth * height * 4)
        for y in 18..<53 {
            for x in 4..<36 {
                let source = (y * width + offset + x) * 4
                let destination = (y * pieceWidth + x) * 4
                for channel in 0..<3 {
                    piece[destination + channel] = background[source + channel]
                    background[source + channel] = inverted ? 255 - background[source + channel] / 2 : background[source + channel] / 2
                }
                piece[destination + 3] = 255
            }
        }
        if duplicateTarget {
            for y in 0..<height {
                for x in 0..<pieceWidth {
                    for channel in 0..<4 {
                        background[(y * width + 160 + x) * 4 + channel] = background[(y * width + offset + x) * 4 + channel]
                    }
                }
            }
        }
        let big = try png(background, width: width, height: height)
        let small = try png(piece, width: pieceWidth, height: height) + Data("0123456789abcdef".utf8)
        return SliderCaptcha(bigImage: big.base64EncodedString(), smallImage: small.base64EncodedString(),
                             tagWidth: pieceWidth, yHeight: 0)
    }

    private static func png(_ pixels: [UInt8], width: Int, height: Int) throws -> Data {
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8,
                                        bitsPerPixel: 32, bytesPerRow: width * 4,
                                        space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
                                            .union(.byteOrder32Big), provider: provider, decode: nil,
                                        shouldInterpolate: false, intent: .defaultIntent))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

private final class SliderDiagnosticRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [SliderCaptchaDiagnostic] = []
    func record(_ event: SliderCaptchaDiagnostic) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }
    func snapshot() -> [SliderCaptchaDiagnostic] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}
