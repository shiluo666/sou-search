import SwiftUI
import Network
import NetworkExtension
import UIKit

// 扶摇 Pro 合一版一期（iOS）：登录扶摇账号自动下发节点、一键连接、节点测速排序、
// 自动选最快、规则/全局/直连、流量到期、日志；手动导入/订阅保留为备用。
// 视觉：深墨绿紧凑版，正文 13–14pt、标题不超过 15pt。

// MARK: - 主题（深墨绿，紧凑协调）

enum FY {
    static let bg = Color(red: 0.027, green: 0.075, blue: 0.059)        // #07130F
    static let panel = Color(red: 0.055, green: 0.141, blue: 0.106)     // #0E241B
    static let panel2 = Color(red: 0.071, green: 0.188, blue: 0.141)    // #123024
    static let line = Color.white.opacity(0.08)
    static let accent = Color(red: 0.184, green: 0.749, blue: 0.561)    // #2FBF8F
    static let accentSoft = Color(red: 0.494, green: 0.886, blue: 0.722)
    static let text = Color(red: 0.918, green: 0.961, blue: 0.937)      // #EAF5EF
    static let muted = Color(red: 0.576, green: 0.702, blue: 0.647)     // #93B3A5
    static let warn = Color(red: 0.910, green: 0.702, blue: 0.294)
    static let bad = Color(red: 0.878, green: 0.396, blue: 0.353)
}

extension View {
    func fyCard(cornerRadius: CGFloat = 14) -> some View {
        background(FY.panel, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(FY.line, lineWidth: 1))
    }
}

// MARK: - Logo（频道头像版，取 App 图标图，登录页与首页头共用）

struct FuyaoLogoView: View {
    var size: CGFloat
    var cornerRadius: CGFloat

    var body: some View {
        Group {
            if let img = Self.appIconImage {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Text("扶")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundColor(FY.bg)
                    .frame(width: size, height: size)
                    .background(FY.accent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }

    private static let appIconImage: UIImage? = {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let name = files.last else { return nil }
        for cand in [name + "@3x", name + "@2x", name] {
            if let path = Bundle.main.path(forResource: cand, ofType: "png"),
               let img = UIImage(contentsOfFile: path) {
                return img
            }
        }
        return UIImage(named: name)
    }()
}

struct FYBackground: View {
    var body: some View {
        ZStack {
            FY.bg
            Circle()
                .fill(FY.accent.opacity(0.16))
                .frame(width: 320, height: 320)
                .blur(radius: 100)
                .offset(x: 150, y: -320)
            Circle()
                .fill(FY.accent.opacity(0.08))
                .frame(width: 300, height: 300)
                .blur(radius: 110)
                .offset(x: -170, y: 340)
        }
        .ignoresSafeArea()
    }
}

// MARK: - 日志

struct LogEntry: Codable, Identifiable {
    var id = UUID()
    var time: Date
    var text: String
    var timeText: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: time)
    }
}

final class LogStore: ObservableObject {
    static let shared = LogStore()
    @Published var entries: [LogEntry] = []
    private let key = "logs.v1"
    private let d = UserDefaults.standard

    init() {
        if let data = d.data(forKey: key),
           let list = try? JSONDecoder().decode([LogEntry].self, from: data) {
            entries = list
        }
    }

    func add(_ text: String) {
        DispatchQueue.main.async {
            self.entries.insert(LogEntry(time: Date(), text: text), at: 0)
            if self.entries.count > 200 { self.entries = Array(self.entries.prefix(200)) }
            if let data = try? JSONEncoder().encode(self.entries) {
                self.d.set(data, forKey: self.key)
            }
        }
    }

    func clear() {
        entries = []
        d.removeObject(forKey: key)
    }

    var plainText: String {
        entries.reversed().map { "[\($0.timeText)] \($0.text)" }.joined(separator: "\n")
    }
}

// MARK: - 数据模型

struct NodeItem: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var proto: String
    var address: String
    var host: String
    var port: Int
    var raw: String
    var recognized: Bool
    var source: String? = nil // "fuyao"=账号下发；订阅链接=手动订阅；nil=手动导入

    var isFuyao: Bool { source == "fuyao" }
    var sourceLabel: String {
        if isFuyao { return "扶摇" }
        if source != nil { return "订阅" }
        return "手动"
    }
}

final class Store: ObservableObject {
    @Published var nodes: [NodeItem] = []
    @Published var selectedID: String = ""
    @Published var subscriptions: [String] = []
    @Published var mode: String = "rule" // global / rule / direct
    @Published var session: FuyaoSession?
    @Published var manualMode: Bool = false
    @Published var sessionExpired: Bool = false
    @Published var latencies: [String: Int] = [:]
    @Published var testingIDs: Set<String> = []
    @Published var isTestingAll: Bool = false
    @Published var autoFastest: Bool = false
    @Published var sortByLatency: Bool = false
    @Published var refreshing: Bool = false
    @Published var coreKind: CoreKind = CoreSelector.current

    private let d = UserDefaults.standard

    init() {
        if let data = d.data(forKey: "nodes.v2"),
           let list = try? JSONDecoder().decode([NodeItem].self, from: data) {
            nodes = list
        }
        selectedID = d.string(forKey: "selectedID") ?? (nodes.first?.id ?? "")
        subscriptions = d.stringArray(forKey: "subscriptions") ?? []
        mode = d.string(forKey: "mode") ?? "rule"
        manualMode = d.bool(forKey: "manualMode")
        autoFastest = d.bool(forKey: "autoFastest")
        sortByLatency = d.bool(forKey: "sortByLatency")
        session = KeychainStore.load()
    }

    var selected: NodeItem? { nodes.first { $0.id == selectedID } }
    var fuyaoCount: Int { nodes.filter { $0.isFuyao }.count }

    var displayNodes: [NodeItem] {
        guard sortByLatency else { return nodes }
        return nodes.sorted {
            let a = latencies[$0.id] ?? Int.max
            let b = latencies[$1.id] ?? Int.max
            if a != b { return a < b }
            return $0.name < $1.name
        }
    }

