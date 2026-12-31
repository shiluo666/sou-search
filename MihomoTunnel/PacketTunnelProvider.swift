import Darwin
import Foundation
import Libmihomo
import NetworkExtension

/// C 桥接（IoctlBridge.c）：ioctl 可变参数 Swift 不可直接调用。
@_silgen_name("fy_ioctl_ptr")
func fyIoctlPtr(_ fd: Int32, _ request: UInt, _ arg: UnsafeMutableRawPointer?) -> Int32

/// mihomo（裁剪版 Libmihomo）隧道扩展：与 sing-box ProxyTunnel 独立进程单活。
/// 主 App 经 providerConfiguration 传 MihomoConfig 生成的 YAML，
/// 扩展设置系统隧道后把 utun fd 填进配置 file-descriptor 再启内核。
/// 不依赖 App Group（与 sing-box 侧同口径，全能签重签安全）。
enum MihomoStage {
    private static let lock = NSLock()
    private static var history: [String] = []
    static func write(_ stage: String, error: String = "") {
        let line = error.isEmpty ? "stage=\(stage)" : "stage=\(stage) error=\(error)"
        lock.lock(); history.append(line); history = Array(history.suffix(30)); lock.unlock()
        NSLog("[FuyaoMihomo] %@", line)
    }
    static func snapshot() -> String {
        lock.lock(); defer { lock.unlock() }
        return history.isEmpty ? "stage=init" : history.joined(separator: " | ")
    }
}

enum MihomoBeacon {
    static func send(_ stage: String, wait: Bool = false, error: String = "") {
        var comps = URLComponents(string: "https://status.shiluo.net/fuyao-beacon")!
        comps.queryItems = [
            URLQueryItem(name: "src", value: "mihomo-tunnel"),
            URLQueryItem(name: "stage", value: stage),
            URLQueryItem(name: "b", value: Bundle.main.bundleIdentifier ?? "?"),
            URLQueryItem(name: "v", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.7"),
        ]
        if !error.isEmpty {
            comps.queryItems?.append(URLQueryItem(name: "e", value: String(error.prefix(120))))
        }
        guard let url = comps.url else { return }
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        if wait {
            let sem = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: req) { _, _, _ in sem.signal() }.resume()
            _ = sem.wait(timeout: .now() + 0.5)
        } else {
            URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
        }
    }
}

