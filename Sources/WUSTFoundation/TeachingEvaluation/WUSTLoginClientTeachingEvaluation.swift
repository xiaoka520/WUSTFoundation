import Foundation

extension WUSTLoginClient {
    /// 读取评教批次。仅明确的空数据标记表示暂无批次，无法确认完整性时抛出错误。
    public func fetchTeachingEvaluationBatches() async throws -> [TeachingEvaluationBatch] {
        do { return try await fetchTeachingEvaluationBatchesCore() }
        catch { throw WUSTOperation.evaluation.outward(error) }
    }

    func fetchTeachingEvaluationBatchesCore() async throws -> [TeachingEvaluationBatch] {
        try await evaluationRequest(EvaluationPage.entry) { html, _ in
            try EvaluationPage.batches(html)
        }
    }

    /// 列出指定批次的课程。已评分和已提交是两个独立状态。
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

    /// 读取当前会话中的评教表。会话更换后需重新读取课程列表。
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

    /// 保存草稿。评分以题目标识符为键，最多两位小数。回执不明确时先重新查询。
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
            let response = try await HTTPTransport().send(request, using: session,
                replay: body == nil ? .readOnly : .never, redirect: body == nil ? .follow : .reject)
            let http = response.http, final = response.url, data = response.data
            if body != nil, (300..<400).contains(http.statusCode) { throw TeachingEvaluationError.writeUnconfirmed }
            if try response.landedOnSchoolLogin() || http.statusCode == 401 {
                throw TeachingEvaluationError.authenticationRequired
            }
            guard http.statusCode == 200 else { throw TeachingEvaluationError.httpStatus(http.statusCode) }
            guard final.scheme == url.scheme, final.host == url.host, final.port == url.port, final.path == url.path else { throw TeachingEvaluationError.invalidPage }
            let text = try body == nil ? response.businessHTMLText() : response.htmlText()
            if let target = AuthServerNavigation.teachingAuthenticationTarget(data: data, url: final) {
                if target.requiresUserVerification { throw WUSTFailureReason.gateway }
                throw TeachingEvaluationError.authenticationRequired
            }
            return try parse(text, session)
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