    func saveNodes() {
        if let data = try? JSONEncoder().encode(nodes) { d.set(data, forKey: "nodes.v2") }
    }
    func select(_ n: NodeItem) {
        selectedID = n.id
        d.set(selectedID, forKey: "selectedID")
    }
    func deleteNode(_ n: NodeItem) {
        nodes.removeAll { $0.id == n.id }
        latencies.removeValue(forKey: n.id)
        if selectedID == n.id {
            selectedID = nodes.first?.id ?? ""
            d.set(selectedID, forKey: "selectedID")
        }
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
    func setAutoFastest(_ v: Bool) { autoFastest = v; d.set(v, forKey: "autoFastest") }
    func setSortByLatency(_ v: Bool) { sortByLatency = v; d.set(v, forKey: "sortByLatency") }
    func setManualMode(_ v: Bool) { manualMode = v; d.set(v, forKey: "manualMode") }
    /// 内核选择持久化；不可用内核（mihomo 筹备中）不落盘、不切换
    func setCoreKind(_ k: CoreKind) {
        guard k.isAvailable else { return }
        coreKind = k
        CoreSelector.current = k
        LogStore.shared.add("内核已选择：\(k.displayName)")
    }
    func clearManualNodes() {
        nodes.removeAll { !$0.isFuyao }
        if selected == nil {
            selectedID = nodes.first?.id ?? ""
            d.set(selectedID, forKey: "selectedID")
        }
        saveNodes()
    }

    // MARK: 账号

    /// 登录成功后落盘并自动拉节点，返回提示语
    func applySession(_ s: FuyaoSession) async -> String {
        await MainActor.run {
            session = s
            sessionExpired = false
            setManualMode(false)
            KeychainStore.save(s)
        }
        LogStore.shared.add("登录成功：\(s.user.email)")
        return await refreshNodes()
    }

    /// 刷新账号信息（流量/到期）+ 节点，返回提示语
    func refreshAccountAndNodes() async -> String {
        guard let s = session else { return "还没登录" }
        await MainActor.run { refreshing = true }
        defer { Task { @MainActor in self.refreshing = false } }
        do {
            if let user = try await FuyaoAPI.me(cookieHeader: s.cookieHeader) {
                var updated = s
                updated.user = user
                updated.savedAt = Date()
                await MainActor.run {
                    session = updated
                    sessionExpired = false
                    KeychainStore.save(updated)
                }
            } else {
                await MainActor.run { sessionExpired = true }
                LogStore.shared.add("登录已失效，账号信息是上次缓存，请重新登录")
                return "登录已失效，请重新登录（节点先保留）"
            }
        } catch {
            LogStore.shared.add("刷新账号失败：\(error.localizedDescription)")
            return "刷新账号失败：\(error.localizedDescription)"
        }
        return await refreshNodes()
    }

    /// 只拉节点（登录后自动调用）
    func refreshNodes() async -> String {
        guard let s = session else { return "还没登录" }
        await MainActor.run { refreshing = true }
        defer { Task { @MainActor in self.refreshing = false } }
        do {
            let text = try await FuyaoAPI.fetchSubscriptionText(subToken: s.user.subToken)
            let count = await MainActor.run { replaceFuyaoNodes(text) }
            LogStore.shared.add("扶摇节点已更新：\(count) 个")
            return "节点已更新，共 \(count) 个"
        } catch {
            LogStore.shared.add("拉取节点失败：\(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    @discardableResult
    func replaceFuyaoNodes(_ text: String) -> Int {
        let oldSelectedRaw = selected?.raw
        var fresh: [NodeItem] = []
        var seen = Set<String>()
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let raw = line.trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty, !seen.contains(raw) else { continue }
            seen.insert(raw)
            var node = Store.parse(raw)
            guard node.recognized else { continue }
            node.source = "fuyao"
            fresh.append(node)
        }
        nodes.removeAll { $0.isFuyao }
        nodes = fresh + nodes
        if let raw = oldSelectedRaw, !raw.isEmpty,
           let again = nodes.first(where: { $0.raw == raw }) {
            select(again)
        } else if selected == nil, let first = nodes.first {
            select(first)
        }
        saveNodes()
        return fresh.count
    }

    func logout() {
        KeychainStore.clear()
        session = nil
        sessionExpired = false
        setManualMode(false)
        nodes.removeAll { $0.isFuyao }
        if selected == nil {
            selectedID = nodes.first?.id ?? ""
            d.set(selectedID, forKey: "selectedID")
        }
        saveNodes()
        LogStore.shared.add("已退出登录，扶摇节点已清除（手动节点保留）")
    }

    // MARK: 手动导入 / 订阅（备用）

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
        let msg = parts.isEmpty ? "没有新的可导入内容" : parts.joined(separator: "，")
        LogStore.shared.add(msg)
        return msg
    }

    func updateSubscription(_ sub: String) async -> String {
        guard let url = URL(string: sub) else { return "订阅链接格式不对" }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("FuyaoPro/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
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
        if let raw = oldSelectedRaw, !raw.isEmpty,
           let again = nodes.first(where: { $0.raw == raw }) {
            select(again)
        }
        return "订阅已更新，\(msg)"
    }

    static func decodeSubscriptionBody(_ body: String) -> String? {
        SubscriptionParser.decodeBody(body)
    }

    static func parse(_ raw: String) -> NodeItem {
        let m = SubscriptionParser.parseNode(raw)
        return NodeItem(id: UUID().uuidString, name: m.name, proto: m.proto,
                        address: m.address, host: m.host, port: m.port,
                        raw: raw, recognized: m.recognized)
    }

    // MARK: 测速（TCP 连接延迟；Hy2 是 UDP，同机同端口 TCP 延迟作线路参考）

    func testOne(_ node: NodeItem) async {
        guard node.recognized, !node.host.isEmpty, node.port > 0 else { return }
        await MainActor.run { testingIDs.insert(node.id) }
        let ms = await Store.tcpLatency(host: node.host, port: node.port)
        await MainActor.run {
            testingIDs.remove(node.id)
            if let ms { latencies[node.id] = ms } else { latencies.removeValue(forKey: node.id) }
        }
        LogStore.shared.add("测速「\(node.name)」：\(ms.map { "\($0) ms" } ?? "超时")")
    }

    /// 批量测速，返回最快节点（自动选最快开启时已选中它）
    func testAll() async -> NodeItem? {
        let targets = nodes.filter { $0.recognized && !$0.host.isEmpty }
        guard !targets.isEmpty else { return nil }
        await MainActor.run { isTestingAll = true }
        defer { Task { @MainActor in self.isTestingAll = false } }
        var index = 0
        while index < targets.count {
            let chunk = Array(targets[index..<min(index + 6, targets.count)])
            await withTaskGroup(of: Void.self) { group in
                for node in chunk {
                    group.addTask { await self.testOne(node) }
                }
            }
            index += chunk.count
        }
        let fastest = targets
            .compactMap { node in latencies[node.id].map { (node, $0) } }
            .min { $0.1 < $1.1 }?.0
        if let fastest {
            LogStore.shared.add("测速完成，最快「\(fastest.name)」\(latencies[fastest.id] ?? 0) ms")
            if autoFastest { select(fastest) }
        } else {
            LogStore.shared.add("测速完成：全部超时（检查网络，或节点端口不通）")
        }
        return fastest
    }

    static func physicalInterfaceType() -> NWInterface.InterfaceType {
        let monitor = NWPathMonitor()
        let path = monitor.currentPath
        monitor.cancel()
        if path.usesInterfaceType(.wifi) { return .wifi }
        if path.usesInterfaceType(.cellular) { return .cellular }
        if path.usesInterfaceType(.wiredEthernet) { return .wiredEthernet }
        return .other
    }

    static func tcpLatency(host: String, port: Int, timeout: Double = 3) async -> Int? {
        guard port > 0, port <= 65535, let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return nil
        }
        return await withCheckedContinuation { cont in
            let params = NWParameters.tcp
            // 强制走物理网卡直连测速，避免已开的其他 VPN 隧道本地应答出假延迟
            params.requiredInterfaceType = Store.physicalInterfaceType()
            params.prohibitExpensivePaths = false
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            let lock = NSLock()
            var finished = false
            let start = Date()
            func finish(_ value: Int?) {
                lock.lock()
                if finished { lock.unlock(); return }
                finished = true
                lock.unlock()
                conn.cancel()
                cont.resume(returning: value)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(Int(Date().timeIntervalSince(start) * 1000))
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                finish(nil)
            }
        }
    }
}

// MARK: - VPN

final class VPNManager: ObservableObject {
    @Published var status: NEVPNStatus = .invalid
    @Published var message: String = ""
    /// 点连接后立即置位，界面马上显示「连接中」，不等保存/启动回调
    @Published var pendingStart = false
    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?

    var isOn: Bool { pendingStart || status == .connected || status == .connecting || status == .reasserting }
    var statusText: String {
        if pendingStart && status != .connected { return "连接中…" }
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

    private func refresh() {
        let old = status
        status = manager?.connection.status ?? .invalid
        if old != status {
            LogStore.shared.add("VPN状态 \(old.rawValue)→\(status.rawValue)（\(statusText)）")
        }
        if status == .connected { pendingStart = false }
        if (old == .connecting || old == .reasserting) && status == .disconnected {
            pendingStart = false
            message = "连接失败，正在读取隧道错误…"
            // 读系统记录的断开错误：扩展失败时把 stage 写进 NSError 回传，
            // 进程已退出时这是唯一真实原因（不依赖 App Group）。
            if #available(iOS 16.0, *), let conn = manager?.connection {
                conn.fetchLastDisconnectError { [weak self] err in
                    DispatchQueue.main.async {
                        let sys = err.map { "系统断开错误 \(($0 as NSError).domain) code=\(($0 as NSError).code) \($0.localizedDescription)" }
                            ?? "系统无断开错误记录"
                        let hint = (err as NSError?)?.code == 12
                            ? "；扩展没被系统拉起，多半是签名证书/描述文件不带 Network Extension 能力，或签名时删了扩展/改了标识符"
                            : ""
                        let text = "连接失败：\(sys)\(hint)"
                        self?.message = text
                        LogStore.shared.add(text)
                    }
                }
            } else {
                fetchTunnelMessage { [weak self] text in
                    self?.message = text
                    LogStore.shared.add(text)
                }
            }
        }
    }

    /// 隧道扩展标识符必须跟随主 App 当前 bundleId：全能签重签会改 bundleId
    /// （扩展随之变成 <新id>.tunnel），写死 com.shiluo.fuyaopro.tunnel 时
    /// 系统找不到 provider，扩展根本不启动，只报 code=12 内部错误。
    static var appBundleID: String {
        Bundle.main.bundleIdentifier ?? "com.shiluo.fuyaopro"
    }
    static var providerBundleID: String {
        CoreSelector.current.providerBundleID(appBundleID: appBundleID)
    }

    static func ownManager(_ managers: [NETunnelProviderManager]?) -> NETunnelProviderManager? {
        // 只认自己的配置，绝不能拿 managers.first（可能是小火箭等其他 App 的 VPN）。
        // 旧版写死 id 的残留配置也接管过来，start 时会用动态 id 覆盖它。
        managers?.first {
            let pid = ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
            return CoreKind.isOwnProviderBundleID(pid, appBundleID: appBundleID)
                || (pid?.hasSuffix(".tunnel") == true && $0.localizedDescription == "扶摇Pro")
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

    func toggle(node: NodeItem?, mode: String) {
        if isOn { stop() } else { start(node: node, mode: mode) }
    }

    func stop() {
        pendingStart = false
        manager?.connection.stopVPNTunnel()
        message = "已断开"
        LogStore.shared.add("已断开连接")
    }

    /// 已连接时切换节点/模式：先断开再按新配置连
    func reconnect(node: NodeItem?, mode: String) {
        guard isOn else { return }
        manager?.connection.stopVPNTunnel()
        LogStore.shared.add("切换配置，正在重连…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.start(node: node, mode: mode)
        }
    }

    func start(node: NodeItem?, mode: String) {
        // 立即进入连接中状态，不等 loadAll/save/load 三段回调才动界面
        pendingStart = true
        if let node { message = "正在连接「\(node.name)」" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, self.pendingStart, self.status != .connected,
                  self.status != .connecting, self.status != .reasserting else { return }
            self.pendingStart = false
        }
        let proceed: ([NETunnelProviderManager]?) -> Void = { [weak self] managers in
            DispatchQueue.main.async {
                guard let self else { return }
                let engine = CoreEngines.current
                guard let node, !node.raw.isEmpty,
                      let plan = engine.makeLaunchPlan(node: NodeModel(item: node),
                                                       mode: RoutingMode(mode),
                                                       appBundleID: VPNManager.appBundleID) else {
                    self.pendingStart = false
                    self.message = "先登录拉节点，或手动导入并选中一个支持的节点（Hy2/VLESS/Trojan/SS）"
                    LogStore.shared.add(self.message)
                    return
                }
                let m = VPNManager.ownManager(managers) ?? NETunnelProviderManager()
                let proto = NETunnelProviderProtocol()
                proto.providerBundleIdentifier = plan.providerBundleID
                proto.serverAddress = plan.serverAddress
                proto.providerConfiguration = plan.providerConfiguration
                m.protocolConfiguration = proto
                m.localizedDescription = "扶摇Pro"
                m.isEnabled = true
                self.manager = m
                LogStore.shared.add("内核 \(plan.core.displayName)，App标识符 \(Bundle.main.bundleIdentifier ?? "?")，隧道标识符 \(plan.providerBundleID)")
                // 诊断信标（只报 bundleId 到自家服务器，区分扩展没拉起/拉起后死）
                if var comps = URLComponents(string: "https://status.shiluo.net/fuyao-beacon") {
                    comps.queryItems = [URLQueryItem(name: "src", value: "app"),
                                        URLQueryItem(name: "stage", value: "start"),
                                        URLQueryItem(name: "b", value: Bundle.main.bundleIdentifier ?? "?"),
                                        URLQueryItem(name: "core", value: plan.core.rawValue),
                                        URLQueryItem(name: "v", value: "1.2.0")]
                    if let url = comps.url {
                        var req = URLRequest(url: url, timeoutInterval: 5)
                        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                        URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
                    }
                }
                m.saveToPreferences { [weak self] saveError in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if let saveError {
                            self.pendingStart = false
                            self.message = "保存失败：\((saveError as NSError).domain) code=\((saveError as NSError).code) \(saveError.localizedDescription)"
                            LogStore.shared.add(self.message)
                            return
                        }
                        m.loadFromPreferences { [weak self] _ in
                            DispatchQueue.main.async {
                                do {
                                    try m.connection.startVPNTunnel()
                                    self?.pollTunnelStage()
                                    self?.message = "正在连接「\(node.name)」"
                                    LogStore.shared.add("连接「\(node.name)」（\(mode) 模式）")
                                } catch {
                                    self?.pendingStart = false
                                    self?.message = "启动失败：\((error as NSError).domain) code=\((error as NSError).code) \(error.localizedDescription)"
                                    LogStore.shared.add(self?.message ?? "连接失败")
                                }
                                self?.refresh()
                            }
                        }
                    }
                }
            }
        }
        if let cached = manager {
            proceed([cached])
        } else {
            NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
                DispatchQueue.main.async {
                    if let error {
                        self?.pendingStart = false
                        self?.message = "读取配置失败：\(error.localizedDescription)"
                        LogStore.shared.add(self?.message ?? "读取配置失败")
                        return
                    }
                    proceed(managers)
                }
            }
        }
    }

    private var pollCount = 0
    private var lastPollText = ""
    func pollTunnelStage() {
        pollCount = 0
        lastPollText = ""
        pollOnce()
    }
    private func pollOnce() {
        let live = manager?.connection.status ?? .invalid
        guard pollCount < 20, live == .connecting || live == .reasserting || pollCount == 0 else { return }
        pollCount += 1
        fetchTunnelMessage { [weak self] text in
            guard let self else { return }
            let combined = text
            if combined != self.lastPollText {
                self.lastPollText = combined
                LogStore.shared.add("隧道状态 \(combined)")
            }
            if combined.contains("error=") && !combined.contains("无响应") {
                self.message = "隧道错误：\(combined)"
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.pollOnce() }
        }
    }

    /// 向隧道扩展要最近一次错误（扩展 handleAppMessage 返回 lastError）
    func fetchTunnelMessage(_ done: @escaping (String) -> Void) {
        guard let session = manager?.connection as? NETunnelProviderSession else {
            done("还没有 VPN 配置，先连接一次")
            return
        }
        do {
            try session.sendProviderMessage(Data("status".utf8)) { data in
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                DispatchQueue.main.async {
                    // nil/空回复 = 扩展进程没在跑或已退出，不是“没有错误”
                    done(text.isEmpty ? "扩展无响应（进程未启动或已退出）" : "隧道最近错误：\(text)")
                }
            }
        } catch {
            done("读取隧道状态失败：\((error as NSError).domain) code=\((error as NSError).code) \(error.localizedDescription)")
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
                LogStore.shared.add(self?.message ?? "")
            }
        }
    }
}

// MARK: - 登录页

struct LoginView: View {
    @ObservedObject var store: Store
    var onLoggedIn: (String) -> Void
    var onManual: () -> Void

