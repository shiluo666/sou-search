import Foundation

/// 把用户导入的节点链接转成 sing-box 配置 JSON。
/// 支持 hysteria2 / vless(reality) / trojan / shadowsocks，其余返回 nil 并由界面提示。
enum SingBoxConfig {

    static func makeConfig(rawLink: String, mode: String) -> String? {
        guard let outbound = outbound(from: rawLink) else { return nil }
        var route: [String: Any] = [
            "auto_detect_interface": true,
            "default_domain_resolver": "dns-bootstrap",
        ]
        // 国内主要域名兜底：规则集还没下载/下载失败时抖音微信等也直连
        // （2026-12-27 真机：rule 模式只有 .cn 直连，抖音 douyin.com 被送去
        // 日本节点刷不出来）。与 geosite-cn 并行，互不依赖。
        // v1.3.5 补齐国内主流应用域名（与 geosite-cn/geoip-cn 并行兜底，
        // 规则集不可用时也不把国内应用送境外）：抖音/微信/QQ/淘宝京东拼多多/
        // B站/小红书/快手/微博/知乎/百度/高德/美团饿了么/滴滴/12306/银行支付等。
        let cnFallback = [".cn", "douyin.com", "douyinpic.com", "douyinvod.com",
            "snssdk.com", "byteimg.com", "bytedance.com", "toutiao.com",
            "zjcdn.com", "pstatp.com", "ixigua.com", "huoshan.com",
            "qq.com", "weixin.qq.com", "wechat.com", "qpic.cn", "gtimg.com",
            "taobao.com", "tmall.com", "alicdn.com", "alipay.com", "alipayobjects.com",
            "jd.com", "360buyimg.com", "pinduoduo.com", "yangkeduo.com",
            "bilibili.com", "bilivideo.com", "hdslb.com",
            "163.com", "126.net", "music.126.net", "netease.com",
            "baidu.com", "bdstatic.com", "zhihu.com", "xiaohongshu.com",
            "xhscdn.com", "kuaishou.com", "gifshow.com", "amap.com",
            "weibo.com", "sina.com.cn", "sinaimg.cn", "sohu.com",
            "iqiyi.com", "youku.com", "mgtv.com", "tencent.com",
            "meituan.com", "meituan.net", "dianping.com", "ele.me",
            "didiglobal.com", "xiaojukeji.com", "12306.cn", "ctrip.com",
            "qunar.com", "fliggy.com", "suning.com", "vip.com",
            "douban.com", "csdn.net", "gitee.com", "mi.com", "huawei.com",
            "apple.com.cn", "icloud.com.cn", "microsoft.com.cn",
            "icbc.com.cn", "ccb.com", "abchina.com", "bankcomm.com",
            "cmbchina.com", "pingan.com", "unionpay.com", "tenpay.com",
            "zuche.com", "ucarinc.com", "10101111.com", "1hai.cn", "aliyuncs.com", "myqcloud.com", "tencentcs.com", "pddpic.com", "jdcdn.com", "kuaishouzt.com", "autohome.com.cn", "bitauto.com", "dongchedi.com", "ly.com", "elong.com", "tuniu.com", "mafengwo.cn", "huya.com", "douyu.com", "acfun.cn", "oppo.com", "vivo.com.cn", "xiaomi.com", "gov.cn", "edu.cn", "didichuxing.com", "kwai.com", "bcebos.com", "gtimg.cn", "music.163.com", "y.qq.com", "map.baidu.com"] // v1.4.12 神州租车zuche.com等国内App直连白名单（原不在名单被误走代理）
        var dns: [String: Any] = [
            "servers": [
                ["type": "https", "tag": "dns-remote", "server": "1.1.1.1", "detour": "proxy"], // v1.4.13 回滚v1.4.12 UDP经代理：VLESS Reality走不了UDP境外解析全死假连通，改回DoH经代理(v1.4.8真机可用)
                ["type": "udp", "tag": "dns-bootstrap", "server": "223.5.5.5"],
                ["type": "udp", "tag": "dns-bootstrap2", "server": "119.29.29.29"],
            ],
            "final": "dns-remote",
            "strategy": "prefer_ipv4",
            "independent_cache": true, // 同 Windows v1.5.9：各 DNS server 独立缓存
        ]
        var cacheEnabled = false
        switch mode {
        case "direct":
            route["rules"] = [["action": "sniff", "sniffer": ["tls", "http"]], ["protocol": "dns", "action": "hijack-dns"]]
            route["final"] = "direct"
        case "global":
            route["rules"] = [["action": "sniff", "sniffer": ["tls", "http"]], ["protocol": "dns", "action": "hijack-dns"]]
            route["final"] = "proxy"
        default: // rule：geosite-cn/geoip-cn + 兜底域名直连，其余走节点
            // 规则集内嵌本地文件（见下），兜底域名保证规则集不可用时
            // 抖音微信等仍直连。
            // 规则集内嵌在扩展里（EmbeddedRulesets），扩展启动时把占位符
            // 换成本地 .srs 路径走 local rule_set。remote 下载在真机上
            // 首次连接失败会中止 sing-box 启动（2026-12-28 真机实锤），不用。
            route["rule_set"] = [
                ["type": "local", "tag": "geosite-cn", "format": "binary",
                 "path": "__FY_GEOSITE_CN__"],
                ["type": "local", "tag": "geoip-cn", "format": "binary",
                 "path": "__FY_GEOIP_CN__"],
            ]
            // v1.4.9：测速域名强制走代理且排在国内直连规则之前。
            // 真机实锤（2026-12-31）：sing-box rule 模式 Speedtest 选了桃园
            // Chief Telecom、ISP 显示 China Mobile，即测速配置请求被
            // geosite-cn/geoip-cn 判直连，测的是直连不是节点，不可比。
            let speedtestDomains = ["speedtest.net", "ookla.com", "ooklaserver.net",
                                    "speedtestcustom.com", "ooklaapi.com"]
            route["rules"] = [
                ["action": "sniff", "sniffer": ["tls", "http"]],
                ["protocol": "dns", "action": "hijack-dns"],
                ["domain_suffix": speedtestDomains, "action": "route", "outbound": "proxy"],
                ["ip_is_private": true, "action": "route", "outbound": "direct"],
                ["domain_suffix": cnFallback, "action": "route", "outbound": "direct"],
                ["rule_set": ["geosite-cn"], "action": "route", "outbound": "direct"],
                ["rule_set": ["geoip-cn"], "action": "route", "outbound": "direct"],
            ]
            route["final"] = "proxy"
            dns["rules"] = [
                ["domain_suffix": speedtestDomains, "action": "route", "server": "dns-remote"],
                ["domain_suffix": cnFallback, "action": "route", "server": "dns-bootstrap"],
                ["rule_set": ["geosite-cn"], "action": "route", "server": "dns-bootstrap"],
            ]
            cacheEnabled = true
        }
        let config: [String: Any] = [
            "log": ["level": "warn", "timestamp": true],
            "dns": dns,
            "inbounds": [[
                "type": "tun", "tag": "tun-in",
                "address": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
                "mtu": 1500, // v1.4.5 测速优化：1280 包数多、NE 扩展 CPU 开销大，公版客户端普遍 1500
                "auto_route": true,
                "stack": "mixed",
                "endpoint_independent_nat": true,
            ]],
            "outbounds": [
                outbound,
                ["type": "direct", "tag": "direct"],
            ],
            "route": route,
            "experimental": ["cache_file": ["enabled": cacheEnabled]],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: config),
              let s = String(data: data, encoding: .utf8) else { return nil }
        return s
    }

