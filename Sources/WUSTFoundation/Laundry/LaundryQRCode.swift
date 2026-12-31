import Foundation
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
        case .qrCodeNotFound: "图片中未识别到设备平台二维码。"
        case .ambiguousQRCodes: "图片包含多个不同设备二维码，请只保留目标设备的二维码。"
        case .invalidImage: "图片无法读取或文件过大。"
        case .invalidSelection: "所选设备或模式不匹配，请重新扫码。"
        case .unsupportedPaymentMethod: "该设备不支持当前支付方式。"
        case .paymentMethodRequired: "服务器提供了多种支付方式，请先选择。"
        case .invalidPaymentResponse: "预支付参数无效。订单可能已创建，请先检查订单状态。"
        }
    }
}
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
public struct LaundryQRCodeReader: Sendable {
    public init() {}
    public func payloads(imageData: Data) throws -> [String] {
        do { return try payloadsCore(imageData: imageData) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func payloadsCore(imageData: Data) throws -> [String] {
        do { return try QRCodeImage.payloads(in: imageData) }
        catch { throw LaundryDeviceStartError.invalidImage }
    }
    public func read(imageData: Data) throws -> LaundryQRCode {
        do { return try readCore(imageData: imageData) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func readCore(imageData: Data) throws -> LaundryQRCode {
        let codes = Set(try payloads(imageData: imageData).compactMap { try? LaundryQRCode(scannedText: $0) })
        guard !codes.isEmpty else { throw LaundryDeviceStartError.qrCodeNotFound }
        guard codes.count == 1, let code = codes.first else { throw LaundryDeviceStartError.ambiguousQRCodes }
        return code
    }
}
