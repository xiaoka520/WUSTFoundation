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
public struct LaundryQRCode: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum Kind: String, Sendable {
        case nqt = "NQT"
        case serialNumber = "SN"
        case imei = "IMEI"
    }

    public let kind: Kind
    public let value: String
    public var nqt: String? { kind == .nqt ? value : nil }
    public var description: String { "LaundryQRCode" }
    public var debugDescription: String { description }

    public init(scannedText: String) throws {
        let text = scannedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 16_384,
              let components = URLComponents(string: text), components.scheme != nil,
              let matches = components.queryItems?.filter({ Kind(rawValue: $0.name) != nil }),
              matches.count == 1, let kind = Kind(rawValue: matches[0].name), let value = matches[0].value else {
            throw LaundryDeviceStartError.invalidQRCode
        }
        try self.init(kind: kind, value: value)
    }

    public init(nqt: String) throws {
        try self.init(kind: .nqt, value: nqt)
    }

    private init(kind: Kind, value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.count <= 4_096, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw LaundryDeviceStartError.invalidQRCode
        }
        self.kind = kind
        self.value = value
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
        let codes = Set((request.results ?? []).compactMap { observation -> LaundryQRCode? in
            guard let text = observation.payloadStringValue else { return nil }
            return try? LaundryQRCode(scannedText: text)
        })
        guard !codes.isEmpty else { throw LaundryDeviceStartError.qrCodeNotFound }
        guard codes.count == 1, let code = codes.first else { throw LaundryDeviceStartError.ambiguousQRCodes }
        return code
    }
}
