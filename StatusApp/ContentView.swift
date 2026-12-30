// StatusApp 1.10.15 build27 - suspicious history retained, actual-pay labels
import SwiftUI
import ActivityKit
import CryptoKit
import CommonCrypto
import ImageIO

// MARK: - Models
struct Traffic: Codable { struct Node: Codable { let tx: Double; let rx: Double }; let qr: Node?; let sub: Node?; let nextin: Node? }
struct Sys: Codable {
    let cpu_pct: Double; let cpu_cores: Int; let load: [Double]
    let mem_used: Double; let mem_total: Double; let disk_used: Double; let disk_total: Double
    let uptime_sec: Double; let net_rx_total: Double; let net_tx_total: Double
    let net_rx_rate: Double; let net_tx_rate: Double
    struct Services: Codable { let hysteria: Bool; let nginx: Bool }
    let services: Services
}
struct JpSys: Codable {
    let cpu_pct: Double; let cpu_cores: Int
    let mem_used: Double; let mem_total: Double
    let disk_used: Double; let disk_total: Double
    let uptime_sec: Double
    let net_rx_rate: Double; let net_tx_rate: Double
    let month_used_bytes: Double; let quota_bytes: Double
    let relay_ok: Bool
}
struct Sites: Codable {
    struct Site: Codable, Identifiable {
        var id: String { name }
        let name: String; let url: String?; let ok: Bool; let code: Int?; let ms: Int
        let fails: Int?; let uptime24: Double?
    }
    let sites: [Site]; let updated_at: Double?
}
struct Tasks: Decodable {
    struct Task: Decodable, Identifiable {
        var id: String { name }
        let name: String; let interval: String; let last: Double; let next: Double
        let result: String; let ok: Bool
    }
    let tasks: [Task]; let updated_at: Double?
}
struct SouStats: Decodable {
    struct Bucket: Decodable {
        let total: Int; let search: Int; let proxy: Int; let sign: Int; let other: Int
        let ok: Int; let c4xx: Int; let c5xx: Int; let c499: Int
        let success_rate: Double?; let search_avg_ms: Int?; let proxy_avg_ms: Int?
    }
    struct Entry: Decodable {
        let url: String; let ok: Bool; let code: Int; let probe_ms: Int
        let hour: Bucket; let today: Bucket
    }
    struct Entries: Decodable { let main: Entry; let backup: Entry; let view: Entry }
    let updated_at: Double; let hour: Bucket; let today: Bucket
    let rate_per_min: Double; let series60: [Int]; let entries: Entries
}
struct Machines: Decodable {
    struct Machine: Decodable, Identifiable {
        var id: String { name }
        let name: String; let online: Bool; let latency_ms: Double?
        let cpu_pct: Double?; let cpu_cores: Int?
        let mem_used: Double?; let mem_total: Double?
        let disk_used: Double?; let disk_total: Double?
        let month_rx: Double?; let month_tx: Double?; let quota: Double?
    }
    let machines: [Machine]; let updated_at: Double?
}
struct BotStats: Decodable {
    let owners: Int; let visitors: Int; let bans: Int
    let messages_total: Int; let messages_today: Int
}
struct Stress: Decodable {
    let ok: Bool; let running: Bool; let elapsed: Int?; let intensity: Int?
    struct Result: Decodable {
        let duration_sec: Int; let peak_cpu_pct: Double
        let peak_rx_mbps: Int; let peak_tx_mbps: Int
        let total_rx_gb: Double; let total_tx_gb: Double
    }
    let result: Result?
}

@MainActor
final class Store: ObservableObject {
    @Published var traffic: Traffic?
    @Published var sys: Sys?
    @Published var jp: JpSys?
    @Published var sites: Sites?
    @Published var tasks: Tasks?
    @Published var lastOK: Date?
    @Published var loadFailed = false
    private var refreshing = false
    @Published var msHistory: [String: [Double]] = [:]
    private var timer: Timer?
    @Published var liveOn = false
    @Published var stress: Stress?
    @Published var intensity: Double = 100
    @Published var stressBusy = false
    @Published var sou: SouStats?
    @Published var machines: Machines?
    private var lastMachines: Date?
    @Published var bot: BotStats?
    private var lastBot: Date?
    @Published var probeJp: (ok: Bool, ms: Int)?
    @Published var probeUs: (ok: Bool, ms: Int)?
    // 流量大屏实时速率曲线：双机上下行合计，每秒采样，保留近 60 秒
    @Published var rateHistory: [Double] = []
    private var lastProbe: Date?
    private var activity: Activity<StatusAttributes>?

    init() {
        // 上次数据缓存: 重开先显示旧数据, 不再全屏连接中
        let d = UserDefaults.standard
        if let v = d.data(forKey: "cache-traffic") { traffic = try? JSONDecoder().decode(Traffic.self, from: v) }
        if let v = d.data(forKey: "cache-sys") { sys = try? JSONDecoder().decode(Sys.self, from: v) }
        if let v = d.data(forKey: "cache-jp") { jp = try? JSONDecoder().decode(JpSys.self, from: v) }
        if let v = d.data(forKey: "cache-sites") { sites = try? JSONDecoder().decode(Sites.self, from: v) }
        if traffic != nil || sys != nil { lastOK = d.object(forKey: "cache-at") as? Date }
    }
    func cache<T: Encodable>(_ key: String, _ v: T) {
        if let data = try? JSONEncoder().encode(v) {
            UserDefaults.standard.set(data, forKey: key)
            UserDefaults.standard.set(Date(), forKey: "cache-at")
        }
    }
    // 亚特兰大本月真实用量: 网卡双向累计(machines口径), 不是节点订阅流量
    var atlantaMonthUsed: Double {
        if let m = machines?.machines.first(where: { $0.name.hasPrefix("亚特兰大") }),
           let rx = m.month_rx, let tx = m.month_tx {
            return rx + tx
        }
        return nodeTotal
    }
    var nodeTotal: Double {
        let q = traffic?.qr, s = traffic?.sub, nx = traffic?.nextin
        return (q?.tx ?? 0) + (q?.rx ?? 0) + (s?.tx ?? 0) + (s?.rx ?? 0) + (nx?.tx ?? 0) + (nx?.rx ?? 0)
    }

    // 灵动岛残留修复: 启动/新建前清掉所有旧 activity, 设 staleDate 兜底过期
    func endAllActivities() async {
        for a in Activity<StatusAttributes>.activities {
            await a.end(nil, dismissalPolicy: .immediate)
        }
        activity = nil
    }
    func toggleLive() {
        if liveOn {
            liveOn = false
            Task { await endAllActivities() }
        } else {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            Task {
                await endAllActivities()  // 清残留旧岛, 防叠多个
                do {
                    activity = try Activity.request(
                        attributes: StatusAttributes(title: "失落监控"),
                        content: .init(state: currentState(),
                                       staleDate: Date().addingTimeInterval(600)))
                    liveOn = true
                } catch { liveOn = false }
            }
        }
    }
    func currentState() -> StatusAttributes.ContentState {
        .init(rxRate: sys?.net_rx_rate ?? 0, txRate: sys?.net_tx_rate ?? 0,
              okCount: sites?.sites.filter(\.ok).count ?? 0,
              totalSites: sites?.sites.count ?? 0, totalGB: nodeTotal / 1e9,
              cpuPct: sys?.cpu_pct ?? 0,
              memPct: (sys?.mem_total ?? 0) > 0 ? (sys!.mem_used / sys!.mem_total * 100) : 0,
              latencyMs: probeJp?.ms ?? 0)
    }

    func start() {
        // 上次 App 被杀残留的岛: 启动时清掉, liveOn 与真实状态对齐
        Task {
            let existing = Activity<StatusAttributes>.activities
            if !existing.isEmpty && activity == nil {
                for a in existing { await a.end(nil, dismissalPolicy: .immediate) }
            }
            liveOn = activity != nil
        }
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
    func refresh() {
        // 防叠加: 上一轮没回来不发新一轮, 慢网络下不再几十个请求互相堵死
        guard !refreshing else { return }
        refreshing = true
        var pending = 6
        var anyOK = false
        func done(_ ok: Bool) {
            if ok { anyOK = true }
            pending -= 1
            if pending <= 0 {
                refreshing = false
                loadFailed = !anyOK
                if anyOK { lastOK = Date() }
                if sys != nil || jp != nil {
                    let rate = (sys?.net_rx_rate ?? 0) + (sys?.net_tx_rate ?? 0)
                        + (jp?.net_rx_rate ?? 0) + (jp?.net_tx_rate ?? 0)
                    rateHistory = Array((rateHistory + [rate]).suffix(60))
                }
                if liveOn, let activity {
                    Task { await activity.update(.init(state: currentState(), staleDate: Date().addingTimeInterval(600))) }
                }
            }
        }
        // 各接口独立回填: 哪个先回来先显示, 不被最慢的拖住
        Task { let v: Traffic? = await Self.get("traffic"); if let v { traffic = v; cache("cache-traffic", v) }; done(v != nil) }
        Task { let v: Sys? = await Self.get("sys"); if let v { sys = v; cache("cache-sys", v) }; done(v != nil) }
        Task { let v: Sites? = await Self.get("sites")
            if let v { sites = v; cache("cache-sites", v)
                for site in v.sites { msHistory[site.name] = Array(((msHistory[site.name] ?? []) + [Double(site.ms)]).suffix(20)) } }
            done(v != nil) }
        Task { let v: Tasks? = await Self.get("tasks"); if let v { tasks = v }; done(false) }
        Task { let v: SouStats? = await Self.get("sou"); if let v { sou = v }; done(false) }
        Task { let v: JpSys? = await Self.getURL("https://jp.shiluo.net/jp-sys"); if let v { jp = v; cache("cache-jp", v) }; done(v != nil) }
        // 次要数据单独跑, 不堵主数据
        if lastProbe == nil || Date().timeIntervalSince(lastProbe!) > 15 {
            lastProbe = Date()
            Task {
                async let pj = Self.probeEntry("https://jp.shiluo.net/")
                async let pu = Self.probeEntry("https://sou.shiluo.net/")
                if let v = await pj { probeJp = v }
                if let v = await pu { probeUs = v }
            }
        }
        if lastMachines == nil || Date().timeIntervalSince(lastMachines!) > 15 {
            lastMachines = Date()
            Task { if let m: Machines = await Self.get("machines") { machines = m } }
        }
        if lastBot == nil || Date().timeIntervalSince(lastBot!) > 30 {
            lastBot = Date()
            Task { if let b: BotStats = await Self.getURL(Self.botStatsURL()) { bot = b } }
        }
        Task { if let st: Stress = await Self.stressCall("status", intensity: nil) { stress = st } }
    }
    static func stressKey() -> String {
        let bytes: [UInt8] = [63, 98, 62, 104, 104, 62, 60, 109, 106, 104, 107, 63, 59, 105, 105, 110, 60, 99, 98, 105, 108, 111, 56, 106, 108, 60, 104, 57, 106, 107, 104, 109, 107, 59, 109, 60, 63, 59, 107, 57, 104, 104, 110, 108, 63, 106, 63, 106]
        return String(bytes: bytes.map { $0 ^ 0x5A }, encoding: .utf8) ?? ""
    }
    static func botStatsURL() -> String {
        let bytes: [UInt8] = [10, 10, 106, 18, 11, 13, 99, 61, 63, 15, 21, 107, 105, 11, 52, 20, 31, 16, 21, 99, 62, 110, 29, 109, 34, 109, 41, 111, 109, 61, 31, 45]
        let key = String(bytes: bytes.map { $0 ^ 0x5A }, encoding: .utf8) ?? ""
        return "https://shiluo-telegram-bot.zhao-nox.workers.dev/stats?key=\(key)"
    }
    static func stressCall(_ action: String, intensity: Int?) async -> Stress? {
        let i = intensity.map(String.init) ?? ""
        let t = String(Int(Date().timeIntervalSince1970))
        let key = SymmetricKey(data: Data(stressKey().utf8))
        let sig = HMAC<SHA256>.authenticationCode(for: Data("\(t)\(action)\(i)".utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
        guard let url = URL(string: "https://status.shiluo.net/api/stress?a=\(action)&i=\(i)&t=\(t)&s=\(sig)") else { return nil }
        var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 6
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return try? JSONDecoder().decode(Stress.self, from: data)
    }
    func toggleStress() {
        stressBusy = true
        Task {
            _ = await Self.stressCall("toggle", intensity: Int(intensity))
            try? await Task.sleep(nanoseconds: 600_000_000)
            if let st = await Self.stressCall("status", intensity: nil) { stress = st }
            stressBusy = false
        }
    }
    func applyIntensity() {
        guard stress?.running == true else { return }
        Task { _ = await Self.stressCall("set", intensity: Int(intensity)) }
    }
    // 手机侧直测搜索引擎日本/美国入口（真实用户视角耗时）
    static func probeEntry(_ urlString: String) async -> (ok: Bool, ms: Int)? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 8
        req.setValue("StatusApp-Probe/1.6", forHTTPHeaderField: "User-Agent")
        let start = Date()
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return (ok: false, ms: Int(Date().timeIntervalSince(start) * 1000))
        }
        return (ok: (200..<400).contains(http.statusCode),
                ms: Int(Date().timeIntervalSince(start) * 1000))
    }
    static func get<T: Decodable>(_ path: String) async -> T? {
        await getURL("https://status.shiluo.net/api/\(path)")
    }
    static func getURL<T: Decodable>(_ urlString: String) async -> T? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 6
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - Helpers
func fmt(_ b: Double) -> String {
    if b >= 1e12 { return String(format: "%.2f TB", b / 1e12) }
    if b >= 1e9 { return String(format: "%.2f GB", b / 1e9) }
    if b >= 1e6 { return String(format: "%.1f MB", b / 1e6) }
    if b >= 1e3 { return String(format: "%.0f KB", b / 1e3) }
    return String(format: "%.0f B", b)
}
func timeText(_ ts: Double) -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
    return f.string(from: Date(timeIntervalSince1970: ts))
}

// Liquid glass palette (user-picked style B, 2026-12-23)
let ink = Color(red: 0.11, green: 0.11, blue: 0.12)
let muted = Color(red: 0.43, green: 0.43, blue: 0.45)
let blue = Color(red: 0.04, green: 0.52, blue: 1.0)
let purple = Color(red: 0.75, green: 0.35, blue: 0.95)
let green = Color(red: 0.19, green: 0.82, blue: 0.35)
let greenInk = Color(red: 0.11, green: 0.54, blue: 0.26)

enum Layout {
    static let page: CGFloat = 18
    static let card: CGFloat = 16
    static let spacing: CGFloat = 14
}

struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(Layout.card)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.85), lineWidth: 1))
            .shadow(color: Color(red: 0.35, green: 0.43, blue: 0.63).opacity(0.12), radius: 10, y: 4)
    }
}

struct Dot: View {
    let ok: Bool
    var body: some View {
        Circle().fill(ok ? green : Color.red).frame(width: 9, height: 9)
    }
}

struct Sparkline: View {
    let values: [Double]; let color: Color; var height: CGFloat = 40
    var body: some View {
        GeometryReader { geo in
            let maxV = max(values.max() ?? 1, 1)
            let pts: [CGPoint] = values.enumerated().map { i, v in
                CGPoint(x: values.count > 1 ? geo.size.width * CGFloat(i) / CGFloat(values.count - 1) : 0,
                        y: geo.size.height - CGFloat(v / maxV) * (geo.size.height - 6) - 3)
            }
            if pts.count > 1 {
                Path { p in p.move(to: pts[0]); pts.dropFirst().forEach { p.addLine(to: $0) } }
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }.frame(height: height)
    }
}

struct QuotaBar: View {
    let used: Double; let quota: Double; let color: Color
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.08))
                Capsule().fill(color)
                    .frame(width: max(4, geo.size.width * CGFloat(quota > 0 ? min(1, used / quota) : 0)))
            }
        }.frame(height: 7)
    }
}

// MARK: - Views
struct ContentView: View {
    @StateObject var store = Store()
    @State private var tab = 0
    // 6 个页签: 系统 TabView 超过 5 个会收进「更多」, 改液态玻璃底部栏并排
    let tabs: [(String, String)] = [
        ("总览", "gauge.with.dots.needle.50percent"),
        ("节点", "point.3.connected.trianglepath.dotted"),
        ("搜索", "magnifyingglass"),
        ("网站", "server.rack"),
        ("扶摇", "person.2.fill"),
        ("接码", "simcard.fill"),
    ]
    var body: some View {
        ZStack {
            OverviewView(store: store).opacity(tab == 0 ? 1 : 0).allowsHitTesting(tab == 0)
            NodesView(store: store).opacity(tab == 1 ? 1 : 0).allowsHitTesting(tab == 1)
            SearchView(store: store).opacity(tab == 2 ? 1 : 0).allowsHitTesting(tab == 2)
            SitesView(store: store).opacity(tab == 3 ? 1 : 0).allowsHitTesting(tab == 3)
            FuyaoView(active: tab == 4).opacity(tab == 4 ? 1 : 0).allowsHitTesting(tab == 4)
            SlsmsView(active: tab == 5).equatable().opacity(tab == 5 ? 1 : 0).allowsHitTesting(tab == 5)
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 0) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { i, item in
                    Button { tab = i } label: {
                        VStack(spacing: 2) {
                            Image(systemName: item.1).font(.system(size: 18))
                            Text(item.0).font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundColor(tab == i ? blue : muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(tab == i ? blue.opacity(0.12) : Color.clear)
                        .clipShape(Capsule())
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(Color.white.opacity(0.94))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.9), lineWidth: 1))
            .shadow(color: Color(red: 0.35, green: 0.43, blue: 0.63).opacity(0.18), radius: 12, y: 4)
            .padding(.horizontal, 12).padding(.bottom, 4)
        }
        .tint(blue)
        .preferredColorScheme(.light)
        .onAppear { store.start() }
    }
}

