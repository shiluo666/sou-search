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
    @Published var sites: Sites?
    @Published var tasks: Tasks?
    @Published var lastOK: Date?
    @Published var rxHistory: [Double] = []
    @Published var txHistory: [Double] = []
    @Published var msHistory: [String: [Double]] = [:]
    private var timer: Timer?
    @Published var liveOn = false
    @Published var stress: Stress?
    @Published var intensity: Double = 100
    @Published var stressBusy = false
    @Published var latencyMs: Int?
    @Published var latencyHistory: [Double] = []
    @Published var sou: SouStats?
    @Published var probeMain: (ok: Bool, ms: Int)?
    @Published var probeBackup: (ok: Bool, ms: Int)?
    private var lastProbe: Date?
    private var activity: Activity<StatusAttributes>?

    func toggleLive() {
        if liveOn {
            liveOn = false
            Task { await activity?.end(nil, dismissalPolicy: .immediate); activity = nil }
        } else {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let state = currentState()
            do {
                activity = try Activity.request(attributes: StatusAttributes(title: "失落监控"),
                                                content: .init(state: state, staleDate: nil))
                liveOn = true
            } catch { liveOn = false }
        }
    }
    func currentState() -> StatusAttributes.ContentState {
        let q = traffic?.qr, su = traffic?.sub, nx = traffic?.nextin
        let total = (q?.tx ?? 0) + (q?.rx ?? 0) + (su?.tx ?? 0) + (su?.rx ?? 0) + (nx?.tx ?? 0) + (nx?.rx ?? 0)
        return .init(rxRate: sys?.net_rx_rate ?? 0, txRate: sys?.net_tx_rate ?? 0,
                     okCount: sites?.sites.filter(\.ok).count ?? 0,
                     totalSites: sites?.sites.count ?? 0, totalGB: total / 1e9,
                     cpuPct: sys?.cpu_pct ?? 0,
                     memPct: (sys?.mem_total ?? 0) > 0 ? (sys!.mem_used / sys!.mem_total * 100) : 0,
                     latencyMs: latencyMs ?? 0)
    }

    func start() {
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
            let (tv, sv, siv, tav, sov) = await (t, s, si, ta, so)
            if let sov { sou = sov }
            if let tv { traffic = tv }
            if let sv {
                sys = sv
                rxHistory = Array((rxHistory + [sv.net_rx_rate]).suffix(40))
                txHistory = Array((txHistory + [sv.net_tx_rate]).suffix(40))
            }
            if let siv {
                sites = siv
                for site in siv.sites {
                    msHistory[site.name] = Array(((msHistory[site.name] ?? []) + [Double(site.ms)]).suffix(20))
                }
            }
            if let tav { tasks = tav }
            if tv != nil || sv != nil { lastOK = Date() }
            if let ms = await Self.measureLatency() {
                latencyMs = ms
                latencyHistory = Array((latencyHistory + [Double(ms)]).suffix(40))
            }
            if lastProbe == nil || Date().timeIntervalSince(lastProbe!) > 15 {
                lastProbe = Date()
                async let pm = Self.probeEntry("https://sou.shiluo.net/")
                async let pb = Self.probeEntry("https://sou.slsms.top/")
                let (pmv, pbv) = await (pm, pb)
                if let pmv { probeMain = pmv }
                if let pbv { probeBackup = pbv }
            }
            if let st: Stress = await Self.stressCall("status", intensity: nil) { stress = st }
            if liveOn, let activity {
                await activity.update(.init(state: currentState(), staleDate: nil))
            }
        }
    }
    static func stressKey() -> String {
        let bytes: [UInt8] = [63, 98, 62, 104, 104, 62, 60, 109, 106, 104, 107, 63, 59, 105, 105, 110, 60, 99, 98, 105, 108, 111, 56, 106, 108, 60, 104, 57, 106, 107, 104, 109, 107, 59, 109, 60, 63, 59, 107, 57, 104, 104, 110, 108, 63, 106, 63, 106]
        return String(bytes: bytes.map { $0 ^ 0x5A }, encoding: .utf8) ?? ""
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
    static func measureLatency() async -> Int? {
        guard let url = URL(string: "https://status.shiluo.net/api/sys") else { return nil }
        var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 8
        let start = Date()
        guard let _ = try? await URLSession.shared.data(for: req) else { return nil }
        return Int(Date().timeIntervalSince(start) * 1000)
    }
    // 手机侧直测 sou 主/备入口（真实用户视角耗时，UA 供后端统计排除）
    static func probeEntry(_ urlString: String) async -> (ok: Bool, ms: Int)? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 8
        req.setValue("StatusApp-Probe/1.5", forHTTPHeaderField: "User-Agent")
        let start = Date()
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return (ok: false, ms: Int(Date().timeIntervalSince(start) * 1000))
        }
        return (ok: (200..<400).contains(http.statusCode),
                ms: Int(Date().timeIntervalSince(start) * 1000))
    }
    static func get<T: Decodable>(_ path: String) async -> T? {
        guard let url = URL(string: "https://status.shiluo.net/api/\(path)") else { return nil }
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
func uptimeText(_ s: Double) -> String {
    let d = Int(s) / 86400, h = Int(s) % 86400 / 3600, m = Int(s) % 3600 / 60
    return d > 0 ? "\(d)天\(h)小时" : "\(h)小时\(m)分"
}
func timeText(_ ts: Double) -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
    return f.string(from: Date(timeIntervalSince1970: ts))
}

