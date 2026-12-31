import CryptoKit
import Foundation
import Security
import SwiftUI
import WebKit

// MARK: - 扶摇官网接口
//
// 官网 https://fuyao888.top 现行接口（与网站前端一致）：
//   POST /api/login {email, password, turnstileToken}
//     -> {ok:1, token, user:{email, planLabel, trafficTotalGb, trafficUsedGb,
//                             expiresAt, subToken, planActive}}
//        同时 Set-Cookie: fy_xb=<token>；失败 {ok:0, err:"..."}
//     注意：登录强制 Cloudflare Turnstile 人机验证，不带 turnstileToken 会 403，
//     所以登录页内嵌 Turnstile 组件取 token，另备网页登录兜底。
//   GET  /api/me（Cookie: fy_xb=...）-> {ok:1, user:{...} 或 user:null（登录失效）}
//   GET  /sub/{subToken} -> base64 节点列表（VLESS / Hysteria2 等）
// 本文件不写死任何账号、密码、节点或订阅链接；subToken 只存钥匙串、不展示。

struct FuyaoUser: Codable, Equatable {
    var email: String
    var planLabel: String?
    var trafficTotalGb: Double
    var trafficUsedGb: Double
    var expiresAt: String?
    var subToken: String
    var planActive: Bool

    var trafficLeftGb: Double { max(trafficTotalGb - trafficUsedGb, 0) }
    var trafficFraction: Double {
        guard trafficTotalGb > 0 else { return 0 }
        return min(max(trafficUsedGb / trafficTotalGb, 0), 1)
    }
    var expiryDate: Date? {
        guard let s = expiresAt, !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return d }
        if let v = Double(s) { return Date(timeIntervalSince1970: v > 1e12 ? v / 1000 : v) }
        return nil
    }
    var expiryText: String {
        guard let d = expiryDate else { return planActive ? "—" : "未开通" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                                   to: Calendar.current.startOfDay(for: d)).day ?? 0
        if days < 0 { return "\(f.string(from: d))（已到期）" }
        if days == 0 { return "\(f.string(from: d))（今天到期）" }
        return "\(f.string(from: d))（剩 \(days) 天）"
    }
}

extension FuyaoUser {
    enum CodingKeys: String, CodingKey {
        case email, planLabel, trafficTotalGb, trafficUsedGb, expiresAt, subToken, planActive
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        email = (try? c.decode(String.self, forKey: .email)) ?? ""
        planLabel = try? c.decodeIfPresent(String.self, forKey: .planLabel)
        trafficTotalGb = FuyaoUser.flexDouble(c, .trafficTotalGb)
        trafficUsedGb = FuyaoUser.flexDouble(c, .trafficUsedGb)
        if let s = try? c.decodeIfPresent(String.self, forKey: .expiresAt) {
            expiresAt = s
        } else if let v = try? c.decodeIfPresent(Double.self, forKey: .expiresAt) {
            expiresAt = String(v)
        } else {
            expiresAt = nil
        }
        subToken = (try? c.decode(String.self, forKey: .subToken)) ?? ""
        if let b = try? c.decode(Bool.self, forKey: .planActive) {
            planActive = b
        } else if let i = try? c.decode(Int.self, forKey: .planActive) {
            planActive = i != 0
        } else {
            planActive = false
        }
    }

    private static func flexDouble(_ c: KeyedDecodingContainer<CodingKeys>, _ k: CodingKeys) -> Double {
        if let v = try? c.decode(Double.self, forKey: k) { return v }
        if let s = try? c.decode(String.self, forKey: k), let v = Double(s) { return v }
        return 0
    }
}

struct FuyaoSession: Codable {
    var token: String?
    var cookie: String? // fy_xb 的值（已编码形态，原样回送）
    var user: FuyaoUser
    var savedAt: Date

    /// /api/me 用的 Cookie 头
    var cookieHeader: String? {
        if let cookie, !cookie.isEmpty { return "fy_xb=\(cookie)" }
        if let token, !token.isEmpty {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))
            let enc = token.addingPercentEncoding(withAllowedCharacters: allowed) ?? token
            return "fy_xb=\(enc)"
        }
        return nil
    }
}

enum FuyaoError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let s): return s }
    }
}