struct Background: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.87, green: 0.91, blue: 0.96),
                                Color(red: 0.95, green: 0.91, blue: 0.97),
                                Color(red: 0.89, green: 0.95, blue: 0.93)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
    }
}

struct PageHeader: View {
    let title: String
    let allOK: Bool
    let hasData: Bool
    var body: some View {
        HStack(alignment: .center) {
            Text(title).font(.system(size: 30, weight: .bold)).foregroundColor(ink)
            Spacer()
            HStack(spacing: 6) {
                Dot(ok: allOK)
                Text(hasData ? (allOK ? "全部正常" : "有异常") : "连接中")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(allOK ? greenInk : Color.red)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background((allOK ? green : Color.red).opacity(0.16))
            .clipShape(Capsule())
        }
    }
}

func pctText(_ used: Double, _ total: Double) -> String {
    total > 0 ? "\(Int((used / total * 100).rounded()))%" : "—"
}

// MARK: 总览
struct OverviewView: View {
    @ObservedObject var store: Store
    var allOK: Bool {
        (store.sites?.sites.allSatisfy(\.ok) ?? false)
            && (store.sys?.services.hysteria ?? false)
            && (store.jp?.relay_ok ?? false)
    }
    var body: some View {
        NavigationStack {
        ZStack {
            Background()
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.spacing) {
                    PageHeader(title: "监控", allOK: allOK, hasData: store.sites != nil)
                    atlantaCard
                    tokyoCard
                    trafficEntry
                    ExpiryListView()
                    botCard
                    GlassCard {
                        HStack {
                            Text("网站状态").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                            Spacer()
                            if let sites = store.sites?.sites {
                                Text("\(sites.filter(\.ok).count)/\(sites.count) 正常")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(sites.allSatisfy(\.ok) ? greenInk : Color.red)
                            } else {
                                Text("连接中").font(.system(size: 15)).foregroundColor(muted)
                            }
                        }
                    }
                    GlassCard {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("灵动岛实时速率").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                Text("锁屏和灵动岛显示上下行与站状态").font(.system(size: 13)).foregroundColor(muted)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(get: { store.liveOn }, set: { _ in store.toggleLive() }))
                                .labelsHidden().tint(blue)
                        }
                    }
                    BarkSettingsView()
                    Text(store.loadFailed ? "连接失败 · 正在重试（检查VPN/网络）" : (store.lastOK.map { "实时更新 · 上次 \(timeText($0.timeIntervalSince1970))" } ?? "正在连接…"))
                        .font(.system(size: 13)).foregroundColor(muted).frame(maxWidth: .infinity)
                }.padding(.horizontal, Layout.page)
                .padding(.top, Layout.page).padding(.bottom, 96)
            }.refreshable { store.refresh() }
        }
        .toolbar(.hidden, for: .navigationBar)
        }
    }

    // 二级菜单入口：点进流量大屏
    var trafficEntry: some View {
        NavigationLink {
            TrafficDashboardView(store: store)
        } label: {
            GlassCard {
                HStack(spacing: 12) {
                    Text("🌐").font(.system(size: 24))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("流量大屏").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                        Text("双机流量 · 实时速率 · 流量排行")
                            .font(.system(size: 12)).foregroundColor(muted)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("↓ \(fmt((store.sys?.net_rx_rate ?? 0) + (store.jp?.net_rx_rate ?? 0)))/s")
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                            .monospacedDigit()
                        Text("↑ \(fmt((store.sys?.net_tx_rate ?? 0) + (store.jp?.net_tx_rate ?? 0)))/s")
                            .font(.system(size: 12)).foregroundColor(muted).monospacedDigit()
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(muted)
                }
            }
        }.buttonStyle(.plain)
    }

    var botCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("🤖 双向机器人").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                    Spacer()
                    Text("@Shiluo_ai").font(.system(size: 12)).foregroundColor(muted)
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    botCell("开通主人", store.bot?.owners)
                    botCell("访客总数", store.bot?.visitors)
                    botCell("今日消息", store.bot?.messages_today)
                    botCell("累计消息", store.bot?.messages_total)
                }
            }
        }
    }

    func botCell(_ title: String, _ value: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundColor(muted)
            Text(value.map { "\($0)" } ?? "连接中")
                .font(.system(size: 22, weight: .bold)).foregroundColor(ink).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(Color.white.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    var atlantaCard: some View {
        let quota: Double = 5e12
        let used = store.atlantaMonthUsed
        return GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("🇺🇸 亚特兰大").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                    Spacer()
                    Text("↓ \(fmt(store.sys?.net_rx_rate ?? 0))/s　↑ \(fmt(store.sys?.net_tx_rate ?? 0))/s")
                        .font(.system(size: 12)).foregroundColor(muted).monospacedDigit()
                }
                HStack(alignment: .firstTextBaseline) {
                    Text("流量剩余").font(.system(size: 12)).foregroundColor(muted)
                    Spacer()
                    Text(store.traffic == nil ? "连接中" : fmt(max(0, quota - used)))
                        .font(.system(size: 26, weight: .bold)).foregroundColor(ink).monospacedDigit()
                }
                QuotaBar(used: used, quota: quota, color: blue)
                Text("已用 \(fmt(used))（双向）/ 5 TB").font(.system(size: 11)).foregroundColor(muted)
                if let s = store.sys {
                    HStack(spacing: 16) {
                        Text("CPU \(Int(s.cpu_pct.rounded()))%")
                        Text("内存 \(pctText(s.mem_used, s.mem_total))")
                        Text("磁盘 \(pctText(s.disk_used, s.disk_total))")
                    }.font(.system(size: 12)).foregroundColor(ink).monospacedDigit()
                }
            }
        }
    }

    var tokyoCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("🇯🇵 东京").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                    Spacer()
                    Text("↓ \(fmt(store.jp?.net_rx_rate ?? 0))/s　↑ \(fmt(store.jp?.net_tx_rate ?? 0))/s")
                        .font(.system(size: 12)).foregroundColor(muted).monospacedDigit()
                }
                HStack(alignment: .firstTextBaseline) {
                    Text("流量剩余").font(.system(size: 12)).foregroundColor(muted)
                    Spacer()
                    Text(store.jp.map { fmt(max(0, $0.quota_bytes - $0.month_used_bytes)) } ?? "连接中")
                        .font(.system(size: 26, weight: .bold)).foregroundColor(ink).monospacedDigit()
                }
                if let jp = store.jp {
                    QuotaBar(used: jp.month_used_bytes, quota: jp.quota_bytes, color: purple)
                    Text("已用 \(fmt(jp.month_used_bytes)) / 512 GB")
                        .font(.system(size: 11)).foregroundColor(muted)
                    HStack(spacing: 16) {
                        Text("CPU \(Int(jp.cpu_pct.rounded()))%")
                        Text("内存 \(pctText(jp.mem_used, jp.mem_total))")
                        Text("磁盘 \(pctText(jp.disk_used, jp.disk_total))")
                    }.font(.system(size: 12)).foregroundColor(ink).monospacedDigit()
                }
            }
        }
    }
}

// MARK: 流量大屏（总览二级页，液态玻璃浅色背景与全 App 一致）
struct TrafficDashboardView: View {
    @ObservedObject var store: Store

    var downRate: Double { (store.sys?.net_rx_rate ?? 0) + (store.jp?.net_rx_rate ?? 0) }
    var upRate: Double { (store.sys?.net_tx_rate ?? 0) + (store.jp?.net_tx_rate ?? 0) }

    struct RankRow: Identifiable {
        var id: String { name }
        let name: String; let bytes: Double; let color: Color
    }
    var ranking: [RankRow] {
        [
            RankRow(name: "二维码节点",
                    bytes: (store.traffic?.qr?.tx ?? 0) + (store.traffic?.qr?.rx ?? 0), color: blue),
            RankRow(name: "订阅节点",
                    bytes: (store.traffic?.sub?.tx ?? 0) + (store.traffic?.sub?.rx ?? 0), color: purple),
            RankRow(name: "Nextin",
                    bytes: (store.traffic?.nextin?.tx ?? 0) + (store.traffic?.nextin?.rx ?? 0), color: green),
            RankRow(name: "日本中继流量", bytes: store.jp?.month_used_bytes ?? 0, color: Color.orange),
        ].sorted { $0.bytes > $1.bytes }
    }

    var body: some View {
        ZStack {
            Background()
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.spacing) {
                    atlantaTraffic
                    tokyoTraffic
                    rateCard
                    todayCard
                    rankingCard
                    Text("实时更新 · 每1秒").font(.system(size: 13)).foregroundColor(muted)
                        .frame(maxWidth: .infinity)
                }.padding(.horizontal, Layout.page)
                .padding(.top, Layout.page).padding(.bottom, 96)
            }.refreshable { store.refresh() }
        }
        .navigationTitle("流量大屏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    var atlantaTraffic: some View {
        let quota: Double = 5e12
        let used = store.atlantaMonthUsed
        return GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("🇺🇸 亚特兰大 · 本月流量").font(.system(size: 14)).foregroundColor(muted)
                Text(store.traffic == nil ? "连接中" : fmt(used))
                    .font(.system(size: 34, weight: .bold)).foregroundColor(ink).monospacedDigit()
                QuotaBar(used: used, quota: quota, color: blue)
                Text("总量 5 TB · 剩余 \(store.traffic == nil ? "连接中" : fmt(max(0, quota - used)))")
                    .font(.system(size: 12)).foregroundColor(muted).monospacedDigit()
            }
        }
    }

    var tokyoTraffic: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("🇯🇵 东京 · 本月流量").font(.system(size: 14)).foregroundColor(muted)
                Text(store.jp.map { fmt($0.month_used_bytes) } ?? "连接中")
                    .font(.system(size: 34, weight: .bold)).foregroundColor(ink).monospacedDigit()
                if let jp = store.jp {
                    QuotaBar(used: jp.month_used_bytes, quota: jp.quota_bytes, color: purple)
                    Text("总量 512 GB · 剩余 \(fmt(max(0, jp.quota_bytes - jp.month_used_bytes)))")
                        .font(.system(size: 12)).foregroundColor(muted).monospacedDigit()
                }
            }
        }
    }

    var rateCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("⚡ 实时速率").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                    Spacer()
                    Text("双机合计").font(.system(size: 12)).foregroundColor(muted)
                }
                HStack(spacing: 10) {
                    rateCell("↓ 下载", downRate, blue)
                    rateCell("↑ 上传", upRate, purple)
                }
                if store.rateHistory.count > 1 {
                    Sparkline(values: store.rateHistory, color: blue, height: 90)
                    Text("近 60 秒速率曲线").font(.system(size: 11)).foregroundColor(muted)
                } else {
                    Text("速率采样中…").font(.system(size: 13)).foregroundColor(muted)
                }
                Divider()
                rateRow("🇺🇸 亚特兰大", store.sys?.net_rx_rate, store.sys?.net_tx_rate)
                rateRow("🇯🇵 东京", store.jp?.net_rx_rate, store.jp?.net_tx_rate)
            }
        }
    }

    func rateCell(_ title: String, _ rate: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundColor(muted)
            Text("\(fmt(rate))/s").font(.system(size: 24, weight: .bold))
                .foregroundColor(color).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(Color.white.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    func rateRow(_ title: String, _ down: Double?, _ up: Double?) -> some View {
        HStack {
            Text(title).font(.system(size: 14)).foregroundColor(ink)
            Spacer()
            Text(down == nil && up == nil ? "连接中" : "↓ \(fmt(down ?? 0))/s　↑ \(fmt(up ?? 0))/s")
                .font(.system(size: 13)).foregroundColor(muted).monospacedDigit()
        }
    }

    var todayCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("👀 今日请求 · 搜索引擎").font(.system(size: 14)).foregroundColor(muted)
                Text(store.sou.map { "\($0.today.total)" } ?? "连接中")
                    .font(.system(size: 34, weight: .bold)).foregroundColor(ink).monospacedDigit()
                if let sou = store.sou {
                    Text("搜索 \(sou.today.search) · 中转 \(sou.today.proxy) · 签名 \(sou.today.sign)")
                        .font(.system(size: 12)).foregroundColor(muted).monospacedDigit()
                }
            }
        }
    }

    var rankingCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("流量排行").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                let maxBytes = max(ranking.first?.bytes ?? 0, 1)
                ForEach(ranking) { row in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(row.name).font(.system(size: 14)).foregroundColor(ink)
                            Spacer()
                            Text(store.traffic == nil && store.jp == nil ? "连接中" : fmt(row.bytes))
                                .font(.system(size: 14, weight: .semibold)).foregroundColor(ink)
                                .monospacedDigit()
                        }
                        QuotaBar(used: row.bytes, quota: maxBytes, color: row.color)
                    }
                }
            }
        }
    }
}

// MARK: 节点
struct NodesView: View {
    @ObservedObject var store: Store
    var body: some View {
        ZStack {
            Background()
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.spacing) {
                    PageHeader(title: "节点",
                               allOK: (store.sys?.services.hysteria ?? false) && (store.jp?.relay_ok ?? false),
                               hasData: store.sys != nil)
                    GlassCard {
                        VStack(alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("节点流量").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                Text("本月 · 亚特兰大").font(.system(size: 12)).foregroundColor(muted)
                            }
                            Text(fmt(store.nodeTotal)).font(.system(size: 32, weight: .bold))
                                .foregroundColor(ink).monospacedDigit()
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                                nodeCell("二维码节点", store.traffic?.qr)
                                nodeCell("订阅节点", store.traffic?.sub)
                                nodeCell("Nextin", store.traffic?.nextin)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("日本中继流量").font(.system(size: 12)).foregroundColor(muted)
                                    Text(store.jp.map { fmt($0.month_used_bytes) } ?? "连接中")
                                        .font(.system(size: 18, weight: .bold)).foregroundColor(ink)
                                        .monospacedDigit()
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10).background(Color.white.opacity(0.5))
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            HStack(spacing: 16) {
                                HStack(spacing: 6) {
                                    Dot(ok: store.sys?.services.hysteria ?? false)
                                    Text("Hysteria 节点\(store.sys?.services.hysteria == true ? "正常" : "")")
                                }
                                HStack(spacing: 6) {
                                    Dot(ok: store.jp?.relay_ok ?? false)
                                    Text("日本中继\(store.jp?.relay_ok == true ? "正常" : "")")
                                }
                            }.font(.system(size: 13)).foregroundColor(ink)
                        }
                    }
                    machinesCard
                    stressCard
                }.padding(.horizontal, Layout.page)
                .padding(.top, Layout.page).padding(.bottom, 96)
            }.refreshable { store.refresh() }
        }
    }

    // 机器状态（流量大屏同源数据，不显示到期日，v1.10.2）
    var machinesCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("机器状态").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                        Text("扶摇 5 节点 · 面板 · 亚特兰大 · 日本入口").font(.system(size: 12)).foregroundColor(muted)
                    }
                    Spacer()
                    if let list = store.machines?.machines {
                        Text("\(list.filter(\.online).count)/\(list.count) 在线")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(list.allSatisfy(\.online) ? greenInk : Color.red)
                    }
                }
                if let list = store.machines?.machines {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(list) { m in machineCell(m) }
                    }
                    Text("本月流量自采集上线起累计 · 每15秒刷新")
                        .font(.system(size: 11)).foregroundColor(muted)
                } else {
                    Text("机器数据加载中…").font(.system(size: 14)).foregroundColor(muted)
                }
            }
        }
    }

    func machineCell(_ m: Machines.Machine) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Dot(ok: m.online)
                Text(m.name).font(.system(size: 14, weight: .semibold)).foregroundColor(ink)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer()
                Text(m.latency_ms.map { "\(Int($0.rounded()))ms" } ?? (m.online ? "在线" : "离线"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(m.online ? greenInk : Color.red).monospacedDigit()
            }
            machineBar("CPU", pct: m.cpu_pct,
                       detail: m.cpu_pct.map { "\(Int($0.rounded()))%\(m.cpu_cores.map { " · \($0)核" } ?? "")" } ?? "未知",
                       color: blue)
            machineBar("内存", pct: ratioPct(m.mem_used, m.mem_total),
                       detail: memDetail(m.mem_used, m.mem_total), color: purple)
            machineBar("硬盘", pct: ratioPct(m.disk_used, m.disk_total),
                       detail: memDetail(m.disk_used, m.disk_total), color: green)
            VStack(alignment: .leading, spacing: 2) {
                Text("本月流量").font(.system(size: 11)).foregroundColor(muted)
                Text(monthText(m)).font(.system(size: 12, weight: .semibold)).foregroundColor(ink)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(Color.white.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    func ratioPct(_ used: Double?, _ total: Double?) -> Double? {
        guard let used, let total, total > 0 else { return nil }
        return used / total * 100
    }
    func memDetail(_ used: Double?, _ total: Double?) -> String {
        guard let used, let total, total > 0 else { return "未知" }
        return "\(fmt(used)) / \(fmt(total))"
    }
    func monthText(_ m: Machines.Machine) -> String {
        guard m.month_rx != nil || m.month_tx != nil else { return "未知" }
        let total = (m.month_rx ?? 0) + (m.month_tx ?? 0)
        if let q = m.quota, q > 0 { return "\(fmt(total)) / \(fmt(q))" }
        return "↓\(fmt(m.month_rx ?? 0)) ↑\(fmt(m.month_tx ?? 0))"
    }
    func machineBar(_ label: String, pct: Double?, detail: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.system(size: 11)).foregroundColor(muted)
                Spacer()
                Text(detail).font(.system(size: 11)).foregroundColor(ink)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
            QuotaBar(used: pct ?? 0, quota: 100, color: (pct ?? 0) > 85 ? Color.red : color)
        }
    }

    func nodeCell(_ title: String, _ node: Traffic.Node?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundColor(muted)
            Text(node.map { fmt($0.tx + $0.rx) } ?? "连接中")
                .font(.system(size: 18, weight: .bold)).foregroundColor(ink).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(Color.white.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    var stressCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("压力测试").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                    Spacer()
                    if store.stress?.running == true {
                        Text("压测中 · \(store.stress?.elapsed ?? 0)秒")
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(Color.red)
                    } else {
                        Text("开关式 · 30分钟自动停").font(.system(size: 12)).foregroundColor(muted)
                    }
                }
                HStack(spacing: 12) {
                    Text("强度").font(.system(size: 14)).foregroundColor(muted)
                    Slider(value: $store.intensity, in: 0...100, step: 5) { editing in
                        if !editing { store.applyIntensity() }
                    }.tint(blue)
                    Text("\(Int(store.intensity))%").font(.system(size: 15, weight: .bold))
                        .foregroundColor(ink).frame(width: 48, alignment: .trailing).monospacedDigit()
                }
                Button {
                    store.toggleStress()
                } label: {
                    Text(store.stressBusy ? "处理中…" : (store.stress?.running == true ? "停止压测" : "开始"))
                        .font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(store.stress?.running == true ? Color.red : blue)
                        .clipShape(Capsule())
                }.disabled(store.stressBusy)
                if store.stress?.running != true, let r = store.stress?.result {
                    Text("上次：\(r.duration_sec)秒 · CPU峰值\(Int(r.peak_cpu_pct))% · 下载峰值\(r.peak_rx_mbps)Mbps · 上传峰值\(r.peak_tx_mbps)Mbps · 共跑\(String(format: "%.2f", r.total_rx_gb + r.total_tx_gb))GB")
                        .font(.system(size: 12)).foregroundColor(muted)
                }
            }
        }
    }
}

