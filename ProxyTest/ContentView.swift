import SwiftUI
import NetworkExtension
import UIKit

// MARK: - 数据模型

struct NodeItem: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var proto: String
    var address: String
    var raw: String
    var recognized: Bool
    var source: String? = nil // 来源订阅链接，手动导入为 nil
}

final class Store: ObservableObject {
    @Published var nodes: [NodeItem] = []
    @Published var selectedID: String = ""
    @Published var subscriptions: [String] = []
    @Published var mode: String = "rule" // global / rule / direct

    private let d = UserDefaults.standard

    init() {
        if let data = d.data(forKey: "nodes.v1"),
           let list = try? JSONDecoder().decode([NodeItem].self, from: data) {
            nodes = list
        }
        // 基础版不预置示例节点：登录扶摇账号自动拉，或手动导入
        nodes.removeAll { $0.id.hasPrefix("ex-") && $0.raw.isEmpty }
        selectedID = d.string(forKey: "selectedID") ?? (nodes.first?.id ?? "")
        subscriptions = d.stringArray(forKey: "subscriptions") ?? []
        mode = d.string(forKey: "mode") ?? "rule"
    }

    static var examples: [NodeItem] {
        [
            NodeItem(id: "ex-jp-hy2", name: "日本 · 东京", proto: "Hysteria2",
                     address: "jp.shiluo.net:443", raw: "", recognized: true),
            NodeItem(id: "ex-jp-tcp", name: "日本 · TCP备用", proto: "VLESS Reality",
                     address: "jp.shiluo.net:8443", raw: "", recognized: true),
            NodeItem(id: "ex-us-hy2", name: "美国 · 亚特兰大", proto: "Hysteria2",
                     address: "82.153.71.175", raw: "", recognized: true),
        ]
    }

    var selected: NodeItem? { nodes.first { $0.id == selectedID } }

    func saveNodes() {
        if let data = try? JSONEncoder().encode(nodes) { d.set(data, forKey: "nodes.v1") }
    }
    func select(_ n: NodeItem) {
        selectedID = n.id
        d.set(selectedID, forKey: "selectedID")
    }
    func deleteNode(_ n: NodeItem) {
        nodes.removeAll { $0.id == n.id }
        if selectedID == n.id { selectedID = nodes.first?.id ?? ""; d.set(selectedID, forKey: "selectedID") }
        saveNodes()
    }
    func addSubscription(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !subscriptions.contains(t) else { return }
        subscriptions.append(t)
        d.set(subscriptions, forKey: "subscriptions")
    }
    func deleteSubscription(_ s: String) {
        subscriptions.removeAll { $0 == s }
        d.set(subscriptions, forKey: "subscriptions")
    }
    func setMode(_ m: String) { mode = m; d.set(m, forKey: "mode") }
    /// 扶摇账号下发节点：整批替换，source 标记不含订阅链接
    func applyFuyaoNodes(_ text: String) -> String {
        let oldRaw = selected?.raw
        nodes.removeAll { $0.source == "fuyao-account" }
        let msg = importText(text, source: "fuyao-account")
        if let raw = oldRaw, !raw.isEmpty, let again = nodes.first(where: { $0.raw == raw }) {
            select(again)
        } else if let first = nodes.first(where: { $0.source == "fuyao-account" }) {
            select(first)
        }
        return msg
    }
    func clearFuyaoNodes() {
        nodes.removeAll { $0.source == "fuyao-account" }
        if selected == nil { selectedID = nodes.first?.id ?? ""; d.set(selectedID, forKey: "selectedID") }
        saveNodes()
    }
    func restoreExamples() {
        for ex in Store.examples where !nodes.contains(where: { $0.id == ex.id }) {
            nodes.append(ex)
        }
        saveNodes()
    }
    func clearNodes() {
        nodes = []; selectedID = ""
        d.set("", forKey: "selectedID"); saveNodes()
    }