let cyan = Color(red: 0.13, green: 0.83, blue: 0.93)
let purple = Color(red: 0.65, green: 0.45, blue: 0.98)
let pink = Color(red: 0.96, green: 0.45, blue: 0.71)
let green = Color(red: 0.20, green: 0.90, blue: 0.55)
let muted = Color(red: 0.62, green: 0.68, blue: 0.82)

// v3 统一排版：页边距 18 / 卡内边距 16 / 卡间距 14，全页共用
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
            .background(Color.white.opacity(0.055))
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1))
    }
}

struct Ring: View {
    let pct: Double; let label: String; let color: Color
    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 9)
                Circle().trim(from: 0, to: max(0.015, min(1, pct / 100)))
                    .stroke(color, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: color.opacity(0.8), radius: 6)
                Text("\(Int(pct.rounded()))%").font(.system(size: 19, weight: .bold)).foregroundColor(.white)
            }.frame(width: 82, height: 82)
            Text(label).font(.system(size: 14)).foregroundColor(muted)
        }.frame(maxWidth: .infinity)
    }
}

struct Sparkline: View {
    let values: [Double]; let color: Color; var height: CGFloat = 56
    var body: some View {
        GeometryReader { geo in
            let maxV = max(values.max() ?? 1, 1)
            let pts: [CGPoint] = values.enumerated().map { i, v in
                CGPoint(x: values.count > 1 ? geo.size.width * CGFloat(i) / CGFloat(values.count - 1) : 0,
                        y: geo.size.height - CGFloat(v / maxV) * (geo.size.height - 6) - 3)
            }
            ZStack {
                if pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: geo.size.height))
                        pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height)); p.closeSubpath()
                    }.fill(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.02)],
                                           startPoint: .top, endPoint: .bottom))
                    Path { p in p.move(to: pts[0]); pts.dropFirst().forEach { p.addLine(to: $0) } }
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .shadow(color: color.opacity(0.9), radius: 5)
                }
            }
        }.frame(height: height)
    }
}

struct Dot: View {
    let ok: Bool
    var body: some View {
        Circle().fill(ok ? green : Color.red).frame(width: 10, height: 10)
            .shadow(color: (ok ? green : Color.red).opacity(0.9), radius: 5)
    }
}

