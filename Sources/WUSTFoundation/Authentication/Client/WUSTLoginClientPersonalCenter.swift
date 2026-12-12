import Foundation

extension WUSTLoginClient {
    public func fetchStudentNickname() async throws -> String? {
        try await withPersonalSession { session in
            try await PersonalCenterService().fetchNickname(using: session)
        }
    }

    public func fetchIdentityQRCode(sceneID: String? = nil) async throws -> IdentityQRCode {
        try await withPersonalSession { session in
            try await PersonalCenterService().fetchIdentityQRCode(sceneID: sceneID, using: session)
        }
    }
}

extension WUSTLoginClient {
    public typealias PersonalCenterRenewal = SiteRenewal

    public func fetchStudentNickname(renewSession: PersonalCenterRenewal) async throws -> String? {
        try await siteRead(.personalCenter, renew: renewSession) { try await $0.fetchStudentNickname() }
    }

    public func fetchStudentAvatar(renewSession: PersonalCenterRenewal) async throws -> Data? {
        try await siteRead(.personalCenter, renew: renewSession) { try await $0.fetchStudentAvatar() }
    }

    public func fetchIdentityQRCode(sceneID: String? = nil, renewSession: PersonalCenterRenewal) async throws -> IdentityQRCode {
        // Only retry the GETs. Issue the code exactly once on the verified session.
        let (owner, generation, preparation) = try await siteRead(.personalCenter, renew: renewSession) { client in
            try await client.prepareIdentityCode(sceneID: sceneID)
        }
        return try await owner.issueIdentityCode(preparation, generation: generation)
    }

    private func prepareIdentityCode(sceneID: String?) async throws -> (WUSTLoginClient, Int, PersonalCenterService.CodePreparation) {
        let generation = version
        let preparation = try await withPersonalSession { session in
            try await PersonalCenterService().prepareCode(sceneID: sceneID, using: session)
        }
        return (self, generation, preparation)
    }

    private func issueIdentityCode(_ preparation: PersonalCenterService.CodePreparation, generation: Int) async throws -> IdentityQRCode {
        try checkActive(generation)
        return try await withPersonalSession { session in
            try await PersonalCenterService().issueCode(preparation, using: session)
        }
    }
}
