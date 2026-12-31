import Foundation

/// Test-only state shared with URLProtocol callbacks, including on iOS 15 and visionOS 1.
/// All access to storage, including reads, is serialized by the same lock.
final class TestLocked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) { storage = initial }

    func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&storage)
    }
}