private struct LoginResponse: Decodable {
    var ok: Bool
    var token: String?
    var user: FuyaoUser?
    var err: String?
    var error: String?
    var message: String?

    enum CodingKeys: String, CodingKey { case ok, token, user, err, error, message }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let b = try? c.decode(Bool.self, forKey: .ok) {
            ok = b
        } else if let i = try? c.decode(Int.self, forKey: .ok) {
            ok = i != 0
        } else {
            ok = false
        }
        token = try? c.decodeIfPresent(String.self, forKey: .token)
        user = try? c.decodeIfPresent(FuyaoUser.self, forKey: .user)
        err = try? c.decodeIfPresent(String.self, forKey: .err)
        error = try? c.decodeIfPresent(String.self, forKey: .error)
        message = try? c.decodeIfPresent(String.self, forKey: .message)
    }

    var failureText: String { err ?? error ?? message ?? "登录失败，请重试" }
}

enum FuyaoAPI {
    static let base = "https://fuyao888.top"
    /// 官网前端公开的 Turnstile sitekey（不是密钥，网站源码里就有）
    static let turnstileSiteKey = "0x4AAAAAAHCDCHWlxByl4FRz"

    private static func request(_ path: String, method: String = "GET",
                                jsonBody: [String: Any]? = nil,
                                cookieHeader: String? = nil) -> URLRequest {
        var req = URLRequest(url: URL(string: base + path)!)
        req.httpMethod = method
        req.timeoutInterval = 20
        req.setValue("FuyaoPro/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        if let cookieHeader { req.setValue(cookieHeader, forHTTPHeaderField: "Cookie") }
        if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
        }
        return req
    }

    private static func fyCookie(from response: URLResponse) -> String? {
        guard let http = response as? HTTPURLResponse,
              let raw = http.value(forHTTPHeaderField: "Set-Cookie") else { return nil }
        for part in raw.components(separatedBy: ",") {
            let seg = part.trimmingCharacters(in: .whitespaces)
            if seg.hasPrefix("fy_xb=") {
                let value = String(seg.dropFirst("fy_xb=".count))
                    .components(separatedBy: ";").first ?? ""
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    /// PoW 登录（同 Windows v1.5.3）：官网一次性挑战 + 工作量证明，
    /// 不依赖 Turnstile 组件加载（challenges 域名不通时旧版直接卡死）。
    /// 挑战不可用时才退回 Turnstile token（若已取得）。
    private static func solvePow(email: String) async throws -> [String: String] {
        let (data, response) = try await URLSession.shared.data(
            for: request("/api/app-login-challenge"))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (j["ok"] as? Bool == true || (j["ok"] as? Int) == 1),
              let challenge = j["challenge"] as? String, !challenge.isEmpty else {
            let err = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["err"] as? String
            throw FuyaoError.message(err ?? "登录验证失败 (HTTP \(code))，请检查网络后重试")
        }
        let difficulty = (j["difficulty"] as? Int) ?? 19
        let target = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return await Task.detached(priority: .userInitiated) {
            var nonce = 0
            while true {
                let digest = SHA256.hash(data: Data("\(challenge):\(nonce):\(target)".utf8))
                var bits = 0
                for byte in digest {
                    if byte == 0 { bits += 8; continue }
                    bits += byte.leadingZeroBitCount
                    break
                }
                if bits >= difficulty {
                    return ["powChallenge": challenge, "powNonce": String(nonce)]
                }
                nonce += 1
            }
        }.value
    }

    static func login(email: String, password: String, turnstileToken: String) async throws -> FuyaoSession {
        var body: [String: Any] = ["email": email, "password": password]
        do {
            for (k, v) in try await solvePow(email: email) { body[k] = v }
        } catch {
            if turnstileToken.isEmpty { throw error }
            body["turnstileToken"] = turnstileToken
        }
        func attempt(_ b: [String: Any]) async throws -> (LoginResponse, URLResponse) {
            let (data, response) = try await URLSession.shared.data(
                for: request("/api/login", method: "POST", jsonBody: b))
            guard let decoded = try? JSONDecoder().decode(LoginResponse.self, from: data) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                throw FuyaoError.message("登录失败：服务器返回异常（\(code)）")
            }
            return (decoded, response)
        }
        var (decoded, response) = try await attempt(body)
        // PoW 挑战绑 IP：网络出口变化（双栈/切网）会校验失败，
        // 已取得 Turnstile token 时自动退回人机验证重试一次。
        if !decoded.ok, body["powChallenge"] != nil, !turnstileToken.isEmpty,
           decoded.failureText.contains("登录验证") {
            let retry: [String: Any] = ["email": email, "password": password,
                                        "turnstileToken": turnstileToken]
            (decoded, response) = try await attempt(retry)
        }
        guard decoded.ok, let user = decoded.user else {
            throw FuyaoError.message(decoded.failureText)
        }
        return FuyaoSession(token: decoded.token, cookie: fyCookie(from: response),
                            user: user, savedAt: Date())
    }

    /// 用网页登录拿到的 fy_xb cookie 换账号信息（WKWebView 给的是未编码原值，
    /// 回送前按 encodeURIComponent 同款规则编码，与官网 Set-Cookie 形态一致）
    static func session(fromCookie rawCookie: String) async throws -> FuyaoSession {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))
        let cookie = rawCookie.addingPercentEncoding(withAllowedCharacters: allowed) ?? rawCookie
        guard let user = try await me(cookieHeader: "fy_xb=\(cookie)") else {
            throw FuyaoError.message("网页登录态无效，请在网页里重新登录后再点「我已登录」")
        }
        return FuyaoSession(token: nil, cookie: cookie, user: user, savedAt: Date())
    }

