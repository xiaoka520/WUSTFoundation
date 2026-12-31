import Foundation

extension WUSTLoginClient {
    public func fetchTeachingEvaluationBatches() async throws -> [TeachingEvaluationBatch] {
        do { return try await fetchTeachingEvaluationBatchesCore() }
        catch { throw WUSTOperation.evaluation.outward(error) }
    }

    func fetchTeachingEvaluationBatchesCore() async throws -> [TeachingEvaluationBatch] {
        try await evaluationRequest(EvaluationPage.entry) { html, _ in
            try EvaluationPage.batches(html)
        }
    }

    public func fetchTeachingEvaluationCourses(in batch: TeachingEvaluationBatch) async throws -> [TeachingEvaluationCourse] {
        do { return try await fetchTeachingEvaluationCoursesCore(in: batch) }
        catch { throw WUSTOperation.evaluation.outward(error) }
    }

    func fetchTeachingEvaluationCoursesCore(in batch: TeachingEvaluationBatch) async throws -> [TeachingEvaluationCourse] {
        guard let url = batch.listURL else { throw TeachingEvaluationError.unavailable }
        return try await evaluationRequest(url, referer: EvaluationPage.entry) { html, session in
            try EvaluationPage.courses(html, scope: EvaluationSession(session))
        }
    }

    public func fetchTeachingEvaluationForm(for course: TeachingEvaluationCourse) async throws -> TeachingEvaluationForm {
        do { return try await fetchTeachingEvaluationFormCore(for: course) }
        catch { throw WUSTOperation.evaluation.outward(error) }
    }

    func fetchTeachingEvaluationFormCore(for course: TeachingEvaluationCourse) async throws -> TeachingEvaluationForm {
        guard let url = course.editURL else { throw TeachingEvaluationError.unavailable }
        return try await evaluationRequest(url, scope: course.scope) { html, _ in
            try EvaluationPage.form(html, course: course)
        }
    }

    public func saveTeachingEvaluationDraft(_ form: TeachingEvaluationForm, scores: [String: Decimal],
                                             comment: String) async throws {
        do { return try await saveTeachingEvaluationDraftCore(form, scores: scores, comment: comment) }
        catch { throw WUSTOperation.evaluationChange.outward(error) }
    }

    func saveTeachingEvaluationDraftCore(_ form: TeachingEvaluationForm, scores: [String: Decimal],
                                             comment: String) async throws {
        try await writeEvaluation(form, scores: scores, comment: comment, submit: false)
    }

    /// 正式提交后学校不允许修改。调用前应让学生确认本次评分和意见。
    public func submitTeachingEvaluation(_ form: TeachingEvaluationForm, scores: [String: Decimal],
                                          comment: String) async throws {
        do { return try await submitTeachingEvaluationCore(form, scores: scores, comment: comment) }
        catch { throw WUSTOperation.evaluationChange.outward(error) }
    }

    func submitTeachingEvaluationCore(_ form: TeachingEvaluationForm, scores: [String: Decimal],
                                          comment: String) async throws {
        try await writeEvaluation(form, scores: scores, comment: comment, submit: true)
    }

    private func writeEvaluation(_ form: TeachingEvaluationForm, scores: [String: Decimal],
                                 comment: String, submit: Bool) async throws {
        let data = try form.body(scores: scores, comment: comment, submit: submit)
        try await evaluationRequest(EvaluationPage.save, referer: form.course.editURL, body: data,
                                    scope: form.course.scope) { html, _ in
            try EvaluationPage.checkReceipt(html, submit: submit)
        }
    }

    private func evaluationRequest<T: Sendable>(_ url: URL, referer: URL? = nil, body: Data? = nil,
                                                scope: EvaluationSession? = nil,
                                                parse: @Sendable (String, URLSession) throws -> T) async throws -> T {
        try await withUndergraduateSessionCore(authenticationFailure: {
            ($0 as? TeachingEvaluationError) == .authenticationRequired
        }) { cookie, session in
            if let scope, !scope.matches(session) { throw TeachingEvaluationError.staleSession }
            var request = SiteConfiguration.teaching.request(url: url, method: body == nil ? "GET" : "POST", cookie: cookie, referer: referer)
            if let body {
                request.httpBody = body
                request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
                request.setValue("https://bkjx.wust.edu.cn", forHTTPHeaderField: "Origin")
            }
            let (data, response) = try await HTTPTransport().bounded(request, limit: HTTPTransport.pageLimit, using: session)
            guard let http = response as? HTTPURLResponse, let final = http.url else { throw TeachingEvaluationError.invalidPage }
            if http.statusCode == 401 || ["auth.wust.edu.cn", "atrust.wust.edu.cn"].contains(final.host ?? "")
                || AuthServerNavigation.redirectsToAuthentication(data: data, url: final) {
                throw TeachingEvaluationError.authenticationRequired
            }
            guard http.statusCode == 200 else { throw TeachingEvaluationError.httpStatus(http.statusCode) }
            guard final.scheme == url.scheme, final.host == url.host, final.port == url.port, final.path == url.path,
                  let html = String(data: data, encoding: .utf8) else { throw TeachingEvaluationError.invalidPage }
            return try parse(html, session)
        }
    }
}

extension EvaluationPage {
    // 保存接口返回隐藏 iframe。未知回执不能作为成功，也不能自动重放。
    static func checkReceipt(_ html: String, submit: Bool) throws {
        let message = submit ? "提交成功" : "保存成功"
        guard html.range(of: #"alert\s*\(\s*['"]"# + message + #"[！!。]?['"]\s*\)"#,
                         options: .regularExpression) != nil else { throw TeachingEvaluationError.writeUnconfirmed }
    }
}