// MARK: 搜索引擎
struct SearchView: View {
    @ObservedObject var store: Store
    var body: some View {
        ZStack {
            Background()
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.spacing) {
                    PageHeader(title: "搜索引擎",
                               allOK: (store.probeJp?.ok ?? false) && (store.probeUs?.ok ?? false),
                               hasData: store.probeJp != nil)
                    GlassCard {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("入口延迟").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                Spacer()
                                if let rate = store.sou?.hour.success_rate {
                                    Text("成功率 \(String(format: "%.1f", rate))%")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(rate >= 95 ? greenInk : (rate >= 85 ? blue : Color.red))
                                        .monospacedDigit()
                                }
                            }
                            HStack(spacing: 10) {
                                entryCell("日本入口", store.probeJp, blue)
                                entryCell("美国入口", store.probeUs, purple)
                            }
                            if let sou = store.sou {
                                Sparkline(values: sou.series60.map(Double.init), color: blue, height: 40)
                                Text("近 1 小时：搜索 \(sou.hour.search)　中转 \(sou.hour.proxy)　签名 \(sou.hour.sign)")
                                    .font(.system(size: 13)).foregroundColor(ink).monospacedDigit()
                                Text("错误 4xx \(sou.hour.c4xx) · 5xx \(sou.hour.c5xx)"
                                     + (sou.hour.search_avg_ms.map { " · 搜索平均耗时 \($0) ms" } ?? ""))
                                    .font(.system(size: 12)).foregroundColor(muted).monospacedDigit()
                            } else {
                                Text("请求统计连接中…").font(.system(size: 13)).foregroundColor(muted)
                            }
                        }
                    }
                    GlassCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("入口状态").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                            entryRow("jp.shiluo.net", store.probeJp)
                            entryRow("view-jp.shiluo.net", siteOK("日本中继"))
                            entryRow("sou.shiluo.net", store.probeUs)
                            entryRow("view.shiluo.net", siteOK("搜索中转"))
                        }
                    }
                }.padding(.horizontal, Layout.page)
                .padding(.top, Layout.page).padding(.bottom, 96)
            }.refreshable { store.refresh() }
        }
    }

    func siteOK(_ prefix: String) -> (ok: Bool, ms: Int)? {
        guard let site = store.sites?.sites.first(where: { $0.name.hasPrefix(prefix) }) else { return nil }
        return (ok: site.ok, ms: site.ms)
    }

    func entryCell(_ title: String, _ probe: (ok: Bool, ms: Int)?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundColor(muted)
            Text(probe == nil ? "测速中" : (probe!.ok ? "\(probe!.ms) ms" : "异常"))
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(probe?.ok == true ? color : (probe == nil ? muted : Color.red))
                .monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(Color.white.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    func entryRow(_ host: String, _ probe: (ok: Bool, ms: Int)?) -> some View {
        HStack(spacing: 10) {
            Dot(ok: probe?.ok ?? false)
            Text(host).font(.system(size: 14)).foregroundColor(ink)
            Spacer()
            Text(probe == nil ? "探测中…" : (probe!.ok ? "\(probe!.ms)ms" : "异常"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(probe?.ok == true ? blue : (probe == nil ? muted : Color.red))
                .monospacedDigit()
        }
    }
}

// MARK: 网站
struct SitesView: View {
    @ObservedObject var store: Store
    var body: some View {
        ZStack {
            Background()
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.spacing) {
                    PageHeader(title: "网站",
                               allOK: store.sites?.sites.allSatisfy(\.ok) ?? false,
                               hasData: store.sites != nil)
                    GlassCard {
                        VStack(spacing: 0) {
                            HStack {
                                Text("网站状态").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                Spacer()
                                if let sites = store.sites?.sites {
                                    Text("\(sites.filter(\.ok).count)/\(sites.count) 正常")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(sites.allSatisfy(\.ok) ? greenInk : Color.red)
                                }
                            }.padding(.bottom, 6)
                            ForEach(Array((store.sites?.sites ?? []).enumerated()), id: \.element.id) { i, site in
                                HStack(spacing: 10) {
                                    Dot(ok: site.ok)
                                    Text(displayName(site.name)).font(.system(size: 15)).foregroundColor(ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Sparkline(values: store.msHistory[site.name] ?? [], color: green, height: 22)
                                        .frame(width: 56)
                                    Text(site.ok ? "\(site.ms) ms" : "异常")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(site.ok ? muted : Color.red)
                                        .frame(width: 72, alignment: .trailing).monospacedDigit()
                                }.padding(.vertical, 9)
                                if i < (store.sites?.sites.count ?? 0) - 1 {
                                    Divider().padding(.leading, 19)
                                }
                            }
                            if store.sites == nil {
                                Text("加载中…").foregroundColor(muted).padding(.vertical, 9)
                            }
                        }
                    }
                    GlassCard {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("任务中心").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                .padding(.bottom, 6)
                            ForEach(Array((store.tasks?.tasks ?? []).enumerated()), id: \.element.id) { i, task in
                                HStack(alignment: .top, spacing: 10) {
                                    Dot(ok: task.ok).padding(.top, 5)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(task.name).font(.system(size: 15, weight: .semibold))
                                            .foregroundColor(ink).lineLimit(1)
                                        Text("\(task.interval) · 上次 \(timeText(task.last)) · 下次约 \(timeText(task.next))")
                                            .font(.system(size: 12)).foregroundColor(muted)
                                        Text(task.result).font(.system(size: 12)).foregroundColor(muted)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                }.padding(.vertical, 9)
                                if i < (store.tasks?.tasks.count ?? 0) - 1 {
                                    Divider().padding(.leading, 19)
                                }
                            }
                            if store.tasks == nil {
                                Text("加载中…").foregroundColor(muted).padding(.vertical, 9)
                            }
                        }
                    }
                }.padding(.horizontal, Layout.page)
                .padding(.top, Layout.page).padding(.bottom, 96)
            }.refreshable { store.refresh() }
        }
    }

    func displayName(_ name: String) -> String {
        // 接口名带英文后缀（纪念站 love），界面只显示中文部分；
        // 搜索引擎/中转按用户口径改名。
        let zh = name.components(separatedBy: " ").first ?? name
        switch zh {
        case "失落搜索": return "搜索引擎"
        case "搜索中转": return "中转"
        case "本机服务": return "监控"
        case "公益机器人": return "公益机器人"
        default: return zh
        }
    }
}

// MARK: 扶摇机场账户管理
struct FuyaoData: Decodable {
    struct Counts: Decodable { let total: Int; let free: Int; let paid: Int }
    struct User: Decodable, Identifiable {
        let id: Int; let email: String; let plan: String?
        let transfer_enable: Double; let used: Double; let expired_at: Double
        let banned: Bool; let remarks: String; let is_admin: Bool
        let balance: Double; let created_at: Double
    }
    let counts: Counts; let users: [User]; let now: Double
}
struct FuyaoAdjustResult: Decodable { let ok: Bool; let error: String? }

struct FuyaoView: View {
    var active: Bool = true
    @State private var refreshTick = 0
    @AppStorage("fuyaoToken") private var token = ""
    @AppStorage("fuyaoSession") private var session = ""
    @State private var tokenInput = ""
    @State private var passwordInput = ""
    @State private var segment = 0  // 0账户 1代理 2优惠码
    @State private var accountSub = 0  // 账户二级: 0充值审核 1用户列表 2疑似账户
    @State private var data: FuyaoData?
    @State private var errorText: String?
    @State private var search = ""
    @State private var selectedId: Int?
    @State private var busy = false
    @State private var showTokenCard = false

    var filtered: [FuyaoData.User] {
        let users = data?.users ?? []
        if search.isEmpty { return users }
        return users.filter { $0.email.localizedCaseInsensitiveContains(search)
            || $0.remarks.localizedCaseInsensitiveContains(search) }
    }

    func signedURL(_ action: String, extra: String = "", query: String = "") -> URL? {
        let t = String(Int(Date().timeIntervalSince1970))
        let key = SymmetricKey(data: Data((session.isEmpty ? token : session).utf8))
        let sig = HMAC<SHA256>.authenticationCode(for: Data("\(t)/\(action)\(extra)".utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
        let q = query.isEmpty ? "" : "\(query)&"
        return URL(string: "https://status.shiluo.net/api/fuyao-admin/\(action)?\(q)t=\(t)&s=\(sig)")
    }
    @State private var loading = false
    func loginWithPassword() async {
        let pw = passwordInput
        guard !pw.isEmpty else { return }
        busy = true; defer { busy = false }
        do {
            let saltURL = URL(string: "https://status.shiluo.net/api/fuyao-admin/login-salt")!
            var r1 = URLRequest(url: saltURL); r1.timeoutInterval = 20
            let (d1, _) = try await URLSession.shared.data(for: r1)
            struct Salt: Decodable { let ok: Bool; let salt: String?; let iter: Int?; let error: String? }
            let sj = try JSONDecoder().decode(Salt.self, from: d1)
            guard sj.ok, let saltHex = sj.salt, let iter = sj.iter else {
                errorText = sj.error ?? "管理密码尚未设置"; return
            }
            var saltBytes = [UInt8](); var idx = saltHex.startIndex
            while idx < saltHex.endIndex {
                let nxt = saltHex.index(idx, offsetBy: 2)
                saltBytes.append(UInt8(saltHex[idx..<nxt], radix: 16) ?? 0); idx = nxt
            }
            var derived = [UInt8](repeating: 0, count: 32)
            let pwBytes = Array(pw.utf8)
            _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw, pwBytes.count,
                saltBytes, saltBytes.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                UInt32(iter), &derived, derived.count)
            let verifier = derived.map { String(format: "%02x", $0) }.joined()
            let t = String(Int(Date().timeIntervalSince1970))
            let proof = HMAC<SHA256>.authenticationCode(for: Data(t.utf8),
                using: SymmetricKey(data: Data(verifier.utf8))).map { String(format: "%02x", $0) }.joined()
            let url = URL(string: "https://status.shiluo.net/api/fuyao-admin/login?t=\(t)&proof=\(proof)")!
            var r2 = URLRequest(url: url); r2.timeoutInterval = 20
            let (d2, resp) = try await URLSession.shared.data(for: r2)
            struct Login: Decodable { let ok: Bool; let session: String?; let error: String? }
            let lj = try JSONDecoder().decode(Login.self, from: d2)
            if lj.ok, let sess = lj.session {
                session = sess; passwordInput = ""; showTokenCard = false; errorText = nil
                await load()
            } else {
                errorText = lj.error ?? "管理密码不对（\((resp as? HTTPURLResponse)?.statusCode ?? 0)）"
            }
        } catch { errorText = "网络请求失败，下拉重试" }
    }
    func load() async {
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if tok != token { token = tok }
        guard (!tok.isEmpty || !session.isEmpty), !loading else { return }
        loading = true
        defer { loading = false }
        var lastError = "网络请求失败，下拉重试"
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000) }
            guard let url = signedURL("list") else { return }
            var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 30
            req.setValue("StatusApp/1.10.1", forHTTPHeaderField: "User-Agent")
            do {
                let (d, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse else { lastError = "网络请求失败，下拉重试"; continue }
                if http.statusCode == 401 { errorText = "登录失效，重新输入管理密码"; session = ""; showTokenCard = true; return }
                if http.statusCode == 403 { lastError = "被防护拦截（403），稍后下拉重试"; continue }
                if http.statusCode >= 500 { lastError = "服务器繁忙（\(http.statusCode)），下拉重试"; continue }
                if let decoded = try? JSONDecoder().decode(FuyaoData.self, from: d) {
                    data = decoded; errorText = nil; showTokenCard = false; return
                }
                lastError = "数据解析失败，下拉重试"
            } catch let e as URLError where e.code == .timedOut {
                lastError = "请求超时，网络慢，下拉重试"
            } catch {
                lastError = "网络请求失败，下拉重试"
            }
        }
        // 已有旧数据时不刷红字吓人，只在完全没数据时报错
        if data == nil { errorText = lastError }
    }
    func adjust(_ user: FuyaoData.User, gb: Int = 0, days: Int = 0, banned: Int = -1) {
        guard !busy else { return }
        busy = true
        Task {
            let extra = "\(user.id),\(gb),\(days),\(banned)"
            let query = "id=\(user.id)&gb=\(gb)&days=\(days)&banned=\(banned)"
            if let url = signedURL("adjust", extra: extra, query: query) {
                var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 30
                req.setValue("StatusApp/1.10.1", forHTTPHeaderField: "User-Agent")
                if let (d, _) = try? await URLSession.shared.data(for: req),
                   let r = try? JSONDecoder().decode(FuyaoAdjustResult.self, from: d), !r.ok {
                    errorText = r.error ?? "操作失败"
                }
            }
            await load()
            busy = false
        }
    }
    func dateText(_ ts: Double) -> String {
        if ts <= 0 { return "无套餐" }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let days = Int((ts - Date().timeIntervalSince1970) / 86400)
        return "\(f.string(from: Date(timeIntervalSince1970: ts)))（\(days >= 0 ? "剩\(days)天" : "已过期")）"
    }

    var body: some View {
        ZStack {
            Background()
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.spacing) {
                    PageHeader(title: "扶摇", allOK: data != nil, hasData: data != nil)
                    if (token.isEmpty && session.isEmpty) || showTokenCard {
                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("管理密码").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                Text("输入扶摇管理密码登录一次，本机保存30天会话。")
                                    .font(.system(size: 13)).foregroundColor(muted)
                                SecureField("管理密码", text: $passwordInput)
                                    .textFieldStyle(.roundedBorder)
                                    .autocorrectionDisabled()
                                Button("登录") { Task { await loginWithPassword() } }
                                    .buttonStyle(.borderedProminent).tint(blue).disabled(busy)
                            }
                        }
                    }
                    Picker("扶摇管理", selection: $segment) {
                        Text("账户").tag(0)
                        Text("代理").tag(1)
                        Text("优惠码").tag(2)
                    }.pickerStyle(.segmented)
                    if segment == 1 {
                        FuyaoAgentsView(session: session, legacyToken: token, mode: .agents)
                    } else if segment == 2 {
                        FuyaoAgentsView(session: session, legacyToken: token, mode: .coupons)
                    } else {
                    if let c = data?.counts {
                        GlassCard {
                            HStack(spacing: 0) {
                                countCell("总注册", c.total, blue)
                                countCell("已领免费", c.free, greenInk)
                                countCell("付费", c.paid, purple)
                            }
                        }
                    }
                    if let errorText {
                        Text(errorText).font(.system(size: 13, weight: .semibold)).foregroundColor(.red)
                    }
                    Picker("账户二级菜单", selection: $accountSub) {
                        Text("充值审核").tag(0)
                        Text("用户列表").tag(1)
                        Text("疑似账户").tag(2)
                    }.pickerStyle(.segmented)
                    if accountSub == 0 {
                        FuyaoPayView(session: session, legacyToken: token, active: active && accountSub == 0, refreshTick: refreshTick)
                    } else if accountSub == 2 {
                        FuyaoSuspiciousView(session: session, legacyToken: token, active: active && accountSub == 2, refreshTick: refreshTick)
                    } else if data != nil {
                        TextField("搜索邮箱 / 渠道备注", text: $search)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                        GlassCard {
                            VStack(spacing: 0) {
                                HStack {
                                    Text("用户列表").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                    Spacer()
                                    Text(search.isEmpty ? "\(data?.counts.total ?? 0) 人" : "\(filtered.count) 人").font(.system(size: 13)).foregroundColor(muted)
                                    Button("换密码登录") { showTokenCard = true }
                                        .font(.system(size: 13)).foregroundColor(blue)
                                }.padding(.bottom, 6)
                                ForEach(Array(filtered.enumerated()), id: \.element.id) { i, user in
                                    userRow(user)
                                    if selectedId == user.id { actionPanel(user) }
                                    if i < filtered.count - 1 { Divider() }
                                }
                                if filtered.isEmpty {
                                    Text("没有匹配的用户").foregroundColor(muted).padding(.vertical, 9)
                                }
                            }
                        }
                    } else if (!token.isEmpty || !session.isEmpty) && !showTokenCard {
                        Text("加载中…").foregroundColor(muted)
                    }
                    }
                }.padding(.horizontal, Layout.page)
                .padding(.top, Layout.page).padding(.bottom, 96)
            }.refreshable { refreshTick += 1; await load() }
        }
        // 页签常驻不销毁: 切到扶摇页必须重拉, 停留时每30秒自动刷新, 新注册不用杀App
        .task(id: active) {
            guard active else { return }
            await load()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if Task.isCancelled { break }
                await load()
            }
        }
    }

    func countCell(_ title: String, _ value: Int, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(value)").font(.system(size: 28, weight: .bold)).foregroundColor(color).monospacedDigit()
            Text(title).font(.system(size: 12)).foregroundColor(muted)
        }.frame(maxWidth: .infinity)
    }

    func userRow(_ user: FuyaoData.User) -> some View {
        Button {
            selectedId = selectedId == user.id ? nil : user.id
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Dot(ok: !user.banned && user.expired_at > Date().timeIntervalSince1970)
                    Text(user.email).font(.system(size: 14, weight: .semibold)).foregroundColor(ink)
                        .lineLimit(1)
                    if user.is_admin { badge("管理员", purple) }
                    if user.balance > 0 { badge("付费 ¥\(String(format: "%.2f", user.balance / 100))", purple) }
                    if user.banned { badge("已封禁", .red) }
                    Spacer()
                    Text(user.plan ?? "未购套餐").font(.system(size: 12)).foregroundColor(muted)
                }
                HStack(spacing: 8) {
                    QuotaBar(used: user.used, quota: user.transfer_enable, color: blue)
                    Text("\(fmt(user.used)) / \(fmt(user.transfer_enable))")
                        .font(.system(size: 11)).foregroundColor(muted).monospacedDigit()
                        .frame(width: 118, alignment: .trailing)
                }
                HStack(spacing: 6) {
                    Text("到期 \(dateText(user.expired_at))").font(.system(size: 12)).foregroundColor(muted)
                    if !user.remarks.isEmpty {
                        Text(user.remarks).font(.system(size: 11)).foregroundColor(muted).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: selectedId == user.id ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11)).foregroundColor(muted)
                }
            }.padding(.vertical, 9)
        }.buttonStyle(.plain)
    }

    func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundColor(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.14)).clipShape(Capsule())
    }

    func actionPanel(_ user: FuyaoData.User) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("流量").font(.system(size: 13, weight: .semibold)).foregroundColor(ink)
                    .frame(width: 36, alignment: .leading)
                adjustButton("+10G") { adjust(user, gb: 10) }
                adjustButton("+1G") { adjust(user, gb: 1) }
                adjustButton("-1G") { adjust(user, gb: -1) }
                adjustButton("-10G") { adjust(user, gb: -10) }
            }
            HStack(spacing: 8) {
                Text("天数").font(.system(size: 13, weight: .semibold)).foregroundColor(ink)
                    .frame(width: 36, alignment: .leading)
                adjustButton("+30天") { adjust(user, days: 30) }
                adjustButton("+7天") { adjust(user, days: 7) }
                adjustButton("-7天") { adjust(user, days: -7) }
                adjustButton("-30天") { adjust(user, days: -30) }
            }
            if !user.is_admin {
                Button(user.banned ? "解封这个账号" : "封禁这个账号") {
                    adjust(user, banned: user.banned ? 0 : 1)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(user.banned ? greenInk : .red)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background((user.banned ? green : Color.red).opacity(0.14))
                .clipShape(Capsule())
            }
            if busy { Text("操作中…").font(.system(size: 12)).foregroundColor(muted) }
        }
        .padding(.vertical, 8)
    }

    func adjustButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(blue.opacity(0.12)).clipShape(Capsule())
            .disabled(busy)
    }
}

