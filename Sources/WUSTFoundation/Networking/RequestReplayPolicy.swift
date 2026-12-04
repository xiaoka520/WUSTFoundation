import Foundation

/// Business semantics, independent of the HTTP verb. Mutation is the safe default.
enum RequestReplayPolicy: Sendable {
    case never
    case readOnly
}