    /// 导入多行文本，返回提示语。source 非空表示来自订阅拉取（只收已知协议、去重）
    func importText(_ text: String, source: String? = nil) -> String {
        let lines = text.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "没有可导入的内容" }
        var addedNodes = 0, addedSubs = 0, unknown = 0, dup = 0
        for line in lines {
            let lower = line.lowercased()
            if source == nil && (lower.hasPrefix("http://") || lower.hasPrefix("https://")) {
                let existed = subscriptions.contains(line)
                addSubscription(line)
                if !existed { addedSubs += 1 } else { dup += 1 }
            } else {
                if nodes.contains(where: { $0.raw == line && !$0.raw.isEmpty }) {
                    dup += 1
                    continue
                }
                var node = Store.parse(line)
                if source != nil && !node.recognized { continue }
                node.source = source
                nodes.append(node); addedNodes += 1
                if !node.recognized { unknown += 1 }
                if selectedID.isEmpty || selected == nil { select(node) }
            }
        }
        saveNodes()
        var parts: [String] = []
        if addedNodes > 0 { parts.append("导入节点 \(addedNodes) 个") }
        if addedSubs > 0 { parts.append("添加订阅 \(addedSubs) 条") }
        if unknown > 0 { parts.append("其中 \(unknown) 条格式未识别，已原样保存") }
        if dup > 0 { parts.append("\(dup) 条已存在，跳过") }
        if parts.isEmpty { return "没有新的可导入内容" }
        return parts.joined(separator: "，")
    }

    /// 拉取订阅并刷新节点：删掉该订阅旧节点，导入新一批
    func updateSubscription(_ sub: String) async -> String {
        guard let url = URL(string: sub) else { return "订阅链接格式不对" }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("v2rayNG/1.8.5", forHTTPHeaderField: "User-Agent")
        let body: String
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return "订阅更新失败：服务器返回 \(http.statusCode)"
            }
            guard let text = String(data: data, encoding: .utf8) else {
                return "订阅更新失败：内容不是文本"
            }
            body = text
        } catch {
            return "订阅更新失败：\(error.localizedDescription)"
        }
        guard let decoded = Store.decodeSubscriptionBody(body) else {
            return "订阅更新失败：没解析出节点（可能是 Clash 格式订阅，暂不支持）"
        }
        let oldSelectedRaw = selected?.raw
        nodes.removeAll { $0.source == sub }
        let msg = importText(decoded, source: sub)
        // 选中节点还在就保持选中（按链接找回新 id）
        if let raw = oldSelectedRaw, !raw.isEmpty,
           let again = nodes.first(where: { $0.raw == raw }) {
            select(again)
        }
        return "订阅已更新，\(msg)"
    }

    /// 订阅内容解码：明文多行链接，或整体 base64
    static func decodeSubscriptionBody(_ body: String) -> String? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://") { return trimmed }
        var b64 = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .components(separatedBy: .whitespacesAndNewlines).joined()
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let text = String(data: data, encoding: .utf8),
              text.contains("://") else { return nil }
        return text
    }

    static func parse(_ raw: String) -> NodeItem {
        let schemes: [String: String] = [
            "hysteria2": "Hysteria2", "hy2": "Hysteria2", "vless": "VLESS",
            "trojan": "Trojan", "ss": "Shadowsocks", "vmess": "VMess",
            "socks": "SOCKS5", "socks5": "SOCKS5", "tuic": "TUIC",
        ]
        let id = UUID().uuidString
        guard let sep = raw.range(of: "://") else {
            return NodeItem(id: id, name: "未识别链接", proto: "未知",
                            address: String(raw.prefix(42)), raw: raw, recognized: false)
        }
        let scheme = String(raw[..<sep.lowerBound]).lowercased()
        guard let proto = schemes[scheme] else {
            return NodeItem(id: id, name: "未识别链接", proto: "未知",
                            address: String(raw.prefix(42)), raw: raw, recognized: false)
        }
        var name = ""
        if let hash = raw.firstIndex(of: "#") {
            let frag = String(raw[raw.index(after: hash)...])
            name = frag.removingPercentEncoding ?? frag
        }
        var host = ""
        var port = ""
        if let comps = URLComponents(string: raw), let h = comps.host, !h.isEmpty {
            host = h
            if let p = comps.port { port = String(p) }
        } else {
            // ss:// 等 URLComponents 解析不了的，手工找 @host:port
            let body = String(raw[sep.upperBound...])
            let main = body.split(separator: "#").first.map(String.init) ?? body
            let afterAt = main.split(separator: "@").last.map(String.init) ?? main
            let hostPort = afterAt.split(separator: "/").first.map(String.init) ?? afterAt
            let hp = hostPort.split(separator: "?").first.map(String.init) ?? hostPort
            if let colon = hp.lastIndex(of: ":") {
                host = String(hp[..<colon])
                port = String(hp[hp.index(after: colon)...])
            } else { host = hp }
        }
        if name.isEmpty { name = host.isEmpty ? proto + " 节点" : host }
        let address = port.isEmpty ? host : "\(host):\(port)"
        return NodeItem(id: id, name: name, proto: proto,
                        address: address.isEmpty ? String(raw.prefix(42)) : address,
                        raw: raw, recognized: true)
    }
}

// MARK: - VPN

final class VPNManager: ObservableObject {
    @Published var status: NEVPNStatus = .invalid
    @Published var message: String = ""
    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?