class PacketTunnelProvider: NEPacketTunnelProvider {
    private var lastError: String = ""

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping (Error?) -> Void) {
        MihomoStage.write("startTunnel-entered bundle=\(Bundle.main.bundleIdentifier ?? "?")")
        MihomoBeacon.send("startTunnel")
        let proto = protocolConfiguration as? NETunnelProviderProtocol
        guard let config = proto?.providerConfiguration?["config"] as? String, !config.isEmpty else {
            completionHandler(NSError(domain: "FuyaoMihomo", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "没有收到节点配置，请先在 App 里选中节点"]))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                try self.startCore(config: config)
                MihomoStage.write("started memMB=\(String(format: "%.1f", LibmihomoMemoryMB()))")
                MihomoBeacon.send("started", error: "memMB=\(String(format: "%.1f", LibmihomoMemoryMB()))")
                // 心跳信标：区分扩展被 jetsam 杀 vs 活着但流量不通
                for delay in [10.0, 30.0, 60.0] {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
                        MihomoBeacon.send("alive", error: "t=\(Int(delay)) memMB=\(String(format: "%.1f", LibmihomoMemoryMB()))")
                    }
                }
                completionHandler(nil)
            } catch {
                self.lastError = "\(error.localizedDescription)"
                MihomoStage.write("failed", error: self.lastError)
                MihomoBeacon.send("failed", wait: true, error: self.lastError)
                LibmihomoStop()
                completionHandler(NSError(domain: "FuyaoMihomo", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: MihomoStage.snapshot()]))
            }
        }
    }

    private func startCore(config: String) throws {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.mtu = 1500
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        settings.ipv4Settings = ipv4
        let dns = NEDNSSettings(servers: ["198.18.0.2"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns

        let sem = DispatchSemaphore(value: 0)
        var settingsError: Error?
        setTunnelNetworkSettings(settings) { error in
            settingsError = error
            sem.signal()
        }
        sem.wait()
        if let settingsError { throw settingsError }
        MihomoStage.write("tunnel-settings-applied")
        MihomoBeacon.send("settings-applied")

        let rawFd = tunnelFileDescriptor()
        guard rawFd >= 0 else {
            throw NSError(domain: "FuyaoMihomo", code: 11,
                userInfo: [NSLocalizedDescriptionKey: "拿不到 TUN 文件描述符（KVC 与 utun fd 扫描均失败）"])
        }
        // dup 一份给内核：内核 stop/改非阻塞不影响系统 packetFlow 的原 fd。
        let dupFd = dup(rawFd)
        let fd = dupFd >= 0 ? dupFd : rawFd
        MihomoStage.write("tun-fd-found raw=\(rawFd) use=\(fd)")
        MihomoBeacon.send("fd-found", error: "raw=\(rawFd) use=\(fd) if=\(Self.utunName(fd))")
        let home = NSHomeDirectory() + "/tmp/mihomo"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let yaml = config.replacingOccurrences(of: "__FY_TUN_FD__", with: "\(fd)")
        MihomoStage.write("core-starting")
        MihomoBeacon.send("core-starting")
        var err: NSError?
        guard LibmihomoStart(yaml, home, &err) else {
            throw err ?? NSError(domain: "FuyaoMihomo", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "mihomo 内核启动失败"])
        }
    }

    /// 拿 utun fd：packetFlow KVC 在真机（iOS 27）返回空，v1.4.6 两次
    /// 连接都死在这里（信标 failed=拿不到 TUN 文件描述符，扩展本身能启动）。
    /// sing-box 侧靠 LibboxGetTunnelFileDescriptor 扫 fd 才连得上，这里同原理：
    /// 先试 KVC（NSNumber 容错），再按 com.apple.net.utun_control 的 ctl_id
    /// 扫进程 fd 表 getpeername 匹配。
    private func tunnelFileDescriptor() -> Int32 {
        if let n = packetFlow.value(forKeyPath: "socket.fileDescriptor") as? NSNumber,
           n.int32Value >= 0 {
            return n.int32Value
        }
        // ctl_info/sockaddr_ctl 未被 Swift Darwin 模块导出，用原始字节布局：
        // ctl_info = u32 ctl_id + char ctl_name[96]；sockaddr_ctl = u8 len,
        // u8 family, u16 sysaddr, u32 sc_id, u32 sc_unit, u32 reserved[5]。
        var ctl = [UInt8](repeating: 0, count: 100)
        let name = Array("com.apple.net.utun_control".utf8)
        for i in 0..<name.count { ctl[4 + i] = name[i] }
        let ctlSock = socket(32, SOCK_DGRAM, 2) // PF_SYSTEM, SYSPROTO_CONTROL
        guard ctlSock >= 0 else { return -1 }
        defer { close(ctlSock) }
        // CTLIOCGINFO = _IOWR('N', 3, struct ctl_info)
        let ioctlOk = ctl.withUnsafeMutableBytes { buf -> Bool in
            fyIoctlPtr(ctlSock, UInt(0xC064_4E03), buf.baseAddress) == 0
        }
        guard ioctlOk else { return -1 }
        let ctlId = ctl.withUnsafeBytes { $0.load(as: UInt32.self) }
        for fd in Int32(0)..<1024 {
            var addr = [UInt8](repeating: 0, count: 32)
            var len = socklen_t(addr.count)
            let ok = addr.withUnsafeMutableBytes { buf -> Int32 in
                getpeername(fd, buf.baseAddress?.assumingMemoryBound(to: sockaddr.self), &len)
            }
            if ok == 0, addr[1] == 32 /* AF_SYSTEM */,
               addr.withUnsafeBytes({ $0.load(fromByteOffset: 4, as: UInt32.self) }) == ctlId {
                return fd
            }
        }
        return -1
    }

    /// getsockopt(SYSPROTO_CONTROL, UTUN_OPT_IFNAME=2) 读 utun 接口名，
    /// 信标带回验证扫到的 fd 真是系统隧道（不是别的 socket）。
    static func utunName(_ fd: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 64)
        var len = socklen_t(buf.count)
        let r = getsockopt(fd, 2 /* SYSPROTO_CONTROL */, 2 /* UTUN_OPT_IFNAME */, &buf, &len)
        return r == 0 ? String(cString: buf) : "?"
    }

    override func stopTunnel(with reason: NEProviderStopReason,
                             completionHandler: @escaping () -> Void) {
        MihomoStage.write("stopTunnel reason=\(reason.rawValue)")
        DispatchQueue.global().async {
            LibmihomoStop()
            completionHandler()
        }
    }

    override func handleAppMessage(_ messageData: Data,
                                   completionHandler: ((Data?) -> Void)?) {
        let text = MihomoStage.snapshot()
            + " | memMB=\(String(format: "%.1f", LibmihomoMemoryMB()))"
            + (lastError.isEmpty ? "" : " | lastError=\(lastError)")
        completionHandler?(text.data(using: .utf8))
    }
}
