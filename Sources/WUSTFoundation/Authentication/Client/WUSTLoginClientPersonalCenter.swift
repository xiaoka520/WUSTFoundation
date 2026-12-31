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

    // Do not retain a profile image indefinitely when only one consumer runs.
    func rememberProfile(_ read: ProfileRead) {
        profileRead = read
        Task { [weak self, id = read.id] in
            do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
            await self?.expireProfile(id)
        }
    }

    private func expireProfile(_ id: UUID) {
        if profileRead?.id == id { profileRead = nil }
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
            var fields = try await PersonalCenterService().profile(using: session, includeAvatar: true)
            try self.checkStudentID(fields.accountSetting?.userid)
            fields.avatarData = StudentAvatarService.optionalImage(fields.headImageIcon)
            fields.headImageIcon = nil
            return fields
        })
        rememberProfile(read)
        do {
            let fields = try await read.task.value
            try Task.checkCancellation()
            return fields
        } catch {
            if profileRead?.id == read.id { profileRead = nil }
            throw error
        }
    }

    /// Uses the same mobile profile as identity-code preparation, without a second avatar request.
    public func fetchStudentDisplayProfile() async throws -> (nickname: String?, avatar: Data?) {
        do { return try await fetchStudentDisplayProfileCore() }
        catch { throw WUSTOperation.personalProfile.outward(error) }
    }

    func fetchStudentDisplayProfileCore() async throws -> (nickname: String?, avatar: Data?) {
        try await withPersonalSession { session in
            let fields = try await self.personalProfile(for: .nickname, using: session)
            guard fields.accountSetting?.userid == self.username else { throw WUSTLoginClientError.studentIDMismatch }
            return (fields.nickname, fields.avatarData)
        }
    }

    /// 读取当前用户的昵称。不要将昵称用作缓存的账号标识。
    public func fetchStudentNickname() async throws -> String? {
        do { return try await fetchStudentNicknameCore() }
        catch { throw WUSTOperation.personalProfile.outward(error) }
    }

    func fetchStudentNicknameCore() async throws -> String? {
        try await withPersonalSession { session in
            try await self.personalProfile(for: .nickname, using: session).nickname
        }
    }

    /// 获取当前用户的身份码。请勿记录、导出或共享原始响应。
    public func fetchIdentityQRCode(sceneID: String? = nil) async throws -> IdentityQRCode {
        do { return try await fetchIdentityQRCodeCore(sceneID: sceneID) }
        catch { throw WUSTOperation.identityCode.outward(error) }
    }

    func fetchIdentityQRCodeCore(sceneID: String? = nil) async throws -> IdentityQRCode {
        let (_, generation, preparation) = try await prepareIdentityCode(sceneID: sceneID)
        return try await issueIdentityCode(preparation, generation: generation)
    }
}

extension WUSTLoginClient {
    /// 个人中心会话需要更新时调用的恢复操作。
    public typealias PersonalCenterRenewal = SiteRenewal

    /// 读取当前用户的昵称。不要将昵称用作缓存的账号标识。
    public func fetchStudentNickname(renewSession: PersonalCenterRenewal) async throws -> String? {
        do { return try await fetchStudentNicknameCore(renewSession: renewSession) }
        catch { throw WUSTOperation.personalProfile.outward(error) }
    }

    func fetchStudentNicknameCore(renewSession: PersonalCenterRenewal) async throws -> String? {
        try await siteRead(.personalCenter, renew: renewSession) { try await $0.fetchStudentNicknameCore() }
    }

    /// 获取头像数据。不要将图片或带凭证的地址写入日志。
    public func fetchStudentAvatar(renewSession: PersonalCenterRenewal) async throws -> Data? {
        do { return try await fetchStudentAvatarCore(renewSession: renewSession) }
        catch { throw WUSTOperation.personalProfile.outward(error) }
    }

    func fetchStudentAvatarCore(renewSession: PersonalCenterRenewal) async throws -> Data? {
        try await siteRead(.personalCenter, renew: renewSession) { try await $0.fetchStudentAvatarCore() }
    }

    /// 获取当前用户的身份码。请勿记录、导出或共享原始响应。
    public func fetchIdentityQRCode(sceneID: String? = nil, renewSession: PersonalCenterRenewal) async throws -> IdentityQRCode {
        do { return try await fetchIdentityQRCodeCore(sceneID: sceneID, renewSession: renewSession) }
        catch { throw WUSTOperation.identityCode.outward(error) }
    }

    func fetchIdentityQRCodeCore(sceneID: String? = nil, renewSession: PersonalCenterRenewal) async throws -> IdentityQRCode {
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
