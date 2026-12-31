import Foundation

extension WUSTOperation {
    /// Scope a business operation to one diagnostic ID. The closure is invoked exactly once.
    /// Wrap outside the service's recovery logic so business-specific errors remain usable inside it.
    public func perform<Value: Sendable>(
        diagnosticID: UUID = UUID(), diagnostics: WUSTDiagnosticHandler? = nil,
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> Value
    ) async throws -> Value {
        let trace = ParsingDiagnostics.Trace(operation: self, id: diagnosticID, retry: 0, handler: diagnostics)
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            try Task.checkCancellation()
            let value = try await ParsingDiagnostics.$trace.withValue(trace, operation: body, isolation: isolation)
            try Task.checkCancellation()
            return value
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            let failure = trace.map(error)
            trace.report(start: start, failure: failure)
            throw failure
        }
    }

    /// Convert a legacy error at a caller boundary without retaining server text, URLs or credentials.
    public func failure(for error: Error, diagnosticID: UUID = UUID()) -> WUSTFailure {
        if let failure = error as? WUSTFailure { return failure }
        return ParsingDiagnostics.Trace(operation: self, id: diagnosticID, retry: 0, handler: nil).map(error)
    }

    func serviceReason(_ error: Error) -> WUSTFailureReason {
        switch error {
        case AuthServerReAuthService.OTPBindingError.noVerificationChannel: return .authentication(.unavailableMethod)
        case AuthServerReAuthService.OTPBindingError.codeRejected: return .authentication(.wrongCode)
        case AuthServerReAuthService.OTPBindingError.sendFailed: return .authentication(.sendFailed)
        case AuthServerReAuthService.OTPBindingError.malformedResponse(let status):
            return (200..<300).contains(status) ? .format : .http(status)
        case AuthServerReAuthService.OTPBindingError.tokenFailed: return .authentication(.incomplete)
        case UndergraduateAuthServiceError.teachingCookieScopeMismatch: return .inconsistent
        case UndergraduateAuthServiceError.sessionRedirected: return .redirect
        case UndergraduateAuthServiceError.cookieCopyFailed: return .business(.storageUnavailable)
        case UndergraduateAuthServiceError.cookieLostDuringValidation, UndergraduateAuthServiceError.invalidSession:
            return .authentication(.incomplete)
        case UndergraduateAuthServiceError.invalidURL, UndergraduateAuthServiceError.invalidEncoding: return .format
        case UndergraduateAuthServiceError.systemUnavailable: return .maintenance
        case UndergraduateAuthServiceError.remoteSystemError: return .http(500)
        case UndergraduateAuthServiceError.studentRecordNotFound: return .business(.unavailable)
        case WUSTLoginClientError.teachingSessionUnavailable: return .business(.teachingUnavailable)
        case WUSTLoginClientError.invalidConfiguration, SliderCaptchaError.invalidAttempts,
             SmartLaundryCheckoutError.invalidCode: return .business(.input)
        case AuthServerLoginError.reAuthRequired, is WUSTLoginClient.OTPNotConfiguredError: return .business(.codeRequired)
        case WUSTLoginClient.OTPVerificationError.attemptsExhausted: return .business(.otpLimit)
        case WUSTLoginClient.OTPVerificationError.rejectedByServer,
             WUSTLoginClient.OTPConfirmationError.localMismatch: return .authentication(.wrongCode)
        case WUSTLoginClientError.verificationMethodMismatch, WUSTLoginClient.OTPConfirmationError.unsupportedDigits:
            return .authentication(.unavailableMethod)
        case SecondClassError.loginForm: return .business(.siteLogin)
        case CampusCardError.passwordCheckFailed: return .business(.cardPassword)
        case CampusCardError.loginFailed: return .authentication(.credentials)
        case CampusCardCaptchaRecognitionError.invalidImage: return .business(.invalidImage)
        case AuthServerPasskeyError.invalidBinding, AuthServerPasskeyError.unavailable: return .business(.passkeyUnavailable)
        case AuthServerPasskeyError.unexpectedRedirect: return .redirect
        case AuthServerPasskeyError.responseTooLarge: return .tooLarge
        case AuthServerPasskeyError.invalidAssertion, AuthServerPasskeyError.invalidChallenge,
             AuthServerPasskeyError.invalidRelyingParty, AuthServerPasskeyError.invalidCredentialList,
             AuthServerLoginError.responseFailure, CampusCardCaptchaRecognitionError.invalidOutput: return .format
        case SliderCaptchaError.noReliableMatch, SliderCaptchaError.challengeRefreshLimitExceeded: return .authentication(.sliderRejected)
        case SmartLaundryCheckoutError.mismatch, SmartLaundryBluetoothError.notReady, SmartLaundryBluetoothError.ambiguous: return .inconsistent
        case SmartLaundryBluetoothError.busy: return .business(.busy)
        case SmartLaundryBluetoothError.uncertain: return .business(.unconfirmed)
        case SmartLaundryBluetoothError.rejected: return .business(.denied)
        case SmartLaundryBluetoothError.unsupported, SmartLaundryBluetoothError.connection, SmartLaundryBluetoothError.notFound,
             SmartLaundryBluetoothError.unavailable, SmartLaundryCheckoutError.unsupported, SmartLaundryCheckoutError.unavailable,
             CampusCardCaptchaRecognitionError.modelUnavailable, CampusCardCaptchaRecognitionError.invalidModel,
             ZhihuishuLoginError.encryptionFailed, SliderCaptchaError.encryptionFailed,
             UndergraduateAuthServiceError.cookieStorageUnavailable: return .business(.unavailable)
        case YuketangError.schoolLoginRequired, YuketangError.platformLoginRequired: return .business(.expired)
        case YuketangError.invalidCallback: return .redirect
        case YuketangError.accountMismatch: return .business(.accountMismatch)
        case SmartLaundryError.http(let status), WeLearnLoginError.httpStatus(let status),
             ZhihuishuLoginError.unexpectedStatusCode(let status), PersonalCenterError.unexpectedStatusCode(let status),
             SecondClassError.unexpectedStatusCode(let status), PasskeyRegistrationError.unexpectedStatusCode(let status),
             HTTPError.unacceptableStatus(let status), UndergraduateAuthServiceError.unexpectedStatusCode(let status),
             SliderCaptchaError.unexpectedStatusCode(let status):
            return (300..<400).contains(status) ? .redirect : .http(status)
        case PasskeyRegistrationError.unexpectedRedirect, SecondClassError.unexpectedRedirect: return .redirect
        case PasskeyRegistrationError.responseTooLarge, PersonalCenterError.responseTooLarge: return .tooLarge
        case SmartLaundryError.verificationRequired, ZhihuishuLoginError.additionalVerificationRequired,
             AuthServerPasswordRecoveryError.additionalIdentityVerificationRequired, SecondClassError.verificationRequired: return .gateway
        case PasskeyRegistrationError.authenticationRequired, SmartLaundryError.loginRequired,
             PersonalCenterError.authenticationRequired, SecondClassError.authenticationRequired,
             WeLearnLoginError.sessionNotConfirmed, WUSTLoginClientError.notAuthenticated: return .business(.expired)
        case PasskeyRegistrationError.operationInProgress, WeLearnLoginError.busy, ZhihuishuLoginError.operationInProgress,
             AuthServerPasswordRecoveryError.operationInProgress, WUSTLoginClientError.operationInProgress: return .business(.busy)
        case WUSTLoginClientError.studentIDMismatch, ZhihuishuLoginError.invalidInput: return .business(.accountMismatch)
        case PasskeyRegistrationError.staleChallenge, PasskeyRegistrationError.verificationNotPending,
             WeLearnLoginError.invalidStep, AuthServerPasswordRecoveryError.invalidStep: return .business(.staleStep)
        case PasskeyRegistrationError.completionUncertain, CampusCardError.bindingUnconfirmed,
             SmartLaundryCheckoutError.uncertain: return .business(.unconfirmed)
        case AuthServerPasswordRecoveryError.passwordRejected: return .business(.passwordRejected)
        case PersonalCenterError.invalidImage: return .business(.invalidImage)
        case CampusCardError.missingRoom: return .business(.noRoom)
        case CampusCardError.missingReading: return .business(.noReading)
        case WeLearnTaskError.incompleteList, PasskeyRegistrationError.devicePageLimitExceeded: return .business(.partial)
        case ZhihuishuCourseError.timedOut: return .network(.timedOut)
        case PasskeyRegistrationError.unsupportedMethod: return .authentication(.unavailableMethod)
        case SmartLaundryError.invalidInput, PersonalCenterError.invalidScene, AuthServerPasswordRecoveryError.invalidInput,
             PasskeyRegistrationError.invalidInput, PasskeyRegistrationError.invalidOperation, PasskeyRegistrationError.invalidApplicationName,
             PasskeyRegistrationError.invalidDeviceName, WeLearnLoginError.invalidInput, CampusCardError.invalidSelection,
             CampusCardError.invalidPaymentLimits, CampusCardError.invalidFoundCardRegistration, CampusCardError.invalidCardPassword:
            return .business(.input)
        case SmartLaundryError.rejected, PersonalCenterError.rejected, AuthServerPasswordRecoveryError.rejected,
             PasskeyRegistrationError.requestRejected, PasskeyRegistrationError.rejected, WeLearnLoginError.rejected,
             WeLearnTaskError.rejected, SecondClassError.rejected: return .business(.denied)
        case PersonalCenterError.unavailable, ZhihuishuLoginError.schoolUnavailable, ZhihuishuCourseError.directoryUnavailable,
             ZhihuishuCourseError.directoriesFailed, CampusCardError.serviceDisabled, SecondClassError.casServiceNotRegistered,
             PasskeyRegistrationError.deviceNotFound, PasskeyRegistrationError.browserIdentityUnavailable: return .business(.unavailable)
        case SmartLaundryError.response(let failure): return failure.reason
        case PasskeyRegistrationError.invalidChallenge, PasskeyRegistrationError.invalidRelyingParty,
             ZhihuishuCourseError.invalidList, HTTPError.invalidEncoding:
            return .format
        default: return additionalReason(error)
        }
    }
}