    var isOn: Bool { status == .connected || status == .connecting || status == .reasserting }
    var statusText: String {
        switch status {
        case .invalid: return "无配置"
        case .disconnected: return "未连接"
        case .connecting: return "连接中…"
        case .connected: return "已连接"
        case .reasserting: return "重连中…"
        case .disconnecting: return "断开中…"
        @unknown default: return "未知"
        }
    }

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        load()
    }

    private func refresh() { status = manager?.connection.status ?? .invalid }

    /// 只认自己的 VPN 配置，别拿到小火箭等其他 App 的（Pro 版踩过的坑）
    static func ownManager(_ managers: [NETunnelProviderManager]?) -> NETunnelProviderManager? {
        managers?.first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == "com.shiluo.fuyao.tunnel"
        }
    }

    func load() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            DispatchQueue.main.async {
                self?.manager = VPNManager.ownManager(managers)
                self?.refresh()
            }
        }
    }

    /// 连接后问隧道扩展要 stage/error，失败原因直接报给用户
    func checkTunnelError() {
        guard let session = manager?.connection as? NETunnelProviderSession else { return }
        try? session.sendProviderMessage(Data("status".utf8)) { [weak self] data in
            guard let data, let text = String(data: data, encoding: .utf8),
                  text.contains("error=") else { return }
            DispatchQueue.main.async { self?.message = "隧道错误 \(text)" }
        }
    }

    func toggle(node: NodeItem?, mode: String) {
        if isOn {
            manager?.connection.stopVPNTunnel()
            message = "已断开"
            return
        }
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.message = "读取配置失败：\(error.localizedDescription)"
                    return
                }
                guard let node, !node.raw.isEmpty,
                      let config = SingBoxConfig.makeConfig(rawLink: node.raw, mode: mode) else {
                    self.message = "先导入并选中一个支持的节点（Hy2/VLESS/Trojan/SS）"
                    return
                }
                let m = VPNManager.ownManager(managers) ?? NETunnelProviderManager()
                let proto = NETunnelProviderProtocol()
                proto.providerBundleIdentifier = "com.shiluo.fuyao.tunnel"
                proto.serverAddress = node.address
                proto.providerConfiguration = ["config": config, "nodeName": node.name]
                m.protocolConfiguration = proto
                m.localizedDescription = "扶摇"
                m.isEnabled = true
                self.manager = m
                m.saveToPreferences { [weak self] saveError in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if let saveError {
                            self.message = "保存失败：\(saveError.localizedDescription)"
                            return
                        }
                        m.loadFromPreferences { [weak self] _ in
                            DispatchQueue.main.async {
                                do {
                                    try m.connection.startVPNTunnel()
                                    self?.message = "正在连接「\(node.name)」"
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self?.checkTunnelError() }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 9) { self?.checkTunnelError() }
                                } catch {
                                    self?.message = "连接失败：\(error.localizedDescription)"
                                }
                                self?.refresh()
                            }
                        }
                    }
                }
            }
        }
    }

    func deleteConfig() {
        manager?.connection.stopVPNTunnel()
        manager?.removeFromPreferences { [weak self] error in
            DispatchQueue.main.async {
                if let error {
                    self?.message = "删除失败：\(error.localizedDescription)"
                } else {
                    self?.message = "已删除 VPN 配置"
                    self?.manager = nil
                    self?.refresh()
                }
            }
        }
    }
}

// MARK: - 界面

private let bgColor = Color(red: 0.957, green: 0.945, blue: 0.918) // #f4f1ea
private let orangeColor = Color(red: 0.851, green: 0.604, blue: 0.169)
private let redColor = Color(red: 0.753, green: 0.224, blue: 0.169)
private let grayColor = Color(red: 0.604, green: 0.584, blue: 0.541)

enum Tab: String, CaseIterable {
    case nodes = "节点", subs = "订阅", rules = "规则", settings = "设置"
    var icon: String {
        switch self {
        case .nodes: return "square.grid.2x2"
        case .subs: return "tray.full"
        case .rules: return "list.bullet.rectangle"
        case .settings: return "gearshape"
        }
    }
}


// MARK: - 液态玻璃

extension View {
    /// 液态玻璃卡片：iOS 26+ 用 glassEffect，低版本回退毛玻璃材质。
    /// strong=true 用于导航/连接卡/按钮：带白色 tint 和高光描边，玻璃感更明显；
    /// 普通卡片只带淡淡 tint，保证文字可读。
    func glassCard(cornerRadius: CGFloat = 20, strong: Bool = false) -> some View {
        modifier(GlassCard(cornerRadius: cornerRadius, strong: strong))
    }
}

struct GlassCard: ViewModifier {
    var cornerRadius: CGFloat
    var strong: Bool = false