    /// 返回 nil 表示登录已失效（user:null）；网络/服务器错误抛错
    static func me(cookieHeader: String?) async throws -> FuyaoUser? {
        guard let cookieHeader else { return nil }
        let (data, response) = try await URLSession.shared.data(
            for: request("/api/me", cookieHeader: cookieHeader))
        if let http = response as? HTTPURLResponse, http.statusCode == 401 { return nil }
        guard let decoded = try? JSONDecoder().decode(LoginResponse.self, from: data) else {
            throw FuyaoError.message("刷新账号失败：服务器返回异常")
        }
        return decoded.user
    }

    /// 拉订阅并解码成多行节点链接；订阅链接本身不落地展示
    static func fetchSubscriptionText(subToken: String) async throws -> String {
        let token = subToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw FuyaoError.message("账号还没有订阅，请先在官网开通套餐") }
        let allowed = CharacterSet.urlPathAllowed
        let enc = token.addingPercentEncoding(withAllowedCharacters: allowed) ?? token
        let (data, response) = try await URLSession.shared.data(for: request("/sub/\(enc)"))
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw FuyaoError.message("拉取节点失败：服务器返回 \(http.statusCode)")
        }
        guard let body = String(data: data, encoding: .utf8),
              let decoded = Store.decodeSubscriptionBody(body) else {
            throw FuyaoError.message("拉取节点失败：订阅内容没解析出节点")
        }
        return decoded
    }
}

// MARK: - 钥匙串（只存登录态，不存密码）

enum KeychainStore {
    private static let service = "com.shiluo.fuyaopro.session"
    private static let account = "fuyao-session"