extension WUSTOperation {
    /// A preflight read and a verification read can fail identically but carry opposite
    /// implications for the write. Keep the original diagnostic and redact as usual.
    func submissionFailure(_ error: Error, evidence: WUSTFailure.SubmissionOutcome) -> any Error {
        let converted = outward(error)
        guard let failure = converted as? WUSTFailure else { return converted }
        return WUSTFailure(operation: self, reason: failure.reason, diagnosticID: failure.diagnosticID,
                           fieldPath: failure.fieldPath, pendingPayment: failure.pendingPayment,
                           retryAfterSeconds: failure.retryAfterSeconds, submissionEvidence: evidence,
                           expectedField: failure.expectedField, actualField: failure.actualField,
                           inboxReason: failure.inboxReason, inboxPage: failure.inboxPage)
    }

    /// Convert only after the service has finished local recovery. Cancellation is control flow.
    func outward(_ error: Error) -> any Error {
        if let pending = error as? LaundryPaymentPreparationError {
            return WUSTFailure(operation: self, reason: .business(.unconfirmed),
                               diagnosticID: ParsingDiagnostics.trace?.id ?? UUID(), fieldPath: [],
                               pendingPayment: pending.binding)
        }
        if case LocalPasskeyAuthenticator.Failure.cancelled = error { return CancellationError() }
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
            return CancellationError()
        }
        if let failure = error as? WUSTFailure { return failure }
        // A callback supplied to withSchoolSession may carry a more specific site rejection.
        let operation: WUSTOperation
        switch error {
        case is NoticeError: operation = .notice
        case is LibraryError: operation = .libraryPage
        case is SecondClassError: operation = .secondClassTranscript
        case is CampusShuttleError: operation = .shuttle
        case is ChaoxingInboxError: operation = .inbox
        case is PersonalCenterError where self == .login: operation = .personalProfile
        default: operation = self
        }
        return operation.failure(for: error, diagnosticID: ParsingDiagnostics.trace?.id ?? UUID())
    }
}