    private var highlight: LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(strong ? 0.95 : 0.65),
                     Color.white.opacity(strong ? 0.25 : 0.15)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.tint(Color.white.opacity(strong ? 0.32 : 0.18)),
                             in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(highlight, lineWidth: strong ? 1.2 : 1))
                .shadow(color: .black.opacity(strong ? 0.10 : 0.05),
                        radius: strong ? 12 : 6, y: strong ? 4 : 2)
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    @ViewBuilder
    private func fallback(_ content: Content) -> some View {
        if true {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.white.opacity(strong ? 0.28 : 0.14)))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(highlight, lineWidth: strong ? 1.2 : 1))
                .shadow(color: .black.opacity(strong ? 0.10 : 0.05),
                        radius: strong ? 12 : 6, y: strong ? 4 : 2)
        }
    }
}

/// 背景淡光晕：给液态玻璃一点可折射的颜色，保持克制
struct AmbientGlow: View {
    var body: some View {
        ZStack {
            bgColor
            Circle()
                .fill(Color(red: 0.98, green: 0.76, blue: 0.45).opacity(0.38))
                .frame(width: 340, height: 340)
                .blur(radius: 90)
                .offset(x: 150, y: -300)
            Circle()
                .fill(Color(red: 0.55, green: 0.78, blue: 0.66).opacity(0.30))
                .frame(width: 320, height: 320)
                .blur(radius: 95)
                .offset(x: -160, y: 320)
            Circle()
                .fill(Color(red: 0.62, green: 0.72, blue: 0.92).opacity(0.22))
                .frame(width: 260, height: 260)
                .blur(radius: 90)
                .offset(x: 170, y: 260)
        }
        .ignoresSafeArea()
    }
}

struct ContentView: View {
    @StateObject private var store = Store()
    @StateObject private var vpn = VPNManager()
    @State private var tab: Tab = .nodes
    @State private var search = ""
    @State private var showImport = false
    @State private var toast = ""
    @State private var qrDisplay: QRDisplayItem?
    @State private var updatingSub: String?
    @State private var session: FuyaoSession?
    @State private var showLogin = false
    @State private var refreshingAccount = false

