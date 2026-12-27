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
        req.setValue("Fuyao/1.0.0 (iOS)", forHTTPHeaderField: "User-Agent")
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

    static func login(email: String, password: String, turnstileToken: String) async throws -> FuyaoSession {
        var body: [String: Any] = ["email": email, "password": password]
        if !turnstileToken.isEmpty { body["turnstileToken"] = turnstileToken }
        let (data, response) = try await URLSession.shared.data(
            for: request("/api/login", method: "POST", jsonBody: body))
        guard let decoded = try? JSONDecoder().decode(LoginResponse.self, from: data) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw FuyaoError.message("登录失败：服务器返回异常（\(code)）")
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
    private static let service = "com.shiluo.fuyao.session"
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

// 基础版配色（米白底，与 ContentView 一致）
enum FY {
    static let bg = Color(red: 0.957, green: 0.945, blue: 0.918)
    static let text = Color.primary
    static let muted = Color(red: 0.604, green: 0.584, blue: 0.541)
    static let accent = Color(red: 0.753, green: 0.224, blue: 0.169)
}
