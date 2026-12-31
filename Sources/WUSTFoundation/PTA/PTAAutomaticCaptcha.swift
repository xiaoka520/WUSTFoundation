#if os(macOS) || os(iOS)
import Foundation
import WebKit
import ImageIO
import CoreGraphics
#if os(macOS)
import AppKit
#else
import UIKit
#endif
/// 本次验证产生的票据和随机串，应仅用于当前登录。
public struct PTACaptchaResult: Sendable {
    /// 当前验证流程的票据，禁止写入日志。
    public let ticket: String
    /// 与验证票据配对的随机字符串。
    public let randStr: String
}
/// 为 PTA 登录获取验证结果的组件。
@MainActor
public final class PTAAutomaticCaptcha: NSObject, WKScriptMessageHandler {
    /// 本次处理产生的诊断信息。
    public private(set) var diagnostic = "idle"
    private var view: WKWebView?
    #if os(macOS)
    private var window: NSWindow?
    #else
    private var host: UIView?
    #endif
    private var pending: CheckedContinuation<PTACaptchaResult, Error>?
    private var timeout: Task<Void, Never>?
    private var matching: Task<Void, Never>?
    private var nonce = ""
    /// 创建本次 PTA 登录使用的验证组件。
    public override init() { super.init() }
    /// 获取供当前 PTA 登录使用的验证结果。
    public func solve() async throws -> PTACaptchaResult {
        do { return try await solveCore() }
        catch { throw WUSTOperation.ptaLogin.outward(error) }
    }

