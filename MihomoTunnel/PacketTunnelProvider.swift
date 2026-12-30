import Foundation
import Libmihomo
import NetworkExtension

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
                MihomoBeacon.send("started")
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

        guard let fd = packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32, fd >= 0 else {
            throw NSError(domain: "FuyaoMihomo", code: 11,
                userInfo: [NSLocalizedDescriptionKey: "拿不到 TUN 文件描述符"])
        }
        let home = NSHomeDirectory() + "/tmp/mihomo"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let yaml = config.replacingOccurrences(of: "__FY_TUN_FD__", with: "\(fd)")
        var err: NSError?
        guard LibmihomoStart(yaml, home, &err) else {
            throw err ?? NSError(domain: "FuyaoMihomo", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "mihomo 内核启动失败"])
        }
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
