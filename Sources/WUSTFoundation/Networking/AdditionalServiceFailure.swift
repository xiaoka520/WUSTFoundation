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
        case LaundryDeviceStartError.invalidPaymentResponse, ShowerPaymentError.invalidCashierParameters: return .format
        case LaundryDeviceStartError.ambiguousQRCodes: return .business(.ambiguous)
        case LaundryDeviceStartError.invalidImage, StudentAvatarError.invalidImage,
             EducgCaptchaRecognitionError.invalidImage, is UtilityCaptchaRecognitionError: return .business(.invalidImage)
        case LaundryAuthError.responseFailure(let detail), LaundryQueryError.responseFailure(let detail):
            switch detail {
            case .unexpectedRedirect: return .redirect
            case .missingData, .missingMessageID: return .missing
            case .orderMismatch: return .inconsistent
            case .nonHTTPResponse: return .unexpectedContent
            case .invalidRequest: return .business(.input)
            default: return .format
            }
        case StudentInfoParserError.fieldNotFound, NoticeError.listNotFound, NoticeError.titleNotFound,
             NoticeError.bodyNotFound: return .missing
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
        case is NoticeError, is StudentInfoParserError, is StudentInfoServiceError, is CampusShuttleError,
             is EducgError, is EducgLoginError, is EducgCaptchaRecognitionError, UtilityClient.Failure.invalid: return .format
        default: return .unexpected
        }
    }
}

extension WUSTOperation {
    /// Convert parser-specific failures before the generic format fallback. Paths consist
    /// only of schema names, never an HTML label, query value, or pagination token.
    func responseDetail(_ error: Error, id: UUID) -> WUSTFailure? {
        func field(_ reason: WUSTFailureReason, _ path: StaticString) -> WUSTFailure {
            WUSTFailure(operation: self, reason: reason, diagnosticID: id,
                        fieldPath: path.description.split(separator: ".").map(String.init),
                        actualField: reason == .missing ? .missing : nil)
        }
        switch error {
        case GradeError.formNotFound, ExamError.formNotFound, TimetableError.formNotFound:
            return field(.missing, "form")
        case GradeError.unsupportedForm, ExamError.unsupportedForm, TimetableError.unsupportedForm:
            return field(.format, "form")
        case GradeError.invalidFormEncoding, ExamError.invalidFormEncoding, TimetableError.invalidFormEncoding:
            return field(.format, "form.encoding")
        case GradeError.unsupportedPagination, ExamError.unsupportedPagination:
            return field(.business(.partial), "pagination")
        case GradeError.selectionNotReflected, ExamError.selectionNotReflected, TimetableError.selectionNotReflected:
            return field(.inconsistent, "query")
        case GradeError.invalidTableStructure, ExamError.invalidTableStructure, TimetableError.invalidTableStructure,
             TrainingPlanError.invalidTableStructure, CreditProgressError.invalidTableStructure:
            return field(.format, "table")
        case GradeError.tableNotFound, ExamError.tableNotFound, TimetableError.tableNotFound, CreditProgressError.tableNotFound:
            return field(.missing, "table")
        case GradeError.invalidEncoding, ExamError.invalidEncoding, TimetableError.invalidEncoding,
             TrainingPlanError.invalidEncoding, CreditProgressError.invalidEncoding, LibraryError.invalidEncoding:
            return field(.format, "encoding")
        case GradeError.invalidURL, ExamError.invalidURL, TimetableError.invalidURL,
             TrainingPlanError.invalidURL, CreditProgressError.invalidURL, LibraryError.invalidURL:
            return field(.format, "url")
        case TimetableError.missingCourseName: return field(.missing, "course.name")
        case TimetableError.missingCourseTime: return field(.missing, "course.time")
        case TimetableError.invalidTimeFormat: return field(.format, "course.time")
        case TimetableError.invalidNumberList: return field(.format, "course.numberList")
        case TimetableError.invalidDate: return field(.format, "date")
        case TimetableError.invalidTeachingWeek: return field(.format, "week")
        case TimetableError.teachingWeekNotFound: return field(.missing, "week")
        case TrainingPlanError.titleNotFound: return field(.missing, "title")
        case TrainingPlanError.planNotFound: return field(.missing, "plan")
        case CreditProgressError.invalidNumber: return field(.format, "table.number")
        case TeachingEvaluationError.invalidPage: return field(.format, "evaluation")
        case LibraryError.invalidPagination: return field(.business(.input), "pagination")
        case LibraryError.invalidBooklistID: return field(.business(.input), "booklistID")
        case LibraryError.invalidPayload: return field(.format, "response")
        case LibraryError.ssoFailed(.unrecognizedPage): return field(.unexpectedContent, "sso")
        case LibraryError.ssoFailed(.missingLibrarySession): return field(.authentication(.incomplete), "sso.session")
        case LibraryError.ssoFailed(.statisticsRejected): return field(.business(.denied), "sso.statistics")
        case LibraryError.ssoFailed(.queryRejected): return field(.business(.denied), "sso.query")
        case LibraryError.payloadFailure(let issue):
            switch issue {
            case .missingData: return field(.missing, "data")
            case .invalidStatistics: return field(.format, "statistics")
            case .invalidBooklists: return field(.format, "booklists")
            case .invalidJSON: return field(.format, "response")
            case .invalidCode: return field(.format, "code")
            case .invalidRecord: return field(.format, "record")
            case .invalidLoan: return field(.format, "loan")
            case .invalidList: return field(.format, "list")
            case .invalidPageFields: return field(.format, "pagination")
            case .pageMismatch: return field(.inconsistent, "page")
            case .inconsistentPageCount: return field(.inconsistent, "pageCount")
            case .inconsistentItemCount: return field(.inconsistent, "items")
            }
        case ChaoxingInboxError.response(let issue):
            return inboxFailure(issue, id: id)
        case let error as ChaoxingCourseError:
            switch error {
            case .invalidLink: return field(.format, "link")
            case .invalidCourseID: return field(.format, "courseID")
            case .invalidClassID: return field(.format, "classID")
            case .invalidCPI: return field(.format, "cpi")
            case .missingDirectory: return field(.missing, "directory")
            case .missingHomework: return field(.missing, "homework")
            case .missingParameters: return field(.missing, "parameters")
            case .invalidJSON: return field(.format, "response")
            case .invalidStatus: return field(.format, "status")
            case .invalidTasks: return field(.format, "tasks")
            case .missingTitle: return field(.missing, "title")
            case .incompleteHomework: return field(.business(.partial), "homework")
            case .invalidPagination: return field(.inconsistent, "pagination")
            case .requestFailed: return nil
            }
        default: return nil
        }
    }

