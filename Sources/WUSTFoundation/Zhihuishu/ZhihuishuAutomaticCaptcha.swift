#if os(macOS) || os(iOS)
import Foundation
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ImageIO

public enum ZhihuishuAutomaticCaptchaError: Error, Sendable, LocalizedError {
    case unavailable, invalidChallenge, timedOut

    public var errorDescription: String? {
        switch self {
        case .unavailable: "智慧树验证组件不可用。"
        case .invalidChallenge: "智慧树验证码数据无效。"
        case .timedOut: "等待智慧树验证码超时。"
        }
    }
}

/// Experimental single-challenge runner. No credentials enter the WebView.
/// Only the official SDK's verified callback can produce a login verification result.
@MainActor
public final class ZhihuishuAutomaticCaptcha: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    public enum Stage: String, Sendable {
        case loading, loadingImages, matching, waitingForVerification, verified
    }
    public private(set) var stage: Stage = .loading
    public private(set) var loadDiagnostic: String = ""
    public private(set) var movementDiagnostic: String = ""
#if os(macOS)
    private var window: NSWindow?
#else
    private var hostView: UIView?
#endif
    private var view: WKWebView?
    private var pending: CheckedContinuation<ZhihuishuCaptchaResult, Error>?
    private var timeout: Task<Void, Never>?
    private var matching: Task<Void, Never>?
    private var nonce = ""
    private var receivedImages = false

    public override init() { super.init() }

    public func solve() async throws -> ZhihuishuCaptchaResult {
        guard view == nil else { throw ZhihuishuLoginError.operationInProgress }
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                nonce = UUID().uuidString
                receivedImages = false
                stage = .loading
                loadDiagnostic = ""
                movementDiagnostic = ""
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                configuration.userContentController.add(self, name: "wustZhihuishuCaptcha")
                configuration.userContentController.add(self, name: "wustAutomaticImages")
                let browser = WKWebView(frame: CGRect(x: 0, y: 0, width: 440, height: 480), configuration: configuration)
                browser.customUserAgent = ZhihuishuClient.userAgent
                browser.navigationDelegate = self
                view = browser
                #if os(macOS)
                let host = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 440, height: 480),
                                    styleMask: .borderless, backing: .buffered, defer: false)
                host.isReleasedWhenClosed = false
                host.contentView = browser
                host.orderBack(nil)
                window = host
                #else
                guard let hostWindow = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .filter({ $0.activationState == .foregroundActive })
                    .flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) else {
                    finish(.failure(ZhihuishuAutomaticCaptchaError.unavailable))
                    return
                }
                // Attach for WebKit layout without presenting or intercepting the App's UI.
                let host = UIView(frame: CGRect(x: -10000, y: -10000, width: 440, height: 480))
                host.isUserInteractionEnabled = false
                host.accessibilityElementsHidden = true
                host.addSubview(browser)
                hostWindow.addSubview(host)
                host.layoutIfNeeded()
                hostView = host
                #endif
                let html = Self.page(nonce: nonce)
                browser.loadHTMLString(html, baseURL: ZhihuishuClient.loginURL)
                timeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 30_000_000_000) }
                    catch { return }
                    if let self, let browser = self.view {
                        self.loadDiagnostic = (try? await browser.evaluateJavaScript("JSON.stringify({wrapper:typeof AbleCaptcha,sdk:typeof initNECaptchaWithFallback,backgrounds:document.querySelectorAll('.yidun_bg-img').length,popup:typeof window.wustCaptchaInstance?.popUp,viewport:innerWidth,drag:window.wustAutomaticPhase,ancestors:(()=>{let e=document.querySelector('.yidun_bg-img'),a=[];while(e){a.push({css:e.className,display:getComputedStyle(e).display,w:e.getBoundingClientRect().width});e=e.parentElement;}return a;})()})")) as? String ?? "unavailable"
                    }
                    self?.finish(.failure(ZhihuishuAutomaticCaptchaError.timedOut))
                }
            }
        } onCancel: { Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) } }
    }

    public func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let browser = view, message.webView === browser, message.frameInfo.isMainFrame,
              let body = message.body as? [String: Any], body["nonce"] as? String == nonce else { return }
        let origin = message.frameInfo.securityOrigin
        guard origin.protocol == "https", origin.host == "login.zhihuishu.com",
              [0,443].contains(origin.port) else { return }
        if message.name == "wustZhihuishuCaptcha" {
            guard body["nonce"] as? String == nonce else { return }
            guard body["kind"] as? String == "verified", let validation = body["validation"] as? String,
                  !validation.isEmpty, validation.utf8.count < 32_768 else {
                if let code = body["code"] as? Int { loadDiagnostic = "SDK error code: \(code)" }
                else { loadDiagnostic = "SDK returned an error without a numeric code" }
                matching?.cancel()
                matching = Task { [weak self, weak browser] in
                    guard let self, let browser else { return }
                    self.movementDiagnostic = (try? await browser.evaluateJavaScript("JSON.stringify(window.wustAutomaticMetrics||{})")) as? String ?? "unavailable"
                    self.finish(.failure(ZhihuishuAutomaticCaptchaError.unavailable))
                }
                return
            }
            matching?.cancel()
            matching = Task { [weak self, weak browser] in
                guard let self, let browser else { return }
                let cookies = await browser.configuration.websiteDataStore.httpCookieStore.allCookies()
                guard self.view === browser else { return }
                self.stage = .verified
                self.finish(.success(.init(validation: validation, cookies: cookies.filter(ZhihuishuClient.isZhihuishuCookie))))
            }
        } else if message.name == "wustAutomaticImages", !receivedImages {
            receivedImages = true
            stage = .loadingImages
            matching = Task { [weak self, weak browser] in
                guard let self, let browser else { return }
                do {
                    let displacement = try await Self.displacement(body, onImagesLoaded: { self.stage = .matching })
                    try Task.checkCancellation()
                    guard self.view === browser else { return }
                    self.stage = .waitingForVerification
                    _ = try await browser.evaluateJavaScript("window.wustAutomaticStart()")
                    let started = ProcessInfo.processInfo.systemUptime
                    let firstProbe = min(12.0, displacement / 4)
                    let probe = firstProbe + min(20.0, displacement / 2)
                    _ = try await browser.evaluateJavaScript("window.wustAutomaticMove(\(firstProbe),0,false)")
                    try await Task.sleep(nanoseconds: 50_000_000)
                    guard let firstMoved = try await browser.evaluateJavaScript("document.querySelector('.yidun_jigsaw').getBoundingClientRect().left-window.wustAutomaticMetrics.startPiece") as? Double,
                          firstMoved.isFinite else { throw ZhihuishuAutomaticCaptchaError.invalidChallenge }
                    _ = try await browser.evaluateJavaScript("window.wustAutomaticMove(\(probe),0,false)")
                    try await Task.sleep(nanoseconds: 50_000_000)
                    self.movementDiagnostic = (try? await browser.evaluateJavaScript("JSON.stringify(window.wustAutomaticMetrics||{})")) as? String ?? "unavailable"
                    guard let moved = try await browser.evaluateJavaScript("document.querySelector('.yidun_jigsaw').getBoundingClientRect().left-window.wustAutomaticMetrics.startPiece") as? Double,
                          moved.isFinite, moved > firstMoved + 1 else { throw ZhihuishuAutomaticCaptchaError.invalidChallenge }
                    let gain = (moved - firstMoved) / (probe - firstProbe)
                    guard (0.5...1.5).contains(gain) else { throw ZhihuishuAutomaticCaptchaError.invalidChallenge }
                    var pointerDistance = probe + displacement - moved
                    guard let maximum = try await browser.evaluateJavaScript("(()=>{const s=document.querySelector('.yidun_slider'),b=document.querySelector('.yidun_bg-img');return b.getBoundingClientRect().width-s.getBoundingClientRect().width;})()") as? Double,
                          maximum.isFinite, pointerDistance > probe, pointerDistance <= maximum else {
                        throw ZhihuishuAutomaticCaptchaError.invalidChallenge
                    }
                    _ = try await browser.evaluateJavaScript("window.wustAutomaticMetrics.targetPiece=\(displacement);window.wustAutomaticMetrics.measuredGain=\(gain)")
                    for step in 1...64 {
                        try await Task.sleep(nanoseconds: 25_000_000)
                        try Task.checkCancellation()
                        guard self.view === browser else { return }
                        let progress = Double(step) / 64
                        let x = probe + (pointerDistance - probe) * (1 - pow(1 - progress, 2))
                        let y = sin(progress * .pi) * 2
                        _ = try await browser.evaluateJavaScript("window.wustAutomaticMove(\(x),\(y),false)")
                    }
                    // Verify the rendered piece position before releasing; early motion can have a dead zone.
                    var aligned = false
                    for _ in 0..<4 {
                        try Task.checkCancellation()
                        try await Task.sleep(nanoseconds: 50_000_000)
                        guard self.view === browser,
                              let actual = try await browser.evaluateJavaScript("document.querySelector('.yidun_jigsaw').getBoundingClientRect().left-window.wustAutomaticMetrics.startPiece") as? Double,
                              actual.isFinite else { throw ZhihuishuAutomaticCaptchaError.invalidChallenge }
                        let residual = displacement - actual
                        if abs(residual) <= 0.75 { aligned = true; break }
                        pointerDistance += residual
                        guard pointerDistance >= 0, pointerDistance <= maximum else {
                            throw ZhihuishuAutomaticCaptchaError.invalidChallenge
                        }
                        _ = try await browser.evaluateJavaScript("window.wustAutomaticMove(\(pointerDistance),0,false)")
                    }
                    guard aligned else { throw ZhihuishuAutomaticCaptchaError.invalidChallenge }
                    let elapsedMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
                    _ = try await browser.evaluateJavaScript("window.wustAutomaticMetrics.elapsedMilliseconds=\(elapsedMilliseconds);window.wustAutomaticMove(\(pointerDistance),0,true)")
                    if self.view === browser {
                        self.movementDiagnostic = (try? await browser.evaluateJavaScript("JSON.stringify(window.wustAutomaticMetrics||{})")) as? String ?? "unavailable"
                    }

                } catch { self.finish(.failure(error)) }
            }
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true else { return .cancel }
        guard action.navigationType == .other,
              action.request.url == ZhihuishuClient.loginURL || action.request.url?.absoluteString == "about:blank" else { return .cancel }
        return .allow
    }

    private func finish(_ result: Result<ZhihuishuCaptchaResult, Error>) {
        guard let continuation = pending else { return }
        pending = nil
        timeout?.cancel(); timeout = nil
        matching?.cancel(); matching = nil
        view?.navigationDelegate = nil
        view?.stopLoading()
        view?.configuration.userContentController.removeScriptMessageHandler(forName: "wustZhihuishuCaptcha")
        view?.configuration.userContentController.removeScriptMessageHandler(forName: "wustAutomaticImages")
        view = nil
        #if os(macOS)
        window?.close(); window = nil
        #else
        hostView?.removeFromSuperview(); hostView = nil
        #endif
        continuation.resume(with: result)
    }

    private static func displacement(_ fields: [String: Any], onImagesLoaded: () -> Void) async throws -> Double {
        guard let backgroundURL = fields["background"] as? String,
              let pieceURL = fields["piece"] as? String,
              let width = fields["width"] as? Double, width.isFinite, (100...2048).contains(width),
              let height = fields["height"] as? Double, height.isFinite, height > 0,
              let top = fields["top"] as? Double, top.isFinite, top >= 0 else {
            throw ZhihuishuAutomaticCaptchaError.invalidChallenge
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let background = try await image(backgroundURL, encoded: fields["backgroundData"] as? String, using: session)
        let piece = try await image(pieceURL, encoded: fields["pieceData"] as? String, using: session)
        onImagesLoaded()
        let bgSize = try dimensions(background), pieceSize = try dimensions(piece)
        let y = top * Double(bgSize.height) / height
        guard y.isFinite, y <= Double(bgSize.height) else { throw ZhihuishuAutomaticCaptchaError.invalidChallenge }
        let challenge = SliderCaptcha(bigImage: background.base64EncodedString(), smallImage: piece.base64EncodedString(),
                                      tagWidth: pieceSize.width, yHeight: Int(y.rounded()))
        let solution = try ZhihuishuEdgeCaptchaSolver().solve(challenge, canvasLength: Int(width.rounded()))
        return Double(solution.pixelOffset) * width / Double(bgSize.width)
    }

    private static func dimensions(_ data: Data) throws -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let fields = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = fields[kCGImagePropertyPixelWidth] as? Int,
              let height = fields[kCGImagePropertyPixelHeight] as? Int,
              (8...2048).contains(width), (8...2048).contains(height) else {
            throw ZhihuishuAutomaticCaptchaError.invalidChallenge
        }
        return (width, height)
    }

    private static func image(_ value: String, encoded: String?, using session: URLSession) async throws -> Data {
        guard let url = URL(string: value), url.scheme == "https", let host = url.host,
              (host == "nosdn.127.net" || host.hasSuffix(".nosdn.127.net")),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else {
            throw ZhihuishuAutomaticCaptchaError.invalidChallenge
        }
        if let encoded, encoded.utf8.count <= 11_000_000,
           let data = Data(base64Encoded: encoded), !data.isEmpty, data.count <= 8_000_000 { return data }
        // Download to disk to avoid retaining unbounded response data in memory.
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(ZhihuishuClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(ZhihuishuClient.loginURL.absoluteString, forHTTPHeaderField: "Referer")
        let (file, response) = try await session.download(for: request, delegate: ImageRedirectPolicy())
        defer { try? FileManager.default.removeItem(at: file) }
        guard let response = response as? HTTPURLResponse, response.url == url, response.statusCode == 200,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...8_000_000).contains(size) else { throw ZhihuishuAutomaticCaptchaError.invalidChallenge }
        return try Data(contentsOf: file)
    }

    static func page(nonce: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <script src="https://base2.zhihuishu.com/ableCaptcha/assets/yidun-captcha.js"></script>
        </head><body><div id="captcha" style="width:300px;min-height:320px"></div><script>
        initNECaptchaWithFallback({element:'#captcha',captchaId:'75f9f716460a422f89a628f50fd8cc2b',width:'300px',mode:'embed',
          onVerify:(error,data)=>{
            if(!error && typeof data?.validate==='string' && data.validate.length){
              window.webkit.messageHandlers.wustZhihuishuCaptcha.postMessage({nonce:'\(nonce)',kind:'verified',validation:data.validate});
            } else if(error) {window.webkit.messageHandlers.wustZhihuishuCaptcha.postMessage({nonce:'\(nonce)',kind:'error',code:Number.isInteger(error.code)?error.code:null});}
          }
        },instance=>{window.wustCaptchaInstance=instance;},()=>{
          window.webkit.messageHandlers.wustZhihuishuCaptcha.postMessage({nonce:'\(nonce)',kind:'error'});
        });
        \(driver.replacingOccurrences(of: "__WF_NONCE__", with: nonce))
        </script></body></html>
        """
    }

    static let driver = #"""
    (()=>{
      let reported=false;
      const timer=setInterval(()=>{
        const bg=document.querySelector('.yidun_bg-img'),piece=document.querySelector('.yidun_jigsaw'),slider=document.querySelector('.yidun_slider');
        if(reported||!bg||!piece||!slider||!bg.complete||!piece.complete||!bg.naturalWidth||!piece.naturalWidth)return;
        const b=bg.getBoundingClientRect(),p=piece.getBoundingClientRect();
        if(b.width<100||b.height<=0){window.wustCaptchaInstance?.popUp();return;}
        reported=true;clearInterval(timer);
        const pixels=image=>{try{const c=document.createElement('canvas');c.width=image.naturalWidth;c.height=image.naturalHeight;c.getContext('2d').drawImage(image,0,0);return c.toDataURL('image/png').split(',')[1];}catch(_){return null;}};
        window.webkit.messageHandlers.wustAutomaticImages.postMessage({nonce:"__WF_NONCE__",backgroundData:pixels(bg),pieceData:pixels(piece),background:bg.currentSrc||bg.src,piece:piece.currentSrc||piece.src,width:b.width,height:b.height,top:Math.max(0,p.top-b.top)});
      },100);
      window.wustAutomaticMetrics={events:0};
      for(const type of ['mousedown','mousemove','mouseup'])document.addEventListener(type,event=>{
        const m=window.wustAutomaticMetrics;
        m.nativeEvents=(m.nativeEvents||0)+1;m.lastTrusted=event.isTrusted;
        if(type==='mousedown'){
          m.nativeStartSlider=document.querySelector('.yidun_slider').getBoundingClientRect().left;
          m.nativeStartPiece=document.querySelector('.yidun_jigsaw').getBoundingClientRect().left;
        }
        m.nativeSlider=document.querySelector('.yidun_slider').getBoundingClientRect().left-(m.nativeStartSlider||0);
        m.nativePiece=document.querySelector('.yidun_jigsaw').getBoundingClientRect().left-(m.nativeStartPiece||0);
      },false);
      let start=null;
      window.wustAutomaticStart=()=>{
        const slider=document.querySelector('.yidun_slider');if(!slider)throw Error('missing slider');
        const r=slider.getBoundingClientRect();start={x:r.left+r.width/2,y:r.top+r.height/2};
        window.wustAutomaticPhase='started';
        window.wustAutomaticMetrics={startSlider:r.left,startPiece:document.querySelector('.yidun_jigsaw').getBoundingClientRect().left,events:0,trusted:false};
        slider.dispatchEvent(new MouseEvent('mousedown',{bubbles:true,cancelable:true,clientX:start.x,clientY:start.y,button:0,buttons:1,view:window}));
      };
      window.wustAutomaticMove=(dx,dy,released)=>{
        if(!start)throw Error('missing start');
        window.wustAutomaticMetrics.events++;
        document.dispatchEvent(new MouseEvent(released?'mouseup':'mousemove',{bubbles:true,cancelable:true,clientX:start.x+dx,clientY:start.y+dy,button:0,buttons:released?0:1,view:window}));
        window.wustAutomaticPhase=released?'released':'moving';
        const metrics=window.wustAutomaticMetrics;
        metrics.requested=dx;
        metrics.slider=document.querySelector('.yidun_slider').getBoundingClientRect().left-metrics.startSlider;
        metrics.piece=document.querySelector('.yidun_jigsaw').getBoundingClientRect().left-metrics.startPiece;
        metrics.released=released;
      };

    })();
    """#
}

private final class ImageRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
#endif
