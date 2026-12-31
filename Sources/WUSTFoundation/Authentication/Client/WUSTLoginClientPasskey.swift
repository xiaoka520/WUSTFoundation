import Foundation

extension WUSTLoginClient {
    /// Creates a native personal-center registration flow from the authenticated client.
    /// The returned object copies cookies, retains this client's transport lifetime, and
    /// becomes unusable after logout or adoption of a different session generation.
    public func makePasskeyRegistration(deviceName: String = PasskeyApplicationIdentity.defaultApplicationName,
                                         applicationName: String? = nil) async throws -> AuthServerPasskeyRegistration {
        do { return try await makePasskeyRegistrationCore(deviceName: deviceName, applicationName: applicationName) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func makePasskeyRegistrationCore(deviceName: String = PasskeyApplicationIdentity.defaultApplicationName,
                                         applicationName: String? = nil) async throws -> AuthServerPasskeyRegistration {
        try await makePasskeyFlow(deviceName: deviceName, applicationName: applicationName, allowsRegistration: true)
    }

    /// A removal-only flow: attempting registration on it fails before any school request.
    public func makePasskeyRemoval(applicationName: String? = nil) async throws -> AuthServerPasskeyRegistration {
        do { return try await makePasskeyRemovalCore(applicationName: applicationName) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func makePasskeyRemovalCore(applicationName: String? = nil) async throws -> AuthServerPasskeyRegistration {
        let name = (applicationName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return try await makePasskeyFlow(deviceName: name.isEmpty ? PasskeyApplicationIdentity.defaultApplicationName : name,
                                  applicationName: applicationName, allowsRegistration: false)
    }

    private func makePasskeyFlow(deviceName: String, applicationName: String?, allowsRegistration: Bool) async throws -> AuthServerPasskeyRegistration {
        let expectedVersion = version
        guard sessions.signInState != .signedOut else { throw WUSTLoginClientError.notAuthenticated }
        try checkActive(expectedVersion)
        let copy = (sessions.session.configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        copy.httpCookieStorage = URLSessionConfiguration.ephemeral.httpCookieStorage
        copy.urlCache = nil
        for cookie in sessions.session.configuration.httpCookieStorage?.cookies ?? [] {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if domain == "auth.wust.edu.cn" || domain == "wust.edu.cn" { copy.httpCookieStorage?.setCookie(cookie) }
        }
        let candidate = URLSession(configuration: copy)
        do {
            return try AuthServerPasskeyRegistration(deviceName: deviceName, applicationName: applicationName, allowsRegistration: allowsRegistration, session: candidate,
                validateOwner: { try await self.checkActive(expectedVersion) },
                otpCode: { date in
                    try await self.passkeyRegistrationOTP(at: date, expectedVersion: expectedVersion)
                })
        } catch {
            candidate.invalidateAndCancel()
            throw error
        }
    }

    private func passkeyRegistrationOTP(at date: Date, expectedVersion: Int) throws -> String? {
        try checkActive(expectedVersion)
        guard let secret = try otp.load(),
              secret.parameters.digits == 6 else { return nil }
        return try secret.code(at: date)
    }
}
