import Foundation

extension WUSTOperation {
    /// Keep only stable cases and numeric HTTP status, never free-form business payloads.
    func additionalReason(_ error: Error) -> WUSTFailureReason {
        switch error {
        case CampusShuttleError.unexpectedStatusCode(let s), GradeError.unexpectedStatusCode(let s),
             LaundryAuthError.unexpectedStatusCode(let s), LaundryQueryError.unexpectedStatusCode(let s),
             StudentAvatarError.unexpectedStatusCode(let s), StudentInfoServiceError.unexpectedStatusCode(let s),
             TeachingEvaluationError.httpStatus(let s), LibraryError.unexpectedStatusCode(let s),
             LibraryError.ssoFailed(.httpStatus(let s)), NoticeError.unexpectedStatusCode(let s),
             ExamError.unexpectedStatusCode(let s), ChaoxingInboxError.unexpectedStatusCode(let s),
             TrainingPlanError.unexpectedStatusCode(let s), CreditProgressError.unexpectedStatusCode(let s),
             TimetableError.unexpectedStatusCode(let s):
            return (300..<400).contains(s) ? .redirect : .http(s)
        case LibraryError.ssoFailed(.loginForm), ChaoxingInboxError.loginForm: return .business(.siteLogin)
        case CampusShuttleError.authenticationRequired, GradeError.authenticationRequired, LaundryAuthError.loginRequired,
             StudentInfoServiceError.authenticationRequired, StudentAvatarError.authenticationRequired,
             TeachingEvaluationError.authenticationRequired, LibraryError.authenticationRequired,
             EducgError.loginRequired, NoticeError.authenticationRequired,
             ExamError.authenticationRequired, PTAError.loginRequired, ChaoxingInboxError.authenticationRequired,
             TrainingPlanError.authenticationRequired, CreditProgressError.authenticationRequired,
             TimetableError.authenticationRequired, UtilityClient.Failure.rejected(-99): return .business(.expired)
        case LibraryError.ssoFailed(.gatewayVerification), LibraryError.ssoFailed(.secondaryVerification),
             PTAError.mfaRequired: return .gateway
        case LaundryAuthError.captchaRequired, PTAError.captchaRequired: return .business(.captchaRequired)
        case LaundryAuthError.accountMismatch: return .business(.accountMismatch)
        case TeachingEvaluationError.staleSession: return .business(.staleSession)
        case TeachingEvaluationError.writeUnconfirmed: return .business(.unconfirmed)
        case LocalPasskeyAuthenticator.Failure.keyUnavailable: return .business(.localKeyUnavailable)
        case UtilityClient.Failure.rejected(-88), UtilityClient.Failure.rejected(-87): return .business(.agreementRequired)
        case LocalPasskeyAuthenticator.Failure.storage: return .business(.storageUnavailable)
        case GradeError.responseTooLarge, ExamError.responseTooLarge, TimetableError.responseTooLarge,
             NoticeError.documentTooLarge, TrainingPlanError.contentTooLarge, StudentAvatarError.imageTooLarge: return .tooLarge
        case GradeError.unexpectedRedirect, LaundryAuthError.unexpectedWebOrigin, ExamError.unexpectedRedirect,
             TimetableError.unexpectedRedirect, NoticeError.unexpectedRedirect, TrainingPlanError.unexpectedRedirect,
             CreditProgressError.unexpectedRedirect, LibraryError.unexpectedRedirect: return .redirect
        case ManualSliderCaptchaError.operationInProgress: return .business(.busy)
        case ManualSliderCaptchaError.verificationRequired: return .business(.captchaRequired)
        case EducgLoginError.expired, ManualSliderCaptchaError.expired: return .authentication(.challengeExpired)
        case ManualSliderCaptchaError.invalidGesture, ManualSliderCaptchaError.invalidImage: return .authentication(.sliderRejected)
        case ManualSliderCaptchaError.webComponentUnavailable: return .business(.unavailable)
        case LaundryDeviceStartError.ambiguousQRCodes: return .business(.ambiguous)
        case LaundryDeviceStartError.invalidImage, StudentAvatarError.invalidImage,
             EducgCaptchaRecognitionError.invalidImage, is UtilityCaptchaRecognitionError: return .business(.invalidImage)
        case GradeError.selectionNotReflected, ExamError.selectionNotReflected, TimetableError.selectionNotReflected,
             LibraryError.payloadFailure(.pageMismatch), LibraryError.payloadFailure(.inconsistentItemCount),
             LibraryError.payloadFailure(.inconsistentPageCount): return .inconsistent
        case LaundryAuthError.responseFailure(let detail), LaundryQueryError.responseFailure(let detail):
            switch detail {
            case .unexpectedRedirect: return .redirect
            case .missingData, .missingMessageID: return .missing
            case .orderMismatch: return .inconsistent
            case .nonHTTPResponse: return .unexpectedContent
            case .invalidRequest: return .business(.input)
            default: return .format
            }
        case TimetableError.missingCourseName, TimetableError.missingCourseTime, TimetableError.teachingWeekNotFound,
             LibraryError.payloadFailure(.missingData), StudentInfoParserError.fieldNotFound,
             GradeError.tableNotFound, ExamError.tableNotFound, TimetableError.tableNotFound,
             NoticeError.listNotFound, NoticeError.titleNotFound, NoticeError.bodyNotFound,
             TrainingPlanError.planNotFound, CreditProgressError.tableNotFound: return .missing
        case LibraryError.casServiceNotRegistered, TeachingEvaluationError.unavailable,
             LocalPasskeyAuthenticator.Failure.unsupportedAlgorithm,
             EducgError.requestFailed, EducgLoginError.encryptionFailed, PTAError.requestFailed,
             ChaoxingCourseError.requestFailed: return .business(.unavailable)
        case PTAError.loginRejected, EducgLoginError.rejected: return .authentication(.credentials)
        case CampusShuttleError.rejected, LaundryAuthError.rejected, LaundryQueryError.rejected, StudentAvatarError.rejected,
             LibraryError.serviceRejected, ChaoxingInboxError.rejected, UtilityClient.Failure.rejected,
             UtilityClient.Failure.authentication: return .business(.denied)
        case LaundryAuthError.invalidPhoneNumber, LaundryAuthError.invalidSMSCode, LaundryQueryError.invalidQuery,
             TeachingEvaluationError.invalidAnswers, GradeError.invalidQuery, ExamError.invalidQuery, TimetableError.invalidTerm,
             PTAError.invalidAccount, is OTPImportError, is OTPQRCodeError, is TOTPError,
             LocalPasskeyAuthenticator.Failure.invalidRequest, is LaundryDeviceStartError, is ShowerPaymentError:
            return .business(.input)
        case is TimetableError, is GradeError, is ExamError, is TrainingPlanError, is CreditProgressError,
             is LibraryError, is NoticeError, is ChaoxingInboxError, is ChaoxingCourseError, is StudentInfoParserError,
             is StudentInfoServiceError, is CampusShuttleError, is TeachingEvaluationError, is EducgError,
             is EducgLoginError, is EducgCaptchaRecognitionError, UtilityClient.Failure.invalid: return .format
        default: return .unexpected
        }
    }
}
