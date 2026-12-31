import Foundation

// MARK: - 扶摇自研层：多内核抽象（第一阶段，v1.2.0 build14）
//
// 扶摇深度定制的是这一层：统一节点模型、订阅解析、配置生成、内核选择、
// 分流策略与日志诊断；内核本体是开源的（sing-box / mihomo），可插拔。
// 对外口径「基于开源内核深度定制」，保留各内核版权与许可证。
//
// 硬约束（见 多内核深度定制方案.md）：
// - iOS NE 扩展内存上限约 50MB，绝不同时跑两个内核，单活切换；
// - 一个进程只能有一个 Go 运行时，每个内核一个独立 Packet Tunnel 扩展：
//   sing-box -> <主App bundleId>.tunnel（现有 ProxyTunnel）
//   mihomo   -> <主App bundleId>.mihomo-tunnel（第二阶段新增 MihomoTunnel）

// MARK: 内核种类

enum CoreKind: String, CaseIterable, Codable {
    case singBox = "sing-box"
    case mihomo = "mihomo"

    var displayName: String {
        switch self {
        case .singBox: return "sing-box"
        case .mihomo: return "mihomo"
        }
    }

    var detail: String {
        switch self {
        case .singBox: return "速度延迟主力 · 自动模式默认，日常刷视频/测速优先"
        case .mihomo: return "Clash 生态兼容 · 规则/兼容场景，sing-box 异常时自动顶上"
        }
    }

    /// 第一阶段只有 sing-box 真正可用；mihomo 入口先行、点了有明确说明。
    var isAvailable: Bool { true }

    /// 隧道扩展 bundleId 后缀，跟随主 App 当前 bundleId
    /// （全能签重签会改 bundleId，扩展随之变成 <新id><后缀>）。
    var providerBundleSuffix: String {
        switch self {
        case .singBox: return ".tunnel"
        case .mihomo: return ".mihomo-tunnel"
        }
    }

    func providerBundleID(appBundleID: String) -> String {
        appBundleID + providerBundleSuffix
    }

    /// 判断某个 providerBundleIdentifier 是不是扶摇自己的隧道扩展
    /// （含旧版写死 id 的残留配置）。
    static func isOwnProviderBundleID(_ pid: String?, appBundleID: String) -> Bool {
        guard let pid else { return false }
        if pid == "com.shiluo.fuyaopro.tunnel" { return true }
        return CoreKind.allCases.contains { pid == $0.providerBundleID(appBundleID: appBundleID) }
    }
}

// MARK: 内核选择（持久化）

enum CoreSelector {
    private static let key = "coreEngine"

    /// 当前选中的内核。存了不可用内核（或没存过）一律回退 sing-box，
    /// 保证第一阶段行为与单内核版完全一致。
    static var current: CoreKind {
        get {
            let raw = UserDefaults.standard.string(forKey: key) ?? ""
            guard let kind = CoreKind(rawValue: raw), kind.isAvailable else { return .singBox }
            return kind
        }
        set {
            // 不可用内核不落盘，避免下次启动误以为已切换
            guard newValue.isAvailable else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
        }
    }
}

// MARK: 统一节点模型
//
// 订阅解析只做一次产出 NodeModel；各内核配置由各自 ConfigBuilder 生成，
// 切内核不用重新拉订阅、节点选择保持。rawLink 保留原始链接，
// Builder 需要的协议细节（Reality 公钥、obfs 等）从链接参数里取。

struct NodeModel: Equatable {
    var name: String
    var proto: String        // 展示名：VLESS / Hysteria2 / Trojan / Shadowsocks …
    var scheme: String       // 链接 scheme 小写：vless / hysteria2 / trojan / ss …
    var host: String
    var port: Int
    var rawLink: String
    var recognized: Bool

    var address: String {
        host.isEmpty ? String(rawLink.prefix(42)) : "\(host):\(port)"
    }

    init(item: NodeItem) {
        name = item.name
        proto = item.proto
        host = item.host
        port = item.port
        rawLink = item.raw
        recognized = item.recognized
        if let sep = item.raw.range(of: "://") {
            scheme = String(item.raw[..<sep.lowerBound]).lowercased()
        } else {
            scheme = ""
        }
    }

    init(name: String, proto: String, scheme: String, host: String,
         port: Int, rawLink: String, recognized: Bool) {
        self.name = name
        self.proto = proto
        self.scheme = scheme
        self.host = host
        self.port = port
        self.rawLink = rawLink
        self.recognized = recognized
    }
}

// MARK: 订阅解析（扶摇层，UI 只消费结果）