struct Pill: View {
    let text: String; let ok: Bool
    var body: some View {
        HStack(spacing: 6) { Dot(ok: ok); Text(text).font(.system(size: 14, weight: .semibold)) }
            .foregroundColor(ok ? green : Color.red)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.white.opacity(0.06)).clipShape(Capsule())
            .overlay(Capsule().stroke((ok ? green : Color.red).opacity(0.45), lineWidth: 1))
    }
}

// MARK: - Views
struct ContentView: View {
    @StateObject var store = Store()
    var body: some View {
        TabView {
            OverviewView(store: store)
                .tabItem { Label("总览", systemImage: "gauge.with.dots.needle.50percent") }
            SitesTasksView(store: store)
                .tabItem { Label("网站与任务", systemImage: "server.rack") }
        }
        .tint(cyan)
        .preferredColorScheme(.dark)
        .onAppear { store.start() }
    }
}

struct Background: View {
    var body: some View {
        ZStack {
            Color(red: 0.03, green: 0.05, blue: 0.13)
            RadialGradient(colors: [purple.opacity(0.45), .clear], center: .topTrailing, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [cyan.opacity(0.30), .clear], center: .leading, startRadius: 0, endRadius: 380)
            RadialGradient(colors: [pink.opacity(0.28), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 420)
        }.ignoresSafeArea()
    }
}

struct OverviewView: View {
    @ObservedObject var store: Store
    var allOK: Bool { (store.sites?.sites.allSatisfy(\.ok) ?? false) && (store.sys?.services.hysteria ?? false) }
    var body: some View {
        ZStack {
            Background()
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.spacing) {
                    HStack(alignment: .top, spacing: Layout.spacing) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 0) {
                                Text("失落").foregroundColor(.white)
                                Text("监控").foregroundStyle(LinearGradient(colors: [cyan, purple], startPoint: .leading, endPoint: .trailing))
                            }.font(.system(size: 34, weight: .bold))
                            Text("亚特兰大 VPS" + (store.sys.map { " · 已运行 \(uptimeText($0.uptime_sec))" } ?? " · 连接中…"))
                                .font(.system(size: 15)).foregroundColor(muted)
                        }
                        Spacer()
                        Pill(text: store.sites == nil ? "连接中" : (allOK ? "全部正常" : "有异常"), ok: allOK)
                    }
                    latencyCard
                    trafficCard
                    HStack(alignment: .top, spacing: Layout.spacing) {
                        nodeCard(title: "二维码节点", node: store.traffic?.qr, sub: "Hysteria2 · " + ((store.sys?.services.hysteria ?? false) ? "运行中" : "—"), color: cyan)
                            .frame(maxWidth: .infinity)
                        nodeCard(title: "订阅节点", node: store.traffic?.sub, sub: "Loon + Clash 合并", color: purple)
                            .frame(maxWidth: .infinity)
                    }
                    nodeCard(title: "Nextin 节点", node: store.traffic?.nextin, sub: "Nextin 独立订阅 · status.shiluo.net/nextin", color: pink)
                    quotaCard
                    souCard
                    sysCard
                    stressCard
                    sitesStrip
                    GlassCard {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("灵动岛实时速率").font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                                Text("锁屏和灵动岛显示上下行与站状态").font(.system(size: 13)).foregroundColor(muted)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(get: { store.liveOn }, set: { _ in store.toggleLive() }))
                                .labelsHidden().tint(cyan)
                        }
                    }
                    Text(store.lastOK.map { "实时更新 · 每1秒 · 上次 \(timeText($0.timeIntervalSince1970))" } ?? "正在连接 status.shiluo.net…")
                        .font(.system(size: 13)).foregroundColor(muted).frame(maxWidth: .infinity)
                }.padding(.horizontal, Layout.page)
                .padding(.vertical, Layout.page)
            }.refreshable { store.refresh() }
        }
    }
    var total: Double {
        let q = store.traffic?.qr, s = store.traffic?.sub, nx = store.traffic?.nextin
        return (q?.tx ?? 0) + (q?.rx ?? 0) + (s?.tx ?? 0) + (s?.rx ?? 0) + (nx?.tx ?? 0) + (nx?.rx ?? 0)
    }
    var trafficCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("本月节点总流量").foregroundColor(muted)
                    Spacer()
                    Text("实时更新 · 1秒").font(.system(size: 14, weight: .semibold)).foregroundColor(cyan)
                }.font(.system(size: 15))
                Text(fmt(total)).font(.system(size: 44, weight: .bold)).foregroundColor(.white)
                HStack(spacing: 18) {
                    Text("↓ 下载 \(fmt(store.sys?.net_rx_rate ?? 0))/s").foregroundColor(cyan)
                    Text("↑ 上传 \(fmt(store.sys?.net_tx_rate ?? 0))/s").foregroundColor(pink)
                }.font(.system(size: 15, weight: .semibold)).monospacedDigit()
                ZStack {
                    Sparkline(values: store.rxHistory, color: cyan, height: 64)
                    Sparkline(values: store.txHistory, color: pink, height: 64)
                }
            }
        }
    }
    var latencyCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("手机到 VPS 延迟").font(.system(size: 15)).foregroundColor(muted)
                    Spacer()
                    if let ms = store.latencyMs {
                        Text("\(ms) ms").font(.system(size: 30, weight: .bold))
                            .foregroundColor(ms < 150 ? green : (ms < 300 ? cyan : pink))
                            .monospacedDigit()
                    } else {
                        Text("测速中…").font(.system(size: 17, weight: .semibold)).foregroundColor(muted)
                    }
                }
                Sparkline(values: store.latencyHistory, color: green, height: 36)
                Text("每1秒请求 status 接口测往返耗时，含 Cloudflare 转发")
                    .font(.system(size: 12)).foregroundColor(muted)
            }
        }
    }
    var quotaCard: some View {
        GlassCard {
                let quota: Double = 5e12
                let pct = min(100, total / quota * 100)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("本月额度 5TB").font(.system(size: 13)).foregroundColor(muted)
                        Spacer()
                        Text(String(format: "已用 %.2f%% · 剩 %@", pct, fmt(max(0, quota - total))))
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(cyan)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.12))
                            Capsule().fill(LinearGradient(colors: [cyan, purple], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(4, geo.size.width * CGFloat(pct / 100)))
                                .shadow(color: cyan.opacity(0.8), radius: 4)
                        }
                    }.frame(height: 8)
                }
        }
    }
    func nodeCard(title: String, node: Traffic.Node?, sub: String, color: Color) -> some View {
        let t = (node?.tx ?? 0) + (node?.rx ?? 0)
        return GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack { Text(title).foregroundColor(muted); Spacer(); Dot(ok: node != nil) }
                    .font(.system(size: 15))
                Text(fmt(t)).font(.system(size: 26, weight: .bold)).foregroundColor(.white)
                Text(sub).font(.system(size: 13)).foregroundColor(muted)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule().fill(color).frame(width: geo.size.width * CGFloat(total > 0 ? t / total : 0))
                            .shadow(color: color.opacity(0.8), radius: 4)
                    }
                }.frame(height: 6)
            }
        }
    }
    var souCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("失落搜索 sou").font(.system(size: 19, weight: .bold)).foregroundColor(.white)
                    Spacer()
                    if let rate = store.sou?.hour.success_rate {
                        Text("成功率 \(String(format: "%.1f", rate))%")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(rate >= 95 ? green : (rate >= 85 ? cyan : pink))
                            .monospacedDigit()
                    } else {
                        Text(store.sou == nil ? "请求统计待后端上线" : "近1小时暂无请求")
                            .font(.system(size: 13)).foregroundColor(muted)
                    }
                }
                if let sou = store.sou {
                    HStack(spacing: 0) {
                        souStat(value: "\(sou.hour.total)", label: "近1小时请求", color: cyan)
                        souStat(value: "\(sou.today.total)", label: "今日请求", color: purple)
                        souStat(value: String(format: "%.1f", sou.rate_per_min), label: "次/分钟", color: pink)
                    }
                    Sparkline(values: sou.series60.map(Double.init), color: cyan, height: 44)
                    HStack(spacing: 14) {
                        Text("搜索 \(sou.hour.search)").foregroundColor(cyan)
                        Text("中转 \(sou.hour.proxy)").foregroundColor(purple)
                        Text("签名 \(sou.hour.sign)").foregroundColor(muted)
                        Spacer()
                        Text("4xx \(sou.hour.c4xx) · 5xx \(sou.hour.c5xx) · 断开 \(sou.hour.c499)")
                            .foregroundColor(sou.hour.c5xx > 0 ? pink : muted)
                    }.font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    if let ms = sou.hour.search_avg_ms {
                        Text("搜索平均耗时 \(ms)ms" + (sou.hour.proxy_avg_ms.map { " · 中转平均 \($0)ms" } ?? ""))
                            .font(.system(size: 13)).foregroundColor(muted).monospacedDigit()
                    }
                }
                VStack(spacing: 10) {
                    souEntryRow(name: "主入口", host: "sou.shiluo.net",
                                probe: store.probeMain, entry: store.sou?.entries.main)
                    souEntryRow(name: "备用入口", host: "sou.slsms.top",
                                probe: store.probeBackup, entry: store.sou?.entries.backup)
                    souEntryRow(name: "中转", host: "view.shiluo.net",
                                probe: nil, entry: store.sou?.entries.view)
                }
                Text("入口耗时为手机直测（每15秒）；请求量为服务器日志聚合，每30秒更新，不含搜索词")
                    .font(.system(size: 12)).foregroundColor(muted)
            }
        }
    }
    func souStat(value: String, label: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(size: 28, weight: .bold)).foregroundColor(.white).monospacedDigit()
            Text(label).font(.system(size: 13)).foregroundColor(color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    func souEntryRow(name: String, host: String,
                     probe: (ok: Bool, ms: Int)?, entry: SouStats.Entry?) -> some View {
        let ok = probe?.ok ?? entry?.ok
        let ms = probe?.ms ?? entry?.probe_ms
        return HStack(spacing: 10) {
            Dot(ok: ok ?? false)
            Text(name).font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
            Text(host).font(.system(size: 13)).foregroundColor(muted).lineLimit(1)
            Spacer()
            if let entry {
                Text("1h \(entry.hour.total) 次").font(.system(size: 13)).foregroundColor(muted)
                    .monospacedDigit()
            }
            Text(ok == nil ? "探测中…" : (ok! ? "\(ms ?? 0)ms" : "异常"))
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(ok == true ? cyan : (ok == nil ? muted : Color.red))
                .frame(width: 76, alignment: .trailing).monospacedDigit()
        }
    }
    var sysCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("VPS 运行状态").font(.system(size: 19, weight: .bold)).foregroundColor(.white)
                    Spacer()
                    if let s = store.sys {
                        Text("\(s.cpu_cores)核 · \(fmt(s.mem_total))内存 · \(fmt(s.disk_total))磁盘")
                            .font(.system(size: 13)).foregroundColor(muted)
                    }
                }
                if let s = store.sys {
                    HStack {
                        Ring(pct: s.cpu_pct, label: "CPU", color: cyan)
                        Ring(pct: s.mem_total > 0 ? s.mem_used / s.mem_total * 100 : 0, label: "内存", color: purple)
                        Ring(pct: s.disk_total > 0 ? s.disk_used / s.disk_total * 100 : 0, label: "磁盘", color: pink)
                    }
                    HStack(spacing: 16) {
                        HStack(spacing: 6) { Dot(ok: s.services.hysteria); Text("Hysteria 节点") }
                        HStack(spacing: 6) { Dot(ok: s.services.nginx); Text("nginx 网站") }
                        Spacer()
                        Text("负载 " + s.load.map { String(format: "%.2f", $0) }.joined(separator: " / "))
                            .foregroundColor(muted)
                    }.font(.system(size: 14)).foregroundColor(.white)
                } else {
                    Text("加载中…").foregroundColor(muted)
                }
            }
        }
    }
    var stressCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("压力测试").font(.system(size: 19, weight: .bold)).foregroundColor(.white)
                    Spacer()
                    if store.stress?.running == true {
                        Text("压测中 · \(store.stress?.elapsed ?? 0)秒")
                            .font(.system(size: 14, weight: .semibold)).foregroundColor(pink)
                    } else {
                        Text("开关式 · 30分钟自动停").font(.system(size: 13)).foregroundColor(muted)
                    }
                }
                HStack(spacing: 12) {
                    Text("强度").font(.system(size: 15)).foregroundColor(muted)
                    Slider(value: $store.intensity, in: 0...100, step: 5) { editing in
                        if !editing { store.applyIntensity() }
                    }.tint(pink)
                    Text("\(Int(store.intensity))%").font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white).frame(width: 52, alignment: .trailing).monospacedDigit()
                }
                if store.stress?.running == true, let sys = store.sys {
                    stressBar(label: "CPU", pct: sys.cpu_pct, text: "\(Int(sys.cpu_pct))%", color: pink)
                    stressBar(label: "下载", pct: min(100, sys.net_rx_rate / 6.5e7 * 100),
                              text: "\(fmt(sys.net_rx_rate))/s", color: cyan)
                    stressBar(label: "上传", pct: min(100, sys.net_tx_rate / 3.5e7 * 100),
                              text: "\(fmt(sys.net_tx_rate))/s", color: purple)
                }
                Button {
                    store.toggleStress()
                } label: {
                    Text(store.stressBusy ? "处理中…" : (store.stress?.running == true ? "停止压测" : "开始压测 · 拉满"))
                        .font(.system(size: 17, weight: .bold)).foregroundColor(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(LinearGradient(colors: store.stress?.running == true ? [Color.red, pink] : [pink, purple],
                                                   startPoint: .leading, endPoint: .trailing))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }.disabled(store.stressBusy)
                if store.stress?.running != true, let r = store.stress?.result {
                    Text("上次：\(r.duration_sec)秒 · CPU峰值\(Int(r.peak_cpu_pct))% · 下载峰值\(r.peak_rx_mbps)Mbps · 上传峰值\(r.peak_tx_mbps)Mbps · 共跑\(String(format: "%.2f", r.total_rx_gb + r.total_tx_gb))GB")
                        .font(.system(size: 13)).foregroundColor(muted)
                }
            }
        }
    }
    func stressBar(label: String, pct: Double, text: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 13)).foregroundColor(muted).frame(width: 36, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(color).frame(width: max(4, geo.size.width * CGFloat(min(100, pct) / 100)))
                        .shadow(color: color.opacity(0.8), radius: 4)
                }
            }.frame(height: 8)
            Text(text).font(.system(size: 13, weight: .semibold)).foregroundColor(color)
                .frame(width: 86, alignment: .trailing).monospacedDigit()
        }
    }
    var sitesStrip: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("网站状态").font(.system(size: 19, weight: .bold)).foregroundColor(.white)
                    Spacer()
                    if let sites = store.sites?.sites {
                        let ok = sites.filter(\.ok).count
                        Text("\(ok)/\(sites.count) 正常").font(.system(size: 14)).foregroundColor(muted)
                    }
                }
                if let sites = store.sites?.sites {
                    HStack {
                        ForEach(sites) { site in
                            VStack(spacing: 8) {
                                Dot(ok: site.ok).scaleEffect(1.3)
                                Text(site.name.components(separatedBy: " ").first ?? site.name)
                                    .font(.system(size: 12)).foregroundColor(muted).lineLimit(1)
                            }.frame(maxWidth: .infinity)
                        }
                    }
                } else { Text("加载中…").foregroundColor(muted) }
            }
        }
    }
}

