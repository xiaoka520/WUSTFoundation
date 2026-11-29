import Foundation
import Vision

public enum LaundryDeviceStartError: Error, Sendable, Equatable {
    case invalidQRCode
    case qrCodeNotFound
    case ambiguousQRCodes
    case invalidImage
    case invalidSelection
    case unsupportedPaymentMethod
    case paymentMethodRequired
    case invalidPaymentResponse
}

/// Contains an opaque device code. The scanned URL is never opened or used as an API host.
public struct LaundryQRCode: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let nqt: String
    public var description: String { "LaundryQRCode" }
    public var debugDescription: String { description }

    public init(scannedText: String) throws {
        let text = scannedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 16_384,
              let components = URLComponents(string: text), components.scheme != nil,
              let matches = components.queryItems?.filter({ $0.name == "NQT" }),
              matches.count == 1, let value = matches[0].value else {
            throw LaundryDeviceStartError.invalidQRCode
        }
        try self.init(nqt: value)
    }

    public init(nqt: String) throws {
        guard !nqt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              nqt.utf8.count <= 4_096, !nqt.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw LaundryDeviceStartError.invalidQRCode
        }
        self.nqt = nqt
    }
}

/// Optional local image decoding. Camera capture and permission UI remain with the App.
public struct LaundryQRCodeReader: Sendable {
    public init() {}

    public func read(imageData: Data) throws -> LaundryQRCode {
        guard !imageData.isEmpty, imageData.count <= 20_000_000 else {
            throw LaundryDeviceStartError.invalidImage
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do { try VNImageRequestHandler(data: imageData).perform([request]) }
        catch { throw LaundryDeviceStartError.invalidImage }
        let codes = Set((request.results ?? []).compactMap { observation -> String? in
            guard let text = observation.payloadStringValue, let code = try? LaundryQRCode(scannedText: text) else { return nil }
            return code.nqt
        })
        guard !codes.isEmpty else { throw LaundryDeviceStartError.qrCodeNotFound }
        guard codes.count == 1, let nqt = codes.first else { throw LaundryDeviceStartError.ambiguousQRCodes }
        return try LaundryQRCode(nqt: nqt)
    }
}