    @State private var email = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var turnstileToken = ""
    @State private var turnstileStatus = "正在加载人机验证…"
    @State private var resetSignal = 0
    @State private var busy = false
    @State private var errorText = ""
    @State private var showWebLogin = false

    var body: some View {
        ZStack {
            FYBackground()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    VStack(spacing: 8) {
                        FuyaoLogoView(size: 44, cornerRadius: 13)
                        Text("扶摇Pro").font(.system(size: 15, weight: .semibold)).foregroundColor(FY.text)
                        Text("登录扶摇账号，节点自动下发，不用复制订阅")
                            .font(.system(size: 12)).foregroundColor(FY.muted)
                    }
                    .padding(.top, 36).padding(.bottom, 4)

                    VStack(spacing: 10) {
                        field(icon: "envelope", placeholder: "扶摇账号邮箱", text: $email, secure: false)
                        HStack(spacing: 8) {
                            Image(systemName: "lock").font(.system(size: 13)).foregroundColor(FY.muted)
                            Group {
                                if showPassword {
                                    TextField("密码", text: $password)
                                } else {
                                    SecureField("密码", text: $password)
                                }
                            }
                            .font(.system(size: 14)).foregroundColor(FY.text)
                            .textInputAutocapitalization(.never).disableAutocorrection(true)
                            Button { showPassword.toggle() } label: {
                                Image(systemName: showPassword ? "eye.slash" : "eye")
                                    .font(.system(size: 13)).foregroundColor(FY.muted)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 11)
                        .background(FY.panel2, in: RoundedRectangle(cornerRadius: 11))
                        .overlay(RoundedRectangle(cornerRadius: 11).stroke(FY.line, lineWidth: 1))

                        TurnstileView(token: $turnstileToken, status: $turnstileStatus,
                                      resetSignal: resetSignal)
                            .frame(height: 72)
                            .background(FY.panel2, in: RoundedRectangle(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(FY.line, lineWidth: 1))
                        if !turnstileStatus.isEmpty {
                            Text(turnstileStatus)
                                .font(.system(size: 11))
                                .foregroundColor(turnstileToken.isEmpty ? FY.muted : FY.accent)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !errorText.isEmpty {
                            Text(errorText).font(.system(size: 12)).foregroundColor(FY.bad)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button { login() } label: {
                            HStack(spacing: 6) {
                                if busy { ProgressView().tint(FY.bg).scaleEffect(0.8) }
                                Text(busy ? "登录中…" : "登录并拉取节点")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(FY.accent, in: RoundedRectangle(cornerRadius: 11))
                            .foregroundColor(FY.bg)
                        }
                        .disabled(busy)
                        .opacity(busy ? 0.7 : 1)
                    }
                    .padding(14).fyCard()

                    HStack(spacing: 10) {
                        Button { showWebLogin = true } label: {
                            Text("网页登录").font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity).padding(.vertical, 11)
                                .fyCard().foregroundColor(FY.accent)
                        }
                        Button { onManual() } label: {
                            Text("手动导入（备用）").font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity).padding(.vertical, 11)
                                .fyCard().foregroundColor(FY.text)
                        }
                    }
                    Button {
                        if let url = URL(string: FuyaoAPI.base) { UIApplication.shared.open(url) }
                    } label: {
                        Text("没有账号 / 续费套餐：去官网 fuyao888.top")
                            .font(.system(size: 12)).foregroundColor(FY.muted)
                    }
                    Text("密码只发给扶摇官网校验，不保存在手机里；登录态存钥匙串")
                        .font(.system(size: 11)).foregroundColor(FY.muted)
                        .padding(.bottom, 24)
                }
                .padding(.horizontal, 16)
            }
        }
        .sheet(isPresented: $showWebLogin) {
            WebLoginView { cookie in
                busy = true
                errorText = ""
                Task {
                    do {
                        let s = try await FuyaoAPI.session(fromCookie: cookie)
                        let msg = await store.applySession(s)
                        await MainActor.run { busy = false; onLoggedIn(msg) }
                    } catch {
                        await MainActor.run {
                            busy = false
                            errorText = error.localizedDescription
                        }
                    }
                }
            }
        }
    }

    private func field(icon: String, placeholder: String, text: Binding<String>, secure: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 13)).foregroundColor(FY.muted)
            TextField(placeholder, text: text)
                .font(.system(size: 14)).foregroundColor(FY.text)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never).disableAutocorrection(true)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(FY.panel2, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(FY.line, lineWidth: 1))
    }

    private func login() {
        let mail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mail.contains("@"), !password.isEmpty else {
            errorText = "邮箱和密码都要填"
            return
        }
        guard !turnstileToken.isEmpty else {
            errorText = "先完成人机验证；加载不出来就用下方「网页登录」"
            return
        }
        busy = true
        errorText = ""
        Task {
            do {
                let s = try await FuyaoAPI.login(email: mail, password: password,
                                                 turnstileToken: turnstileToken)
                let msg = await store.applySession(s)
                await MainActor.run { busy = false; password = ""; onLoggedIn(msg) }
            } catch {
                await MainActor.run {
                    busy = false
                    errorText = error.localizedDescription
                    turnstileToken = ""
                    turnstileStatus = "请重新完成人机验证"
                    resetSignal += 1
                }
                LogStore.shared.add("登录失败：\(error.localizedDescription)")
            }
        }
    }
}