    var body: some View {
        ZStack {
            AmbientGlow()
            VStack(spacing: 0) {
                header
                Group {
                    switch tab {
                    case .nodes: nodesPage
                    case .subs: subsPage
                    case .rules: rulesPage
                    case .settings: settingsPage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            // 底部导航悬浮在内容之上，滚动时卡片从玻璃下透出
            VStack {
                Spacer()
                tabBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }

            if !toast.isEmpty {
                VStack {
                    Spacer()
                    Text(toast).font(.system(size: 12))
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Color.black.opacity(0.82))
                        .foregroundColor(.white).cornerRadius(999)
                        .padding(.bottom, 86)
                }
                .transition(.opacity)
            }
        }
        .sheet(isPresented: $showImport) {
            ImportView { text in
                showToast(store.importText(text))
            }
        }
        .sheet(item: $qrDisplay) { item in
            QRDisplayView(item: item)
        }
        .sheet(isPresented: $showLogin) {
            LoginView { newSession in
                session = newSession
                KeychainStore.save(newSession)
                refreshAccount(showResult: true)
            }
        }
        .onAppear {
            if session == nil, let saved = KeychainStore.load() {
                session = saved
                refreshAccount(showResult: false)
            }
        }
        .onChange(of: vpn.message) { msg in
            if !msg.isEmpty { showToast(msg) }
        }
    }

    private func showToast(_ s: String) {
        withAnimation { toast = s }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
            withAnimation { if toast == s { toast = "" } }
        }
    }

    private var header: some View {
        HStack {
            Button {
                vpn.load()
                showToast("状态已刷新：\(vpn.statusText)")
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 14, weight: .semibold)).foregroundColor(redColor)
                    .frame(width: 36, height: 36).glassCard(cornerRadius: 18, strong: true)
                    .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
            }
            Spacer()
            Text(tab.rawValue).font(.system(size: 16, weight: .semibold))
            Spacer()
            Button { showImport = true } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold)).foregroundColor(redColor)
                    .frame(width: 36, height: 36).glassCard(cornerRadius: 18, strong: true)
                    .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
            }
        }
        .padding(.bottom, 12)
    }

    // 节点页
    private var filteredNodes: [NodeItem] {
        if search.isEmpty { return store.nodes }
        return store.nodes.filter {
            $0.name.localizedCaseInsensitiveContains(search) ||
            $0.address.localizedCaseInsensitiveContains(search) ||
            $0.proto.localizedCaseInsensitiveContains(search)
        }
    }

    private var nodesPage: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 9) {
                accountCard
                // 连接卡
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vpn.statusText).font(.system(size: 14, weight: .semibold))
                        Text(store.selected.map { "当前：\($0.name)" } ?? "未选择节点")
                            .font(.system(size: 11)).foregroundColor(grayColor)
                        Text("sing-box 引擎 · 登录后选节点一键连接")
                            .font(.system(size: 11)).foregroundColor(orangeColor)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { vpn.isOn },
                        set: { _ in vpn.toggle(node: store.selected, mode: store.mode) }
                    ))
                    .labelsHidden()
                    .tint(.green)
                }
                .padding(14).glassCard(strong: true)

                // 搜索
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundColor(grayColor)
                    TextField("搜索节点", text: $search).font(.system(size: 13))
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundColor(grayColor)
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Color(red: 0.914, green: 0.898, blue: 0.859)).cornerRadius(999)

                if filteredNodes.isEmpty {
                    VStack(spacing: 6) {
                        Text("还没有节点").font(.system(size: 14, weight: .semibold))
                        Text("先登录扶摇账号自动拉节点，或点右上角 + 手动导入").font(.system(size: 11)).foregroundColor(grayColor)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 28)
                    .glassCard()
                }

                ForEach(filteredNodes) { node in
                    nodeCard(node)
                }

                Text("长按节点可删除 · 扶摇节点登录后自动更新")
                    .font(.system(size: 11)).foregroundColor(grayColor)
                    .padding(.top, 2).padding(.bottom, 86)
            }
        }
    }

    private var accountCard: some View {
        Group {
            if let user = session?.user {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(user.email).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text("\(user.planLabel ?? "扶摇套餐") · 剩余 \(String(format: "%.1f", user.trafficLeftGb))/\(String(format: "%.0f", user.trafficTotalGb)) GB")
                            .font(.system(size: 11)).foregroundColor(grayColor)
                        Text("到期 \(user.expiryText)").font(.system(size: 11)).foregroundColor(orangeColor)
                    }
                    Spacer()
                    Button { refreshAccount(showResult: true) } label: {
                        if refreshingAccount { ProgressView().scaleEffect(0.8) }
                        else { Image(systemName: "arrow.clockwise").font(.system(size: 14)) }
                    }
                    .foregroundColor(redColor).disabled(refreshingAccount)
                    Button("退出") { logout() }
                        .font(.system(size: 12, weight: .semibold)).foregroundColor(grayColor)
                }
                .padding(14).glassCard(strong: true)
            } else {
                Button { showLogin = true } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("登录扶摇账号").font(.system(size: 14, weight: .semibold)).foregroundColor(.primary)
                            Text("登录后自动拉节点，选一个就能连").font(.system(size: 11)).foregroundColor(grayColor)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 12)).foregroundColor(grayColor)
                    }
                    .padding(14).glassCard(strong: true)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func refreshAccount(showResult: Bool) {
        guard let current = session, !refreshingAccount else { return }
        refreshingAccount = true
        Task {
            do {
                var updated = current
                if let fresh = try await FuyaoAPI.me(cookieHeader: current.cookieHeader) {
                    updated.user = fresh
                }
                let text = try await FuyaoAPI.fetchSubscriptionText(subToken: updated.user.subToken)
                await MainActor.run {
                    session = updated
                    KeychainStore.save(updated)
                    let msg = store.applyFuyaoNodes(text)
                    refreshingAccount = false
                    if showResult { showToast("节点已更新，\(msg)") }
                }
            } catch {
                await MainActor.run {
                    refreshingAccount = false
                    if showResult { showToast(error.localizedDescription) }
                }
            }
        }
    }

    private func logout() {
        session = nil
        KeychainStore.clear()
        store.clearFuyaoNodes()
        showToast("已退出登录")
    }

    private func nodeCard(_ node: NodeItem) -> some View {
        let selected = node.id == store.selectedID
        return Button { store.select(node) } label: {
            HStack(spacing: 12) {
                Text(iconText(node))
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(Color(red: 0.953, green: 0.937, blue: 0.894))
                    .cornerRadius(12).foregroundColor(.primary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name).font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.primary).lineLimit(1)
                    Text("\(node.proto) · \(node.address)")
                        .font(.system(size: 12)).foregroundColor(orangeColor).lineLimit(1)
                    Text(node.recognized
                         ? (node.source == "fuyao-account" ? "扶摇账号下发" : (node.source.map { "来自订阅 · \(hostOf($0))" } ?? "延迟 -- ms"))
                         : "格式未识别，已原样保存")
                        .font(.system(size: 11)).foregroundColor(grayColor).lineLimit(1)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                        .foregroundColor(redColor)
                } else {
                    Image(systemName: "chevron.right").font(.system(size: 12))
                        .foregroundColor(Color(red: 0.788, green: 0.769, blue: 0.722))
                }
            }
            .padding(12)
            .glassCard()
            .overlay(RoundedRectangle(cornerRadius: 20)
                .stroke(selected ? redColor : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { store.select(node) } label: { Label("设为当前节点", systemImage: "checkmark") }
            if !node.raw.isEmpty && node.source != "fuyao-account" {
                Button {
                    qrDisplay = QRDisplayItem(title: node.name, content: node.raw)
                } label: { Label("显示二维码", systemImage: "qrcode") }
                Button {
                    UIPasteboard.general.string = node.raw
                    showToast("节点链接已复制")
                } label: { Label("复制链接", systemImage: "doc.on.doc") }
            }
            Button(role: .destructive) {
                store.deleteNode(node)
                showToast("已删除「\(node.name)」")
            } label: { Label("删除节点", systemImage: "trash") }
        }
    }

    private func iconText(_ node: NodeItem) -> String {
        if node.name.contains("日本") { return "JP" }
        if node.name.contains("美国") { return "US" }
        if node.name.contains("香港") { return "HK" }
        if node.name.contains("新加坡") { return "SG" }
        return String(node.proto.prefix(2)).uppercased()
    }

    // 订阅页
    @State private var newSub = ""
    private var subsPage: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 9) {
                HStack(spacing: 8) {
                    TextField("粘贴订阅链接 https://…", text: $newSub)
                        .font(.system(size: 13)).autocapitalization(.none).disableAutocorrection(true)
                    Button("添加") {
                        let t = newSub.trimmingCharacters(in: .whitespaces)
                        if t.isEmpty { showToast("先粘贴订阅链接") }
                        else { store.addSubscription(t); newSub = ""; showToast("订阅已添加") }
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(redColor)
                }
                .padding(14).glassCard()

                HStack(spacing: 9) {
                    Button { showImport = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "qrcode.viewfinder").font(.system(size: 14))
                            Text("扫码添加").font(.system(size: 13, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .glassCard(strong: true).foregroundColor(redColor)
                    }
                    if !store.subscriptions.isEmpty {
                        Button { updateAllSubs() } label: {
                            HStack(spacing: 6) {
                                if updatingSub != nil {
                                    ProgressView().scaleEffect(0.8)
                                } else {
                                    Image(systemName: "arrow.clockwise").font(.system(size: 14))
                                }
                                Text("全部更新").font(.system(size: 13, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .glassCard(strong: true).foregroundColor(redColor)
                        }
                        .disabled(updatingSub != nil)
                    }
                }

                if store.subscriptions.isEmpty {
                    VStack(spacing: 6) {
                        Text("还没有订阅").font(.system(size: 14, weight: .semibold))
                        Text("粘贴或扫码添加，点更新拉取节点")
                            .font(.system(size: 11)).foregroundColor(grayColor)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 28)
                    .glassCard()
                }

                ForEach(store.subscriptions, id: \.self) { sub in
                    HStack(spacing: 12) {
                        Image(systemName: "link").font(.system(size: 14))
                            .frame(width: 44, height: 44)
                            .background(Color(red: 0.933, green: 0.965, blue: 0.933))
                            .cornerRadius(12)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(hostOf(sub)).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Text(sub).font(.system(size: 12)).foregroundColor(orangeColor).lineLimit(1)
                            Text("点卡片看二维码，点右侧按钮更新")
                                .font(.system(size: 11)).foregroundColor(grayColor)
                        }
                        Spacer()
                        Button {
                            qrDisplay = QRDisplayItem(title: "订阅 · \(hostOf(sub))", content: sub)
                        } label: {
                            Image(systemName: "qrcode").font(.system(size: 16)).foregroundColor(grayColor)
                        }
                        Button { updateSub(sub) } label: {
                            if updatingSub == sub {
                                ProgressView().scaleEffect(0.8)
                            } else {
                                Image(systemName: "arrow.clockwise").font(.system(size: 14)).foregroundColor(grayColor)
                            }
                        }
                        .disabled(updatingSub != nil)
                    }
                    .padding(12).glassCard()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        qrDisplay = QRDisplayItem(title: "订阅 · \(hostOf(sub))", content: sub)
                    }
                    .contextMenu {
                        Button { updateSub(sub) } label: { Label("更新订阅", systemImage: "arrow.clockwise") }
                        Button {
                            qrDisplay = QRDisplayItem(title: "订阅 · \(hostOf(sub))", content: sub)
                        } label: { Label("显示二维码", systemImage: "qrcode") }
                        Button {
                            UIPasteboard.general.string = sub
                            showToast("订阅链接已复制")
                        } label: { Label("复制链接", systemImage: "doc.on.doc") }
                        Button(role: .destructive) {
                            store.deleteSubscription(sub)
                            showToast("订阅已删除（已导入的节点保留）")
                        } label: { Label("删除订阅", systemImage: "trash") }
                    }
                }
            }
            .padding(.bottom, 86)
        }
    }

    private func hostOf(_ s: String) -> String {
        URLComponents(string: s)?.host ?? "订阅"
    }

    private func updateSub(_ sub: String) {
        guard updatingSub == nil else { return }
        updatingSub = sub
        Task {
            let msg = await store.updateSubscription(sub)
            await MainActor.run {
                updatingSub = nil
                showToast(msg)
            }
        }
    }

    private func updateAllSubs() {
        guard updatingSub == nil, !store.subscriptions.isEmpty else { return }
        updatingSub = "__all__"
        Task {
            var msgs: [String] = []
            for sub in store.subscriptions {
                msgs.append(await store.updateSubscription(sub))
            }
            await MainActor.run {
                updatingSub = nil
                showToast(msgs.joined(separator: "；"))
            }
        }
    }

    // 规则页
    @AppStorage("rule.cnDirect") private var cnDirect = true
    @AppStorage("rule.globalProxy") private var globalProxy = true
    @AppStorage("rule.adBlock") private var adBlock = false

    private var rulesPage: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 9) {
                ForEach([("global", "全局代理", "所有流量走当前节点"),
                         ("rule", "规则分流", "国内直连，国外走节点"),
                         ("direct", "全部直连", "不走节点")], id: \.0) { item in
                    Button { store.setMode(item.0); showToast("已切换：\(item.1)") } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.1).font(.system(size: 14, weight: .semibold)).foregroundColor(.primary)
                                Text(item.2).font(.system(size: 11)).foregroundColor(grayColor)
                            }
                            Spacer()
                            if store.mode == item.0 {
                                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                                    .foregroundColor(redColor)
                            }
                        }
                        .padding(14).glassCard()
                        .overlay(RoundedRectangle(cornerRadius: 20)
                            .stroke(store.mode == item.0 ? redColor : Color.clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }

                ruleToggle("国内直连", "大陆域名/IP 不走节点", $cnDirect)
                ruleToggle("国外代理", "境外流量走当前节点", $globalProxy)
                ruleToggle("广告拦截", "拦截常见广告域名", $adBlock)

                Text("规则随连接配置一同下发引擎")
                    .font(.system(size: 11)).foregroundColor(grayColor).padding(.top, 2)
            }
            .padding(.bottom, 86)
        }
    }

    private func ruleToggle(_ title: String, _ sub: String, _ binding: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(sub).font(.system(size: 11)).foregroundColor(grayColor)
            }
            Spacer()
            Toggle("", isOn: binding).labelsHidden().tint(.green)
        }
        .padding(14).glassCard()
    }

    // 设置页
    private var settingsPage: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 9) {
                settingRow("版本", "扶摇基础版 1.0.0（sing-box 引擎）") { showToast("登录拉节点 + 一键连接") }
                settingRow("VPN 状态", vpn.statusText) { vpn.load(); showToast("状态已刷新") }
                settingRow("删除 VPN 配置", "断开并移除系统里的配置") { vpn.deleteConfig() }
                settingRow("扶摇官网", "fuyao888.top · 开通/续费套餐") {
                    if let url = URL(string: "https://fuyao888.top") { UIApplication.shared.open(url) }
                }
                settingRow("清空全部节点", "删除本机保存的节点列表") {
                    store.clearNodes(); showToast("节点已清空")
                }
                settingRow("关于", "节点只保存在本机，不上传") {
                    showToast("导入的链接只存本机")
                }
            }
            .padding(.bottom, 86)
        }
    }

    private func settingRow(_ title: String, _ sub: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundColor(.primary)
                    Text(sub).font(.system(size: 12)).foregroundColor(orangeColor)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12))
                    .foregroundColor(Color(red: 0.788, green: 0.769, blue: 0.722))
            }
            .padding(14).glassCard()
        }
        .buttonStyle(.plain)
    }

    // 底部胶囊导航
    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button { tab = t } label: {
                    VStack(spacing: 2) {
                        Image(systemName: t.icon).font(.system(size: 16))
                        Text(t.rawValue).font(.system(size: 10))
                    }
                    .foregroundColor(tab == t ? redColor : Color.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(tab == t ? Color(red: 0.925, green: 0.906, blue: 0.867) : Color.clear)
                    .cornerRadius(999)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .glassCard(cornerRadius: 999, strong: true)
        .padding(.top, 10)
    }
}