enum SubscriptionParser {
    /// 订阅正文可能是明文多行链接，也可能是整段 base64；解出多行链接文本。
    static func decodeBody(_ body: String) -> String? {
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

    /// 单条节点链接 -> 统一节点模型（识别不了也原样保留，recognized=false）
    static func parseNode(_ raw: String) -> NodeModel {
        let schemes: [String: String] = [
            "hysteria2": "Hysteria2", "hy2": "Hysteria2", "vless": "VLESS",
            "trojan": "Trojan", "ss": "Shadowsocks", "vmess": "VMess",
            "socks": "SOCKS5", "socks5": "SOCKS5", "tuic": "TUIC",
        ]
        guard let sep = raw.range(of: "://") else {
            return NodeModel(name: "未识别链接", proto: "未知", scheme: "",
                             host: "", port: 0, rawLink: raw, recognized: false)
        }
        let scheme = String(raw[..<sep.lowerBound]).lowercased()
        guard let proto = schemes[scheme] else {
            return NodeModel(name: "未识别链接", proto: "未知", scheme: scheme,
                             host: "", port: 0, rawLink: raw, recognized: false)
        }
        var name = ""
        if let hash = raw.firstIndex(of: "#") {
            let frag = String(raw[raw.index(after: hash)...])
            name = frag.removingPercentEncoding ?? frag
        }
        var host = ""
        var port = 0
        if let comps = URLComponents(string: raw), let h = comps.host, !h.isEmpty {
            host = h
            port = comps.port ?? 443
        } else {
            let body = String(raw[sep.upperBound...])
            let main = body.split(separator: "#").first.map(String.init) ?? body
            let afterAt = main.split(separator: "@").last.map(String.init) ?? main
            let hostPort = afterAt.split(separator: "/").first.map(String.init) ?? afterAt
            let hp = hostPort.split(separator: "?").first.map(String.init) ?? hostPort
            if let colon = hp.lastIndex(of: ":") {
                host = String(hp[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                port = Int(hp[hp.index(after: colon)...]) ?? 443
            } else {
                host = hp
                port = 443
            }
        }
        if name.isEmpty { name = host.isEmpty ? proto + " 节点" : host }
        return NodeModel(name: name, proto: proto, scheme: scheme,
                         host: host, port: port, rawLink: raw, recognized: true)
    }
}

// MARK: 分流策略（一份维护，各 Builder 翻译）

enum RoutingMode: String {
    case rule, global, direct

    init(_ raw: String) { self = RoutingMode(rawValue: raw) ?? .rule }
}

// MARK: ConfigBuilder：NodeModel + 分流模式 -> 内核配置文本

protocol ConfigBuilder {
    var core: CoreKind { get }
    /// 返回 nil 表示该内核不支持这个节点/生成失败，界面给出明确提示。
    func buildConfig(node: NodeModel, mode: RoutingMode) -> String?
}

/// sing-box 配置生成：现有 SingBoxConfig 演进，行为与单内核版逐字一致
/// （rule 分流 geosite-cn/geoip-cn + 国内域名兜底、DNS、tun 入站全保留）。
struct SingBoxConfigBuilder: ConfigBuilder {
    let core: CoreKind = .singBox
    func buildConfig(node: NodeModel, mode: RoutingMode) -> String? {
        SingBoxConfig.makeConfig(rawLink: node.rawLink, mode: mode.rawValue)
    }
}

/// mihomo 配置生成骨架（第二阶段实现 YAML：proxies/rules/dns，
/// 分流规则与 sing-box 同源翻译）。第一阶段不可用，返回 nil。
struct MihomoConfigBuilder: ConfigBuilder {
    let core: CoreKind = .mihomo
    func buildConfig(node: NodeModel, mode: RoutingMode) -> String? {
        MihomoConfig.makeConfig(rawLink: node.rawLink, mode: mode.rawValue)
    }
}

// MARK: CoreEngine：统一启动接口
//
// VPNManager 只认 CoreLaunchPlan，不再直接碰某个内核的配置格式与扩展 id。
// 启动/停止/状态/日志的系统侧流程（NETunnelProviderManager、pendingStart、
// 状态轮询、断开错误读取）仍在 VPNManager，时序与单内核版一致。

struct CoreLaunchPlan {
    var core: CoreKind
    var providerBundleID: String
    var serverAddress: String
    var providerConfiguration: [String: Any]
    var nodeName: String
}

protocol CoreEngine {
    var kind: CoreKind { get }
    var builder: ConfigBuilder { get }
    func makeLaunchPlan(node: NodeModel, mode: RoutingMode,
                        appBundleID: String) -> CoreLaunchPlan?
}

struct SingBoxEngine: CoreEngine {
    let kind: CoreKind = .singBox
    let builder: ConfigBuilder = SingBoxConfigBuilder()

    func makeLaunchPlan(node: NodeModel, mode: RoutingMode,
                        appBundleID: String) -> CoreLaunchPlan? {
        guard !node.rawLink.isEmpty,
              let config = builder.buildConfig(node: node, mode: mode) else { return nil }
        return CoreLaunchPlan(
            core: kind,
            providerBundleID: kind.providerBundleID(appBundleID: appBundleID),
            serverAddress: node.address,
            providerConfiguration: ["config": config, "nodeName": node.name],
            nodeName: node.name)
    }
}

/// mihomo 引擎骨架：第二阶段接 Libmihomo + MihomoTunnel 扩展后启用。
struct MihomoEngine: CoreEngine {
    let kind: CoreKind = .mihomo
    let builder: ConfigBuilder = MihomoConfigBuilder()

    func makeLaunchPlan(node: NodeModel, mode: RoutingMode,
                        appBundleID: String) -> CoreLaunchPlan? {
        guard !node.rawLink.isEmpty,
              let config = builder.buildConfig(node: node, mode: mode) else { return nil }
        return CoreLaunchPlan(
            core: kind,
            providerBundleID: kind.providerBundleID(appBundleID: appBundleID),
            serverAddress: node.address,
            providerConfiguration: ["config": config, "nodeName": node.name],
            nodeName: node.name)
    }
}

enum CoreEngines {
    static func engine(for kind: CoreKind) -> CoreEngine {
        switch kind {
        case .singBox: return SingBoxEngine()
        case .mihomo: return MihomoEngine()
        }
    }

    static var current: CoreEngine { engine(for: CoreSelector.current) }
}