// MARK: - 主界面

enum FYTab: String, CaseIterable {
    case home = "首页", nodes = "节点", me = "我的"
    var icon: String {
        switch self {
        case .home: return "house"
        case .nodes: return "square.grid.2x2"
        case .me: return "person.crop.circle"
        }
    }
}

struct ContentView: View {
    @StateObject private var store = Store()
    @StateObject private var vpn = VPNManager()
    @StateObject private var logs = LogStore.shared
    @State private var tab: FYTab = .home
    @State private var search = ""
    @State private var showImport = false
    @State private var showLoginAgain = false
    @State private var showLogs = false
    @State private var showCorePicker = false
    @State private var toast = ""
    @State private var qrDisplay: QRDisplayItem?
    @State private var updatingSub: String?
    @State private var newSub = ""
    @State private var didLaunchRefresh = false

    var body: some View {
        Group {
            if store.session == nil && !store.manualMode {
                LoginView(store: store, onLoggedIn: { msg in
                    tab = .home
                    showToast(msg)
                }, onManual: {
                    store.setManualMode(true)
                    LogStore.shared.add("进入手动导入模式（未登录）")
                })
            } else {
                mainView
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showImport) {
            ImportView { text in showToast(store.importText(text)) }
        }
        .sheet(item: $qrDisplay) { item in QRDisplayView(item: item) }
        .sheet(isPresented: $showLogs) {
            ZStack {
                FYBackground()
                VStack(spacing: 0) {
                    HStack {
                        Text("日志").font(.system(size: 17, weight: .bold)).foregroundColor(FY.text)
                        Spacer()
                        Button { showLogs = false } label: {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                                .foregroundColor(FY.muted)
                                .frame(width: 32, height: 32).fyCard(cornerRadius: 16)
                        }
                    }
                    .padding(.bottom, 10)
                    logsPage
                }
                .padding(.horizontal, 14).padding(.top, 16)
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showCorePicker) {
            CorePickerView(store: store) { msg in showToast(msg) }
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showLoginAgain) {
            LoginView(store: store, onLoggedIn: { msg in
                showLoginAgain = false
                showToast(msg)
            }, onManual: { showLoginAgain = false })
        }
        .onChange(of: vpn.message) { msg in
            if !msg.isEmpty { showToast(msg) }
        }
        .task {
            guard !didLaunchRefresh else { return }
            didLaunchRefresh = true
            if store.session != nil {
                let msg = await store.refreshAccountAndNodes()
                LogStore.shared.add("启动刷新：\(msg)")
                if store.sessionExpired { showToast(msg) }
            }
        }
    }

    private func showToast(_ s: String) {
        withAnimation { toast = s }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
            withAnimation { if toast == s { toast = "" } }
        }
    }

    private var mainView: some View {
        ZStack {
            FYBackground()
            VStack(spacing: 0) {
                header
                Group {
                    switch tab {
                    case .home: homePage
                    case .nodes: nodesPage
                    case .me: mePage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            VStack {
                Spacer()
                tabBar.padding(.horizontal, 14).padding(.bottom, 10)
            }
            if !toast.isEmpty {
                VStack {
                    Spacer()
                    Text(toast).font(.system(size: 12))
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Color.black.opacity(0.85), in: Capsule())
                        .overlay(Capsule().stroke(FY.line, lineWidth: 1))
                        .foregroundColor(FY.text)
                        .padding(.bottom, 84)
                }
                .transition(.opacity)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            FuyaoLogoView(size: 28, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text("扶摇Pro").font(.system(size: 14, weight: .semibold)).foregroundColor(FY.text)
                Text(store.session?.user.email ?? "手动模式（未登录）")
                    .font(.system(size: 11)).foregroundColor(FY.muted).lineLimit(1)
            }
            Spacer()
            Button { refreshAll() } label: {
                Group {
                    if store.refreshing {
                        ProgressView().tint(FY.accent).scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.accent)
                    }
                }
                .frame(width: 34, height: 34).fyCard(cornerRadius: 17)
            }
            .disabled(store.refreshing)
            Button { showImport = true } label: {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .semibold)).foregroundColor(FY.accent)
                    .frame(width: 34, height: 34).fyCard(cornerRadius: 17)
            }
        }
        .padding(.bottom, 10)
    }

    private func refreshAll() {
        guard store.session != nil else {
            showToast("手动模式没有账号可刷新，去「我的」登录扶摇账号")
            return
        }
        Task {
            let msg = await store.refreshAccountAndNodes()
            await MainActor.run { showToast(msg) }
        }
    }

    // MARK: 首页

    private var homePage: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                if store.sessionExpired {
                    banner("登录已失效，流量/到期是缓存数据", actionTitle: "重新登录") {
                        showLoginAgain = true
                    }
                }
                accountCard
                connectCard
                modeCard
                quickNodeCard
                Text("sing-box 内核 · 节点由扶摇账号自动下发")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .padding(.bottom, 84)
            }
        }
    }

    private func banner(_ text: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 13)).foregroundColor(FY.warn)
            Text(text).font(.system(size: 12)).foregroundColor(FY.text)
            Spacer()
            Button(actionTitle, action: action)
                .font(.system(size: 12, weight: .semibold)).foregroundColor(FY.accent)
        }
        .padding(12).fyCard()
    }

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let user = store.session?.user {
                HStack(spacing: 8) {
                    Text(planDisplayLabel(user))
                        .font(.system(size: 14, weight: .semibold)).foregroundColor(FY.text)
                    Text(user.planActive ? "生效中" : "未生效")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(user.planActive ? FY.bg : FY.warn)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(user.planActive ? FY.accent : FY.warn.opacity(0.18),
                                    in: Capsule())
                    Spacer()
                    Text("到期 \(user.expiryText)")
                        .font(.system(size: 11)).foregroundColor(FY.muted)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("剩余 \(formatGb(user.trafficLeftGb)) GB")
                        .font(.system(size: 14, weight: .semibold)).foregroundColor(FY.accent)
                    Text("已用 \(formatGb(user.trafficUsedGb)) / 共 \(formatGb(user.trafficTotalGb)) GB")
                        .font(.system(size: 11)).foregroundColor(FY.muted)
                    Spacer()
                    Text("\(store.fuyaoCount) 个扶摇节点")
                        .font(.system(size: 11)).foregroundColor(FY.muted)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(FY.panel2)
                        Capsule().fill(user.trafficFraction > 0.9 ? FY.bad : FY.accent)
                            .frame(width: geo.size.width * CGFloat(user.trafficFraction))
                    }
                }
                .frame(height: 6)
            } else {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("手动模式").font(.system(size: 14, weight: .semibold)).foregroundColor(FY.text)
                        Text("登录扶摇账号后自动下发节点并显示流量/到期")
                            .font(.system(size: 11)).foregroundColor(FY.muted)
                    }
                    Spacer()
                    Button("登录") { showLoginAgain = true }
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.bg)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(FY.accent, in: Capsule())
                }
            }
        }
        .padding(13).fyCard()
    }

    private func planDisplayLabel(_ user: FuyaoUser) -> String {
        guard let label = user.planLabel else { return "未开通套餐" }
        // 服务端 plan 名与实际流量额度可能不一致（如管理员手动调额），以实际额度为准
        if user.trafficTotalGb > 0,
           let r = label.range(of: #"[0-9]+(\.[0-9]+)?\s*GB"#, options: .regularExpression) {
            return label.replacingCharacters(in: r, with: "\(formatGb(user.trafficTotalGb))GB")
        }
        return label
    }

    private func formatGb(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }

    private var connectCard: some View {
        VStack(spacing: 11) {
            HStack(spacing: 10) {
                Circle()
                    .fill(vpn.status == .connected ? FY.accent : (vpn.isOn ? FY.warn : FY.muted))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(vpn.statusText).font(.system(size: 14, weight: .semibold)).foregroundColor(FY.text)
                    Text(store.selected.map { "当前：\($0.name) · \($0.proto)" } ?? "未选择节点")
                        .font(.system(size: 11)).foregroundColor(FY.muted).lineLimit(1)
                }
                Spacer()
                if let sel = store.selected, let ms = store.latencies[sel.id] {
                    Text("\(ms) ms").font(.system(size: 13, weight: .semibold))
                        .foregroundColor(latencyColor(ms))
                }
            }
            Button { connectToggle() } label: {
                Text(vpn.isOn ? "断开" : "一键连接")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(vpn.isOn ? FY.panel2 : FY.accent,
                                in: RoundedRectangle(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11)
                        .stroke(vpn.isOn ? FY.bad.opacity(0.6) : Color.clear, lineWidth: 1))
                    .foregroundColor(vpn.isOn ? FY.bad : FY.bg)
            }
        }
        .padding(13).fyCard()
    }

    private func connectToggle() {
        if !vpn.isOn, let sel = store.selected, sel.isFuyao,
           let user = store.session?.user, !user.planActive {
            showToast("套餐未生效/已到期，节点可能连不上，先去官网续费")
            LogStore.shared.add("套餐未生效仍尝试连接「\(sel.name)」")
        }
        vpn.toggle(node: store.selected, mode: store.mode)
    }

    private var modeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("分流模式").font(.system(size: 13, weight: .semibold)).foregroundColor(FY.text)
                Spacer()
                Text(modeHint).font(.system(size: 11)).foregroundColor(FY.muted)
            }
            HStack(spacing: 6) {
                ForEach([("rule", "规则"), ("global", "全局"), ("direct", "直连")], id: \.0) { item in
                    Button { switchMode(item.0) } label: {
                        Text(item.1).font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 9)
                            .background(store.mode == item.0 ? FY.accent : FY.panel2,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .foregroundColor(store.mode == item.0 ? FY.bg : FY.muted)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(13).fyCard()
    }

    private var modeHint: String {
        switch store.mode {
        case "global": return "全部走节点"
        case "direct": return "全部直连"
        default: return "国内直连，国外走节点"
        }
    }

    private func switchMode(_ m: String) {
        guard store.mode != m else { return }
        store.setMode(m)
        LogStore.shared.add("切换模式：\(m)")
        if vpn.isOn {
            vpn.reconnect(node: store.selected, mode: m)
            showToast("已切换模式，正在重连")
        } else {
            showToast("已切换：\(modeHint)")
        }
    }

    private var quickNodeCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("节点").font(.system(size: 13, weight: .semibold)).foregroundColor(FY.text)
                Text("共 \(store.nodes.count) 个").font(.system(size: 11)).foregroundColor(FY.muted)
                Spacer()
                Button { testAllNodes() } label: {
                    HStack(spacing: 5) {
                        if store.isTestingAll {
                            ProgressView().tint(FY.accent).scaleEffect(0.7)
                        } else {
                            Image(systemName: "bolt").font(.system(size: 12))
                        }
                        Text(store.isTestingAll ? "测速中" : "全部测速")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(FY.accent)
                }
                .disabled(store.isTestingAll || store.nodes.isEmpty)
                Button { tab = .nodes } label: {
                    Text("全部").font(.system(size: 12, weight: .semibold)).foregroundColor(FY.muted)
                }
            }
            if store.nodes.isEmpty {
                Text(store.session == nil ? "点右上角 + 手动导入，或登录扶摇账号自动下发"
                                           : "还没有节点，点右上角刷新拉取")
                    .font(.system(size: 12)).foregroundColor(FY.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                ForEach(Array(store.displayNodes.prefix(5))) { node in
                    nodeRow(node, compact: true)
                }
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("自动选最快").font(.system(size: 13)).foregroundColor(FY.text)
                    Text("测速后自动切到延迟最低的节点")
                        .font(.system(size: 11)).foregroundColor(FY.muted)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { store.autoFastest },
                                         set: { store.setAutoFastest($0) }))
                    .labelsHidden().tint(FY.accent)
            }
            .padding(.top, 2)
        }
        .padding(13).fyCard()
    }

    private func testAllNodes() {
        if vpn.isOn { showToast("已连接时测速走隧道，结果仅供参考") }
        Task {
            let before = store.selectedID
            let fastest = await store.testAll()
            await MainActor.run {
                if let fastest {
                    let ms = store.latencies[fastest.id] ?? 0
                    if store.autoFastest && fastest.id != before && vpn.isOn {
                        vpn.reconnect(node: fastest, mode: store.mode)
                        showToast("已切到最快「\(fastest.name)」\(ms) ms，正在重连")
                    } else {
                        showToast("最快「\(fastest.name)」\(ms) ms")
                    }
                } else {
                    showToast("测速全部超时，检查网络")
                }
            }
        }
    }

    private func latencyColor(_ ms: Int) -> Color {
        if ms < 120 { return FY.accent }
        if ms < 300 { return FY.warn }
        return FY.bad
    }

    // MARK: 节点页

    private var filteredNodes: [NodeItem] {
        if search.isEmpty { return store.displayNodes }
        return store.displayNodes.filter {
            $0.name.localizedCaseInsensitiveContains(search) ||
            $0.address.localizedCaseInsensitiveContains(search) ||
            $0.proto.localizedCaseInsensitiveContains(search)
        }
    }

    private var nodesPage: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundColor(FY.muted)
                    TextField("搜索节点", text: $search)
                        .font(.system(size: 13)).foregroundColor(FY.text)
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12)).foregroundColor(FY.muted)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(FY.panel, in: Capsule())
                .overlay(Capsule().stroke(FY.line, lineWidth: 1))

                HStack(spacing: 8) {
                    Button { testAllNodes() } label: {
                        HStack(spacing: 5) {
                            if store.isTestingAll {
                                ProgressView().tint(FY.accent).scaleEffect(0.7)
                            } else {
                                Image(systemName: "bolt").font(.system(size: 12))
                            }
                            Text("全部测速").font(.system(size: 12, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .fyCard().foregroundColor(FY.accent)
                    }
                    .disabled(store.isTestingAll || store.nodes.isEmpty)
                    Button { store.setSortByLatency(!store.sortByLatency) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.arrow.down").font(.system(size: 12))
                            Text(store.sortByLatency ? "按延迟排序中" : "按延迟排序")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .fyCard().foregroundColor(store.sortByLatency ? FY.accent : FY.text)
                    }
                }

                if filteredNodes.isEmpty {
                    VStack(spacing: 5) {
                        Text("还没有节点").font(.system(size: 13, weight: .semibold)).foregroundColor(FY.text)
                        Text(store.session == nil ? "登录扶摇账号自动下发，或点 + 手动导入"
                                                   : "点右上角刷新重新拉取节点")
                            .font(.system(size: 11)).foregroundColor(FY.muted)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 24).fyCard()
                }
                ForEach(filteredNodes) { node in
                    nodeRow(node, compact: false)
                }
                Text("长按节点：测速 / 二维码 / 复制 / 删除")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .padding(.top, 2).padding(.bottom, 84)
            }
        }
    }

    private func nodeRow(_ node: NodeItem, compact: Bool) -> some View {
        let selected = node.id == store.selectedID
        return Button { selectNode(node) } label: {
            HStack(spacing: 10) {
                Text(iconText(node))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(selected ? FY.bg : FY.accentSoft)
                    .frame(width: 38, height: 38)
                    .background(selected ? FY.accent : FY.panel2,
                                in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(node.name).font(.system(size: 13, weight: .semibold))
                            .foregroundColor(FY.text).lineLimit(1)
                        Text(node.sourceLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(node.isFuyao ? FY.accent : FY.muted)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(FY.panel2, in: Capsule())
                    }
                    Text(compact ? node.proto : "\(node.proto) · \(node.address)")
                        .font(.system(size: 11)).foregroundColor(FY.muted).lineLimit(1)
                }
                Spacer()
                if store.testingIDs.contains(node.id) {
                    ProgressView().tint(FY.accent).scaleEffect(0.7)
                } else if let ms = store.latencies[node.id] {
                    Text("\(ms) ms").font(.system(size: 12, weight: .semibold))
                        .foregroundColor(latencyColor(ms))
                } else if node.recognized {
                    Text("-- ms").font(.system(size: 11)).foregroundColor(FY.muted)
                }
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                        .foregroundColor(FY.accent)
                }
            }
            .padding(compact ? 9 : 11)
            .background(compact ? FY.panel2.opacity(0.55) : FY.panel,
                        in: RoundedRectangle(cornerRadius: compact ? 11 : 14))
            .overlay(RoundedRectangle(cornerRadius: compact ? 11 : 14)
                .stroke(selected ? FY.accent.opacity(0.7) : FY.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { selectNode(node) } label: { Label("设为当前节点", systemImage: "checkmark") }
            if node.recognized {
                Button { Task { await store.testOne(node) } } label: {
                    Label("测速", systemImage: "bolt")
                }
            }
            if !node.raw.isEmpty && !node.isFuyao {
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
                showToast(node.isFuyao ? "已删除，刷新后会重新下发" : "已删除「\(node.name)」")
            } label: { Label("删除节点", systemImage: "trash") }
        }
    }

    private func selectNode(_ node: NodeItem) {
        guard node.id != store.selectedID else { return }
        store.select(node)
        LogStore.shared.add("选择节点「\(node.name)」")
        if vpn.isOn {
            vpn.reconnect(node: node, mode: store.mode)
            showToast("已切换「\(node.name)」，正在重连")
        }
    }

    private func iconText(_ node: NodeItem) -> String {
        if node.name.contains("日本") { return "JP" }
        if node.name.contains("美国") || node.name.contains("美西") { return "US" }
        if node.name.contains("香港") { return "HK" }
        if node.name.contains("新加坡") { return "SG" }
        return String(node.proto.prefix(2)).uppercased()
    }

    // MARK: 日志页

    private var logsPage: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        vpn.fetchTunnelMessage { msg in
                            LogStore.shared.add(msg)
                            showToast(msg)
                        }
                    } label: {
                        Text("查隧道状态").font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .fyCard().foregroundColor(FY.accent)
                    }
                    Button {
                        UIPasteboard.general.string = logs.plainText
                        showToast("日志已复制")
                    } label: {
                        Text("复制日志").font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .fyCard().foregroundColor(FY.text)
                    }
                    Button {
                        logs.clear()
                        showToast("日志已清空")
                    } label: {
                        Text("清空").font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .fyCard().foregroundColor(FY.bad)
                    }
                }
                if logs.entries.isEmpty {
                    Text("还没有日志，登录、拉节点、连接、测速都会记在这里")
                        .font(.system(size: 12)).foregroundColor(FY.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(13).fyCard()
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(logs.entries) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                Text(entry.timeText)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(FY.muted)
                                Text(entry.text)
                                    .font(.system(size: 12)).foregroundColor(FY.text)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 7)
                            if entry.id != logs.entries.last?.id {
                                Divider().background(FY.line)
                            }
                        }
                    }
                    .padding(.horizontal, 13).padding(.vertical, 6).fyCard()
                }
                Text("隧道内核日志在系统扩展里，这里记录 App 侧操作与隧道最近错误")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .padding(.bottom, 84)
            }
        }
    }

    // MARK: 我的

    private var mePage: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                accountCard
                if store.session != nil {
                    settingRow("刷新账号与节点", "流量、到期、节点一起更新") { refreshAll() }
                    settingRow("去官网续费 / 买流量包", "fuyao888.top") {
                        if let url = URL(string: FuyaoAPI.base) { UIApplication.shared.open(url) }
                    }
                } else {
                    settingRow("登录扶摇账号", "自动下发节点，显示流量/到期") { showLoginAgain = true }
                }

                sectionTitle("手动备用")
                settingRow("手动导入节点 / 订阅", "粘贴、扫码、相册识别") { showImport = true }
                manualSubsCard
                settingRow("清空手动节点", "只删手动/订阅节点，扶摇节点保留") {
                    store.clearManualNodes()
                    showToast("手动节点已清空")
                }

                sectionTitle("连接")
                settingRow("内核", "\(store.coreKind.displayName)（当前）· mihomo 筹备中") { showCorePicker = true }
                settingRow("日志", "查隧道状态、复制 / 清空日志") { showLogs = true }
                settingRow("VPN 状态", vpn.statusText) {
                    vpn.load()
                    showToast("状态已刷新：\(vpn.statusText)")
                }
                settingRow("删除 VPN 配置", "断开并移除系统里的配置") { vpn.deleteConfig() }

                sectionTitle("关于")
                settingRow("版本", "扶摇Pro 1.2.0（多内核深度定制）") {
                    showToast("登录自动订阅 · 测速 · 规则/全局/直连")
                }
                settingRow("开源声明", "基于开源内核深度定制，保留原许可证") {
                    showToast("当前内核 sing-box（GPL-3.0），mihomo 筹备中")
                }
                if store.session != nil {
                    Button {
                        if vpn.isOn { vpn.stop() }
                        store.logout()
                        tab = .home
                        showToast("已退出登录")
                    } label: {
                        Text("退出登录").font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .fyCard().foregroundColor(FY.bad)
                    }
                }
                Spacer(minLength: 84)
            }
        }
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s).font(.system(size: 12, weight: .semibold)).foregroundColor(FY.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
    }

    private var manualSubsCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("粘贴手动订阅链接 https://…", text: $newSub)
                    .font(.system(size: 13)).foregroundColor(FY.text)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                Button("添加") {
                    let t = newSub.trimmingCharacters(in: .whitespaces)
                    if t.isEmpty { showToast("先粘贴订阅链接") }
                    else { store.addSubscription(t); newSub = ""; showToast("订阅已添加") }
                }
                .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.accent)
            }
            ForEach(store.subscriptions, id: \.self) { sub in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(hostOf(sub)).font(.system(size: 13, weight: .semibold))
                            .foregroundColor(FY.text).lineLimit(1)
                        Text(sub).font(.system(size: 11)).foregroundColor(FY.muted).lineLimit(1)
                    }
                    Spacer()
                    Button { updateSub(sub) } label: {
                        if updatingSub == sub {
                            ProgressView().tint(FY.accent).scaleEffect(0.7)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13)).foregroundColor(FY.accent)
                        }
                    }
                    .disabled(updatingSub != nil)
                    Button {
                        store.deleteSubscription(sub)
                        showToast("订阅已删除（已导入节点保留）")
                    } label: {
                        Image(systemName: "trash").font(.system(size: 13)).foregroundColor(FY.bad)
                    }
                }
                .padding(.vertical, 2)
            }
            if store.subscriptions.isEmpty {
                Text("没有手动订阅，扶摇账号节点不需要手动订阅")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(13).fyCard()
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

    private func settingRow(_ title: String, _ sub: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(FY.text)
                    Text(sub).font(.system(size: 11)).foregroundColor(FY.muted).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundColor(FY.muted)
            }
            .padding(13).fyCard()
        }
        .buttonStyle(.plain)
    }

    // MARK: 底部导航

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(FYTab.allCases, id: \.self) { t in
                Button { tab = t } label: {
                    VStack(spacing: 2) {
                        Image(systemName: t.icon).font(.system(size: 15))
                        Text(t.rawValue).font(.system(size: 10))
                    }
                    .foregroundColor(tab == t ? FY.accent : FY.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(tab == t ? FY.panel2 : Color.clear,
                                in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .background(FY.panel.opacity(0.96), in: Capsule())
        .overlay(Capsule().stroke(FY.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

// MARK: - 手动导入（备用）

struct ImportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var showScanner = false
    @State private var hint = ""
    var onImport: (String) -> Void

    var body: some View {
        ZStack {
            FYBackground()
            VStack(spacing: 11) {
                HStack {
                    Button("取消") { dismiss() }
                        .font(.system(size: 13)).foregroundColor(FY.muted)
                    Spacer()
                    Text("手动导入").font(.system(size: 14, weight: .semibold)).foregroundColor(FY.text)
                    Spacer()
                    Button("导入") {
                        onImport(text)
                        dismiss()
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.accent)
                }
                Text("备用入口：粘贴节点链接（hysteria2://、vless://、trojan://、ss://）或订阅链接，一行一个；也可以扫码或相册识别。只保存在本机。")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Button { showScanner = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "qrcode.viewfinder").font(.system(size: 13))
                            Text("扫码导入").font(.system(size: 13, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .fyCard().foregroundColor(FY.accent)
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
                    Text(hint).font(.system(size: 11)).foregroundColor(FY.bad)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                TextEditor(text: $text)
                    .font(.system(size: 13)).foregroundColor(FY.text)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 170)
                    .padding(8)
                    .background(FY.panel, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(FY.line, lineWidth: 1))
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                Button {
                    if let s = UIPasteboard.general.string { text = s }
                } label: {
                    Text("从剪贴板粘贴").font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .fyCard().foregroundColor(FY.accent)
                }
                Spacer()
            }
            .padding(14)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showScanner) {
            QRScannerView { code in
                onImport(code)
                dismiss()
            }
        }
    }
}

// MARK: - 内核选择（多内核第一阶段入口）

struct CorePickerView: View {
    @ObservedObject var store: Store
    var onToast: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showMihomoInfo = false

    var body: some View {
        ZStack {
            FYBackground()
            VStack(spacing: 8) {
                HStack {
                    Text("内核").font(.system(size: 17, weight: .bold)).foregroundColor(FY.text)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                            .foregroundColor(FY.muted)
                            .frame(width: 32, height: 32).fyCard(cornerRadius: 16)
                    }
                }
                .padding(.bottom, 6)

                ForEach(CoreKind.allCases, id: \.self) { kind in
                    Button {
                        if kind.isAvailable {
                            store.setCoreKind(kind)
                            onToast("当前内核：\(kind.displayName)")
                            dismiss()
                        } else {
                            showMihomoInfo = true
                        }
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(kind.displayName)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(FY.text)
                                    if !kind.isAvailable {
                                        Text("筹备中")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(FY.warn)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(FY.panel2, in: Capsule())
                                    }
                                }
                                Text(kind.detail)
                                    .font(.system(size: 11)).foregroundColor(FY.muted)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            if store.coreKind == kind {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 18)).foregroundColor(FY.accent)
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11)).foregroundColor(FY.muted)
                            }
                        }
                        .padding(13).fyCard()
                    }
                    .buttonStyle(.plain)
                }

                Text("扶摇的节点解析、分流规则与调度是自研统一层，内核可插拔；当前 sing-box 负责连接，mihomo 接入后可在同一节点列表里切换，订阅不用重拉。")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.top, 16)
        }
        .alert("mihomo 筹备中", isPresented: $showMihomoInfo) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("mihomo（Clash 生态内核）正在接入：需要单独编译内核并新增一个隧道扩展，真机内存压测通过后才会开放切换。现阶段请继续用 sing-box，节点和分流不受影响。")
        }
    }
}