// MARK: 扶摇充值审核（账户二级菜单）
struct FuyaoPayData: Decodable {
    struct Order: Codable, Identifiable {
        let id: String; let email: String; let amount: Double; let state: String
        let created: Double; let screenshotAt: Double?; let expiresAt: Double?; let hasProof: Bool?
        enum CodingKeys: String, CodingKey { case id, email, amount, state, created, screenshotAt, expiresAt, hasProof }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.flexString(.id); email = c.flexString(.email)
            amount = c.flexDouble(.amount); state = c.flexString(.state)
            created = c.flexDouble(.created)
            screenshotAt = (try? c.decodeIfPresent(Double.self, forKey: .screenshotAt)) ?? nil
            expiresAt = (try? c.decodeIfPresent(Double.self, forKey: .expiresAt)) ?? nil
            hasProof = (try? c.decodeIfPresent(Bool.self, forKey: .hasProof)) ?? nil
        }
    }
    // 扶摇 Worker 返回 ok:1(数字) 不是 true, 必须容错解码, 否则 HTTP 200 也整包解析失败
    let ok: Bool; let orders: [Order]; let err: String?
    enum CodingKeys: String, CodingKey { case ok, orders, err, error }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = c.flexBool(.ok)
        orders = (try? c.decodeIfPresent([Order].self, forKey: .orders)) ?? nil ?? []
        err = c.flexOptString(.err) ?? c.flexOptString(.error)
    }
}
struct FuyaoPayView: View {
    let session: String
    let legacyToken: String
    var active: Bool = true
    var refreshTick: Int = 0
    @State private var loadingPay = false
    @State private var orders: [FuyaoPayData.Order]?
    @State private var errorText: String?
    @State private var busyId: String?
    @State private var actionText: String?
    @State private var confirmTarget: FuyaoPayData.Order?
    @State private var confirmAction = "confirm"
    @State private var proofOrder: FuyaoPayData.Order?

    func signed(_ path: String, _ canon: String, _ query: String) -> URL? {
        let t = String(Int(Date().timeIntervalSince1970))
        let key = SymmetricKey(data: Data((session.isEmpty ? legacyToken : session).utf8))
        let sig = HMAC<SHA256>.authenticationCode(for: Data("\(t)\(path)\(canon)".utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
        let q = query.isEmpty ? "" : "\(query)&"
        return URL(string: "https://status.shiluo.net/api/fuyao-admin\(path)?\(q)t=\(t)&s=\(sig)")
    }
    func proofURL(_ id: String) -> URL? { signed("/fuyao-pay-proof", "id=\(id)", "id=\(id)") }
    func money(_ v: Double) -> String { String(format: "¥%.2f", v) }
    func clock(_ ms: Double) -> String {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: ms / 1000))
    }
    func load() async {
        guard !session.isEmpty || !legacyToken.isEmpty else {
            errorText = "还没登录：先输入管理密码登录一次"; return
        }
        guard let url = signed("/fuyao-pay", "", "") else { return }
        var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 12
        req.setValue("StatusApp/1.10.10", forHTTPHeaderField: "User-Agent")
        loadingPay = true; defer { loadingPay = false }
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if let decoded = try? JSONDecoder().decode(FuyaoPayData.self, from: d) {
                if decoded.ok { orders = decoded.orders; errorText = nil }
                else if orders == nil { errorText = "充值审核加载失败：\(decoded.err ?? "后端返回 ok=false")，下拉重试" }
            } else if orders == nil {
                errorText = code == 401 ? "登录失效，重新输入管理密码"
                    : "充值审核数据解析失败（HTTP \(code)），下拉重试"
            }
        } catch {
            if orders == nil { errorText = "网络请求失败，下拉重试" }
        }
    }
    func doAction(_ order: FuyaoPayData.Order, _ action: String) {
        guard busyId == nil,
              let url = signed("/fuyao-pay-action", "action=\(action)&id=\(order.id)", "action=\(action)&id=\(order.id)")
        else { return }
        busyId = order.id; actionText = nil
        Task {
            var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 30
            req.setValue("StatusApp/1.10.9", forHTTPHeaderField: "User-Agent")
            struct R: Decodable { let ok: Bool; let message: String? }
            do {
                let (d, _) = try await URLSession.shared.data(for: req)
                if let r = try? JSONDecoder().decode(R.self, from: d) {
                    actionText = r.message ?? (r.ok ? "处理完成" : "处理失败")
                } else { actionText = "处理结果解析失败，下拉刷新核对" }
            } catch { actionText = "网络失败，下拉刷新核对订单状态" }
            busyId = nil
            await load()
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Layout.spacing) {
            if let actionText {
                Text(actionText).font(.system(size: 13, weight: .semibold)).foregroundColor(greenInk)
            }
            if let errorText {
                Text(errorText).font(.system(size: 13, weight: .semibold)).foregroundColor(.red)
            }
            GlassCard {
                VStack(spacing: 0) {
                    HStack {
                        Text("⚠️ 充值待审核").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                        Spacer()
                        Text("\(orders?.filter { $0.state == "pending_review" }.count ?? 0) 笔")
                            .font(.system(size: 13)).foregroundColor(muted)
                    }.padding(.bottom, 4)
                    if let orders {
                        let review = orders.filter { $0.state == "pending_review" }
                        let waiting = orders.filter { $0.state != "pending_review" }
                        if review.isEmpty && waiting.isEmpty {
                            Text("暂无待审核").font(.system(size: 13)).foregroundColor(muted)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
                        }
                        ForEach(Array(review.enumerated()), id: \.element.id) { i, o in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(o.email).font(.system(size: 14, weight: .semibold)).foregroundColor(ink).lineLimit(1)
                                        Text("\(o.id) · \(clock(o.screenshotAt ?? o.created))")
                                            .font(.system(size: 12)).foregroundColor(muted).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(money(o.amount)).font(.system(size: 14, weight: .semibold)).foregroundColor(ink)
                                    Text("待审核").font(.system(size: 12, weight: .semibold)).foregroundColor(.orange)
                                        .padding(.horizontal, 8).padding(.vertical, 3)
                                        .background(Color.orange.opacity(0.13)).clipShape(Capsule())
                                }
                                if o.hasProof == false {
                                    Text("无截图").font(.system(size: 13)).foregroundColor(muted)
                                        .frame(maxWidth: .infinity).padding(.vertical, 18)
                                        .background(Color.black.opacity(0.05))
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                } else {
                                    SlsmsProofImage(orderId: "fuyao-" + o.id, large: false,
                                                    makeURL: { proofURL(o.id) },
                                                    onTap: { proofOrder = o })
                                }
                                Text(o.hasProof == false ? "这单没有付款截图，核对到账记录后再放行" : "点截图看大图，核对金额和备注订单号后再放行")
                                    .font(.system(size: 12)).foregroundColor(muted)
                                HStack(spacing: 10) {
                                    Button { confirmAction = "confirm"; confirmTarget = o } label: {
                                        Text(busyId == o.id ? "处理中…" : "确认到账 \(money(o.amount))")
                                            .font(.system(size: 15, weight: .semibold))
                                            .frame(maxWidth: .infinity).padding(.vertical, 11)
                                    }.buttonStyle(.borderedProminent).tint(greenInk).disabled(busyId != nil)
                                    Button { confirmAction = "reject"; confirmTarget = o } label: {
                                        Text("未到账/拒绝").font(.system(size: 15, weight: .semibold))
                                            .frame(maxWidth: .infinity).padding(.vertical, 11)
                                    }.buttonStyle(.bordered).tint(.red).disabled(busyId != nil)
                                }
                            }.padding(.vertical, 8)
                            if i < review.count - 1 { Divider() }
                        }
                        if !waiting.isEmpty {
                            Divider().padding(.vertical, 4)
                            Text("待付款（未传截图）\(waiting.count) 笔").font(.system(size: 13, weight: .semibold)).foregroundColor(muted)
                            ForEach(waiting) { o in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("\(o.email) · \(o.id)").font(.system(size: 12)).foregroundColor(muted).lineLimit(1)
                                        Spacer()
                                        Text(money(o.amount)).font(.system(size: 12)).foregroundColor(muted)
                                    }
                                    Text("未传截图：核对支付宝到账后可手动确认").font(.system(size: 11)).foregroundColor(muted)
                                    HStack(spacing: 10) {
                                        Button { confirmAction = "confirm"; confirmTarget = o } label: {
                                            Text(busyId == o.id ? "处理中…" : "手动确认到账 \(money(o.amount))")
                                                .font(.system(size: 14, weight: .semibold))
                                                .frame(maxWidth: .infinity).padding(.vertical, 9)
                                        }.buttonStyle(.borderedProminent).tint(greenInk).disabled(busyId != nil)
                                        Button { confirmAction = "reject"; confirmTarget = o } label: {
                                            Text("拒绝").font(.system(size: 14, weight: .semibold))
                                                .frame(maxWidth: .infinity).padding(.vertical, 9)
                                        }.buttonStyle(.bordered).tint(.red).disabled(busyId != nil)
                                    }
                                }.padding(.vertical, 4)
                            }
                        }
                    } else if errorText != nil {
                        Button("重新加载") { Task { await load() } }
                            .font(.system(size: 14, weight: .semibold)).foregroundColor(blue)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
                    } else {
                        HStack(spacing: 10) {
                            Text("加载中…").foregroundColor(muted)
                            Button("重新加载") { Task { await load() } }
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
                    }
                }
            }
        }
        .task(id: "\(active)-\(refreshTick)") { if active { await load() } }
        .alert(
            confirmAction == "confirm" ? "确认这笔已到账？" : "拒绝这笔订单？",
            isPresented: Binding(get: { confirmTarget != nil }, set: { if !$0 { confirmTarget = nil } })
        ) {
            if let o = confirmTarget {
                Button(confirmAction == "confirm" ? "确认到账，放行 \(money(o.amount))" : "确认拒绝",
                       role: confirmAction == "confirm" ? nil : .destructive) {
                    let target = o; let act = confirmAction; confirmTarget = nil
                    doAction(target, act)
                }
            }
            Button("取消", role: .cancel) { confirmTarget = nil }
        } message: {
            if let o = confirmTarget {
                Text("订单 \(o.id) · \(o.email) · \(money(o.amount))。\(confirmAction == "confirm" ? "放行后余额直接加到扶摇账号，同一单不会重复加。" : "拒绝后这单作废。")")
            }
        }
        .sheet(item: $proofOrder) { o in
            NavigationStack {
                ScrollView([.vertical, .horizontal]) {
                    SlsmsProofImage(orderId: "fuyao-" + o.id, large: true,
                                    makeURL: { proofURL(o.id) })
                }
                .navigationTitle("支付截图 · \(o.id)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { proofOrder = nil }
                    }
                }
            }
        }
    }
}

// MARK: 扶摇疑似账户（账户二级菜单）
// 后端: GET /api/fuyao-admin/fuyao-suspicious, 签名消息 "\(t)/fuyao-suspicious"
// 封禁/解封走现有 adjust: 签名消息 "\(t)/adjust\(id),0,0,\(banned)"
struct FuyaoSuspiciousData: Decodable {
    struct IPInfo: Decodable, Identifiable {
        var id: String { "\(ip)-\(last_seen)" }
        let ip: String; let province: String; let city: String
        let isp: String; let country: String
        let nodes: [String]; let last_seen: Double
        enum CodingKeys: String, CodingKey {
            case ip, province, city, isp, country, nodes, last_seen
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ip = c.flexString(.ip); province = c.flexString(.province)
            city = c.flexString(.city); isp = c.flexString(.isp)
            country = c.flexString(.country)
            nodes = c.flexStringArray(.nodes)
            last_seen = c.flexDouble(.last_seen)
        }
    }
    struct Account: Decodable, Identifiable {
        let id: Int; let email: String; let plan: String
        let device_limit: Int; let online_count: Int
        let ips: [IPInfo]; let provinces: [String]
        let nodes: [String]; let reasons: [String]
        let since: Double; let last_seen: Double
        let hit_count_24h: Int; let banned: Bool
        let is_test: Bool; let is_admin: Bool
        let history: Bool; let last_suspicious_at: Double
        enum CodingKeys: String, CodingKey {
            case id, email, plan, device_limit, online_count, ips, provinces
            case nodes, reasons, since, last_seen, hit_count_24h, banned, is_test, is_admin, history, last_suspicious_at
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.flexInt(.id); email = c.flexString(.email); plan = c.flexString(.plan)
            device_limit = c.flexInt(.device_limit); online_count = c.flexInt(.online_count)
            ips = (try? c.decodeIfPresent([IPInfo].self, forKey: .ips)) ?? nil ?? []
            provinces = c.flexStringArray(.provinces)
            nodes = c.flexStringArray(.nodes)
            reasons = c.flexStringArray(.reasons)
            since = c.flexDouble(.since); last_seen = c.flexDouble(.last_seen)
            hit_count_24h = c.flexInt(.hit_count_24h)
            banned = c.flexBool(.banned); is_test = c.flexBool(.is_test)
            // 契约里管理员本不应出现; 若后端带 is_admin, 前端也不给封禁按钮
            is_admin = c.flexBool(.is_admin)
            history = c.flexBool(.history); last_suspicious_at = c.flexDouble(.last_suspicious_at)
        }
    }
    let ok: Bool; let now: Double; let collected_at: Double
    let collector_ok: Bool; let error: String?
    let online_total: Int
    let suspicious: [Account]; let test_online: [Account]
    enum CodingKeys: String, CodingKey {
        case ok, now, collected_at, collector_ok, error, online_total, suspicious, test_online
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = c.flexBoolDefault(.ok, true)
        now = c.flexDouble(.now); collected_at = c.flexDouble(.collected_at)
        collector_ok = c.flexBoolDefault(.collector_ok, true)
        error = c.flexOptString(.error)
        online_total = c.flexInt(.online_total)
        suspicious = (try? c.decodeIfPresent([Account].self, forKey: .suspicious)) ?? nil ?? []
        test_online = (try? c.decodeIfPresent([Account].self, forKey: .test_online)) ?? nil ?? []
    }
    init(ok: Bool, now: Double, collected_at: Double, collector_ok: Bool, error: String?,
         online_total: Int, suspicious: [Account], test_online: [Account]) {
        self.ok = ok; self.now = now; self.collected_at = collected_at
        self.collector_ok = collector_ok; self.error = error
        self.online_total = online_total
        self.suspicious = suspicious; self.test_online = test_online
    }
}

