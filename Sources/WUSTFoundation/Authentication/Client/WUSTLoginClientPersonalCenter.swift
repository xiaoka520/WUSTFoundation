import Foundation

extension WUSTLoginClient {
    public func fetchStudentNickname() async throws -> String? {
        try await withAuthenticatedSession { session in
            try await PersonalCenterService().fetchNickname(using: session)
        }
    }

    public func fetchIdentityQRCode(sceneID: String? = nil) async throws -> IdentityQRCode {
        try await withAuthenticatedSession { session in
            try await PersonalCenterService().fetchIdentityQRCode(sceneID: sceneID, using: session)
        }
    }
}
