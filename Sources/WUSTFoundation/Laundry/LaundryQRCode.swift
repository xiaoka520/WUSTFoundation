import Foundation
import Vision

public enum LaundryDeviceStartError: Error, Sendable, Equatable, LocalizedError {
    case invalidQRCode
    case qrCodeNotFound
    case ambiguousQRCodes
    case invalidImage
    case invalidSelection
    case unsupportedPaymentMethod
    case paymentMethodRequired
    case invalidPaymentResponse

    public var errorDescription: String? {
        switch self {
        case .invalidQRCode: "二维码内容无效，未找到唯一的 NQT、SN 或 IMEI 设备参数。"
        case .qrCodeNotFound: "图片中未识别到胖乖设备二维码。"
        case .ambiguousQRCodes: "图片包含多个不同设备二维码，请只保留目标设备的二维码。"
        case .invalidImage: "图片无法读取或文件过大。"
        case .invalidSelection: "所选设备或模式不匹配，请重新扫码。"
        case .unsupportedPaymentMethod: "该设备不支持当前支付方式。"
        case .paymentMethodRequired: "服务器提供了多种支付方式，请先选择。"
        case .invalidPaymentResponse: "预支付参数无效。订单可能已创建，请先检查订单状态。"
        }
    }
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