    static func outbound(from raw: String) -> [String: Any]? {
        let link = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sep = link.range(of: "://") else { return nil }
        let scheme = String(link[..<sep.lowerBound]).lowercased()
        switch scheme {
        case "hysteria2", "hy2": return hysteria2(link)
        case "vless": return vless(link)
        case "trojan": return trojan(link)
        case "ss": return shadowsocks(link)
        default: return nil
        }
    }

    private static func query(_ c: URLComponents) -> [String: String] {
        var q: [String: String] = [:]
        for item in c.queryItems ?? [] { q[item.name.lowercased()] = item.value ?? "" }
        return q
    }

    private static func hysteria2(_ link: String) -> [String: Any]? {
        guard let c = URLComponents(string: link), let host = c.host else { return nil }
        let q = query(c)
        var tls: [String: Any] = ["enabled": true]
        if let sni = q["sni"], !sni.isEmpty { tls["server_name"] = sni }
        if q["insecure"] == "1" || q["allowinsecure"] == "1" { tls["insecure"] = true }
        // 同 Windows v1.5.9 头号根因修复：通用 URI 订阅不下发 up/down，
        // 不填 Hy2 降级 BBR 跨境跑不满；默认补面板 bandwidth 100/100 走
        // Brutal 与公版 Clash 对齐，订阅有真实值时优先用订阅值。
        func mbps(_ keys: [String]) -> Int {
            for k in keys {
                if let v = q[k], let n = Int(v.filter { $0.isNumber }), n > 0 { return n }
            }
            return 100
        }
        var ob: [String: Any] = [
            "type": "hysteria2", "tag": "proxy",
            "server": host, "server_port": c.port ?? 443,
            "password": c.password ?? c.user ?? "",
            "up_mbps": mbps(["upmbps", "up"]),
            "down_mbps": mbps(["downmbps", "down"]),
            "tls": tls,
        ]
        if let obfs = q["obfs"], !obfs.isEmpty {
            ob["obfs"] = ["type": obfs, "password": q["obfs-password"] ?? ""]
        }
        return ob
    }