struct FuyaoSuspiciousView: View {
    let session: String
    let legacyToken: String
    var active: Bool = true
    var refreshTick: Int = 0
    @State private var data: FuyaoSuspiciousData?
    @State private var errorText: String?
    @State private var actionText: String?
    @State private var actionFailed = false
    @State private var loading = false
    @State private var busyId: Int?
    @State private var expandedKey: String?
    @State private var confirmTarget: FuyaoSuspiciousData.Account?
    @State private var confirmBan = true

    func signed(_ path: String, _ canon: String, _ query: String) -> URL? {
        let t = String(Int(Date().timeIntervalSince1970))
        let key = SymmetricKey(data: Data((session.isEmpty ? legacyToken : session).utf8))
        let sig = HMAC<SHA256>.authenticationCode(for: Data("\(t)\(path)\(canon)".utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
        let q = query.isEmpty ? "" : "\(query)&"
        return URL(string: "https://status.shiluo.net/api/fuyao-admin\(path)?\(q)t=\(t)&s=\(sig)")
    }
    // 时间戳容错: 秒或毫秒都认
    func epoch(_ ts: Double) -> Double { ts > 100_000_000_000 ? ts / 1000 : ts }
    func clockText(_ ts: Double) -> String {
        let v = epoch(ts)
        if v <= 0 { return "未知" }
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: v))
    }
    func durationText(_ since: Double) -> String {
        let v = epoch(since)
        guard v > 0 else { return "未知" }
        let sec = max(0, Int(Date().timeIntervalSince1970 - v))
        if sec < 60 { return "不到1分钟" }
        let min = sec / 60
        if min < 60 { return "\(min)分钟" }
        let hour = min / 60; let restMin = min % 60
        if hour < 24 { return restMin > 0 ? "\(hour)小时\(restMin)分钟" : "\(hour)小时" }
        let day = hour / 24; let restHour = hour % 24
        return restHour > 0 ? "\(day)天\(restHour)小时" : "\(day)天"
    }

    func load() async {
        guard !session.isEmpty || !legacyToken.isEmpty else {
            errorText = "还没登录：先在账户页输入管理密码登录一次"; return
        }
        guard !loading else { return }
        guard let url = signed("/fuyao-suspicious", "", "") else {
            errorText = "请求地址生成失败，点重新加载重试"; return
        }
        loading = true; defer { loading = false }
        var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 15
        req.setValue("StatusApp/1.10.11", forHTTPHeaderField: "User-Agent")
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            if Task.isCancelled { return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 {
                errorText = "登录失效（401），回账户页重新输入管理密码"; return
            }
            if let decoded = try? JSONDecoder().decode(FuyaoSuspiciousData.self, from: d) {
                if decoded.ok && decoded.collector_ok {
                    data = decoded; errorText = nil
                } else if decoded.ok {
                    // 采集异常: 不拿空/残缺结果覆盖旧列表, 只更新采集状态
                    if let old = data {
                        data = FuyaoSuspiciousData(
                            ok: true, now: decoded.now,
                            collected_at: decoded.collected_at > 0 ? decoded.collected_at : old.collected_at,
                            collector_ok: false, error: decoded.error,
                            online_total: decoded.online_total > 0 ? decoded.online_total : old.online_total,
                            suspicious: old.suspicious, test_online: old.test_online)
                        errorText = "采集异常：\(decoded.error ?? "在线数据暂时采不到")。下面是上次数据，可能不完整"
                    } else {
                        data = decoded
                        errorText = "采集异常：\(decoded.error ?? "在线数据暂时采不到")。当前列表可能不完整"
                    }
                } else {
                    errorText = "疑似账户加载失败：\(decoded.error ?? "后端返回 ok=false")\(data == nil ? "" : "。下面是上次数据")"
                }
            } else {
                errorText = "疑似账户数据解析失败（HTTP \(code)）\(data == nil ? "" : "。下面是上次数据")"
            }
        } catch let e as URLError where e.code == .timedOut {
            if !Task.isCancelled {
                errorText = "请求超时，网络慢\(data == nil ? "" : "。下面是上次数据")"
            }
        } catch {
            if !Task.isCancelled {
                errorText = "网络请求失败：\(error.localizedDescription)\(data == nil ? "" : "。下面是上次数据")"
            }
        }
    }

    func doBan(_ account: FuyaoSuspiciousData.Account, ban: Bool) {
        guard busyId == nil, !account.is_admin, !account.is_test else { return }
        let bannedVal = ban ? 1 : 0
        guard let url = signed("/adjust", "\(account.id),0,0,\(bannedVal)",
                               "id=\(account.id)&gb=0&days=0&banned=\(bannedVal)") else {
            actionFailed = true; actionText = "操作地址生成失败，没有执行，请重试"; return
        }
        busyId = account.id; actionText = nil
        Task {
            var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 30
            req.setValue("StatusApp/1.10.11", forHTTPHeaderField: "User-Agent")
            var ok = false
            var msg = "后端没有返回结果"
            do {
                let (d, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 {
                    msg = "登录失效（401），回账户页重新输入管理密码"
                } else if let r = try? JSONDecoder().decode(FuyaoOpResult.self, from: d) {
                    ok = r.ok
                    msg = r.error ?? (r.ok ? "" : "后端返回 ok=false（HTTP \(code)）")
                } else {
                    msg = "操作结果解析失败（HTTP \(code)）"
                }
            } catch {
                msg = "网络请求失败：\(error.localizedDescription)"
            }
            await load()
            busyId = nil
            actionFailed = !ok
            if ok {
                actionText = errorText == nil
                    ? "已\(ban ? "封禁" : "解封") \(account.email)，列表已刷新"
                    : "已\(ban ? "封禁" : "解封") \(account.email)，但列表刷新有异常，下拉核对"
            } else {
                actionText = "\(ban ? "封禁" : "解封")失败：\(msg)，下拉刷新核对账号状态"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.spacing) {
            GlassCard {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("⚠️ 疑似账户").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                        Spacer()
                        Text("\(data?.suspicious.count ?? 0) 个")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor((data?.suspicious.isEmpty ?? true) ? greenInk : Color.red)
                            .monospacedDigit()
                    }
                    if let data {
                        Text("含近7天历史疑似，下线也保留可封禁 · 在线 \(data.online_total) 个 · 采集 \(clockText(data.collected_at))\(loading ? " · 刷新中…" : "")")
                            .font(.system(size: 13)).foregroundColor(muted).monospacedDigit()
                    } else {
                        Text(loading ? "加载中…" : "暂无数据")
                            .font(.system(size: 13)).foregroundColor(muted)
                    }
                }
            }
            if let actionText {
                Text(actionText).font(.system(size: 13, weight: .semibold))
                    .foregroundColor(actionFailed ? Color.red : greenInk)
            }
            if let errorText {
                VStack(alignment: .leading, spacing: 8) {
                    Text(errorText).font(.system(size: 13, weight: .semibold)).foregroundColor(.red)
                    Button(loading ? "加载中…" : "重新加载") { Task { await load() } }
                        .font(.system(size: 14, weight: .semibold)).foregroundColor(blue)
                        .disabled(loading)
                }
            }
            if let data {
                if data.suspicious.isEmpty {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(data.collector_ok ? "暂无疑似账户" : "暂无疑似账户（采集异常）")
                                .font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                            Text("在线账号 \(data.online_total) 个 · 采集 \(clockText(data.collected_at))")
                                .font(.system(size: 13)).foregroundColor(muted).monospacedDigit()
                            if !data.collector_ok {
                                Text("采集异常期间不能确认真的没有疑似账户，恢复后会自动刷新。")
                                    .font(.system(size: 13)).foregroundColor(.orange)
                            }
                        }
                    }
                } else {
                    ForEach(data.suspicious) { account in
                        accountCard(account, testSection: false)
                    }
                }
                if !data.test_online.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("测试账号在线（\(data.test_online.count)）")
                            .font(.system(size: 15, weight: .semibold)).foregroundColor(ink)
                        Text("测试账号只展示，不提供封禁。")
                            .font(.system(size: 12)).foregroundColor(muted)
                    }.padding(.top, 4)
                    ForEach(data.test_online) { account in
                        accountCard(account, testSection: true)
                    }
                }
            } else if errorText == nil {
                GlassCard {
                    HStack(spacing: 12) {
                        Text("加载中…").foregroundColor(muted)
                        Button("重新加载") { Task { await load() } }
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                            .disabled(loading)
                    }
                }
            }
        }
        // 切入自动加载 + 父级下拉 refreshTick 触发; 停留每30秒自动刷新
        .task(id: "\(active)-\(refreshTick)") {
            guard active else { return }
            await load()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if Task.isCancelled { break }
                await load()
            }
        }
        .alert(
            confirmBan ? "封禁这个账号？" : "解封这个账号？",
            isPresented: Binding(get: { confirmTarget != nil }, set: { if !$0 { confirmTarget = nil } })
        ) {
            if let a = confirmTarget {
                Button(confirmBan ? "确认封禁" : "确认解封",
                       role: confirmBan ? .destructive : nil) {
                    let target = a; let ban = confirmBan; confirmTarget = nil
                    doBan(target, ban: ban)
                }
            }
            Button("取消", role: .cancel) { confirmTarget = nil }
        } message: {
            if let a = confirmTarget {
                Text(confirmBan
                     ? "\(a.email)：封禁后该账号将无法正常使用扶摇节点，直到你在这里或用户列表解封。套餐和余额不会被删除。"
                     : "\(a.email)：解封后该账号恢复正常使用扶摇节点。")
            }
        }
    }

    func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundColor(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.14)).clipShape(Capsule())
    }
    func infoRow(_ label: String, _ value: String, color: Color = ink) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).font(.system(size: 13)).foregroundColor(muted)
                .frame(width: 76, alignment: .leading)
            Text(value).font(.system(size: 13)).foregroundColor(color)
            Spacer(minLength: 0)
        }
    }
    func accountCard(_ a: FuyaoSuspiciousData.Account, testSection: Bool) -> some View {
        let key = "\(testSection ? "test" : "susp")-\(a.id)"
        let expanded = expandedKey == key
        let overLimit = a.device_limit > 0 && a.online_count > a.device_limit
        return GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    expandedKey = expanded ? nil : key
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Dot(ok: !a.banned)
                            Text(a.email.isEmpty ? "账号 #\(a.id)" : a.email)
                                .font(.system(size: 14, weight: .semibold)).foregroundColor(ink)
                                .lineLimit(1)
                            if a.banned { badge("已封禁", .red) }
                            if a.history { badge("历史疑似", .orange) }
                            if a.is_test || testSection { badge("测试", purple) }
                            if a.is_admin { badge("管理员", purple) }
                            Spacer()
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11)).foregroundColor(muted)
                        }
                        HStack(spacing: 8) {
                            Text("套餐 \(a.plan.isEmpty ? "未知" : a.plan)")
                                .font(.system(size: 13)).foregroundColor(muted).lineLimit(1)
                            Spacer()
                            Text("在线IP \(a.online_count)/\(a.device_limit > 0 ? "\(a.device_limit)" : "不限")")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(overLimit ? Color.red : ink).monospacedDigit()
                        }
                        infoRow("省份", a.provinces.isEmpty ? "未知" : a.provinces.joined(separator: "、"))
                        infoRow("节点", a.nodes.isEmpty ? "未知" : a.nodes.joined(separator: "、"))
                        infoRow("疑似原因",
                                a.reasons.isEmpty ? "后端未提供" : a.reasons.joined(separator: "；"),
                                color: a.reasons.isEmpty ? muted : Color.orange)
                        infoRow(a.history ? "最近触发" : "持续", a.history ? "\(clockText(a.last_suspicious_at)) · 最后在线 \(clockText(a.last_seen))" : "\(durationText(a.since)) · 最后在线 \(clockText(a.last_seen))")
                        infoRow("24h撞上限", "\(a.hit_count_24h) 次")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
                if !testSection && !a.is_test && !a.is_admin {
                    Button { confirmBan = !a.banned; confirmTarget = a } label: {
                        Text(busyId == a.id ? "处理中…" : (a.banned ? "解封这个账号" : "封禁这个账号"))
                            .font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 11)
                            .background(a.banned ? greenInk : Color.red).clipShape(Capsule())
                    }.buttonStyle(.plain).disabled(busyId != nil)
                }
                if expanded {
                    Divider()
                    Text("在线 IP 明细（\(a.ips.count)）")
                        .font(.system(size: 14, weight: .semibold)).foregroundColor(ink)
                    if a.ips.isEmpty {
                        Text("后端未提供 IP 明细").font(.system(size: 13)).foregroundColor(muted)
                    } else {
                        ForEach(Array(a.ips.enumerated()), id: \.offset) { _, ip in
                            ipRow(ip)
                        }
                    }
                    if testSection || a.is_test {
                        Text("测试账号，只展示，不提供封禁。")
                            .font(.system(size: 13)).foregroundColor(muted)
                    } else if a.is_admin {
                        Text("管理员账号，不提供封禁。")
                            .font(.system(size: 13)).foregroundColor(muted)
                    }
                }
            }
        }
    }
    func ipRow(_ ip: FuyaoSuspiciousData.IPInfo) -> some View {
        let place = [ip.country, ip.province, ip.city, ip.isp]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(ip.ip.isEmpty ? "IP 未知" : ip.ip)
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(ink)
                    .monospacedDigit().lineLimit(1)
                Spacer()
                Text("最后在线 \(clockText(ip.last_seen))")
                    .font(.system(size: 12)).foregroundColor(muted).monospacedDigit()
            }
            Text(place.isEmpty ? "归属地未知" : place)
                .font(.system(size: 12)).foregroundColor(muted)
            if !ip.nodes.isEmpty {
                Text("节点：\(ip.nodes.joined(separator: "、"))")
                    .font(.system(size: 12)).foregroundColor(muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(Color.white.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: 扶摇推广代理管理
// 容错解码：后端若把布尔发成 0/1、数字发成浮点/字符串、字段缺失或为 null，
// 不能让整个代理列表解码失败只剩「加载中」。缺失字段给默认值，ok=false 时带 error。
extension KeyedDecodingContainer {
    func flexBool(_ key: Key) -> Bool {
        if let v = try? decode(Bool.self, forKey: key) { return v }
        if let v = try? decode(Int.self, forKey: key) { return v != 0 }
        if let v = try? decode(String.self, forKey: key) {
            return v == "1" || v.lowercased() == "true"
        }
        return false
    }
    func flexInt(_ key: Key) -> Int {
        if let v = try? decode(Int.self, forKey: key) { return v }
        if let v = try? decode(Double.self, forKey: key) { return Int(v) }
        if let v = try? decode(String.self, forKey: key) { return Int(v) ?? 0 }
        return 0
    }
    func flexDouble(_ key: Key) -> Double {
        if let v = try? decode(Double.self, forKey: key) { return v }
        if let v = try? decode(String.self, forKey: key) { return Double(v) ?? 0 }
        return 0
    }
    func flexString(_ key: Key) -> String {
        if let v = try? decode(String.self, forKey: key) { return v }
        if let v = try? decode(Int.self, forKey: key) { return String(v) }
        return ""
    }
    func flexOptInt(_ key: Key) -> Int? {
        guard contains(key), !((try? decodeNil(forKey: key)) ?? true) else { return nil }
        return flexInt(key)
    }
    func flexOptString(_ key: Key) -> String? {
        guard contains(key), !((try? decodeNil(forKey: key)) ?? true) else { return nil }
        let v = flexString(key)
        return v.isEmpty ? nil : v
    }
    func flexBoolDefault(_ key: Key, _ fallback: Bool) -> Bool {
        guard contains(key), !((try? decodeNil(forKey: key)) ?? true) else { return fallback }
        return flexBool(key)
    }
    func flexStringArray(_ key: Key) -> [String] {
        if let v = try? decodeIfPresent([String].self, forKey: key) { return v }
        if let v = try? decodeIfPresent([Int].self, forKey: key) { return v.map(String.init) }
        let single = flexString(key)
        return single.isEmpty ? [] : [single]
    }
}
struct FuyaoAgentsData: Decodable {
    struct Coupon: Decodable, Identifiable {
        let id: Int; let code: String; let name: String; let show: Bool
        let limit_use: Int?; let used: Int; let ended_at: Double; let status: String
        enum CodingKeys: String, CodingKey { case id, code, name, show, limit_use, used, ended_at, status }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.flexInt(.id); code = c.flexString(.code); name = c.flexString(.name)
            show = c.flexBool(.show); limit_use = c.flexOptInt(.limit_use)
            used = c.flexInt(.used); ended_at = c.flexDouble(.ended_at)
            let st = c.flexString(.status)
            status = st.isEmpty ? (show ? "启用中" : "已停用") : st
        }
    }
    struct Suspicious: Decodable, Identifiable {
        let order_id: Int; let email: String; let reasons: [String]; let paid_at: Double
        var id: Int { order_id }
        enum CodingKeys: String, CodingKey { case order_id, email, reasons, paid_at }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            order_id = c.flexInt(.order_id); email = c.flexString(.email)
            reasons = (try? c.decode([String].self, forKey: .reasons)) ?? []
            paid_at = c.flexDouble(.paid_at)
        }
    }
    struct Commission: Decodable {
        let paid_users: Int; let orders: Int; let total_paid_cents: Int
        let pending_cents: Int; let settled_cents: Int; let withdrawn_cents: Int
        let withdrawable_cents: Int; let can_withdraw: Bool; let tier: String; let rate: Int?
        let balance_only_cents: Int?; let suspicious: [Suspicious]?
        enum CodingKeys: String, CodingKey {
            case paid_users, orders, total_paid_cents, pending_cents, settled_cents
            case withdrawn_cents, withdrawable_cents, can_withdraw, tier, rate
            case balance_only_cents, suspicious
        }
        init() {
            paid_users = 0; orders = 0; total_paid_cents = 0; pending_cents = 0
            settled_cents = 0; withdrawn_cents = 0; withdrawable_cents = 0
            can_withdraw = false; tier = "30%"; rate = nil
            balance_only_cents = nil; suspicious = nil
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            paid_users = c.flexInt(.paid_users); orders = c.flexInt(.orders)
            total_paid_cents = c.flexInt(.total_paid_cents)
            pending_cents = c.flexInt(.pending_cents)
            settled_cents = c.flexInt(.settled_cents)
            withdrawn_cents = c.flexInt(.withdrawn_cents)
            withdrawable_cents = c.flexInt(.withdrawable_cents)
            can_withdraw = c.flexBool(.can_withdraw)
            let t = c.flexString(.tier); tier = t.isEmpty ? "30%" : t
            rate = c.flexOptInt(.rate)
            balance_only_cents = c.flexOptInt(.balance_only_cents)
            suspicious = try? c.decode([Suspicious].self, forKey: .suspicious)
        }
    }
    struct Agent: Decodable, Identifiable {
        let id: Int; let name: String; let remark: String
        let invite_code: String; let invite_email: String?; let invite_link: String
        let enabled: Bool; let source: String?; let frozen: Int?
        let coupon: Coupon?; let commission: Commission
        enum CodingKeys: String, CodingKey {
            case id, name, remark, invite_code, invite_email, invite_link
            case enabled, source, frozen, coupon, commission
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.flexInt(.id); name = c.flexString(.name); remark = c.flexString(.remark)
            invite_code = c.flexString(.invite_code)
            invite_email = c.flexOptString(.invite_email)
            invite_link = c.flexString(.invite_link)
            // enabled 缺失时默认启用，避免把正常代理误显示停用；后端明确发 0/false 才停用
            enabled = c.contains(.enabled) ? c.flexBool(.enabled) : true
            source = c.flexOptString(.source); frozen = c.flexOptInt(.frozen)
            coupon = try? c.decode(Coupon.self, forKey: .coupon)
            commission = (try? c.decode(Commission.self, forKey: .commission)) ?? Commission()
        }
    }
    struct Overview: Decodable {
        let pending_cents: Int; let withdrawable_cents: Int; let withdrawn_cents: Int
        enum CodingKeys: String, CodingKey { case pending_cents, withdrawable_cents, withdrawn_cents }
        init() { pending_cents = 0; withdrawable_cents = 0; withdrawn_cents = 0 }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pending_cents = c.flexInt(.pending_cents)
            withdrawable_cents = c.flexInt(.withdrawable_cents)
            withdrawn_cents = c.flexInt(.withdrawn_cents)
        }
    }
    let ok: Bool; let error: String?
    let agents: [Agent]; let orphan_coupons: [Coupon]; let overview: Overview
    enum CodingKeys: String, CodingKey { case ok, error, agents, orphan_coupons, overview }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = c.contains(.ok) ? c.flexBool(.ok) : true
        error = c.flexOptString(.error)
        agents = (try? c.decode([Agent].self, forKey: .agents)) ?? []
        orphan_coupons = (try? c.decode([Coupon].self, forKey: .orphan_coupons)) ?? []
        overview = (try? c.decode(Overview.self, forKey: .overview)) ?? Overview()
    }
}
struct FuyaoOpResult: Decodable {
    let ok: Bool; let error: String?
    enum CodingKeys: String, CodingKey { case ok, error, message }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = c.contains(.ok) ? c.flexBool(.ok) : false
        error = c.flexOptString(.error) ?? c.flexOptString(.message)
    }
}

