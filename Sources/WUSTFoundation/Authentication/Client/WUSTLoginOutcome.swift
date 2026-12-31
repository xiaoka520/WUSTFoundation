import Foundation

/// Only a user-supplied code interrupts a successful sign-in.
public enum WUSTLoginOutcome: Sendable {
    /// 认证完成，仍需检查登录结果中的教务会话状态。
    case authenticated(WUSTLoginResult)
    /// 登录等待用户输入验证码，继续操作时需传回关联的挑战。
    case codeRequired(WUSTCodeChallenge)
}

/// Bound to a pending login. Does not expose the server's user ID or service URL.
public struct WUSTCodeChallenge: Sendable {
    /// 当前流程可供选择的验证方式。
    public let methods: [AuthServerReAuthMethod]
    fileprivate let id: UUID
    fileprivate let diagnosticID: UUID
}

extension WUSTLoginClient {
    /// Reuses the account's existing session and the credential operation gate.
    public func login(password: String, maxSliderAttempts: Int = 3,
                      destination: SchoolLoginDestination = .teaching,
                      sliderDiagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil,
                      diagnostics: WUSTDiagnosticHandler? = nil) async throws -> WUSTLoginOutcome {
        let trace = ParsingDiagnostics.Trace(operation: .login, id: UUID(), retry: 0, handler: diagnostics)
        return try await trace.run {
            try await self.loginOutcome(password: password, attempts: maxSliderAttempts, destination: destination, slider: sliderDiagnostics)
        }
    }

    private func loginOutcome(password: String, attempts: Int, destination: SchoolLoginDestination,
                              slider: (@Sendable (SliderCaptchaDiagnostic) -> Void)?) async throws -> WUSTLoginOutcome {
        do {
            let result = try await loginWithAuthServerCore(password: password, maxSliderAttempts: attempts, destination: destination, diagnostics: slider)
            guard result.isSignedIn else { throw WUSTFailureReason.authentication(.incomplete) }
            return .authenticated(result)
        } catch AuthServerLoginError.reAuthRequired {
            return try codeChallenge()
        } catch is OTPVerificationError {
            return try codeChallenge()
        }
    }

    /// A handle for a verification already started by a different login method.
    public var pendingCodeChallenge: WUSTCodeChallenge? {
        guard let pending = authentication.pendingReAuth else { return nil }
        let methods = pending.challenge.availableMethods.filter(\.isSupported)
        guard !methods.isEmpty else { return nil }
        return .init(methods: methods, id: pending.id, diagnosticID: pending.diagnosticID)
    }

    private func codeChallenge() throws -> WUSTLoginOutcome {
        try Task.checkCancellation()
        guard authentication.pendingReAuth != nil else { throw AuthServerReAuthError.challengeExpired }
        guard let challenge = pendingCodeChallenge else { throw WUSTFailureReason.authentication(.unavailableMethod) }
        return .codeRequired(challenge)
    }

    /// Must be requested explicitly. Manual OTP never sends a message.
    public func requestCode(_ method: AuthServerReAuthMethod, for challenge: WUSTCodeChallenge,
                            diagnostics: WUSTDiagnosticHandler? = nil) async throws -> AuthServerReAuthSMSSending {
        let trace = ParsingDiagnostics.Trace(operation: .sendCode, id: challenge.diagnosticID, retry: 0, handler: diagnostics)
        return try await trace.run { try await self.sendSelectedCode(method, for: challenge) }
    }

    private func sendSelectedCode(_ method: AuthServerReAuthMethod, for challenge: WUSTCodeChallenge) async throws -> AuthServerReAuthSMSSending {
        guard authentication.pendingReAuth?.id == challenge.id else { throw AuthServerReAuthError.challengeExpired }
        guard challenge.methods.contains(method) else { throw AuthServerReAuthError.methodUnavailable(method) }
        switch method {
        case .sms: return try await sendReAuthSMSCode()
        case .weCom: return try await sendReAuthWeComCode()
        default: throw AuthServerReAuthError.methodUnavailable(method)
        }
    }

    /// Enter an external authenticator's code without importing its seed.
    public func submitCode(_ code: String, method: AuthServerReAuthMethod, for challenge: WUSTCodeChallenge,
                           diagnostics: WUSTDiagnosticHandler? = nil) async throws -> WUSTLoginResult {
        let trace = ParsingDiagnostics.Trace(operation: .submitCode, id: challenge.diagnosticID, retry: 0, handler: diagnostics)
        return try await trace.run { try await self.submitSelectedCode(code, method: method, for: challenge) }
    }

    private func submitSelectedCode(_ code: String, method: AuthServerReAuthMethod, for challenge: WUSTCodeChallenge) async throws -> WUSTLoginResult {
        guard let pending = authentication.pendingReAuth, pending.id == challenge.id else { throw AuthServerReAuthError.challengeExpired }
        guard challenge.methods.contains(method) else { throw AuthServerReAuthError.methodUnavailable(method) }
        if method == .otp && pending.challenge.currentMethod != .otp { _ = try await selectOTPMethodCore() }
        guard authentication.pendingReAuth?.id == challenge.id else { throw AuthServerReAuthError.challengeExpired }
        guard pendingReAuthChallenge?.currentMethod == method else { throw AuthServerReAuthError.unexpectedMethod(method) }
        let result = try await submitReAuthCodeCore(code)
        guard result.isSignedIn else { throw WUSTFailureReason.authentication(.incomplete) }
        return result
    }
}