    func solveCore() async throws -> PTACaptchaResult {
        guard pending == nil else { throw PTAError.captchaRequired }
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                diagnostic = "loading"
                nonce = UUID().uuidString
                let config = WKWebViewConfiguration()
                config.websiteDataStore = .nonPersistent()
                config.userContentController.add(self, name: "ptaCaptcha")
                config.userContentController.addUserScript(WKUserScript(source: Self.bridge(nonce), injectionTime: .atDocumentEnd, forMainFrameOnly: false))
                let browser = WKWebView(frame: CGRect(x: 0, y: 0, width: 440, height: 550), configuration: config)
                view = browser
                #if os(macOS)
                let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 440, height: 550), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = browser
                window.orderBack(nil)
                self.window = window
                #else
                guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .filter({ $0.activationState == .foregroundActive }).flatMap({ $0.windows }).first(where: \.isKeyWindow) else {
                    finish(.failure(PTAError.captchaRequired)); return
                }
                let host = UIView(frame: CGRect(x: -10000, y: -10000, width: 440, height: 550))
                host.isUserInteractionEnabled = false
                host.accessibilityElementsHidden = true
                host.addSubview(browser); window.addSubview(host)
                self.host = host
                #endif
                browser.loadHTMLString("""
                <html><head><meta name="viewport" content="width=device-width,initial-scale=1"><script src="https://turing.captcha.qcloud.com/TCaptcha.js"></script></head><body><script>
                window.onload=()=>{try{window.ptaSDK=new TencentCaptcha('194593025',r=>{window.webkit.messageHandlers.ptaCaptcha.postMessage({nonce:'\(nonce)',kind:'result',ret:r.ret,ticket:r.ticket||'',randStr:r.randstr||''});});window.ptaSDK.show();}catch(e){window.webkit.messageHandlers.ptaCaptcha.postMessage({nonce:'\(nonce)',kind:'error'});}};
                </script></body></html>
                """, baseURL: URL(string: "https://pintia.cn/"))
                timeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 25_000_000_000) } catch { return }
                    self?.diagnostic += "; timedOut"
                    self?.finish(.failure(PTAError.captchaRequired))
                }
            }
        } onCancel: { Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) } }
    }
    /// 接收验证页面发送的结果，并交给当前验证流程处理。
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let browser = view, message.webView === browser,
              let body = message.body as? [String: Any], body["nonce"] as? String == nonce else { return }
        let origin = message.frameInfo.securityOrigin
        guard origin.protocol == "https", [0, 443].contains(origin.port) else { return }
        if message.frameInfo.isMainFrame, origin.host == "pintia.cn" {
            guard body["kind"] as? String == "result", body["ret"] as? Int == 0,
                  let ticket = body["ticket"] as? String, !ticket.isEmpty, ticket.utf8.count < 32768,
                  let rand = body["randStr"] as? String, !rand.isEmpty, rand.utf8.count < 1024 else {
                finish(.failure(PTAError.captchaRequired)); return
            }
            diagnostic = "verified"
            finish(.success(PTACaptchaResult(ticket: ticket, randStr: rand)))
        } else if !message.frameInfo.isMainFrame, origin.host == "turing.captcha.gtimg.com", matching == nil {
            let frame = message.frameInfo
            matching = Task { [weak self] in
                guard let self else { return }
                do {
                    self.diagnostic = "matching"
                    let dx = try await Self.displacement(body)
                    try Task.checkCancellation()
                    guard self.view === browser else { return }
                    self.diagnostic = "moving"
                    _ = try await Self.evaluate("window.ptaBegin()", in: frame, on: browser)
                    try await Task.sleep(nanoseconds: 50_000_000)
                    let gain = try await Self.evaluate("window.ptaGain()", in: frame, on: browser)
                    guard gain.isFinite, gain > 0.1, gain < 5 else {
                        self.diagnostic = "movementNotApplied"
                        self.finish(.failure(PTAError.captchaRequired)); return
                    }
                    let distance = dx / gain
                    guard distance.isFinite, distance > 0, distance < 2048 else { throw PTAError.captchaRequired }
                    for step in 1...40 {
                        try await Task.sleep(nanoseconds: 20_000_000)
                        try Task.checkCancellation()
                        guard self.view === browser else { return }
                        let x = 10 + (distance - 10) * Double(step) / 40
                        _ = try await Self.evaluate("window.ptaStep(\(x),false)", in: frame, on: browser)
                    }
                    _ = try await Self.evaluate("window.ptaStep(\(distance),true)", in: frame, on: browser)
                    self.diagnostic = "waitingForVerification"
                } catch {
                    if self.diagnostic == "matching" { self.diagnostic = "matchingRejected" }
                    self.finish(.failure(error))
                }
            }
        }
    }
    private static func evaluate(_ script: String, in frame: WKFrameInfo, on browser: WKWebView) async throws -> Double {
        try await withCheckedThrowingContinuation { continuation in
            browser.evaluateJavaScript(script, in: frame, in: .page) { result in
                continuation.resume(with: result.flatMap { value in
                    guard let number = value as? NSNumber else { return .failure(PTAError.captchaRequired) }
                    return .success(number.doubleValue)
                })
            }
        }
    }
    private func finish(_ result: Result<PTACaptchaResult, Error>) {
        guard let continuation = pending else { return }
        pending = nil
        timeout?.cancel(); timeout = nil
        matching?.cancel(); matching = nil
        view?.stopLoading()
        view?.configuration.userContentController.removeScriptMessageHandler(forName: "ptaCaptcha")
        view = nil
        #if os(macOS)
        window?.close(); window = nil
        #else
        host?.removeFromSuperview(); host = nil
        #endif
        continuation.resume(with: result)
    }
    private static func displacement(_ body: [String: Any]) async throws -> Double {
        func number(_ key: String) throws -> Double {
            guard let n = body[key] as? Double, n.isFinite, abs(n) <= 4096 else { throw PTAError.captchaRequired }
            return n
        }
        func image(_ key: String) async throws -> CGImage {
            guard let text = body[key] as? String, let url = URL(string: text), url.scheme == "https",
                  ["turing.captcha.qcloud.com", "turing.captcha.gtimg.com"].contains(url.host ?? ""),
                  url.user == nil, url.password == nil, [nil, 443].contains(url.port),
                  url.path == "/cap_union_new_getcapbysig" else { throw PTAError.captchaRequired }
            let config = URLSessionConfiguration.ephemeral
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            let (data, response) = try await HTTPTransport().bounded(URLRequest(url: url, timeoutInterval: 8), limit: 8_000_000, using: session)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 8_000_000,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? Int, (1...4096).contains(w),
                  let h = properties[kCGImagePropertyPixelHeight] as? Int, (1...4096).contains(h),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw PTAError.captchaRequired }
            return image
        }
        let background = try await image("background")
        let sprite = try await image("sprite")
        let width = try number("width"), spriteWidth = try number("spriteWidth")
        guard width >= 100, spriteWidth > 0 else { throw PTAError.captchaRequired }
        let scale = Double(sprite.width) / spriteWidth
        let rect = CGRect(x: try -number("spriteX") * scale, y: try -number("spriteY") * scale,
                          width: try number("pieceWidth") * scale, height: try number("pieceHeight") * scale).integral
        guard rect.minX >= 0, rect.minY >= 0, rect.maxX <= Double(sprite.width), rect.maxY <= Double(sprite.height),
              let piece = sprite.cropping(to: rect) else { throw PTAError.captchaRequired }
        func png(_ image: CGImage) throws -> Data {
            let bytes = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) else { throw PTAError.captchaRequired }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { throw PTAError.captchaRequired }
            return bytes as Data
        }
        let y = try number("top") * Double(background.width) / width
        let challenge = try SliderCaptcha(bigImage: png(background).base64EncodedString(), smallImage: png(piece).base64EncodedString(), tagWidth: piece.width, yHeight: Int(y.rounded()))
        let result = try PTAEdgeCaptchaSolver().solve(challenge, canvasLength: Int(width.rounded()))
        let dx = try result.moveLength - number("left")
        guard dx > 0, dx < width else { throw PTAError.captchaRequired }
        return dx
    }
    private static func bridge(_ nonce: String) -> String {
        #"""
        (()=>{
         if(location.hostname!=='turing.captcha.gtimg.com')return;
         let sent=false;
         const url=e=>getComputedStyle(e).backgroundImage.match(/^url\(["']?(.*?)["']?\)$/)?.[1];
         const timer=setInterval(()=>{
          const bg=document.getElementById('slideBg'),handle=document.querySelector('.tc-slider-normal');
          const piece=[...document.querySelectorAll('.tc-fg-item')].find(e=>!e.classList.contains('tc-slider-normal')&&getComputedStyle(e).cursor==='pointer'&&url(e));
          if(sent||!bg||!piece||!handle||!url(bg)||!bg.getBoundingClientRect().width)return;
          const b=bg.getBoundingClientRect(),p=piece.getBoundingClientRect(),s=getComputedStyle(piece),pos=s.backgroundPosition.split(' ').map(parseFloat);
          if(!(p.width>10&&p.width<100&&p.height>10&&p.height<100))return;
          sent=true;clearInterval(timer);
          let drag;
          window.ptaBegin=()=>{
           const h=handle.getBoundingClientRect(),x=h.x+h.width/2,y=h.y+h.height/2;
           const send=(target,type,px,buttons)=>target.dispatchEvent(new MouseEvent(type,{bubbles:true,cancelable:true,view:window,clientX:px,clientY:y,button:0,buttons}));
           drag={x,y,start:piece.getBoundingClientRect().left,send};
           send(handle,'mousedown',x,1);
           send(handle,'mousemove',x+10,1);
           return 0;
          };
          window.ptaGain=()=>drag?(piece.getBoundingClientRect().left-drag.start)/10:0;
          window.ptaStep=(dx,final)=>{
           if(!drag)return 0;
           drag.send(handle,'mousemove',drag.x+dx,1);
           if(final)drag.send(document,'mouseup',drag.x+dx,0);
           return piece.getBoundingClientRect().left-drag.start;
          };
          window.webkit.messageHandlers.ptaCaptcha.postMessage({nonce:'__NONCE__',kind:'challenge',background:url(bg),sprite:url(piece),width:b.width,top:p.top-b.top,left:p.left-b.left,pieceWidth:p.width,pieceHeight:p.height,spriteWidth:parseFloat(s.backgroundSize),spriteX:pos[0],spriteY:pos[1]});
         },100);
         setTimeout(()=>clearInterval(timer),22000);
        })();
        """#.replacingOccurrences(of: "__NONCE__", with: nonce)
    }
}
#endif