// MARK: - 导入

struct ImportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var showScanner = false
    @State private var hint = ""
    var onImport: (String) -> Void

    var body: some View {
        ZStack {
            AmbientGlow()
            VStack(spacing: 12) {
                HStack {
                    Button("取消") { dismiss() }
                        .font(.system(size: 13)).foregroundColor(grayColor)
                    Spacer()
                    Text("导入节点").font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button("导入") {
                        onImport(text)
                        dismiss()
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(redColor)
                }
                Text("粘贴节点链接（hysteria2://、vless://、trojan://、ss:// 等）或订阅链接，一行一个；也可以扫二维码或从相册识别。只保存在本机。")
                    .font(.system(size: 11)).foregroundColor(grayColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 9) {
                    Button { showScanner = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "qrcode.viewfinder").font(.system(size: 14))
                            Text("扫码导入").font(.system(size: 13, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .glassCard(strong: true).foregroundColor(redColor)
                    }
                    PhotoQRButton { codes in
                        if codes.isEmpty {
                            hint = "这张图里没识别到二维码，换一张清晰的试试"
                        } else {
                            onImport(codes.joined(separator: "\n"))
                            dismiss()
                        }
                    }
                }
                if !hint.isEmpty {
                    Text(hint).font(.system(size: 11)).foregroundColor(redColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                TextEditor(text: $text)
                    .font(.system(size: 13))
                    .frame(minHeight: 180)
                    .padding(8)
                    .glassCard()
                    .autocapitalization(.none).disableAutocorrection(true)
                Button {
                    if let s = UIPasteboard.general.string { text = s }
                } label: {
                    Text("从剪贴板粘贴").font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .glassCard(strong: true).foregroundColor(redColor)
                }
                Spacer()
            }
            .padding(14)
        }
        .sheet(isPresented: $showScanner) {
            QRScannerView { code in
                onImport(code)
                dismiss()
            }
        }
    }
}

// MARK: - 扶摇登录

struct LoginView: View {
    @Environment(\.dismiss) private var dismiss
    var onLogin: (FuyaoSession) -> Void
    @State private var email = ""
    @State private var password = ""
    @State private var tsToken = ""
    @State private var tsStatus = ""
    @State private var tsReset = 0
    @State private var busy = false
    @State private var hint = ""
    @State private var showWebLogin = false

    var body: some View {
        ZStack {
            AmbientGlow()
            VStack(spacing: 12) {
                HStack {
                    Button("取消") { dismiss() }
                        .font(.system(size: 13)).foregroundColor(grayColor)
                    Spacer()
                    Text("登录扶摇").font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Color.clear.frame(width: 36, height: 1)
                }
                Text("用扶摇官网账号登录，节点自动下发，不用粘贴订阅链接。")
                    .font(.system(size: 11)).foregroundColor(grayColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TextField("邮箱", text: $email)
                    .font(.system(size: 14)).autocapitalization(.none).disableAutocorrection(true)
                    .keyboardType(.emailAddress).textContentType(.username)
                    .padding(14).glassCard()
                SecureField("密码", text: $password)
                    .font(.system(size: 14)).textContentType(.password)
                    .padding(14).glassCard()
                TurnstileView(token: $tsToken, status: $tsStatus, resetSignal: tsReset)
                    .frame(height: 70)
                if !tsStatus.isEmpty {
                    Text(tsStatus).font(.system(size: 11)).foregroundColor(grayColor)
                }
                if !hint.isEmpty {
                    Text(hint).font(.system(size: 12)).foregroundColor(redColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { doLogin() } label: {
                    HStack(spacing: 8) {
                        if busy { ProgressView().scaleEffect(0.85) }
                        Text(busy ? "登录中…" : "登录并拉节点")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .glassCard(strong: true).foregroundColor(redColor)
                }
                .disabled(busy)
                Button("人机验证出不来？用网页登录") { showWebLogin = true }
                    .font(.system(size: 12)).foregroundColor(grayColor)
                Spacer()
            }
            .padding(14)
        }
        .sheet(isPresented: $showWebLogin) {
            WebLoginView { cookie in
                Task {
                    do {
                        let s = try await FuyaoAPI.session(fromCookie: cookie)
                        await MainActor.run { onLogin(s); dismiss() }
                    } catch {
                        await MainActor.run { hint = error.localizedDescription }
                    }
                }
            }
        }
    }

    private func doLogin() {
        let e = email.trimmingCharacters(in: .whitespaces)
        guard !e.isEmpty, !password.isEmpty else { hint = "先填邮箱和密码"; return }
        guard !tsToken.isEmpty else { hint = "等上面人机验证通过再点登录，或用网页登录"; return }
        busy = true; hint = ""
        Task {
            do {
                let s = try await FuyaoAPI.login(email: e, password: password, turnstileToken: tsToken)
                await MainActor.run { busy = false; onLogin(s); dismiss() }
            } catch {
                await MainActor.run {
                    busy = false
                    hint = error.localizedDescription
                    tsToken = ""; tsReset += 1
                }
            }
        }
    }
}
