import Foundation

extension WUSTOperation {
    // A scoped request may refine an operation (e.g. a generic card query into a balance read).
    // Direct API calls still have a service, an operation and a safe, schema-only field path.
    func issue(_ reason: WUSTFailureReason, _ path: StaticString,
               file: StaticString = #fileID, line: UInt = #line) -> WUSTFailure {
        let trace = ParsingDiagnostics.trace
        let operation = resolvedOperation
        let failure = WUSTFailure(operation: operation, reason: reason, diagnosticID: trace?.id ?? UUID(),
                                   fieldPath: path.description.split(separator: ".").map(String.init))
        trace?.report(start: DispatchTime.now().uptimeNanoseconds, failure: failure, source: "\(file):\(line)")
        return failure
    }

    func badField<T>(_ value: Any?, _ path: StaticString, expected: T.Type,
                  file: StaticString = #fileID, line: UInt = #line) -> WUSTFailure {
        let reason: WUSTFailureReason
        if value == nil { reason = .missing }
        else if value is NSNull { reason = .null }
        else if value is T { reason = .format }
        else { reason = .type }
        return issue(reason, path, file: file, line: line)
    }

    private var resolvedOperation: WUSTOperation {
        guard let scope = ParsingDiagnostics.trace?.operation, scope.service == service || self == .transport else { return self }
        return scope
    }

    func decodingFailure(_ error: Error) -> WUSTFailure {
        resolvedOperation.failure(for: error, diagnosticID: ParsingDiagnostics.trace?.id ?? UUID())
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            try ParsingDiagnostics.validate(data, expecting: .json)
            return try JSONDecoder().decode(type, from: data)
        } catch {
            if let failure = error as? WUSTFailure { throw failure }
            let trace = ParsingDiagnostics.trace
            let failure = decodingFailure(error)
            trace?.report(start: start, expected: .json, actual: ParsingDiagnostics.shape(data), failure: failure)
            throw failure
        }
    }

    func object(_ data: Data) throws -> [String: Any] {
        do {
            try ParsingDiagnostics.validate(data, expecting: .json)
            guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw WUSTFailureReason.type
            }
            return fields
        } catch let reason as WUSTFailureReason {
            throw issue(reason, "response")
        } catch {
            throw issue(.format, "response")
        }
    }
}

extension WUSTOperation {
    /// Walk a fixed schema path without including any server-provided keys in diagnostics.
    func required<Value>(_ object: [String: Any], _ path: StaticString, as type: Value.Type) throws -> Value {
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
            throw WUSTFailure(operation: resolvedOperation, reason: reason,
                              diagnosticID: trace?.id ?? UUID(), fieldPath: Array(parts.prefix(count)))
        }
        guard let value = current as? Value else { throw issue(.type, path) }
        return value
    }
}