struct FuyaoAgentsView: View {
    enum Mode { case agents, coupons }
    let session: String
    let legacyToken: String
    var mode: Mode = .agents
    @State private var data: FuyaoAgentsData?
    @State private var errorText: String?
    @State private var busy = false
    @State private var showCreate = false
    @State private var showCouponCreate = false
    @State private var detail: FuyaoAgentsData.Agent?
    @State private var orphanDetail: FuyaoAgentsData.Coupon?
    @State private var confirmText: String?
    @State private var confirmAction: (() -> Void)?
    @State private var loading = false

    func yuan(_ cents: Int) -> String { String(format: "¥%.2f", Double(cents) / 100) }
    func couponDate(_ ts: Double) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: ts))
    }
    func signedURL(_ path: String, params: [String: String] = [:]) -> URL? {
        let canon = params.keys.sorted().map { "\($0)=\(params[$0]!)" }.joined(separator: "&")
        let t = String(Int(Date().timeIntervalSince1970))
        let key = SymmetricKey(data: Data((session.isEmpty ? legacyToken : session).utf8))
        let sig = HMAC<SHA256>.authenticationCode(for: Data("\(t)\(path)\(canon)".utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
        var comps = URLComponents(string: "https://status.shiluo.net/api/fuyao-admin\(path)")!
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "t", value: t), URLQueryItem(name: "s", value: sig)]
        return comps.url
    }
    func load() async {
        // 没登录时别拿空密钥签名去请求（必 401 还看不出原因），直接说清
        guard !session.isEmpty || !legacyToken.isEmpty else {
            if data == nil { errorText = "还没登录：先在账户页输入管理密码登录，再回代理页" }
            return
        }
        guard !loading else { return }
        loading = true
        defer { loading = false }
        var lastError = "代理数据加载失败，下拉重试"
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000) }
            guard let url = signedURL("/agents") else { lastError = "请求地址生成失败"; break }
            var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 30
            req.setValue("StatusApp/1.10.1", forHTTPHeaderField: "User-Agent")
            do {
                let (d, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 {
                    if data == nil { errorText = "登录失效（401），回账户页重新输入管理密码" }
                    return
                }
                if code == 403 { lastError = "被防护拦截（403），稍后下拉重试"; continue }
                if code >= 500 { lastError = "服务器繁忙（\(code)），下拉重试"; continue }
                do {
                    let decoded = try JSONDecoder().decode(FuyaoAgentsData.self, from: d)
                    if !decoded.ok {
                        lastError = decoded.error ?? "后端返回失败（HTTP \(code)）"
                        break
                    }
                    data = decoded; errorText = nil; return
                } catch {
                    // 带上状态码和解码细节，方便定位是哪个字段对不上，不再只报笼统失败
                    let detail = String("\(error)".prefix(160))
                    lastError = "代理数据解析失败（HTTP \(code)）：\(detail)"
                    break
                }
            } catch let e as URLError where e.code == .timedOut {
                lastError = "请求超时，网络慢，下拉重试"
            } catch {
                lastError = "网络请求失败：\(error.localizedDescription)，下拉重试"
            }
        }
        if data == nil { errorText = lastError }
    }
    func op(_ path: String, _ params: [String: String]) {
        guard !session.isEmpty || !legacyToken.isEmpty else {
            errorText = "还没登录：先在账户页输入管理密码登录"; return
        }
        guard !busy, let url = signedURL(path, params: params) else { return }
        busy = true
        Task {
            var opError: String?
            var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 30
            req.setValue("StatusApp/1.10.1", forHTTPHeaderField: "User-Agent")
            do {
                let (d, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 { opError = "登录失效（401），回账户页重新输入管理密码" }
                else if let r = try? JSONDecoder().decode(FuyaoOpResult.self, from: d) {
                    if !r.ok { opError = r.error ?? "操作失败（HTTP \(code)）" }
                } else { opError = "操作结果解析失败（HTTP \(code)）" }
            } catch {
                opError = "操作请求失败：\(error.localizedDescription)"
            }
            await load()
            if let opError { errorText = opError }
            busy = false
        }
    }
    func confirm(_ text: String, _ action: @escaping () -> Void) {
        confirmText = text; confirmAction = action
    }

    var allCoupons: [(coupon: FuyaoAgentsData.Coupon, owner: String)] {
        var list: [(FuyaoAgentsData.Coupon, String)] = []
        for ag in data?.agents ?? [] { if let cp = ag.coupon { list.append((cp, "代理·\(ag.name)")) } }
        for cp in data?.orphan_coupons ?? [] { list.append((cp, "独立活动码")) }
        return list
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Layout.spacing) {
            if mode == .coupons { couponsBody }
            if mode == .agents, let ov = data?.overview {
                GlassCard {
                    HStack(spacing: 0) {
                        cell("佣金待结算", yuan(ov.pending_cents), purple)
                        cell("可提现合计", yuan(ov.withdrawable_cents), greenInk)
                        cell("已提现", yuan(ov.withdrawn_cents), blue)
                    }
                }
            } else if mode == .agents && loading {
                GlassCard {
                    Text("佣金总览加载中…").font(.system(size: 14)).foregroundColor(muted)
                }
            }
            if let errorText, data != nil {
                Text(errorText).font(.system(size: 13, weight: .semibold)).foregroundColor(.red)
            }
            if mode == .agents { GlassCard {
                VStack(spacing: 0) {
                    HStack {
                        Text("推广代理").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                        Spacer()
                        if busy { Text("操作中…").font(.system(size: 12)).foregroundColor(muted) }
                        Button("新建代理") { showCreate = true }
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                    }.padding(.bottom, 6)
                    ForEach(Array((data?.agents ?? []).enumerated()), id: \.element.id) { i, ag in
                        agentRow(ag)
                        if i < (data?.agents.count ?? 1) - 1 { Divider() }
                    }
                    if data != nil && (data?.agents.isEmpty ?? false) {
                        Text("还没有代理，点右上角新建").foregroundColor(muted).padding(.vertical, 9)
                    }
                    if data == nil {
                        if loading {
                            Text("加载中…").foregroundColor(muted).padding(.vertical, 9)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(errorText ?? "代理列表还没加载")
                                    .font(.system(size: 13, weight: .semibold)).foregroundColor(.red)
                                Button("重新加载") { Task { await load() } }
                                    .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
                        }
                    }
                }
            }

            }
        }
        .task(id: session + "|" + legacyToken) { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $showCreate) {
            FuyaoAgentCreateView { params in
                showCreate = false
                confirm("确认新建代理「\(params["name"] ?? "")」？") { op("/agent-create", params) }
            }
        }
        .sheet(isPresented: $showCouponCreate) {
            FuyaoCouponCreateView { params in
                showCouponCreate = false
                confirm("确认新建优惠码「\(params["code"]?.isEmpty == false ? params["code"]! : "自动生成")」（\(params["limit_use"] ?? "100")张/\(params["days"] ?? "30")天/8折）？") { op("/coupon-create", params) }
            }
        }
        .sheet(item: $orphanDetail) { cp in
            FuyaoCouponEditView(coupon: cp,
                onOp: { params in orphanDetail = nil; op("/coupon-op", params) },
                onConfirm: { text, action in orphanDetail = nil; confirm(text, action) })
        }
        .sheet(item: $detail) { ag in
            FuyaoAgentDetailView(agent: ag, yuan: yuan,
                onOp: { path, params in detail = nil; op(path, params) },
                onConfirm: { text, action in detail = nil; confirm(text, action) })
        }
        .alert("确认操作", isPresented: Binding(get: { confirmText != nil },
               set: { if !$0 { confirmText = nil } })) {
            Button("取消", role: .cancel) { confirmText = nil }
            Button("确认") { let a = confirmAction; confirmText = nil; a?() }
        } message: { Text(confirmText ?? "") }
    }

    @ViewBuilder var couponsBody: some View {
        GlassCard {
            HStack(spacing: 0) {
                cell("优惠码总数", "\(allCoupons.count)", blue)
                cell("启用中", "\(allCoupons.filter { $0.coupon.show }.count)", greenInk)
                cell("已使用", "\(allCoupons.reduce(0) { $0 + $1.coupon.used })", purple)
            }
        }
        GlassCard {
            VStack(spacing: 0) {
                HStack {
                    Text("优惠码管理").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                    Spacer()
                    if busy { Text("操作中…").font(.system(size: 12)).foregroundColor(muted) }
                    Button("新建优惠码") { showCouponCreate = true }
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                }.padding(.bottom, 6)
                Text("结账8折、每账号限用一次，与代理佣金分开管理。停码不影响代理链接佣金。")
                    .font(.system(size: 12)).foregroundColor(muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 4)
                ForEach(Array(allCoupons.enumerated()), id: \.element.coupon.id) { i, item in
                    Button { orphanDetail = item.coupon } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.coupon.code).font(.system(size: 15, weight: .semibold)).foregroundColor(ink)
                                Spacer()
                                Text(item.coupon.status).font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(item.coupon.show ? greenInk : muted)
                            }
                            Text("\(item.owner) · \(item.coupon.name) · 已用 \(item.coupon.used)/\(item.coupon.limit_use ?? 0) · 到期 \(couponDate(item.coupon.ended_at))")
                                .font(.system(size: 12)).foregroundColor(muted).lineLimit(1)
                        }.padding(.vertical, 9)
                    }.buttonStyle(.plain)
                    if i < allCoupons.count - 1 { Divider() }
                }
                if data != nil && allCoupons.isEmpty {
                    Text("还没有优惠码，点右上角新建").foregroundColor(muted).padding(.vertical, 9)
                }
                if data == nil {
                    if loading { Text("加载中…").foregroundColor(muted).padding(.vertical, 9) }
                    else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(errorText ?? "优惠码还没加载").font(.system(size: 13, weight: .semibold)).foregroundColor(.red)
                            Button("重新加载") { Task { await load() } }
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
                    }
                }
            }
        }
    }
    func cell(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 19, weight: .bold)).foregroundColor(color).monospacedDigit()
            Text(title).font(.system(size: 12)).foregroundColor(muted)
        }.frame(maxWidth: .infinity)
    }
    func agentRow(_ ag: FuyaoAgentsData.Agent) -> some View {
        Button { detail = ag } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Dot(ok: ag.enabled)
                    Text(ag.name).font(.system(size: 15, weight: .semibold)).foregroundColor(ink).lineLimit(1)
                    if ag.source == "auto20" { badge("拉满20自动升级", purple) }
                    if (ag.frozen ?? 0) == 1 { badge("佣金冻结", .red) }
                    if !(ag.commission.suspicious ?? []).isEmpty { badge("可疑订单", .orange) }
                    Spacer()
                }
                Text("拉新链接佣金 \(ag.commission.tier)，观众走邀请首单9折")
                    .font(.system(size: 12)).foregroundColor(muted)
                HStack(spacing: 10) {
                    Text("付费 \(ag.commission.paid_users) 人").font(.system(size: 12)).foregroundColor(muted)
                    Text("待结算 \(yuan(ag.commission.pending_cents))").font(.system(size: 12)).foregroundColor(muted)
                    Text("可提现 \(yuan(ag.commission.withdrawable_cents))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(ag.commission.can_withdraw ? greenInk : muted)
                    if ag.commission.can_withdraw { badge("满¥50可提现", greenInk) }
                }
            }.padding(.vertical, 9)
        }.buttonStyle(.plain)
    }
    func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundColor(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.14)).clipShape(Capsule())
    }
}

