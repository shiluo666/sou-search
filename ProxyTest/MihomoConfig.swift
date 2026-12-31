import Foundation

// 扶摇自研层：mihomo 配置生成（v1.3.7 双核正式接入）
// 与 SingBoxConfig 同源分流：国内域名兜底直连 + GEOIP CN，其余走节点。
// 流畅/内存优先：log warning、关 ipv6、fake-ip（v1.4.8：normal 模式真机 DNS 黑洞、流量不通，改 iOS 标准 fake-ip）、关 profile 落盘、
// 测速并发封顶由上层做；规则集本地内嵌占位符，禁止远程下载阻塞启动
// （sing-box 侧 2026-12-28 真机已踩过远程规则集 403 中止启动的坑）。
enum MihomoConfig {

    static let cnFallback = [".cn", "douyin.com", "douyinpic.com", "douyinvod.com",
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

    static func makeConfig(rawLink: String, mode: String) -> String? {
        guard let proxy = proxyYAML(from: rawLink) else { return nil }
        var rules: [String] = []
        switch mode {
        case "direct":
            rules = ["MATCH,DIRECT"]
        case "global":
            rules = ["MATCH,扶摇节点"]
        default:
            // v1.4.9：测速域名强制走代理排最前（与 sing-box 同口径，
            // 防被国内直连规则吞掉测成直连、结果不可比）。
            rules = ["speedtest.net", "ookla.com", "ooklaserver.net",
                     "speedtestcustom.com", "ooklaapi.com"]
                .map { "DOMAIN-SUFFIX,\($0),扶摇节点" }
            rules += cnFallback.map {
                $0.hasPrefix(".")
                    ? "DOMAIN-SUFFIX,\($0.dropFirst()),DIRECT"
                    : "DOMAIN-SUFFIX,\($0),DIRECT"
            }
            rules += [
                "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
                "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
                "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
                "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
                "MATCH,扶摇节点",
            ]
        }
        let rulesYAML = rules.map { "  - \($0)" }.joined(separator: "\n")
        return """
        mode: rule
        log-level: warning
        ipv6: false
        allow-lan: false
        unified-delay: true
        tcp-concurrent: true
        keep-alive-interval: 15
        find-process-mode: 'off'
        sniffer:
          enable: false
        geodata-mode: false
        geo-auto-update: false
        profile:
          store-selected: false
          store-fake-ip: false
        dns:
          enable: true
          listen: 127.0.0.1:1053
          ipv6: false
          enhanced-mode: fake-ip
          fake-ip-range: 198.18.0.1/16
          fake-ip-filter:
            - '*.lan'
            - '*.local'
            - '*.zuche.com'
            - '*.ucarinc.com'
            - '*.10101111.com'
            - '*.qq.com'
            - '*.wechat.com'
            - '*.douyin.com'
            - '*.taobao.com'
            - '*.jd.com'
            - '*.bilibili.com'
            - '*.xiaohongshu.com'
            - '*.meituan.com'
            - '*.alipay.com'
            - '*.cn'
          respect-rules: true
          default-nameserver:
            - 223.5.5.5
            - 119.29.29.29
          proxy-server-nameserver:
            - 223.5.5.5
            - 119.29.29.29
          direct-nameserver:
            - 223.5.5.5
            - 119.29.29.29
          # v1.4.9 打开慢修复：原 nameserver 是 DoH 经代理，冷启动要先
          # 经节点建 TLS 再查，Speedtest 开屏批量查域名全排队等 DoH
          # 握手（真机打开测速界面明显慢于 sing-box/小火箭）。改 UDP
          # DNS 经代理：无握手、单包往返，解析仍在境外不污染。
          nameserver:
            - 1.1.1.1#扶摇节点
            - 8.8.8.8#扶摇节点
        tun:
          enable: true
          # v1.4.9 上传/启动优化：gvisor 纯用户态 TCP 上传跑不满
          # （真机 mihomo 上传 14.2 vs sing-box mixed 76.4 Mbps，
          # 同节点东京）。mixed = TCP 系统栈 + UDP gvisor，与
          # sing-box mixed 同口径，上传与建连延迟对齐 sing-box。
          stack: mixed
          file-descriptor: __FY_TUN_FD__
          dns-hijack:
            - any:53
          auto-route: false
          auto-detect-interface: false
          mtu: 1500
        proxies:
        \(proxy)
        proxy-groups:
          - name: 扶摇节点
            type: select
            proxies:
              - 节点
        rules:
        \(rulesYAML)
        """
    }

    // MARK: 单节点 YAML（name 固定「节点」，避免节点名特殊字符破 YAML）

    static func proxyYAML(from raw: String) -> String? {
        let link = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sep = link.range(of: "://") else { return nil }
        switch String(link[..<sep.lowerBound]).lowercased() {
        case "hysteria2", "hy2": return hysteria2(link)
        case "vless": return vless(link)
        case "trojan": return trojan(link)
        case "ss": return shadowsocks(link)
        default: return nil
        }
    }

    private static func q(_ c: URLComponents) -> [String: String] {
        var d: [String: String] = [:]
        for i in c.queryItems ?? [] { d[i.name.lowercased()] = i.value ?? "" }
        return d
    }
    private static func esc(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private static func hysteria2(_ link: String) -> String? {
        guard let c = URLComponents(string: link), let host = c.host else { return nil }
        let query = q(c)
        var lines = [
            "  - name: 节点",
            "    type: hysteria2",
            "    server: \(esc(host))",
            "    port: \(c.port ?? 443)",
            "    password: \(esc(c.password ?? c.user ?? ""))",
            "    udp: true",
            "    fast-open: true",
        ]
        // 同 Windows v1.5.9：订阅缺 up/down 时默认 100/100 走 Brutal，
        // 不填降级 BBR 跑不满；订阅有真实值优先。
        func mbps(_ keys: [String]) -> Int {
            for k in keys {
                if let v = query[k], let n = Int(v.filter { $0.isNumber }), n > 0 { return n }
            }
            return 100
        }
        lines.append("    up: '\(mbps(["upmbps", "up"])) Mbps'")
        lines.append("    down: '\(mbps(["downmbps", "down"])) Mbps'")
        if let sni = query["sni"], !sni.isEmpty { lines.append("    sni: \(esc(sni))") }
        if query["insecure"] == "1" || query["allowinsecure"] == "1" {
            lines.append("    skip-cert-verify: true")
        }
        if let obfs = query["obfs"], !obfs.isEmpty {
            lines.append("    obfs: \(esc(obfs))")
            lines.append("    obfs-password: \(esc(query["obfs-password"] ?? ""))")
        }
        return lines.joined(separator: "\n")
    }

    private static func vless(_ link: String) -> String? {
        guard let c = URLComponents(string: link), let host = c.host,
              let uuid = c.user, !uuid.isEmpty else { return nil }
        let query = q(c)
        var lines = [
            "  - name: 节点",
            "    type: vless",
            "    server: \(esc(host))",
            "    port: \(c.port ?? 443)",
            "    uuid: \(esc(uuid))",
            "    udp: true",
            "    fast-open: true",
        ]
        let security = (query["security"] ?? "").lowercased()
        if security == "reality" || security == "tls" {
            lines.append("    tls: true")
            if let sni = query["sni"], !sni.isEmpty { lines.append("    servername: \(esc(sni))") }
            lines.append("    client-fingerprint: \(esc(query["fp"] ?? "chrome"))")
            if query["allowinsecure"] == "1" { lines.append("    skip-cert-verify: true") }
            if security == "reality" {
                lines.append("    reality-opts:")
                lines.append("      public-key: \(esc(query["pbk"] ?? ""))")
                lines.append("      short-id: \(esc(query["sid"] ?? ""))")
            }
        }
        if let flow = query["flow"], !flow.isEmpty { lines.append("    flow: \(esc(flow))") }
        lines.append("    packet-encoding: xudp")
        switch (query["type"] ?? "tcp").lowercased() {
        case "ws":
            lines.append("    network: ws")
            lines.append("    ws-opts:")
            lines.append("      path: \(esc(query["path"] ?? "/"))")
            if let h = query["host"], !h.isEmpty {
                lines.append("      headers:")
                lines.append("        Host: \(esc(h))")
            }
        case "grpc":
            lines.append("    network: grpc")
            lines.append("    grpc-opts:")
            lines.append("      grpc-service-name: \(esc(query["servicename"] ?? ""))")
        default:
            lines.append("    network: tcp")
        }
        return lines.joined(separator: "\n")
    }

    private static func trojan(_ link: String) -> String? {
        guard let c = URLComponents(string: link), let host = c.host else { return nil }
        let query = q(c)
        var lines = [
            "  - name: 节点",
            "    type: trojan",
            "    server: \(esc(host))",
            "    port: \(c.port ?? 443)",
            "    password: \(esc(c.password ?? c.user ?? ""))",
            "    udp: true",
            "    fast-open: true",
        ]
        if let sni = query["sni"], !sni.isEmpty { lines.append("    sni: \(esc(sni))") }
        if query["allowinsecure"] == "1" { lines.append("    skip-cert-verify: true") }
        return lines.joined(separator: "\n")
    }

    private static func shadowsocks(_ link: String) -> String? {
        // 复用 SingBoxConfig 的解析口径：借其 outbound 字典转 YAML，避免两套解析漂移
        guard let ob = SingBoxConfig.outbound(from: link),
              let server = ob["server"] as? String,
              let port = ob["server_port"] as? Int,
              let method = ob["method"] as? String,
              let password = ob["password"] as? String else { return nil }
        return [
            "  - name: 节点",
            "    type: ss",
            "    server: \(esc(server))",
            "    port: \(port)",
            "    cipher: \(esc(method))",
            "    password: \(esc(password))",
            "    udp: true",
            "    fast-open: true",
        ].joined(separator: "\n")
    }
}