    static func save(_ session: FuyaoSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load() -> FuyaoSession? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(FuyaoSession.self, from: data)
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Turnstile 人机验证组件

struct TurnstileView: UIViewRepresentable {
    @Binding var token: String
    @Binding var status: String
    var resetSignal: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "turnstile")
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        context.coordinator.webView = web
        context.coordinator.lastReset = resetSignal
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0;padding:0;background:transparent}#w{width:100%}</style>
        <script src="https://challenges.cloudflare.com/turnstile/v0/api.js?onload=onTsLoad&render=explicit" async defer></script>
        </head><body><div id="w"></div><script>
        var widgetId=null;
        function post(t){window.webkit.messageHandlers.turnstile.postMessage(t);}
        function onTsLoad(){
          try{
            widgetId=turnstile.render('#w',{sitekey:'\(FuyaoAPI.turnstileSiteKey)',theme:'dark',size:'flexible',
              callback:function(t){post({type:'token',token:t});},
              'expired-callback':function(){post({type:'expired'});},
              'error-callback':function(){post({type:'error'});}});
          }catch(e){post({type:'error'});}
        }
        function resetTs(){ if(widgetId!==null&&window.turnstile){ try{turnstile.reset(widgetId);}catch(e){} } }
        </script></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: FuyaoAPI.base + "/"))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastReset != resetSignal {
            context.coordinator.lastReset = resetSignal
            web.evaluateJavaScript("resetTs()", completionHandler: nil)
        }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var parent: TurnstileView
        weak var webView: WKWebView?
        var lastReset: Int = 0
        init(_ parent: TurnstileView) { self.parent = parent }

        func userContentController(_ controller: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let dict = message.body as? [String: Any],
                  let type = dict["type"] as? String else { return }
            DispatchQueue.main.async {
                switch type {
                case "token":
                    self.parent.token = (dict["token"] as? String) ?? ""
                    self.parent.status = self.parent.token.isEmpty ? "" : "人机验证已通过"
                case "expired":
                    self.parent.token = ""
                    self.parent.status = "人机验证已过期，请重新验证"
                default:
                    self.parent.token = ""
                    self.parent.status = "人机验证加载失败，可用下方网页登录"
                }
            }
        }
    }
}

// MARK: - 网页登录兜底（Turnstile 组件不可用时）

struct WebLoginView: View {
    @Environment(\.dismiss) private var dismiss
    var onCookie: (String) -> Void
    @State private var hint = "在网页里登录扶摇账号，登录成功后点右上角「我已登录」"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { dismiss() }
                    .font(.system(size: 13)).foregroundColor(FY.muted)
                Spacer()
                Text("网页登录").font(.system(size: 14, weight: .semibold)).foregroundColor(FY.text)
                Spacer()
                Button("我已登录") { checkCookie() }
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.accent)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Text(hint).font(.system(size: 11)).foregroundColor(FY.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.bottom, 8)
            WebPageView(url: URL(string: FuyaoAPI.base + "/")!)
        }
        .background(FY.bg)
    }

    private func checkCookie() {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            DispatchQueue.main.async {
                if let c = cookies.first(where: { $0.name == "fy_xb" && !$0.value.isEmpty }) {
                    onCookie(c.value)
                    dismiss()
                } else {
                    hint = "还没检测到登录态，请先在网页里完成登录再点「我已登录」"
                }
            }
        }
    }
}

private struct WebPageView: UIViewRepresentable {
    var url: URL
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
}

// MARK: - 解锁测试（同 Windows v1.5.4-1.5.8 口径）
//
// 经当前 VPN 隧道出口实测（iOS App 流量走系统隧道；规则模式下国内域名
// 直连、国外走节点，与 Windows 经本地代理的判定口径一致）。
// 能明确判定才报支持/不支持，判定不了报测试失败，绝不猜。
// URLSession 默认跟随重定向（Prime 307 / TikTok 302），首跳 Location
// 由 delegate 记录供 Netflix 判地区；TLS/超时/5xx 重试一次。

struct UnlockResult: Equatable {
    var status: String // supported / unsupported / failed
    var region: String
    var detail: String
    var at: Date
    var label: String {
        switch status {
        case "supported": return "支持"
        case "unsupported": return "不支持"
        default: return "测试失败"
        }
    }
}

struct UnlockService: Identifiable {
    let id: String
    let name: String
}

enum UnlockTester {
    static let services: [UnlockService] = [
        .init(id: "bilibili-cn", name: "哔哩哔哩大陆"),
        .init(id: "bilibili-hk", name: "哔哩哔哩港澳台"),
        .init(id: "bahamut", name: "Bahamut Anime"),
        .init(id: "chatgpt", name: "ChatGPT Web"),
        .init(id: "claude", name: "Claude"),
        .init(id: "disney", name: "Disney+"),
        .init(id: "gemini", name: "Gemini"),
        .init(id: "meta-ai", name: "Meta AI"),
        .init(id: "netflix", name: "Netflix"),
        .init(id: "prime", name: "Prime Video"),
        .init(id: "spotify", name: "Spotify"),
        .init(id: "tiktok", name: "TikTok"),
        .init(id: "youtube-premium", name: "YouTube Premium"),
    ]