struct FuyaoAgentCreateView: View {
    var onSubmit: ([String: String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var remark = ""
    @State private var email = ""
    @State private var withCoupon = false
    @State private var code = ""
    @State private var limitUse = "100"
    @State private var days = "30"
    var body: some View {
        NavigationView {
            Form {
                Section("代理") {
                    TextField("代理名称/博主名", text: $name)
                    TextField("备注（选填）", text: $remark)
                    TextField("代理邮箱（选填，留空自动建账号）", text: $email)
                        .keyboardType(.emailAddress).autocorrectionDisabled()
                    Text("拉新链接复用代理账号邀请码，和网站邀请链接同一条；佣金实付30%，满¥50可提现。")
                        .font(.system(size: 12)).foregroundColor(muted)
                }
                Section("优惠码（可选）") {
                    Toggle("开通优惠码（结账8折）", isOn: $withCoupon)
                    if withCoupon {
                        TextField("优惠码（留空自动生成）", text: $code).autocorrectionDisabled()
                        HStack { Text("限量"); Spacer(); TextField("100", text: $limitUse)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 80) }
                        HStack { Text("有效期天数"); Spacer(); TextField("30", text: $days)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 80) }
                        Text("首次付费月付8折，每账号一次；季付/流量包/试用不适用。")
                            .font(.system(size: 12)).foregroundColor(muted)
                    }
                }
            }
            .navigationTitle("新建代理")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        var p = ["name": name, "remark": remark, "email": email,
                                 "with_coupon": withCoupon ? "1" : "0"]
                        if withCoupon { p["code"] = code; p["limit_use"] = limitUse; p["days"] = days }
                        onSubmit(p)
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct FuyaoAgentDetailView: View {
    let agent: FuyaoAgentsData.Agent
    var yuan: (Int) -> String
    var onOp: (String, [String: String]) -> Void
    var onConfirm: (String, @escaping () -> Void) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var newCode = ""
    @State private var rateInput = ""
    @State private var editCode = ""
    @State private var editLimit = "100"
    @State private var editDays = "30"
    @State private var openLimit = "100"
    @State private var openDays = "30"
    var body: some View {
        NavigationView {
            List {
                Section("代理") {
                    row("名称", agent.name)
                    if !agent.remark.isEmpty { row("备注", agent.remark) }
                    row("来源", agent.source == "auto20" ? "拉满20付费自动升级" : "站长手动开通")
                    row("状态", agent.enabled ? "启用中" : "已停用")
                    row("佣金比例", "\(agent.commission.rate ?? 30)%（实付）")
                    if !agent.invite_link.isEmpty {
                        Button("复制拉新链接（邀请码管归因）") {
                            UIPasteboard.general.string = agent.invite_link
                        }
                        Text(agent.invite_link).font(.system(size: 12)).foregroundColor(muted)
                    }
                }
                Section("佣金") {
                    row("付费人数", "\(agent.commission.paid_users)")
                    row("订单实付总额", yuan(agent.commission.total_paid_cents))
                    row("待结算（7天内）", yuan(agent.commission.pending_cents))
                    row("可提现", yuan(agent.commission.withdrawable_cents)
                        + (agent.commission.can_withdraw ? "（满¥50）" : "（未满¥50）"))
                    row("已提现", yuan(agent.commission.withdrawn_cents))
                    if (agent.commission.balance_only_cents ?? 0) > 0 {
                        row("升级前返利（只抵扣）", yuan(agent.commission.balance_only_cents ?? 0))
                    }
                    if agent.commission.withdrawable_cents > 0 {
                        Button("标记提现已打款 \(yuan(agent.commission.withdrawable_cents))") {
                            onConfirm("确认已给「\(agent.name)」打款 \(yuan(agent.commission.withdrawable_cents))？标记后不可撤销。") {
                                onOp("/agent-withdraw", ["id": "\(agent.id)"])
                            }
                        }
                    }
                    HStack {
                        TextField("自定义佣金比例%（默认30）", text: $rateInput).keyboardType(.numberPad)
                        Button("保存") {
                            onConfirm("把「\(agent.name)」佣金比例改成 \(rateInput)%？只影响之后订单，留审计记录。") {
                                onOp("/agent-rate", ["id": "\(agent.id)", "rate": rateInput])
                            }
                        }.disabled(rateInput.isEmpty)
                    }
                    if (agent.frozen ?? 0) == 1 {
                        Button("解冻佣金") {
                            onConfirm("解冻「\(agent.name)」的佣金？") {
                                onOp("/agent-freeze", ["id": "\(agent.id)", "frozen": "0"])
                            }
                        }
                    } else {
                        Button("冻结佣金（可疑时）", role: .destructive) {
                            onConfirm("冻结「\(agent.name)」的佣金？冻结后不能提现，解冻后恢复。") {
                                onOp("/agent-freeze", ["id": "\(agent.id)", "frozen": "1"])
                            }
                        }
                    }
                }
                if let sus = agent.commission.suspicious, !sus.isEmpty {
                    Section("可疑订单（不计佣金/升级人数）") {
                        ForEach(sus) { s in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.email).font(.system(size: 13, weight: .semibold))
                                Text(s.reasons.joined(separator: "、"))
                                    .font(.system(size: 12)).foregroundColor(.orange)
                            }
                        }
                    }
                }
                Section("优惠码（结账8折）") {
                    if let cp = agent.coupon {
                        row("优惠码", cp.code)
                        row("已用/限量", "\(cp.used)/\(cp.limit_use ?? 0)")
                        row("状态", cp.status)
                        row("到期", couponDate(cp.ended_at))
                        Button("复制优惠码") { UIPasteboard.general.string = cp.code }
                        TextField("编辑码字", text: $editCode).autocorrectionDisabled()
                            .textInputAutocapitalization(.characters)
                        HStack {
                            Text("限量"); Spacer()
                            TextField("100", text: $editLimit).keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing).frame(width: 90)
                        }
                        HStack {
                            Text("有效期（从今天起天数）"); Spacer()
                            TextField("30", text: $editDays).keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing).frame(width: 90)
                        }
                        Button("保存编辑（码字/限量/有效期）") {
                            onConfirm("把优惠码改成 \(editCode.uppercased())、限量 \(editLimit) 张、有效期 \(editDays) 天？已用记录保留。") {
                                onOp("/agent-coupon", ["id": "\(agent.id)", "action": "edit",
                                    "code": editCode.uppercased(), "limit_use": editLimit, "days": editDays])
                            }
                        }.disabled(editCode.trimmingCharacters(in: .whitespaces).isEmpty)
                        if cp.show {
                            Button("停用优惠码（不影响链接佣金）", role: .destructive) {
                                onConfirm("停用优惠码 \(cp.code)？代理链接和已产生佣金不受影响。") {
                                    onOp("/agent-coupon", ["id": "\(agent.id)", "action": "disable"])
                                }
                            }
                        } else {
                            Button("重新开放优惠码") {
                                onConfirm("重新开放优惠码 \(editCode.uppercased())（限量 \(editLimit)、\(editDays) 天）？") {
                                    onOp("/agent-coupon", ["id": "\(agent.id)", "action": "enable",
                                        "code": editCode.uppercased(), "limit_use": editLimit, "days": editDays])
                                }
                            }
                        }
                    } else {
                        Text("该代理没有优惠码，观众走邀请首单9折。")
                            .font(.system(size: 13)).foregroundColor(muted)
                    }
                    TextField(agent.coupon == nil ? "新优惠码（留空自动生成）" : "更换为新优惠码",
                              text: $newCode).autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                    HStack {
                        Text("限量"); Spacer()
                        TextField("100", text: $openLimit).keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing).frame(width: 90)
                    }
                    HStack {
                        Text("有效期天数"); Spacer()
                        TextField("30", text: $openDays).keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing).frame(width: 90)
                    }
                    Button(agent.coupon == nil ? "开放优惠码" : "更换优惠码") {
                        onConfirm(agent.coupon == nil ? "给「\(agent.name)」开放优惠码（\(openLimit)张/\(openDays)天/首单8折）？"
                                                      : "更换优惠码？旧码立即停用。") {
                            onOp("/agent-coupon", ["id": "\(agent.id)",
                                "action": agent.coupon == nil ? "enable" : "replace",
                                "code": newCode.uppercased(), "limit_use": openLimit, "days": openDays])
                        }
                    }
                }
                Section {
                    if agent.enabled {
                        Button("停用代理（链接归因+优惠码同时失效）", role: .destructive) {
                            onConfirm("停用代理「\(agent.name)」？拉新链接归因和优惠码同时失效，已产生佣金记录保留。") {
                                onOp("/agent-toggle", ["id": "\(agent.id)", "enabled": "0"])
                            }
                        }
                    } else {
                        Button("启用代理") {
                            onConfirm("启用代理「\(agent.name)」？") {
                                onOp("/agent-toggle", ["id": "\(agent.id)", "enabled": "1"])
                            }
                        }
                    }
                }
            }
            .navigationTitle(agent.name)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onAppear {
                if let cp = agent.coupon {
                    editCode = cp.code
                    editLimit = "\(cp.limit_use ?? 100)"
                    editDays = "\(max(1, Int((cp.ended_at - Date().timeIntervalSince1970) / 86400)))"
                }
            }
        }
    }
    func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundColor(muted); Spacer(); Text(v).fontWeight(.semibold) }
    }
    func couponDate(_ ts: Double) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: ts))
    }
}


struct FuyaoCouponCreateView: View {
    var onSubmit: ([String: String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var code = ""
    @State private var limitUse = "100"
    @State private var days = "30"
    var body: some View {
        NavigationView {
            Form {
                Section("优惠码（独立活动码，不绑代理）") {
                    TextField("名称（如博主名/活动名）", text: $name)
                    TextField("优惠码（留空自动生成）", text: $code).autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                    HStack { Text("限量"); Spacer(); TextField("100", text: $limitUse)
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 80) }
                    HStack { Text("有效期天数"); Spacer(); TextField("30", text: $days)
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 80) }
                    Text("结账8折，每账号限用一次；季付/流量包/试用/免费期内不可用，与邀请9折不叠加。")
                        .font(.system(size: 12)).foregroundColor(muted)
                }
            }
            .navigationTitle("新建优惠码")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("新建") { onSubmit(["name": name, "code": code.uppercased(),
                        "limit_use": limitUse, "days": days]) }
                }
            }
        }
    }
}

struct FuyaoCouponEditView: View {
    let coupon: FuyaoAgentsData.Coupon
    var onOp: ([String: String]) -> Void
    var onConfirm: (String, @escaping () -> Void) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var limitUse = "100"
    @State private var days = "30"
    var body: some View {
        NavigationView {
            Form {
                Section("优惠码") {
                    HStack { Text("名称").foregroundColor(muted); Spacer(); Text(coupon.name).fontWeight(.semibold) }
                    HStack { Text("已用/限量").foregroundColor(muted); Spacer()
                        Text("\(coupon.used)/\(coupon.limit_use ?? 0)").fontWeight(.semibold) }
                    HStack { Text("状态").foregroundColor(muted); Spacer(); Text(coupon.status).fontWeight(.semibold) }
                    HStack { Text("到期").foregroundColor(muted); Spacer()
                        Text(couponDate(coupon.ended_at)).fontWeight(.semibold) }
                    Button("复制优惠码") { UIPasteboard.general.string = coupon.code }
                }
                Section("编辑") {
                    TextField("码字", text: $code).autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                    HStack { Text("限量"); Spacer()
                        TextField("100", text: $limitUse).keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing).frame(width: 90) }
                    HStack { Text("有效期（从今天起天数）"); Spacer()
                        TextField("30", text: $days).keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing).frame(width: 90) }
                    Button("保存编辑") {
                        onConfirm("把优惠码改成 \(code.uppercased())、限量 \(limitUse) 张、有效期 \(days) 天？") {
                            onOp(["coupon_id": "\(coupon.id)", "action": "edit",
                                  "code": code.uppercased(), "limit_use": limitUse, "days": days])
                        }
                    }.disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section {
                    if coupon.show {
                        Button("停用优惠码", role: .destructive) {
                            onConfirm("停用优惠码 \(coupon.code)？") {
                                onOp(["coupon_id": "\(coupon.id)", "action": "disable"])
                            }
                        }
                    } else {
                        Button("重新开放优惠码") {
                            onConfirm("重新开放优惠码 \(code.uppercased())（限量 \(limitUse)、\(days) 天）？") {
                                onOp(["coupon_id": "\(coupon.id)", "action": "enable",
                                      "code": code.uppercased(), "limit_use": limitUse, "days": days])
                            }
                        }
                    }
                }
            }
            .navigationTitle(coupon.code)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onAppear {
                code = coupon.code
                limitUse = "\(coupon.limit_use ?? 100)"
                days = "\(max(1, Int((coupon.ended_at - Date().timeIntervalSince1970) / 86400)))"
            }
        }
    }
    func couponDate(_ ts: Double) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: ts))
    }
}

// MARK: 到期清单（tasks.json expiry_items）
struct ExpiryData: Decodable {
    struct Item: Decodable, Identifiable {
        let name: String?; let title: String?
        let expires_at: String?; let expiry: String?; let date: String?
        let days_left: Int?; let remaining_days: Int?; let days: Int?
        let auto_renew: Bool?; let urgent: Bool?
        var id: String { (name ?? title ?? "") + (expires_at ?? expiry ?? date ?? "") }
        var displayName: String { name ?? title ?? "未命名" }
        var displayDate: String { expires_at ?? expiry ?? date ?? "" }
        var displayDays: Int? { days_left ?? remaining_days ?? days }
    }
    let expiry_items: [Item]?
}
struct ExpiryListView: View {
    @State private var items: [ExpiryData.Item] = []
    @State private var loaded = false
    @State private var expanded = false
    @State private var errorText: String?

    func load() async {
        guard let url = URL(string: "https://status.shiluo.net/api/tasks") else { return }
        var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 15
        req.setValue("StatusApp/1.10.1", forHTTPHeaderField: "User-Agent")
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { errorText = "到期清单加载失败（HTTP \(code)）"; loaded = true; return }
            let decoded = try JSONDecoder().decode(ExpiryData.self, from: d)
            items = (decoded.expiry_items ?? []).sorted {
                ($0.displayDays ?? 9999) < ($1.displayDays ?? 9999)
            }
            errorText = nil
        } catch {
            errorText = "到期清单加载失败：\(error.localizedDescription)"
        }
        loaded = true
    }

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Text("到期清单").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                        Spacer()
                        if loaded && !items.isEmpty {
                            Text("共 \(items.count) 项").font(.system(size: 12)).foregroundColor(muted)
                        }
                        Text(expanded ? "收起" : "展开")
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(blue)
                    }
                }.buttonStyle(.plain)
                if !loaded {
                    Text("加载中…").foregroundColor(muted).font(.system(size: 13))
                } else if let errorText {
                    HStack(spacing: 10) {
                        Text(errorText).foregroundColor(.red).font(.system(size: 13, weight: .semibold))
                        Button("重试") { Task { loaded = false; await load() } }
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                    }
                } else if items.isEmpty {
                    Text("暂无到期数据").foregroundColor(muted).font(.system(size: 13))
                } else if expanded {
                    ForEach(items) { item in itemRow(item) }
                } else {
                    // 默认折叠：只露最近到期的一项，其余点展开看全清单
                    if let nearest = items.first { itemRow(nearest) }
                    if items.count > 1 {
                        Button("展开看全部 \(items.count) 项") {
                            withAnimation(.easeInOut(duration: 0.2)) { expanded = true }
                        }.font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                    }
                }
            }
        }
        .task { await load() }
    }

    func itemRow(_ item: ExpiryData.Item) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName).font(.system(size: 14, weight: .semibold))
                    .foregroundColor(ink).lineLimit(1)
                Text(item.displayDate + ((item.auto_renew ?? false) ? " · 自动续费" : " · 手动续费"))
                    .font(.system(size: 12)).foregroundColor(muted)
            }
            Spacer()
            if let d = item.displayDays {
                Text(d < 0 ? "已过期 \(-d) 天" : "剩 \(d) 天")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor((item.urgent ?? (d <= 30)) ? .red : muted)
            }
        }.padding(.vertical, 4)
    }
}

// MARK: Bark 通知设置（总览页底部折叠卡，灵动岛开关下面；不占代理页）
// 保存/测试走与代理页相同的签名请求，会话从本机保存的扶摇登录态读取。
struct BarkSettingsView: View {
    @AppStorage("fuyaoToken") private var token = ""
    @AppStorage("fuyaoSession") private var session = ""
    @AppStorage("barkNode") private var barkNode = true
    @AppStorage("barkOrder") private var barkOrder = true
    @AppStorage("barkWithdraw") private var barkWithdraw = true
    @AppStorage("barkCoupon") private var barkCoupon = true
    @AppStorage("barkExpiry") private var barkExpiry = true
    @State private var expanded = false
    @State private var busy = false
    @State private var statusText: String?
    @State private var statusIsError = false

    var onCount: Int {
        [barkNode, barkOrder, barkWithdraw, barkCoupon, barkExpiry].filter { $0 }.count
    }

    func signedURL(_ path: String, params: [String: String] = [:]) -> URL? {
        let canon = params.keys.sorted().map { "\($0)=\(params[$0]!)" }.joined(separator: "&")
        let t = String(Int(Date().timeIntervalSince1970))
        let key = SymmetricKey(data: Data((session.isEmpty ? token : session).utf8))
        let sig = HMAC<SHA256>.authenticationCode(for: Data("\(t)\(path)\(canon)".utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
        var comps = URLComponents(string: "https://status.shiluo.net/api/fuyao-admin\(path)")!
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "t", value: t), URLQueryItem(name: "s", value: sig)]
        return comps.url
    }
    func op(_ path: String, _ params: [String: String], okText: String) {
        guard !session.isEmpty || !token.isEmpty else {
            statusText = "还没登录：先去扶摇页输入管理密码登录，再回来保存"
            statusIsError = true; return
        }
        guard !busy, let url = signedURL(path, params: params) else { return }
        busy = true; statusText = nil
        Task {
            var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 30
            req.setValue("StatusApp/1.10.1", forHTTPHeaderField: "User-Agent")
            do {
                let (d, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 {
                    statusText = "登录失效（401），去扶摇页重新输入管理密码"; statusIsError = true
                } else if let r = try? JSONDecoder().decode(FuyaoOpResult.self, from: d) {
                    statusText = r.ok ? okText : (r.error ?? "操作失败（HTTP \(code)）")
                    statusIsError = !r.ok
                } else {
                    statusText = "操作结果解析失败（HTTP \(code)）"; statusIsError = true
                }
            } catch {
                statusText = "请求失败：\(error.localizedDescription)"; statusIsError = true
            }
            busy = false
        }
    }

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Text("🔔 Bark 通知").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                        Spacer()
                        Text("已开 \(onCount)/5").font(.system(size: 12)).foregroundColor(muted)
                        Text(expanded ? "收起" : "展开")
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(blue)
                    }
                }.buttonStyle(.plain)
                if expanded {
                    Text("Key 已存后端，App 里不用填。告警与 Telegram 并行推送。")
                        .font(.system(size: 12)).foregroundColor(muted)
                    Toggle("节点/网站故障", isOn: $barkNode)
                    Toggle("扶摇新订单待确认", isOn: $barkOrder)
                    Toggle("代理提现申请", isOn: $barkWithdraw)
                    Toggle("优惠码用完", isOn: $barkCoupon)
                    Toggle("机器/域名到期", isOn: $barkExpiry)
                    HStack(spacing: 10) {
                        Button("保存分类开关") {
                            op("/bark-save", ["node": barkNode ? "1" : "0", "order": barkOrder ? "1" : "0",
                                "withdraw": barkWithdraw ? "1" : "0", "coupon": barkCoupon ? "1" : "0",
                                "expiry": barkExpiry ? "1" : "0"], okText: "已保存")
                        }.font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                        Button("发送测试通知") { op("/bark-test", [:], okText: "测试通知已发送，看手机 Bark") }
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(greenInk)
                        if busy { Text("处理中…").font(.system(size: 12)).foregroundColor(muted) }
                    }
                    if let statusText {
                        Text(statusText).font(.system(size: 13, weight: .semibold))
                            .foregroundColor(statusIsError ? .red : greenInk)
                    }
                }
            }.font(.system(size: 14))
        }
    }
}

// MARK: 接码专区（今日订单/收入/退款、待审核、待付款、上游、最近订单）
// 数据走 /api/fuyao-admin/slsms: 复用扶摇管理会话签名, 接码管理密钥只在后端
struct SlsmsData: Codable {
    struct Today: Codable {
        let orders: Int; let revenue: Double; let refunds: Double
        let done: Int; let waiting: Int; let refunded: Int
        let rechargeOrders: Int; let rechargePaid: Double
    }
    struct Total: Codable { let orders: Int; let revenue: Double; let refunds: Double }
    struct Order: Codable, Identifiable {
        let id: String; let kind: String; let label: String
        let amount: Double; let state: String; let method: String?
        let created: Double; let screenshotAt: Double?; let expiresAt: Double?; let hasProof: Bool?
    }
    struct Price: Codable { let name: String; let cost: Double; let count: Int }
    struct Upstream: Codable {
        let ok: Bool; let down: Bool; let checkedAt: Double
        let balance: Double?; let prices: [String: Price]
    }
    let ok: Bool; let now: Double; let today: Today; let total: Total
    let pendingReview: [Order]; let pendingPayment: [Order]; let recent: [Order]
    let upstream: Upstream
}