    private static func vless(_ link: String) -> [String: Any]? {
        guard let c = URLComponents(string: link), let host = c.host,
              let uuid = c.user, !uuid.isEmpty else { return nil }
        let q = query(c)
        var ob: [String: Any] = [
            "type": "vless", "tag": "proxy",
            "server": host, "server_port": c.port ?? 443,
            "uuid": uuid,
        ]
        if let flow = q["flow"], !flow.isEmpty { ob["flow"] = flow }
        ob["packet_encoding"] = "xudp" // UDP/QUIC 走 xudp，公版客户端同口径
        let security = (q["security"] ?? "").lowercased()
        if security == "reality" || security == "tls" {
            var tls: [String: Any] = ["enabled": true]
            if let sni = q["sni"], !sni.isEmpty { tls["server_name"] = sni }
            if q["allowinsecure"] == "1" { tls["insecure"] = true }
            let fp = q["fp"] ?? "chrome"
            tls["utls"] = ["enabled": true, "fingerprint": fp]
            if security == "reality" {
                tls["reality"] = [
                    "enabled": true,
                    "public_key": q["pbk"] ?? "",
                    "short_id": q["sid"] ?? "",
                ]
            }
            ob["tls"] = tls
        }
        let type = (q["type"] ?? "tcp").lowercased()
        if type == "ws" {
            ob["transport"] = ["type": "ws", "path": q["path"] ?? "/",
                               "headers": ["Host": q["host"] ?? ""]]
        } else if type == "grpc" {
            ob["transport"] = ["type": "grpc", "service_name": q["servicename"] ?? ""]
        }
        return ob
    }

    private static func trojan(_ link: String) -> [String: Any]? {
        guard let c = URLComponents(string: link), let host = c.host else { return nil }
        let q = query(c)
        var tls: [String: Any] = ["enabled": true]
        if let sni = q["sni"], !sni.isEmpty { tls["server_name"] = sni }
        if q["allowinsecure"] == "1" { tls["insecure"] = true }
        return [
            "type": "trojan", "tag": "proxy",
            "server": host, "server_port": c.port ?? 443,
            "password": c.password ?? c.user ?? "",
            "tls": tls,
        ]
    }

    private static func shadowsocks(_ link: String) -> [String: Any]? {
        // ss://base64(method:password)@host:port#name 或 ss://method:password@host:port
        var body = String(link.dropFirst("ss://".count))
        if let hash = body.firstIndex(of: "#") { body = String(body[..<hash]) }
        if let qm = body.firstIndex(of: "?") { body = String(body[..<qm]) }
        guard let at = body.lastIndex(of: "@") else {
            // 整体 base64
            guard let decoded = base64Decode(body),
                  let at2 = decoded.lastIndex(of: "@") else { return nil }
            return ssParts(userinfo: String(decoded[..<at2]),
                           hostPort: String(decoded[decoded.index(after: at2)...]))
        }
        var userinfo = String(body[..<at])
        let hostPort = String(body[body.index(after: at)...])
        if !userinfo.contains(":"), let decoded = base64Decode(userinfo) {
            userinfo = decoded
        } else {
            userinfo = userinfo.removingPercentEncoding ?? userinfo
        }
        return ssParts(userinfo: userinfo, hostPort: hostPort)
    }

    private static func ssParts(userinfo: String, hostPort: String) -> [String: Any]? {
        guard let colon = userinfo.firstIndex(of: ":") else { return nil }
        let method = String(userinfo[..<colon])
        let password = String(userinfo[userinfo.index(after: colon)...])
        var host = hostPort
        var port = 8388
        if let c = hostPort.lastIndex(of: ":") {
            host = String(hostPort[..<c])
            port = Int(hostPort[hostPort.index(after: c)...]) ?? 8388
        }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return [
            "type": "shadowsocks", "tag": "proxy",
            "server": host, "server_port": port,
            "method": method, "password": password,
        ]
    }

    private static func base64Decode(_ s: String) -> String? {
        var t = s.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        guard let data = Data(base64Encoded: t) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
