import Foundation
import CommonCrypto

/// New /authserver slider verification. All calls must use the same caller-owned session.
public struct AuthServerCaptchaService: Sendable {
    private let baseURL: URL
    private let referer: URL

    /// 指定认证服务根地址和验证请求的来源页。
    public init(baseURL: URL = URL(string: "https://auth.wust.edu.cn/authserver/")!, referer: URL? = nil) {
        self.baseURL = baseURL
        self.referer = referer ?? baseURL.appendingPathComponent("login")
    }

    /// Establishes an anonymous CAS session. Call before fetching a login form/challenge.
    public func beginSession(using session: URLSession,
                             diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws {
        do { return try await beginSessionCore(using: session, diagnostics: diagnostics) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func beginSessionCore(using session: URLSession,
                             diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws {
        diagnostics?(.phase(.session))
        _ = try await request(path: "login", using: session, diagnostics: diagnostics)
    }

    /// 获取与当前会话绑定的滑块挑战。刷新后应丢弃旧挑战。
    public func fetchChallenge(using session: URLSession,
                               diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws -> SliderCaptcha {
        do { return try await fetchChallengeCore(using: session, diagnostics: diagnostics) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func fetchChallengeCore(using session: URLSession,
                               diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws -> SliderCaptcha {
        diagnostics?(.phase(.fetch))
        let data = try await request(path: "common/openSliderCaptcha.htl", using: session, diagnostics: diagnostics)
        diagnostics?(.phase(.decode))
        let challenge = try JSONDecoder().decode(SliderCaptcha.self, from: data)
        let images = try challenge.imageData()
        diagnostics?(.challenge(backgroundBytes: images.background.count, pieceBytes: images.piece.count,
                                tagWidth: challenge.tagWidth, yHeight: challenge.yHeight))
        return challenge
    }

    /// Returns only after the server confirms errorCode == 1; HTTP 200 alone is insufficient.
    public func verify(_ challenge: SliderCaptcha, solution: SliderCaptchaSolution,
                       using session: URLSession) async throws {
        do { return try await verifyCore(challenge, solution: solution, using: session) }
        catch { throw WUSTOperation.submitCode.outward(error) }
    }

    func verifyCore(_ challenge: SliderCaptcha, solution: SliderCaptchaSolution,
                       using session: URLSession) async throws {
        let payload = SliderVerificationPayload(solution: solution)
        try await verify(challenge, payload: payload, using: session)
    }

    func verify(_ challenge: SliderCaptcha, payload: SliderVerificationPayload,
                using session: URLSession,
                diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws {
        diagnostics?(.phase(.verification))
        let data = try challenge.imageData()
        // The official component obtains its per-challenge AES key from the PNG trailer.
        let keyBytes = data.piece.suffix(16)
        guard keyBytes.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw SliderCaptchaError.invalidImage
        }
        let key = String(decoding: keyBytes, as: UTF8.self)
        let sign = try AuthServerEncryption.encrypt(JSONEncoder().encode(payload), key: key)
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "sign", value: sign)]
        guard let encoded = form.percentEncodedQuery else { throw SliderCaptchaError.encryptionFailed }
        let body = Data(encoded.replacingOccurrences(of: "+", with: "%2B").utf8)
        let result = try await request(path: "common/verifySliderCaptcha.htl", body: body, using: session, diagnostics: diagnostics)
        let object = try WUSTOperation.login.object(result)
        guard let value = object["errorCode"] else { throw WUSTOperation.login.issue(.missing, "errorCode") }
        if value is NSNull { throw WUSTOperation.login.issue(.null, "errorCode") }
        let code: Int?
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            code = Int(exactly: number.doubleValue)
        } else if let text = value as? String {
            code = Int(text)
        } else { code = nil }
        guard let code else { throw WUSTOperation.login.issue(.type, "errorCode") }
        diagnostics?(.result(code: code))
        guard code == 1 else { throw SliderCaptchaError.rejected(code) }
    }

    /// Unreliable images refresh independently; maxAttempts bounds verification submissions.
    public func solveAndVerify(using session: URLSession, maxAttempts: Int = 3,
                               diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws -> SliderCaptchaSolution {
        do { return try await solveAndVerifyCore(using: session, maxAttempts: maxAttempts, diagnostics: diagnostics) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func solveAndVerifyCore(using session: URLSession, maxAttempts: Int = 3,
                               diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws -> SliderCaptchaSolution {
        try await solveAndVerify(using: session, maxAttempts: maxAttempts, prepared: nil, diagnostics: diagnostics)
    }

    // The prepared value is only reused for the first submission, never after a rejection.
    func solveAndVerify(using session: URLSession, maxAttempts: Int,
                        prepared: PreparedSliderCaptcha?,
                        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)?) async throws -> SliderCaptchaSolution {
        guard (1...5).contains(maxAttempts) else { throw SliderCaptchaError.invalidAttempts }
        var lastError: SliderCaptchaError = .noReliableMatch
        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            do {
                let value: PreparedSliderCaptcha
                if attempt == 0, let prepared { value = prepared }
                else { value = try await prepare(using: session, diagnostics: diagnostics) }
                diagnostics?(.phase(.waiting))
                let remaining = value.remainingWaitNanoseconds()
                if remaining > 0 { try await Task.sleep(nanoseconds: remaining) }
                try Task.checkCancellation()
                try await verify(value.challenge, payload: value.payload, using: session, diagnostics: diagnostics)
                return value.solution
            } catch {
                let kind: String
                if let slider = error as? SliderCaptchaError { kind = "SliderCaptchaError.\(slider)" }
                else if let network = error as? URLError { kind = "URLError(\(network.code.rawValue))" }
                else { kind = String(reflecting: type(of: error)) }
                diagnostics?(.failure(kind: kind))
                guard let error = error as? SliderCaptchaError else { throw error }
                switch error {
                case .rejected:
                    lastError = error
                    if attempt + 1 == maxAttempts { throw error }
                default: throw error
                }
            }
        }
        throw lastError
    }

    func prepare(using session: URLSession,
                 diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)?) async throws -> PreparedSliderCaptcha {
        let (challenge, solution) = try await reliableChallenge(using: session, diagnostics: diagnostics)
        diagnostics?(.match(pixelOffset: solution.pixelOffset, moveLength: solution.moveLength,
                            confidence: solution.confidence))
        diagnostics?(.phase(.preparing))
        let payload = SliderVerificationPayload(solution: solution)
        let value = PreparedSliderCaptcha(challenge: challenge, solution: solution, payload: payload)
        diagnostics?(.trajectory(points: payload.tracks.count, durationMilliseconds: payload.durationMilliseconds,
                                 verticalMin: payload.tracks.map(\.b).min() ?? 0,
                                 verticalMax: payload.tracks.map(\.b).max() ?? 0))
        diagnostics?(.trajectoryPoints(SliderCaptchaTrace(canvasLength: payload.canvasLength,
            moveLength: payload.moveLength,
            tracks: payload.tracks.map { .init(a: $0.a, b: $0.b, c: $0.c) })))
        return value
    }

    private func reliableChallenge(using session: URLSession,
                                   diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)?) async throws -> (SliderCaptcha, SliderCaptchaSolution) {
        let limit = 10
        for index in 0..<limit {
            try Task.checkCancellation()
            let challenge = try await fetchChallenge(using: session, diagnostics: diagnostics)
            diagnostics?(.phase(.matching))
            do {
                let solution = try SliderCaptchaSolver().solveCore(challenge, diagnostics: diagnostics)
                return (challenge, solution)
            } catch SliderCaptchaError.noReliableMatch {
                diagnostics?(.challengeDiscarded(count: index + 1, limit: limit))
                // No movement wait or verification POST for an unreliable image.
            }
        }
        throw SliderCaptchaError.challengeRefreshLimitExceeded(limit)
    }

    private func request(path: String, body: Data? = nil, using session: URLSession,
                         diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.timeoutInterval = 20
        AuthServerRequestHeaders.apply(to: &request, ajax: path != "login", referer: path == "login" ? nil : referer)
        if body != nil { request.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type") }
        diagnostics?(.requestProfile(name: "Safari-compatible/18.0"))
        diagnostics?(.request(endpoint: path, cookieCount: session.configuration.httpCookieStorage?.cookies?.count ?? 0))
        let (data, response) = try await HTTPTransport().bounded(request, limit: HTTPTransport.pageLimit, using: session)
        if let http = response as? HTTPURLResponse {
            diagnostics?(.httpResponse(endpoint: path, status: http.statusCode,
                                       expectedHost: http.url?.host == request.url?.host,
                                       cookieCount: session.configuration.httpCookieStorage?.cookies?.count ?? 0))
        }
        guard let response = response as? HTTPURLResponse,
              response.url?.host == request.url?.host else { throw WUSTOperation.login.issue(.redirect, "captchaURL") }
        guard response.statusCode == 200 else { throw SliderCaptchaError.unexpectedStatusCode(response.statusCode) }
        return data
    }
}

struct PreparedSliderCaptcha: Sendable {
    let challenge: SliderCaptcha
    let solution: SliderCaptchaSolution
    let payload: SliderVerificationPayload
    let startedAtNanoseconds: UInt64

    init(challenge: SliderCaptcha, solution: SliderCaptchaSolution, payload: SliderVerificationPayload,
         startedAtNanoseconds: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        self.challenge = challenge
        self.solution = solution
        self.payload = payload
        self.startedAtNanoseconds = startedAtNanoseconds
    }

    func remainingWaitNanoseconds(now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> UInt64 {
        let duration = UInt64(payload.durationMilliseconds) * 1_000_000
        let elapsed = now >= startedAtNanoseconds ? now - startedAtNanoseconds : 0
        return elapsed >= duration ? 0 : duration - elapsed
    }
}

struct SliderVerificationPayload: Encodable, Sendable {
    struct Point: Encodable, Sendable { let a: Double; let b: Double; let c: Int }
    let canvasLength: Int
    let moveLength: Double
    let tracks: [Point]

    init(solution: SliderCaptchaSolution) {
        var random = SystemRandomNumberGenerator()
        self.init(solution: solution, using: &random)
    }

    init<R: RandomNumberGenerator>(solution: SliderCaptchaSolution, using random: inout R) {
        canvasLength = solution.canvasLength
        moveLength = solution.moveLength
        let duration = 1_400
        // Frame-based observations, including dropped frames, totaling 1.4 seconds.
        var points = [Point(a: 0, b: 0, c: 0)]
        var elapsed = 0
        let direction = Bool.random(using: &random) ? 1.0 : -1.0
        // Component-coordinate pixels; scale down the drift for short drags.
        let drift = Double.random(in: 20...40, using: &random) * min(1, solution.moveLength / 160)
        // Retain the old correlated noise and millesimal fluctuations spatially.
        // Local smoothing removes sharp joins without flattening the entire path.
        let spatialSteps = 24
        let noiseScale = 1.2 * min(1, solution.moveLength / 40)
        var noise = 0.0
        var offsets = [0.0]
        for _ in 1..<spatialSteps {
            noise = max(-0.8, min(0.8, noise * 0.6 + Double.random(in: -0.45...0.45, using: &random)))
            let magnitude = Double(Int.random(in: 1...99, using: &random)) / 1_000
            let fine = Bool.random(using: &random) ? magnitude : -magnitude
            offsets.append(noise + fine)
        }
        offsets.append(0)
        let smoothed = (0...spatialSteps).map { index in
            let previous = offsets[max(0, index - 1)]
            let next = offsets[min(spatialSteps, index + 1)]
            let local = (previous + 2 * offsets[index] + next) / 4
            return local * sin(.pi * Double(index) / Double(spatialSteps)) * noiseScale
        }
        let controls = [0.0, 0] + smoothed + [0.0, 0]
        let spans = controls.count - 3
        var path: [(a: Double, b: Double, length: Double)] = [(0, 0, 0)]
        for sample in 1...600 {
            let position = Double(sample) / 600
            let scaled = position * Double(spans)
            let index = min(spans - 1, Int(scaled))
            let u = scaled - Double(index)
            let u2 = u * u, u3 = u2 * u, remaining = 1 - u
            let offset = (remaining * remaining * remaining * controls[index]
                + (3 * u3 - 6 * u2 + 4) * controls[index + 1]
                + (-3 * u3 + 3 * u2 + 3 * u + 1) * controls[index + 2]
                + u3 * controls[index + 3]) / 6
            let a = solution.moveLength * position
            let b = direction * (drift * position + offset)
            let previous = path[path.count - 1]
            path.append((a, b, previous.length + hypot(a - previous.a, b - previous.b)))
        }
        let totalLength = path[path.count - 1].length
        var segment = 0
        let timing = SliderMovementTiming(durationMilliseconds: duration, using: &random)
        let sampling = SliderSamplingClock(durationMilliseconds: duration, using: &random)
        let steps = sampling.frameCounts.count
        let fineJitter = SliderFineJitter(durationMilliseconds: duration, using: &random)
        for step in 1...steps {
            let timestamp = sampling.timestamps[step]
            // Local fast/slow variation is integrated from a continuous speed profile.
            let progress = timing.progress(at: timestamp)
            // Apply the speed profile to distance along the curved path, not to both axes.
            let targetLength = totalLength * progress
            while segment + 1 < path.count - 1, path[segment + 1].length < targetLength {
                segment += 1
            }
            let first = path[segment], last = path[segment + 1]
            let fraction = (targetLength - first.length) / (last.length - first.length)
            let baseY = first.b + (last.b - first.b) * fraction
            // Fine temporal jitter is separate from the smoothed spatial path so it
            // survives in the submitted points and permits small local reversals.
            let fineY = fineJitter.value(at: timestamp) * min(1, solution.moveLength / 40)
            points.append(Point(a: step == steps ? solution.moveLength : first.a + (last.a - first.a) * fraction,
                                b: step == steps ? direction * drift : baseY + direction * fineY,
                                c: timestamp - elapsed))
            elapsed = timestamp
        }
        tracks = points
    }

    var durationMilliseconds: Int { tracks.reduce(0) { $0 + $1.c } }
}

enum AuthServerEncryption {
    static func encrypt(_ payload: Data, key: String) throws -> String {
        let keyData = Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard [16, 24, 32].contains(keyData.count) else { throw SliderCaptchaError.encryptionFailed }
        let alphabet = Array("ABCDEFGHJKMNPQRSTWXYZabcdefhijkmnprstwxyz2345678".utf8)
        let prefix = Data((0..<64).map { _ in alphabet.randomElement()! })
        let iv = Data((0..<16).map { _ in alphabet.randomElement()! })
        let plaintext = prefix + payload
        var output = Data(count: plaintext.count + kCCBlockSizeAES128)
        let capacity = output.count
        var written = 0
        let status = output.withUnsafeMutableBytes { destination in
            plaintext.withUnsafeBytes { source in
                keyData.withUnsafeBytes { key in
                    iv.withUnsafeBytes { iv in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding), key.baseAddress, keyData.count,
                                iv.baseAddress, source.baseAddress, plaintext.count,
                                destination.baseAddress, capacity, &written)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw SliderCaptchaError.encryptionFailed }
        output.count = written
        return output.base64EncodedString()
    }
}
