import Foundation

extension WUSTLoginClient {
    struct ProfileRead {
        enum Consumer { case nickname, identity }
        var consumers: Set<Consumer>
        let transport: URLSession
        let task: Task<PersonalCenterService.Profile, Error>
        let started = Date()
        let id = UUID()
    }

    // A login profile can serve both consumers once. Never share code preparation or issuance.
    private func personalProfile(for consumer: ProfileRead.Consumer, using session: URLSession) async throws -> PersonalCenterService.Profile {
        try Task.checkCancellation()
        if var read = profileRead, read.consumers.insert(consumer).inserted, read.transport === session,
           (0..<30).contains(Date().timeIntervalSince(read.started)) {
            profileRead = read.consumers.count == 2 ? nil : read
            let fields = try await read.task.value
            try Task.checkCancellation()
            return fields
        }
        let read = ProfileRead(consumers: [consumer], transport: session, task: Task {
            try await PersonalCenterService().profile(using: session)
        })
        profileRead = read
        do {
            let fields = try await read.task.value
            try Task.checkCancellation()
            return fields
        } catch {
            if profileRead?.id == read.id { profileRead = nil }
            throw error
        }
    }

    public func fetchStudentNickname() async throws -> String? {
        try await withPersonalSession { session in
            try await self.personalProfile(for: .nickname, using: session).nickname
        }
    }

    public func fetchIdentityQRCode(sceneID: String? = nil) async throws -> IdentityQRCode {
        let (_, generation, preparation) = try await prepareIdentityCode(sceneID: sceneID)
        return try await issueIdentityCode(preparation, generation: generation)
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
            let fields = try await self.personalProfile(for: .identity, using: session)
            return try await PersonalCenterService().prepareCode(sceneID: sceneID, fields: fields, using: session)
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