// 付款截图: 按订单号稳定加载一次并缓存。旧写法在 body 里现签 URL(t 每秒变),
// 全局 3 秒刷新一重绘 AsyncImage 就换新 URL 反复重下, 永远转圈还拖卡整页。
struct SlsmsProofImage: View {
    let orderId: String
    let large: Bool
    let makeURL: () -> URL?
    var onTap: (() -> Void)? = nil
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0
    private static let cache = NSCache<NSString, UIImage>()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: large ? nil : 220)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .onTapGesture { onTap?() }
            } else if failed {
                VStack(spacing: 8) {
                    Text("截图加载失败（可能已过期）")
                        .font(.system(size: 13)).foregroundColor(muted)
                    Button("重试加载") { failed = false; attempt += 1 }
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 18).padding(.vertical, 8)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(Color.black.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 18)
            }
        }
        .task(id: "\(orderId)-\(attempt)") { await loadOnce() }
    }
    func loadOnce() async {
        if let hit = Self.cache.object(forKey: orderId as NSString) { image = hit; return }
        guard let url = makeURL() else { failed = true; return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        req.setValue("StatusApp/1.10.9", forHTTPHeaderField: "User-Agent")
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { failed = true; return }
            // 解码/缩图放后台线程, 大截图不在主线程解码卡滚动
            let maxPx = large ? 1600 : 900
            let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let src = CGImageSourceCreateWithData(d as CFData, nil) else { return UIImage(data: d) }
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceThumbnailMaxPixelSize: maxPx,
                                             kCGImageSourceCreateThumbnailWithTransform: true]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                    return UIImage(cgImage: cg)
                }
                return UIImage(data: d)
            }.value
            guard let img else { failed = true; return }
            Self.cache.setObject(img, forKey: orderId as NSString)
            image = img
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

struct SlsmsView: View, Equatable {
    // 父视图被全局 Store 每 3 秒刷新重绘时, 接码页输入没变就不重跑 body
    static func == (a: SlsmsView, b: SlsmsView) -> Bool { a.active == b.active }
    let active: Bool
    init(active: Bool) {
        self.active = active
        // 本地缓存秒开: 上次数据先显示, 后台静默刷新, 不整页空白等接口(冷缓存实测约6秒)
        if let raw = UserDefaults.standard.data(forKey: "slsmsCacheV1"),
           let cached = try? JSONDecoder().decode(SlsmsData.self, from: raw) {
            _data = State(initialValue: cached)
        }
    }
    @AppStorage("fuyaoToken") private var token = ""
    @AppStorage("fuyaoSession") private var session = ""
    @State private var data: SlsmsData?
    @State private var errorText: String?
    @State private var loading = false
    @State private var busyId: String?
    @State private var actionText: String?
    @State private var confirmTarget: SlsmsData.Order?
    @State private var confirmAction = "confirm"
    @State private var proofOrder: SlsmsData.Order?
    @State private var lastLoadAt: Date?

    func signed(_ path: String, _ canon: String, _ query: String) -> URL? {
        let t = String(Int(Date().timeIntervalSince1970))
        let key = SymmetricKey(data: Data((session.isEmpty ? token : session).utf8))
        let sig = HMAC<SHA256>.authenticationCode(for: Data("\(t)\(path)\(canon)".utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
        return URL(string: "https://status.shiluo.net/api/fuyao-admin\(path)?\(query)&t=\(t)&s=\(sig)")
    }
    func proofURL(_ id: String) -> URL? { signed("/slsms-proof", "id=\(id)", "id=\(id)") }
    func doAction(_ order: SlsmsData.Order, _ action: String) {
        guard busyId == nil,
              let url = signed("/slsms-action", "action=\(action)&id=\(order.id)", "action=\(action)&id=\(order.id)")
        else { return }
        busyId = order.id; actionText = nil
        Task {
            var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 30
            req.setValue("StatusApp/1.10.9", forHTTPHeaderField: "User-Agent")
            struct R: Decodable { let ok: Bool; let already: Bool?; let message: String? }
            do {
                let (d, _) = try await URLSession.shared.data(for: req)
                if let r = try? JSONDecoder().decode(R.self, from: d) {
                    actionText = r.message ?? (r.ok ? "处理完成" : "处理失败")
                } else { actionText = "处理结果解析失败，下拉刷新核对" }
            } catch { actionText = "网络失败，下拉刷新核对订单状态" }
            busyId = nil
            await load(force: true)
        }
    }

    func load(force: Bool = false) async {
        guard !session.isEmpty || !token.isEmpty else {
            errorText = "还没登录：先去扶摇页输入管理密码登录一次，再回来下拉刷新"
            return
        }
        guard !loading else { return }
        // 节流: 切页签/轮询触发的重复加载 10 秒内只跑一次; 下拉和操作后 force
        if !force, data != nil, let lastLoadAt, Date().timeIntervalSince(lastLoadAt) < 10 { return }
        loading = true; defer { loading = false }
        let t = String(Int(Date().timeIntervalSince1970))
        let key = SymmetricKey(data: Data((session.isEmpty ? token : session).utf8))
        let sig = HMAC<SHA256>.authenticationCode(for: Data("\(t)/slsms".utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
        guard let url = URL(string: "https://status.shiluo.net/api/fuyao-admin/slsms?t=\(t)&s=\(sig)") else { return }
        var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 15
        req.setValue("StatusApp/1.10.9", forHTTPHeaderField: "User-Agent")
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 {
                errorText = "登录失效，去扶摇页重新输入管理密码"; session = ""; return
            }
            if let decoded = try? JSONDecoder().decode(SlsmsData.self, from: d), decoded.ok {
                data = decoded; errorText = nil; lastLoadAt = Date()
                if let raw = try? JSONEncoder().encode(decoded) {
                    UserDefaults.standard.set(raw, forKey: "slsmsCacheV1")
                }
            } else if data == nil {
                errorText = "接码数据加载失败（HTTP \(code)），下拉重试"
            }
        } catch {
            if data == nil { errorText = "网络请求失败，下拉重试" }
        }
    }
    func money(_ v: Double) -> String { String(format: "¥%.2f", v) }
    func stateText(_ s: String) -> String {
        ["waiting": "等待验证码", "done": "已收码", "refunded": "已退款",
         "pending_payment": "待付款", "pending_review": "待审核", "paid": "已到账",
         "rejected": "已拒绝", "cancelled": "已取消", "expired": "超时未付款"][s] ?? s
    }
    func stateColor(_ s: String) -> Color {
        switch s {
        case "done", "paid": return greenInk
        case "pending_review": return Color.orange
        case "waiting", "pending_payment": return blue
        case "refunded", "rejected", "expired", "cancelled": return muted
        default: return muted
        }
    }
    func clock(_ ms: Double) -> String {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: ms / 1000))
    }
    func cell(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.system(size: 19, weight: .bold)).foregroundColor(color).lineLimit(1)
            Text(title).font(.system(size: 12)).foregroundColor(muted)
        }.frame(maxWidth: .infinity)
    }
    @ViewBuilder func orderRow(_ o: SlsmsData.Order, showId: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(o.label + ((o.method == "alipay") ? " · 支付宝" : (o.method == "usdt-trc20" ? " · USDT" : "")))
                    .font(.system(size: 14, weight: .semibold)).foregroundColor(ink)
                Text((showId ? o.id + " · " : "") + clock(o.created))
                    .font(.system(size: 12)).foregroundColor(muted).lineLimit(1)
            }
            Spacer()
            Text(money(o.amount)).font(.system(size: 14, weight: .semibold)).foregroundColor(ink)
            Text(stateText(o.state)).font(.system(size: 12, weight: .semibold))
                .foregroundColor(stateColor(o.state))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(stateColor(o.state).opacity(0.13)).clipShape(Capsule())
        }.padding(.vertical, 7)
    }
    @ViewBuilder func orderCard(_ title: String, _ orders: [SlsmsData.Order], empty: String, showId: Bool = false) -> some View {
        GlassCard {
            VStack(spacing: 0) {
                HStack {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                    Spacer()
                    Text("\(orders.count) 笔").font(.system(size: 13)).foregroundColor(muted)
                }.padding(.bottom, 4)
                if orders.isEmpty {
                    Text(empty).font(.system(size: 13)).foregroundColor(muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
                } else {
                    ForEach(Array(orders.enumerated()), id: \.element.id) { i, o in
                        orderRow(o, showId: showId)
                        if i < orders.count - 1 { Divider() }
                    }
                }
            }
        }
    }

    var body: some View {
        ZStack {
            Background()
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.spacing) {
                    PageHeader(title: "接码", allOK: data?.upstream.ok ?? false, hasData: data != nil)
                    if let errorText {
                        Text(errorText).font(.system(size: 13, weight: .semibold)).foregroundColor(.red)
                    }
                    if let d = data {
                        GlassCard {
                            VStack(spacing: 12) {
                                HStack(spacing: 0) {
                                    cell("今日下单", "\(d.today.orders)", blue)
                                    cell("成功收入", money(d.today.revenue), greenInk)
                                    cell("退回余额", money(d.today.refunds), Color.orange)
                                }
                                Divider()
                                HStack(spacing: 0) {
                                    cell("已收码", "\(d.today.done)", greenInk)
                                    cell("等验证码", "\(d.today.waiting)", blue)
                                    cell("充值到账", money(d.today.rechargePaid), purple)
                                }
                                Text("累计下单 \(d.total.orders) 单 · 成功收入 \(money(d.total.revenue)) · 退回余额 \(money(d.total.refunds))（退款不算收入）")
                                    .font(.system(size: 12)).foregroundColor(muted)
                            }
                        }
                        if let actionText {
                            Text(actionText).font(.system(size: 13, weight: .semibold)).foregroundColor(greenInk)
                        }
                        if !d.pendingReview.isEmpty {
                            GlassCard {
                                VStack(spacing: 0) {
                                    HStack {
                                        Text("⚠️ 待审核").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                        Spacer()
                                        Text("\(d.pendingReview.count) 笔").font(.system(size: 13)).foregroundColor(muted)
                                    }.padding(.bottom, 4)
                                    ForEach(Array(d.pendingReview.enumerated()), id: \.element.id) { i, o in
                                        VStack(alignment: .leading, spacing: 8) {
                                            orderRow(o, showId: true)
                                            if o.hasProof == false {
                                                Text("无截图")
                                                    .font(.system(size: 13)).foregroundColor(muted)
                                                    .frame(maxWidth: .infinity).padding(.vertical, 18)
                                                    .background(Color.black.opacity(0.05))
                                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                            } else {
                                            SlsmsProofImage(orderId: o.id, large: false,
                                                            makeURL: { proofURL(o.id) },
                                                            onTap: { proofOrder = o })
                                            }
                                            Text(o.hasProof == false ? "这单没有付款截图，核对到账记录后再放行" : "点截图看大图，核对金额和备注订单号后再放行")
                                                .font(.system(size: 12)).foregroundColor(muted)
                                            HStack(spacing: 10) {
                                                Button {
                                                    confirmAction = "confirm"; confirmTarget = o
                                                } label: {
                                                    Text(busyId == o.id ? "处理中…" : "确认到账 \(money(o.amount))")
                                                        .font(.system(size: 15, weight: .semibold))
                                                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                                                }.buttonStyle(.borderedProminent).tint(greenInk)
                                                .disabled(busyId != nil)
                                                Button {
                                                    confirmAction = "reject"; confirmTarget = o
                                                } label: {
                                                    Text("未到账/拒绝")
                                                        .font(.system(size: 15, weight: .semibold))
                                                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                                                }.buttonStyle(.bordered).tint(.red)
                                                .disabled(busyId != nil)
                                            }
                                        }.padding(.vertical, 8)
                                        if i < d.pendingReview.count - 1 { Divider() }
                                    }
                                }
                            }
                        }
                        GlassCard {
                            VStack(spacing: 0) {
                                HStack {
                                    Text("待付款").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                    Spacer()
                                    Text("\(d.pendingPayment.count) 笔").font(.system(size: 13)).foregroundColor(muted)
                                }.padding(.bottom, 4)
                                if d.pendingPayment.isEmpty {
                                    Text("没有待付款订单").font(.system(size: 13)).foregroundColor(muted)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
                                } else {
                                    ForEach(Array(d.pendingPayment.enumerated()), id: \.element.id) { i, o in
                                        VStack(alignment: .leading, spacing: 8) {
                                            orderRow(o, showId: true)
                                            Text("未传截图。核对支付宝到账记录后可手动确认；确认没付款可取消。")
                                                .font(.system(size: 12)).foregroundColor(muted)
                                            HStack(spacing: 10) {
                                                Button {
                                                    confirmAction = "confirm"; confirmTarget = o
                                                } label: {
                                                    Text(busyId == o.id ? "处理中…" : "手动确认到账 \(money(o.amount))")
                                                        .font(.system(size: 15, weight: .semibold))
                                                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                                                }.buttonStyle(.borderedProminent).tint(greenInk)
                                                .disabled(busyId != nil)
                                                Button {
                                                    confirmAction = "cancel"; confirmTarget = o
                                                } label: {
                                                    Text("取消订单")
                                                        .font(.system(size: 15, weight: .semibold))
                                                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                                                }.buttonStyle(.bordered).tint(.red)
                                                .disabled(busyId != nil)
                                            }
                                        }.padding(.vertical, 8)
                                        if i < d.pendingPayment.count - 1 { Divider() }
                                    }
                                }
                            }
                        }
                        GlassCard {
                            VStack(spacing: 0) {
                                HStack {
                                    Text("上游 HeroSMS").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                    Spacer()
                                    Dot(ok: d.upstream.ok && !d.upstream.down)
                                    Text(d.upstream.down ? "故障中" : (d.upstream.ok ? "正常" : "无数据"))
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(d.upstream.ok && !d.upstream.down ? greenInk : .red)
                                }.padding(.bottom, 6)
                                HStack(spacing: 0) {
                                    cell("上游余额", d.upstream.balance.map { String(format: "$%.2f", $0) } ?? "—", blue)
                                    cell("约人民币", d.upstream.balance.map { "¥\(Int(($0 * 7.1).rounded()))" } ?? "—", muted)
                                }.padding(.bottom, 6)
                                ForEach(["tg", "go", "x", "ai", "wa"], id: \.self) { k in
                                    if let p = d.upstream.prices[k] {
                                        HStack {
                                            Text(p.name).font(.system(size: 14)).foregroundColor(ink)
                                            Spacer()
                                            Text(String(format: "成本 $%.3f", p.cost))
                                                .font(.system(size: 13)).foregroundColor(muted)
                                            Text("库存 \(p.count)").font(.system(size: 13)).foregroundColor(muted)
                                                .frame(width: 110, alignment: .trailing)
                                        }.padding(.vertical, 5)
                                        if k != "wa" { Divider() }
                                    }
                                }
                            }
                        }
                        orderCard("最近订单", d.recent, empty: "还没有订单")
                        Text("更新于 \(clock(d.now)) · 下拉刷新")
                            .font(.system(size: 12)).foregroundColor(muted)
                    } else if errorText == nil {
                        // 首次无缓存: 骨架占位, 不整页空白
                        ForEach(0..<3, id: \.self) { _ in
                            GlassCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.07))
                                        .frame(width: 140, height: 16)
                                    RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.05))
                                        .frame(maxWidth: .infinity).frame(height: 44)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("加载中…").foregroundColor(muted)
                        }
                    }
                }.padding(.horizontal, Layout.page).padding(.top, Layout.page).padding(.bottom, 96)
            }.refreshable { await load(force: true) }
        }
        .alert(
            confirmAction == "confirm" ? "确认这笔已到账？" : (confirmAction == "cancel" ? "取消这笔待付款订单？" : "拒绝这笔订单？"),
            isPresented: Binding(get: { confirmTarget != nil }, set: { if !$0 { confirmTarget = nil } })
        ) {
            if let o = confirmTarget {
                Button(confirmAction == "confirm" ? "确认到账，放行 \(money(o.amount))" : (confirmAction == "cancel" ? "确认取消订单" : "确认拒绝"),
                       role: confirmAction == "confirm" ? nil : .destructive) {
                    let target = o; let act = confirmAction == "cancel" ? "reject" : confirmAction; confirmTarget = nil
                    doAction(target, act)
                }
            }
            Button("取消", role: .cancel) { confirmTarget = nil }
        } message: {
            if let o = confirmTarget {
                Text("订单 \(o.id) · \(money(o.amount))。\(confirmAction == "confirm" ? "放行后余额直接加到买家账户，同一单不会重复加。" : (confirmAction == "cancel" ? "取消后这单不再待付款，买家不会加余额。" : "拒绝后买家会收到未到账通知。"))")
            }
        }
        .sheet(item: $proofOrder) { o in
            NavigationStack {
                ScrollView([.vertical, .horizontal]) {
                    SlsmsProofImage(orderId: o.id, large: true,
                                    makeURL: { proofURL(o.id) })
                }
                .navigationTitle("支付截图 · \(o.id)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { proofOrder = nil }
                    }
                }
            }
        }
        .task {
            // 预取: App 启动后稍等1.5秒后台拉一次, 第一次点开接码页直接有数据
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await load()
        }
        .task(id: active) {
            guard active else { return }
            await load()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if Task.isCancelled { break }
                await load()
            }
        }
    }
}

// build trigger v1.10.13 build25 slsms pending payment actions