    private static let blocked: [String: [String]] = [
        "chatgpt": ["CN", "HK", "MO", "RU", "BY", "IR", "KP", "CU", "SY"],
        "claude": ["CN", "HK", "MO", "RU", "BY", "IR", "KP", "CU", "SY", "VE"],
        "gemini": ["CN", "HK", "MO", "RU", "BY", "IR", "KP", "CU", "SY"],
        "disney": ["CN", "HK", "MO", "RU", "BY", "IR", "KP", "CU", "SY", "VE"],
        "spotify": ["CN", "RU", "BY", "IR", "KP", "CU", "SY"],
    ]
    private static let metaAIAllowed: Set<String> = Set(
        ("US CA AU NZ GB IE JP KR IN SG PH ID MY TH VN BR MX AR CL CO PE ZA NG KE EG PK BD NP LK AE SA QA KW IL TR " +
         "DE FR ES IT NL BE CH AT SE NO DK FI PL PT GR CZ RO HU UA RS HR BG SK SI LT LV EE IS LU MT CY")
            .split(separator: " ").map(String.init))

    private struct Resp {
        var status: Int
        var body: String
        var finalURL: String
        var firstLocation: String
    }

    private final class RedirectRecorder: NSObject, URLSessionTaskDelegate {
        var firstLocation = ""
        var hops = 0
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            hops += 1
            if firstLocation.isEmpty {
                firstLocation = response.value(forHTTPHeaderField: "Location") ?? ""
            }
            completionHandler(hops > 5 ? nil : request)
        }
    }

    private static func fetch(_ urlStr: String, headers: [String: String] = [:], timeout: Double = 10) async throws -> Resp {
        guard let url = URL(string: urlStr) else { throw FuyaoError.message("地址无效") }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
                     forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout + 5
        cfg.httpCookieStorage = nil
        let recorder = RedirectRecorder()
        let session = URLSession(configuration: cfg, delegate: recorder, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let body = String(data: data.prefix(400 * 1024), encoding: .utf8) ?? ""
        return Resp(status: http?.statusCode ?? 0, body: body,
                    finalURL: http?.url?.absoluteString ?? urlStr,
                    firstLocation: recorder.firstLocation)
    }

    private static func parseTrace(_ body: String) -> String {
        for line in body.split(separator: "\n") where line.hasPrefix("loc=") {
            let v = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            if v.count == 2 { return v }
        }
        return ""
    }

    private static func ok(_ region: String = "") -> UnlockResult {
        UnlockResult(status: "supported", region: region, detail: "", at: Date())
    }
    private static func no(_ region: String = "") -> UnlockResult {
        UnlockResult(status: "unsupported", region: region, detail: "", at: Date())
    }
    private static func fail(_ detail: String) -> UnlockResult {
        UnlockResult(status: "failed", region: "", detail: detail, at: Date())
    }

    private static func byLoc(loc: String, blockedList: [String], ownTrace: String?) async -> UnlockResult {
        var useLoc = loc
        if let ownTrace, let r = try? await fetch(ownTrace) {
            let own = parseTrace(r.body)
            if !own.isEmpty { useLoc = own }
        }
        if useLoc.isEmpty { return fail("拿不到出口地区") }
        return blockedList.contains(useLoc) ? no(useLoc) : ok(useLoc)
    }

    private static func regexFirst(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
    private static func contains(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func testOne(id: String, loc: String) async throws -> UnlockResult {
        switch id {
        case "bilibili-cn", "bilibili-hk":
            let avid = id == "bilibili-cn" ? "82846771&cid=141927292" : "50762636&cid=100279344"
            let ep = id == "bilibili-cn" ? "307247" : "183799"
            let r = try await fetch("https://api.bilibili.com/pgc/player/web/playurl?avid=\(avid)&qn=0&type=&otype=json&ep_id=\(ep)&fourk=1&fnver=0&fnval=16",
                                    headers: ["Referer": "https://www.bilibili.com/"])
            if let j = (try? JSONSerialization.jsonObject(with: Data(r.body.utf8))) as? [String: Any],
               let code = j["code"] as? Int {
                if code == 0 { return ok(id == "bilibili-cn" ? "CN" : "") }
                if code == -10403 { return no() }
                return fail("哔哩哔哩返回 code=\(code)")
            }
            return fail("哔哩哔哩响应无法判定 (HTTP \(r.status))")
        case "bahamut":
            let r = try await fetch("https://ani.gamer.com.tw/ajax/token.php?adID=89422&sn=14667",
                                    headers: ["Referer": "https://ani.gamer.com.tw/"])
            if r.body.contains("animeSn") { return ok("TW") }
            if contains("error|限制|地區", in: r.body) { return no(loc) }
            if r.status == 403 && !loc.isEmpty && loc != "TW" { return no(loc) }
            return fail("Bahamut 响应无法判定 (HTTP \(r.status))")
        case "chatgpt":
            return await byLoc(loc: loc, blockedList: blocked["chatgpt"] ?? [],
                               ownTrace: "https://chatgpt.com/cdn-cgi/trace")
        case "claude":
            return await byLoc(loc: loc, blockedList: blocked["claude"] ?? [],
                               ownTrace: "https://claude.ai/cdn-cgi/trace")
        case "disney":
            if !loc.isEmpty && (blocked["disney"] ?? []).contains(loc) { return no(loc) }
            let r = try await fetch("https://www.disneyplus.com/", headers: ["Accept-Language": "en-US"])
            if contains("not available in your (region|country)|unavailable in your region", in: r.body) { return no(loc) }
            if (200..<400).contains(r.status) && contains("disney", in: r.body) { return ok(loc) }
            return fail("Disney+ 响应无法判定 (HTTP \(r.status))")
        case "gemini":
            return await byLoc(loc: loc, blockedList: blocked["gemini"] ?? [], ownTrace: nil)
        case "meta-ai":
            if loc.isEmpty { return fail("拿不到出口地区") }
            return metaAIAllowed.contains(loc) ? ok(loc) : no(loc)
        case "netflix":
            let r = try await fetch("https://www.netflix.com/title/81215567",
                                    headers: ["Accept-Language": "en-US"])
            let regionRaw = regexFirst("^/([a-z]{2})(?:-[a-z]{2})?/", in: r.firstLocation)
                ?? regexFirst("netflix\\.com/([a-z]{2})(?:-[a-z]{2})?/", in: r.finalURL)
            let region = regionRaw?.uppercased() ?? ""
            if r.status == 404 { return no(region) }
            if r.status == 200 || (300..<400).contains(r.status) {
                return ok(region.isEmpty ? loc : region)
            }
            return fail("Netflix 响应无法判定 (HTTP \(r.status))")
        case "prime":
            let r = try await fetch("https://www.primevideo.com/", headers: ["Accept-Language": "en-US"])
            if let m = regexFirst("\"currentTerritory\"\\s*:\\s*\"([A-Z]{2})\"", in: r.body)
                ?? regexFirst("\"territory\"\\s*:\\s*\"([A-Z]{2})\"", in: r.body)
                ?? regexFirst("\"region\"\\s*:\\s*\"([A-Z]{2})\"", in: r.body) {
                return ok(m)
            }
            if contains("not available in your (region|country)|unavailable in your region", in: r.body) { return no(loc) }
            let host = URL(string: r.finalURL)?.host ?? ""
            if (200..<400).contains(r.status)
                && (contains("prime ?video", in: r.body) || contains("(^|\\.)(primevideo|amazon)\\.", in: host)) {
                return ok(loc)
            }
            return fail("Prime Video 响应无法判定 (HTTP \(r.status))")
        case "spotify":
            if let r = try? await fetch("https://www.spotify.com/api/content/v1/country-selector?format=json&platform=web"),
               let j = (try? JSONSerialization.jsonObject(with: Data(r.body.utf8))) as? [String: Any] {
                let cc = (j["country_code"] as? String) ?? (j["countryCode"] as? String)
                    ?? ((j["country"] as? [String: Any])?["code"] as? String) ?? ""
                if !cc.isEmpty {
                    return (blocked["spotify"] ?? []).contains(cc) ? no(cc) : ok(cc)
                }
            }
            return await byLoc(loc: loc, blockedList: blocked["spotify"] ?? [], ownTrace: nil)
        case "tiktok":
            let r = try await fetch("https://www.tiktok.com/", headers: ["Accept-Language": "en-US"])
            if let m = regexFirst("\"region\"\\s*:\\s*\"([A-Z]{2})\"", in: r.body)
                ?? regexFirst("\"countryCode\"\\s*:\\s*\"([A-Z]{2})\"", in: r.body) {
                return ok(m)
            }
            if contains("not available in your (region|country)|unavailable in your region", in: r.body) { return no(loc) }
            let host = URL(string: r.finalURL)?.host ?? ""
            if (200..<400).contains(r.status)
                && (contains("tiktok", in: r.body) || host.hasSuffix("tiktok.com")) {
                return ok(loc)
            }
            return fail("TikTok 响应无法判定 (HTTP \(r.status))")
        case "youtube-premium":
            var lastDetail = "YouTube 请求失败"
            // 真机 JP 节点两入口均 TLS 失败：三轮交替重试+更长超时，
            // 并发测完后 run() 还会单独重试一次；仍失败如实报失败不假支持。
            for (attempt, url) in ["https://www.youtube.com/premium",
                                   "https://music.youtube.com/premium",
                                   "https://www.youtube.com/premium"].enumerated() {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                do {
                    let r = try await fetch(url, headers: ["Accept-Language": "en-US", "Cookie": "CONSENT=YES+1"], timeout: 15)
                    if contains("Premium is not available in your country|not available in your country", in: r.body) {
                        return no(loc)
                    }
                    let gl = regexFirst("\"INNERTUBE_CONTEXT_GL\"\\s*:\\s*\"([A-Z]{2})\"", in: r.body)
                        ?? regexFirst("\"gl\"\\s*:\\s*\"([A-Z]{2})\"", in: r.body)
                    if r.status == 200 && contains("youtube", in: r.body) {
                        return ok(gl ?? loc)
                    }
                    lastDetail = "YouTube 响应无法判定 (HTTP \(r.status))"
                } catch {
                    lastDetail = cleanErr(error)
                }
            }
            return fail(lastDetail)
        default:
            return fail("未知服务")
        }
    }

    private static func cleanErr(_ e: Error) -> String {
        let m = e.localizedDescription
        if contains("timed out|超时", in: m) { return "请求超时" }
        if contains("SSL|TLS|certificate", in: m) { return "TLS 连接失败" }
        return String(m.prefix(80))
    }

    /// 跑全部或单个；onResult 逐项回调（主线程外调用，UI 侧自行切回）。
    /// 返回出口地区。并发 4，与 Windows 一致。
    static func run(onlyId: String? = nil,
                    onResult: @escaping (String, UnlockResult) -> Void) async -> String {
        var loc = ""
        if let r = try? await fetch("https://www.cloudflare.com/cdn-cgi/trace") {
            loc = parseTrace(r.body)
        }
        let list = onlyId == nil ? services : services.filter { $0.id == onlyId }
        var collected: [String: UnlockResult] = [:]
        let collectLock = NSLock()
        await withTaskGroup(of: Void.self) { group in
            var idx = 0
            func enqueue(_ g: inout TaskGroup<Void>) {
                guard idx < list.count else { return }
                let svc = list[idx]; idx += 1
                g.addTask {
                    var result: UnlockResult
                    do {
                        result = try await testOne(id: svc.id, loc: loc)
                    } catch {
                        // 超时/TLS 类重试一次，仍失败如实报测试失败
                        do { result = try await testOne(id: svc.id, loc: loc) }
                        catch { result = fail(cleanErr(error)) }
                    }
                    if result.status == "failed" && contains("HTTP 5\\d\\d", in: result.detail) {
                        if let retry = try? await testOne(id: svc.id, loc: loc) { result = retry }
                    }
                    collectLock.lock(); collected[svc.id] = result; collectLock.unlock()
                    onResult(svc.id, result)
                }
            }
            for _ in 0..<min(4, list.count) { enqueue(&group) }
            while await group.next() != nil { enqueue(&group) }
        }
        // YouTube 并发时 TLS 易被节点/服务端掐：全量测完后单独重试一次（无并发竞争）
        if onlyId == nil, collected["youtube-premium"]?.status == "failed" {
            if let retry = try? await testOne(id: "youtube-premium", loc: loc) {
                onResult("youtube-premium", retry)
            }
        }
        return loc
    }
}
