import SwiftUI
import ActivityKit
import CryptoKit

// MARK: - Models
struct Traffic: Decodable { struct Node: Decodable { let tx: Double; let rx: Double }; let qr: Node?; let sub: Node?; let nextin: Node? }
struct Sys: Decodable {
    let cpu_pct: Double; let cpu_cores: Int; let load: [Double]
    let mem_used: Double; let mem_total: Double; let disk_used: Double; let disk_total: Double
    let uptime_sec: Double; let net_rx_total: Double; let net_tx_total: Double
    let net_rx_rate: Double; let net_tx_rate: Double
    struct Services: Decodable { let hysteria: Bool; let nginx: Bool }
    let services: Services
}
struct JpSys: Decodable {
    let cpu_pct: Double; let cpu_cores: Int
    let mem_used: Double; let mem_total: Double
    let disk_used: Double; let disk_total: Double
    let uptime_sec: Double
    let net_rx_rate: Double; let net_tx_rate: Double
    let month_used_bytes: Double; let quota_bytes: Double
    let relay_ok: Bool
}
struct Sites: Decodable {
    struct Site: Decodable, Identifiable {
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
struct Restock: Decodable {
    struct Item: Decodable, Identifiable {
        var id: Int
        let name: String; let price: String; let stock: Int; let in_stock: Bool
    }
    struct Product: Decodable, Identifiable {
        var id: String { key }
        let key: String; let name: String; let url: String; let price: String
        let status: String; let checked_at: Double; let notified: Bool?
        let items: [Item]?
    }
    let updated_at: Double; let products: [Product]; let alert_configured: Bool?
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
    @Published var msHistory: [String: [Double]] = [:]
    private var timer: Timer?
    @Published var liveOn = false
    @Published var stress: Stress?
    @Published var intensity: Double = 100
    @Published var stressBusy = false
    @Published var sou: SouStats?
    @Published var bot: BotStats?
    private var lastBot: Date?
    @Published var restock: Restock?
    private var lastRestock: Date?
    @Published var probeJp: (ok: Bool, ms: Int)?
    @Published var probeUs: (ok: Bool, ms: Int)?
    // 流量大屏实时速率曲线：双机上下行合计，每秒采样，保留近 60 秒
    @Published var rateHistory: [Double] = []
    private var lastProbe: Date?
    private var activity: Activity<StatusAttributes>?

