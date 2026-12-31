import Foundation

extension WUSTOperation {
    // A scoped request may refine an operation (e.g. a generic card query into a balance read).
    // Direct API calls still have a service, an operation and a safe, schema-only field path.
    func issue(_ reason: WUSTFailureReason, _ path: StaticString,
               file: StaticString = #fileID, line: UInt = #line,
               expectedField: WUSTDiagnosticEvent.FieldKind? = nil,
               actualField: WUSTDiagnosticEvent.FieldKind? = nil) -> WUSTFailure {
        let trace = ParsingDiagnostics.trace
        let operation = resolvedOperation
        let failure = WUSTFailure(operation: operation, reason: reason, diagnosticID: trace?.id ?? UUID(),
                                   fieldPath: path.description.split(separator: ".").map(String.init),
                                   expectedField: expectedField, actualField: actualField ?? reason.absence)
        trace?.report(start: DispatchTime.now().uptimeNanoseconds, failure: failure, source: "\(file):\(line)",
                      expectedField: expectedField, actualField: actualField)
        return failure
    }

    func badField<T>(_ value: Any?, _ path: StaticString, expected: T.Type,
                  file: StaticString = #fileID, line: UInt = #line) -> WUSTFailure {
        let reason: WUSTFailureReason
        if value == nil { reason = .missing }
        else if value is NSNull { reason = .null }
        else if value is T && Self.matchesField(value, type: T.self) { reason = .format }
        else { reason = .type }
        return issue(reason, path, file: file, line: line, expectedField: .schema(T.self), actualField: .observed(value))
    }

    private static func matchesField(_ value: Any?, type: Any.Type) -> Bool {
        let expected = WUSTDiagnosticEvent.FieldKind.schema(type)
        return expected == .other || expected == .observed(value)
    }

    private var resolvedOperation: WUSTOperation {
        guard let scope = ParsingDiagnostics.trace?.operation, scope.service == service || self == .transport else { return self }
        return scope
    }

    func decodingFailure(_ error: Error, json: Data? = nil) -> WUSTFailure {
        let trace = ParsingDiagnostics.trace
        return ParsingDiagnostics.Trace(operation: resolvedOperation, id: trace?.id ?? UUID(),
                                        retry: 0, handler: nil).map(error, json: json)
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            try ParsingDiagnostics.validate(data, expecting: .json)
            return try JSONDecoder().decode(type, from: data)
        } catch {
            if let failure = error as? WUSTFailure { throw failure }
            let trace = ParsingDiagnostics.trace
            let failure = decodingFailure(error, json: data)
            trace?.report(start: start, expected: .json, actual: ParsingDiagnostics.shape(data), failure: failure)
            throw failure
        }
    }

    func object(_ data: Data) throws -> [String: Any] {
        do {
            try ParsingDiagnostics.validate(data, expecting: .json)
            let root = try JSONSerialization.jsonObject(with: data)
            guard let fields = root as? [String: Any] else {
                throw badField(root, "response", expected: [String: Any].self)
            }
            return fields
        } catch let failure as WUSTFailure { throw failure }
        catch let reason as WUSTFailureReason {
            throw issue(reason, "response")
        } catch {
            throw issue(.format, "response")
        }
    }
}

extension WUSTOperation {
    /// Walk a fixed schema path without including any server-provided keys in diagnostics.
    func required<Value>(_ object: [String: Any], _ path: StaticString, as type: Value.Type,
                         file: StaticString = #fileID, line: UInt = #line) throws -> Value {
        let parts = path.description.split(separator: ".").map(String.init)
        var current: Any = object
        for (index, part) in parts.enumerated() {
            let reason: WUSTFailureReason
            if let fields = current as? [String: Any] {
                if let next = fields[part] {
                    if !(next is NSNull) { current = next; continue }
                    reason = .null
                } else { reason = .missing }
            } else { reason = .type }
            let trace = ParsingDiagnostics.trace
            let count = reason == .type ? index : index + 1
            let failure = WUSTFailure(operation: resolvedOperation, reason: reason,
                                      diagnosticID: trace?.id ?? UUID(), fieldPath: Array(parts.prefix(count)),
                                      expectedField: count == parts.count ? .schema(type) : .object,
                                      actualField: reason.absence ?? .observed(current))
            trace?.report(start: DispatchTime.now().uptimeNanoseconds, failure: failure, source: "\(file):\(line)")
            throw failure
        }
        guard let value = current as? Value, Self.matchesField(current, type: type) else {
            throw issue(.type, path, file: file, line: line, expectedField: .schema(type), actualField: .observed(current))
        }
        return value
    }
}

extension WUSTDiagnosticEvent.FieldKind {
    static func schema(_ type: Any.Type) -> Self {
        if type == String.self { return .string }
        if type == Bool.self { return .boolean }
        if type is any BinaryInteger.Type || type is any BinaryFloatingPoint.Type || type == Decimal.self { return .number }
        if type is any JSONDictionaryType.Type { return .object }
        if type is any JSONArrayType.Type { return .array }
        return .other
    }

    static func observed(_ value: Any?) -> Self {
        guard let value else { return .missing }
        if value is NSNull { return .null }
        if let number = value as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? .boolean : .number
        }
        if value is String { return .string }
        if value is [String: Any] { return .object }
        if value is [Any] { return .array }
        return .other
    }
}

private protocol JSONDictionaryType {}
private protocol JSONArrayType {}
extension Dictionary: JSONDictionaryType {}
extension Array: JSONArrayType {}

private extension WUSTFailureReason {
    var absence: WUSTDiagnosticEvent.FieldKind? {
        switch self {
        case .missing: .missing
        case .null: .null
        default: nil
        }
    }
}

extension WUSTDiagnosticEvent.FieldKind {
    // Only inspect the failing value, using the original decoder path locally.
    // Never use the decoder's debugDescription, which may include a payload.
    static func observed(in data: Data?, path: [any CodingKey]) -> Self? {
        guard let data else { return nil }
        var node: Any
        do { node = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }
        catch { return nil }
        for key in path {
            if let object = node as? [String: Any], let child = object[key.stringValue] {
                node = child
            } else if let array = node as? [Any], let index = key.intValue, array.indices.contains(index) {
                node = array[index]
            } else { return nil }
        }
        return observed(node)
    }
}