struct SitesTasksView: View {
    @ObservedObject var store: Store
    var body: some View {
        ZStack {
            Background()
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.spacing) {
                    HStack(alignment: .top, spacing: Layout.spacing) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 0) {
                                Text("网站").foregroundColor(.white)
                                Text("与任务").foregroundStyle(LinearGradient(colors: [cyan, purple], startPoint: .leading, endPoint: .trailing))
                            }.font(.system(size: 34, weight: .bold))
                            Text("每分钟巡检 · 异常推送到 Telegram").font(.system(size: 15)).foregroundColor(muted)
                        }
                        Spacer()
                        Pill(text: "巡检中", ok: true)
                    }
                    if let sites = store.sites?.sites {
                        let ok = sites.filter(\.ok).count
                        GlassCard {
                            HStack {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("\(ok) / \(sites.count)").font(.system(size: 40, weight: .bold))
                                        .foregroundColor(ok == sites.count ? green : Color.red)
                                    Text((ok == sites.count ? "全部站点正常" : "有站点异常")
                                         + (sites.first?.uptime24.map { " · 24h 可用率 \(String(format: "%.0f", $0))%" } ?? ""))
                                        .font(.system(size: 14)).foregroundColor(muted)
                                }
                                Spacer()
                                Sparkline(values: sites.map { Double($0.ms) }, color: green, height: 48)
                                    .frame(width: 110)
                            }
                        }
                    }
                    Text("网站状态").font(.system(size: 20, weight: .bold)).foregroundColor(.white)
                    GlassCard {
                        VStack(spacing: 0) {
                            ForEach(Array((store.sites?.sites ?? []).enumerated()), id: \.element.id) { i, site in
                                HStack(spacing: 12) {
                                    Dot(ok: site.ok)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(site.name).font(.system(size: 17, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                                        Text(site.url?.replacingOccurrences(of: "https://", with: "") ?? "")
                                            .font(.system(size: 13)).foregroundColor(muted).lineLimit(1).truncationMode(.middle)
                                    }
                                    .layoutPriority(1)
                                    Spacer(minLength: 8)
                                    Sparkline(values: store.msHistory[site.name] ?? [], color: green, height: 26)
                                        .frame(width: 64)
                                    Text(site.ok ? "\(site.ms)ms" : "异常")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundColor(site.ok ? cyan : Color.red)
                                        .frame(width: 70, alignment: .trailing).monospacedDigit()
                                }.padding(.vertical, 12)
                                if i < (store.sites?.sites.count ?? 0) - 1 {
                                    Divider().background(Color.white.opacity(0.1)).padding(.leading, 22)
                                }
                            }
                            if store.sites == nil { Text("加载中…").foregroundColor(muted) }
                        }
                    }
                    Text("任务中心").font(.system(size: 20, weight: .bold)).foregroundColor(.white)
                    GlassCard {
                        VStack(spacing: 0) {
                            ForEach(Array((store.tasks?.tasks ?? []).enumerated()), id: \.element.id) { i, task in
                                HStack(spacing: 12) {
                                    Dot(ok: task.ok)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(task.name).font(.system(size: 17, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                                        Text("\(task.interval) · 上次 \(timeText(task.last)) · 下次约 \(timeText(task.next))")
                                            .font(.system(size: 13)).foregroundColor(muted)
                                        Text(task.result).font(.system(size: 13)).foregroundColor(muted)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                }.padding(.vertical, 12)
                                if i < (store.tasks?.tasks.count ?? 0) - 1 {
                                    Divider().background(Color.white.opacity(0.1)).padding(.leading, 22)
                                }
                            }
                            if store.tasks == nil { Text("加载中…").foregroundColor(muted) }
                        }
                    }
                }.padding(.horizontal, Layout.page)
                .padding(.vertical, Layout.page)
            }.refreshable { store.refresh() }
        }
    }
}