    private func inboxFailure(_ issue: ChaoxingInboxResponseIssue, id: UUID) -> WUSTFailure {
        typealias Kind = WUSTDiagnosticEvent.FieldKind
        let actual: Kind = switch issue.valueType {
        case "missing": .missing
        case "null": .null
        case "boolean": .boolean
        case "number": .number
        case "string": .string
        case "array": .array
        case "object": .object
        default: .other
        }
        let path: [String]
        let expected: Kind?
        let reason: WUSTFailureReason
        func invalid(_ kind: Kind) -> WUSTFailureReason {
            switch actual {
            case .missing: .missing
            case .null: .null
            case .string: .format  // A string can contain a serialized object or array.
            default: actual == kind ? .format : .type
            }
        }
        switch issue.reason {
        case .html: path = ["response"]; expected = .object; reason = .unexpectedContent
        case .invalidJSON: path = ["response"]; expected = .object; reason = .format
        case .invalidRoot: path = ["response"]; expected = .object; reason = invalid(.object)
        case .missingStatus, .invalidStatus:
            path = ["status"]; expected = .boolean
            reason = actual == .number ? .format : invalid(.boolean)
        case .invalidNotices: path = ["notices"]; expected = .object; reason = invalid(.object)
        case .invalidList: path = ["notices", "list"]; expected = .array; reason = invalid(.array)
        case .invalidRow:
            path = ["notices", "list", "?"]; expected = .object
            reason = actual == .string ? .type : invalid(.object)
        case .missingCursor, .invalidCursor:
            path = ["notices", "lastGetId"]; expected = nil // String or number.
            reason = actual == .number ? .format : invalid(.string)
        case .repeatedCursor:
            path = ["notices", "lastGetId"]; expected = nil; reason = .inconsistent
        }
        return WUSTFailure(operation: self, reason: reason, diagnosticID: id, fieldPath: path,
                           expectedField: expected, actualField: actual, inboxReason: issue.reason, inboxPage: issue.page)
    }
}