    var greencloud: Restock.Product? { restock?.products.first { $0.key == "greencloud" } }
    var vpsnatItems: [Restock.Item] {
        restock?.products.first { $0.key == "vpsnat" }?.items ?? []
    }
    var restockInCount: Int {
        (greencloud?.status == "in" ? 1 : 0) + vpsnatItems.filter(\.in_stock).count
    }
    var restockWatchCount: Int {
        (restock?.products.filter { $0.items == nil }.count ?? 0) + vpsnatItems.count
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
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
    func refresh() {
        Task {
            async let t: Traffic? = Self.get("traffic")
            async let s: Sys? = Self.get("sys")
            async let si: Sites? = Self.get("sites")
            async let ta: Tasks? = Self.get("tasks")
            async let so: SouStats? = Self.get("sou")
            async let j: JpSys? = Self.getURL("https://jp.shiluo.net/jp-sys")
            let (tv, sv, siv, tav, sov, jv) = await (t, s, si, ta, so, j)
            if let sov { sou = sov }
            if let tv { traffic = tv }
            if let sv { sys = sv }
            if let jv { jp = jv }
            if let siv {
                sites = siv
                for site in siv.sites {
                    msHistory[site.name] = Array(((msHistory[site.name] ?? []) + [Double(site.ms)]).suffix(20))
                }
            }
            if let tav { tasks = tav }
            if sys != nil || jp != nil {
                let rate = (sys?.net_rx_rate ?? 0) + (sys?.net_tx_rate ?? 0)
                    + (jp?.net_rx_rate ?? 0) + (jp?.net_tx_rate ?? 0)
                rateHistory = Array((rateHistory + [rate]).suffix(60))
            }
            if tv != nil || sv != nil { lastOK = Date() }
            if lastProbe == nil || Date().timeIntervalSince(lastProbe!) > 15 {
                lastProbe = Date()
                async let pj = Self.probeEntry("https://jp.shiluo.net/")
                async let pu = Self.probeEntry("https://sou.shiluo.net/")
                let (pjv, puv) = await (pj, pu)
                if let pjv { probeJp = pjv }
                if let puv { probeUs = puv }
            }
            if lastBot == nil || Date().timeIntervalSince(lastBot!) > 30 {
                lastBot = Date()
                if let b: BotStats = await Self.getURL(Self.botStatsURL()) { bot = b }
            }
            // 补货巡检亚特兰大机每 3 分钟一轮，App 侧 30 秒拉一次足够
            if lastRestock == nil || Date().timeIntervalSince(lastRestock!) > 30 {
                lastRestock = Date()
                if let r: Restock = await Self.get("restock") { restock = r }
            }
            if let st: Stress = await Self.stressCall("status", intensity: nil) { stress = st }
            if liveOn, let activity {
                await activity.update(.init(state: currentState(), staleDate: Date().addingTimeInterval(600)))
            }
        }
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
        var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 8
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
        var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 8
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
    var body: some View {
        TabView {
            OverviewView(store: store)
                .tabItem { Label("总览", systemImage: "gauge.with.dots.needle.50percent") }
            NodesView(store: store)
                .tabItem { Label("节点", systemImage: "point.3.connected.trianglepath.dotted") }
            SearchView(store: store)
                .tabItem { Label("搜索引擎", systemImage: "magnifyingglass") }
            SitesView(store: store)
                .tabItem { Label("网站", systemImage: "server.rack") }
            FuyaoView()
                .tabItem { Label("扶摇", systemImage: "person.2.fill") }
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
                    restockEntry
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
                    Text(store.lastOK.map { "实时更新 · 每1秒 · 上次 \(timeText($0.timeIntervalSince1970))" } ?? "正在连接…")
                        .font(.system(size: 13)).foregroundColor(muted).frame(maxWidth: .infinity)
                }.padding(.horizontal, Layout.page)
                .padding(.vertical, Layout.page)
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

    // 二级菜单入口：点进 VPS 补货大屏
    var restockEntry: some View {
        NavigationLink {
            RestockDashboardView(store: store)
        } label: {
            GlassCard {
                HStack(spacing: 12) {
                    Text("🛒").font(.system(size: 24))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("VPS 补货大屏").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                        Text("GreenCloud 东京 · VPSNAT 日本三网")
                            .font(.system(size: 12)).foregroundColor(muted)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(store.restock == nil ? "连接中"
                             : (store.restockInCount > 0 ? "\(store.restockInCount) 款有货" : "暂无货"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(store.restockInCount > 0 ? greenInk : muted)
                            .monospacedDigit()
                        Text(store.greencloud.map {
                                "东京 Mini \($0.status == "in" ? "有货" : ($0.status == "out" ? "缺货" : "待确认"))"
                             } ?? "每3分钟巡检")
                            .font(.system(size: 12)).foregroundColor(muted)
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
        let used = store.nodeTotal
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
                Text("已用 \(fmt(used)) / 5 TB").font(.system(size: 11)).foregroundColor(muted)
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
                .padding(.vertical, Layout.page)
            }.refreshable { store.refresh() }
        }
        .navigationTitle("流量大屏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    var atlantaTraffic: some View {
        let quota: Double = 5e12
        let used = store.nodeTotal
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

// MARK: VPS 补货大屏（总览二级页，液态玻璃浅色背景与全 App 一致）
// 数据：亚特兰大机每 3 分钟巡检 GreenCloud 配置页 + VPSNAT 日本售罄款，
// 经 status.shiluo.net/api/restock 下发；真有货只通知确认、不自行购买。
struct RestockDashboardView: View {
    @ObservedObject var store: Store

    var sortedItems: [Restock.Item] {
        store.vpsnatItems.sorted {
            if $0.in_stock != $1.in_stock { return $0.in_stock }
            return $0.stock > $1.stock
        }
    }

    func statusText(_ status: String) -> String {
        switch status {
        case "in": return "有货"
        case "out": return "缺货"
        case "blocked": return "被拦截"
        default: return "待确认"
        }
    }
    func statusColor(_ status: String) -> Color {
        switch status {
        case "in": return greenInk
        case "out": return muted
        default: return Color.orange
        }
    }

    var body: some View {
        ZStack {
            Background()
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.spacing) {
                    summaryCard
                    greencloudCard
                    vpsnatCard
                    Text("每3分钟巡检 · 真有货只通知确认、不自行购买")
                        .font(.system(size: 13)).foregroundColor(muted)
                        .frame(maxWidth: .infinity)
                }.padding(.horizontal, Layout.page)
                .padding(.vertical, Layout.page)
            }.refreshable { store.refresh() }
        }
        .navigationTitle("VPS 补货大屏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    var summaryCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("🛒 补货盯守").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                    Spacer()
                    Text(store.restock.map { "上次检查 \(timeText($0.updated_at))" } ?? "连接中")
                        .font(.system(size: 12)).foregroundColor(muted).monospacedDigit()
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                                    GridItem(.flexible())], spacing: 10) {
                    summaryCell("监控对象",
                                store.restock == nil ? "连接中" : "\(store.restockWatchCount)")
                    summaryCell("当前有货",
                                store.restock == nil ? "连接中" : "\(store.restockInCount)")
                    summaryCell("检查频率", "每3分钟")
                }
            }
        }
    }

    func summaryCell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundColor(muted)
            Text(value).font(.system(size: 22, weight: .bold)).foregroundColor(ink)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(Color.white.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    var greencloudCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("🎯 重点蹲守").font(.system(size: 12)).foregroundColor(muted)
                    Spacer()
                    if let gc = store.greencloud {
                        HStack(spacing: 6) {
                            Dot(ok: gc.status == "in")
                            Text(statusText(gc.status))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(statusColor(gc.status))
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(statusColor(gc.status).opacity(0.14))
                        .clipShape(Capsule())
                    }
                }
                Text(store.greencloud?.name ?? "GreenCloud 东京 Mini")
                    .font(.system(size: 20, weight: .bold)).foregroundColor(ink)
                Text(store.greencloud?.price ?? "连接中")
                    .font(.system(size: 14)).foregroundColor(muted)
                if let gc = store.greencloud {
                    HStack {
                        Text("上次检查 \(timeText(gc.checked_at))")
                            .font(.system(size: 12)).foregroundColor(muted).monospacedDigit()
                        Spacer()
                        if let url = URL(string: gc.url) {
                            Link("打开配置页", destination: url)
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(blue)
                        }
                    }
                }
            }
        }
    }

    var vpsnatCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("VPSNAT 日本三网").font(.system(size: 16, weight: .semibold))
                        .foregroundColor(ink)
                    Spacer()
                    Text(store.restock == nil ? "连接中"
                         : "\(store.vpsnatItems.filter(\.in_stock).count)/\(store.vpsnatItems.count) 有货")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(store.vpsnatItems.contains(where: \.in_stock) ? greenInk : muted)
                        .monospacedDigit()
                }.padding(.bottom, 6)
                ForEach(Array(sortedItems.enumerated()), id: \.element.id) { i, item in
                    HStack(alignment: .top, spacing: 10) {
                        Dot(ok: item.in_stock).padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.system(size: 14)).foregroundColor(ink)
                                .lineLimit(2)
                            Text(item.price.isEmpty ? "价格待确认" : item.price)
                                .font(.system(size: 12)).foregroundColor(muted)
                        }
                        Spacer()
                        Text(item.in_stock ? "有货 · 库存 \(item.stock)"
                             : (item.stock > 0 ? "暂不可订 · 库存 \(item.stock)" : "缺货"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(item.in_stock ? greenInk
                                             : (item.stock > 0 ? Color.orange : muted))
                            .monospacedDigit().multilineTextAlignment(.trailing)
                    }.padding(.vertical, 9)
                    if i < sortedItems.count - 1 {
                        Divider().padding(.leading, 19)
                    }
                }
                if store.restock == nil {
                    Text("加载中…").foregroundColor(muted).padding(.vertical, 9)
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
                    stressCard
                }.padding(.horizontal, Layout.page)
                .padding(.vertical, Layout.page)
            }.refreshable { store.refresh() }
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
                .padding(.vertical, Layout.page)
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
                .padding(.vertical, Layout.page)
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
    @AppStorage("fuyaoToken") private var token = ""
    @State private var tokenInput = ""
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
        let key = SymmetricKey(data: Data(token.utf8))
        let sig = HMAC<SHA256>.authenticationCode(for: Data("\(t)/\(action)\(extra)".utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
        let q = query.isEmpty ? "" : "\(query)&"
        return URL(string: "https://status.shiluo.net/api/fuyao-admin/\(action)?\(q)t=\(t)&s=\(sig)")
    }
    @State private var loading = false
    func load() async {
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if tok != token { token = tok }
        guard !tok.isEmpty, !loading else { return }
        loading = true
        defer { loading = false }
        var lastError = "网络请求失败，下拉重试"
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000) }
            guard let url = signedURL("list") else { return }
            var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 30
            req.setValue("StatusApp/1.9.1", forHTTPHeaderField: "User-Agent")
            do {
                let (d, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse else { lastError = "网络请求失败，下拉重试"; continue }
                if http.statusCode == 401 { errorText = "令牌不对，重新输入"; showTokenCard = true; return }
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
                req.setValue("StatusApp/1.9.1", forHTTPHeaderField: "User-Agent")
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
                    if token.isEmpty || showTokenCard {
                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("管理令牌").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                Text("首次打开粘贴管理令牌，存在本机，后续自动连接。")
                                    .font(.system(size: 13)).foregroundColor(muted)
                                SecureField("粘贴令牌", text: $tokenInput)
                                    .textFieldStyle(.roundedBorder)
                                    .autocorrectionDisabled()
                                Button("保存并连接") {
                                    token = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                    Task { await load() }
                                }.buttonStyle(.borderedProminent).tint(blue)
                            }
                        }
                    }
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
                    if data != nil {
                        TextField("搜索邮箱 / 渠道备注", text: $search)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                        GlassCard {
                            VStack(spacing: 0) {
                                HStack {
                                    Text("用户列表").font(.system(size: 16, weight: .semibold)).foregroundColor(ink)
                                    Spacer()
                                    Text("\(filtered.count) 人").font(.system(size: 13)).foregroundColor(muted)
                                    Button("换令牌") { showTokenCard = true }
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
                    } else if !token.isEmpty && !showTokenCard {
                        Text("加载中…").foregroundColor(muted)
                    }
                }.padding(.horizontal, Layout.page)
                .padding(.vertical, Layout.page)
            }.refreshable { await load() }
        }
        .task { await load() }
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
                    if user.banned { badge("已禁用", .red) }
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
                Button(user.banned ? "启用账号" : "禁用账号") {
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
