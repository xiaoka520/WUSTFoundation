/// Only active calls are retained. No result or credential is cached after completion.
actor LaundryMutations {
    enum Resource: Hashable, Sendable { case device(String), order(String), sku(String) }
    private enum Account: Hashable { case smart(String), laundry(String) }
    private struct Key: Hashable { let account: Account; let resource: Resource }
    static let shared = LaundryMutations()
    private var active = Set<Key>()

    func performSmart<T: Sendable>(_ resource: Resource, token: String,
                              _ operation: @Sendable () async throws -> T) async throws -> T {
        try await perform(Key(account: .smart(token), resource: resource), operation)
    }

    func perform<T: Sendable>(_ resource: Resource, for credential: LaundryCredential,
                              _ operation: @Sendable () async throws -> T) async throws -> T {
        try await perform(Key(account: .laundry(credential.userID), resource: resource), operation)
    }

    private func perform<T: Sendable>(_ key: Key, _ operation: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard active.insert(key).inserted else { throw WUSTFailureReason.business(.busy) }
        defer { active.remove(key) }
        return try await operation()
    }
}
