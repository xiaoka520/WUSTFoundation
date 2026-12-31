import Foundation

/// 保留对象、数组、标量和空值类型的图书馆字段。
public indirect enum LibraryJSONValue: Codable, Hashable, Sendable {
    /// 包含键值对的对象。
    case object([String: LibraryJSONValue])
    /// 保留元素顺序的数组。
    case array([LibraryJSONValue])
    /// 字符串原值。
    case string(String)
    /// 整数。
    case integer(Int64)
    /// 数值。
    case number(Double)
    /// 布尔值。
    case bool(Bool)
    /// 源记录显式提供的空值。
    case null

    /// 递归解码记录并保留空值、布尔值和数值之间的区别。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if decoder.codingPath.last?.stringValue == "fineSum",
                  let amount = try? container.decode(Decimal.self) {
            // Keep the public number representation when it round-trips exactly.
            let number = NSDecimalNumber(decimal: amount).doubleValue
            if JSONScalar.decimal(String(number)) == amount {
                self = .number(number)
            } else {
                self = .string(NSDecimalNumber(decimal: amount).stringValue)
            }
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([LibraryJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: LibraryJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported library JSON value.")
        }
    }

    /// 按当前 JSON 值的类型编码，区分空值、布尔值和数字。
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    /// 能无损解释为整数时的值。
    public var integerValue: Int? {
        switch self {
        case .integer(let value): Int(exactly: value)
        case .number(let value) where value.rounded() == value: Int(exactly: value)
        case .string(let value): Int(value)
        default: nil
        }
    }

    /// 可解释为字符串时的值。
    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }
}
