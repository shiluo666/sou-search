import Foundation
import Libbox
import Network
import NetworkExtension

/// sing-box (Libbox) 内核接入：主 App 经 providerConfiguration 传配置 JSON，
/// 扩展内启动 CommandServer，OpenTun 回调里设置系统隧道并把 tun fd 交给内核。
/// v1.0.4 起不依赖 App Group：全能签重签常改 bundleId 且描述文件未必含
/// group.com.shiluo.fuyaopro，带 application-groups 的 entitlements 与描述文件
/// 对不上时扩展进程根本拉不起来（code=12、共享日志为空）。
/// 状态只存扩展内存，经 handleAppMessage 回传；失败经 completionHandler 的
/// NSError 回传，主 App 用 fetchLastDisconnectError 读到 stage+原因。
enum TunnelStage {
    private static let lock = NSLock()
    private static var history: [String] = []
    static func write(stage: String, error: String = "") {
        let line = error.isEmpty ? "stage=\(stage)" : "stage=\(stage) error=\(error)"
        lock.lock(); history.append(line); history = Array(history.suffix(30)); lock.unlock()
        NSLog("[FuyaoTunnel] %@", line)
    }
    static func snapshot() -> String {
        lock.lock(); defer { lock.unlock() }
        return history.isEmpty ? "stage=init" : history.joined(separator: " | ")
    }
}


/// 诊断信标：只报 stage 和 bundleId 到自家 status 服务器（不含节点/账号/配置），
/// 用来区分“扩展进程根本没被系统拉起（签名 profile 不含 NE）”和“拉起后死掉”。
/// 服务器 nginx access log 里 grep fuyao-beacon 即可；确认连通后可删。
enum TunnelBeacon {
    static func send(_ stage: String) {
        let bundle = Bundle.main.bundleIdentifier ?? "?"
        var comps = URLComponents(string: "https://status.shiluo.net/fuyao-beacon")!
        comps.queryItems = [
            URLQueryItem(name: "src", value: "tunnel"),
            URLQueryItem(name: "stage", value: stage),
            URLQueryItem(name: "b", value: bundle),
            URLQueryItem(name: "v", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.2"),
        ]
        guard let url = comps.url else { return }
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
    }

    /// 只给 failed 用：短等 0.5 秒确保进程退出前大概率发出。
    /// startTunnel/started/openTun 一律异步 send 不阻塞——2026-12-27 真机
    /// 已连通后用户反馈点连接卡一下，三处串行等 HTTP 往返就是卡顿源。
    static func sendAndWait(_ stage: String, error: String = "") {
        let bundle = Bundle.main.bundleIdentifier ?? "?"
        var comps = URLComponents(string: "https://status.shiluo.net/fuyao-beacon")!
        comps.queryItems = [
            URLQueryItem(name: "src", value: "tunnel"),
            URLQueryItem(name: "stage", value: stage),
            URLQueryItem(name: "b", value: bundle),
            URLQueryItem(name: "v", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.2"),
        ]
        if !error.isEmpty {
            comps.queryItems?.append(URLQueryItem(name: "e", value: String(error.prefix(120))))
        }
        guard let url = comps.url else { return }
        var req = URLRequest(url: url, timeoutInterval: 1)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { _, _, _ in sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + 0.5)
    }
}

class PacketTunnelProvider: NEPacketTunnelProvider {
    private var commandServer: LibboxCommandServer?
    private var platformInterface: PlatformInterfaceImpl?
    private var lastError: String = ""
    private var stage: String = "init"

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping (Error?) -> Void) {
        TunnelStage.write(stage: "startTunnel-entered bundle=\(Bundle.main.bundleIdentifier ?? "?")")
        TunnelBeacon.send("startTunnel")
        let proto = protocolConfiguration as? NETunnelProviderProtocol
        let config = proto?.providerConfiguration?["config"] as? String
        guard let config, !config.isEmpty else {
            TunnelStage.write(stage: "no-config", error: "providerConfiguration 里没有 config")
            completionHandler(NSError(domain: "FuyaoTunnel", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "没有收到节点配置，请先在 App 里登录拉节点或手动导入并选中节点"]))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                self.stage = "starting"
                TunnelStage.write(stage: "starting")
                try self.startService(config: config)
                self.stage = "started"
                TunnelStage.write(stage: "started")
                TunnelBeacon.send("started")
                completionHandler(nil)
            } catch {
                self.lastError = "\(type(of: error)) \((error as NSError).domain) code=\((error as NSError).code) \(error.localizedDescription)"
                TunnelStage.write(stage: "failed", error: self.lastError)
                TunnelBeacon.sendAndWait("failed", error: self.lastError)
                NSLog("[FuyaoTunnel] start failed: %@", self.lastError)
                self.stopService()
                completionHandler(NSError(domain: "FuyaoTunnel", code: (error as NSError).code,
                    userInfo: [NSLocalizedDescriptionKey: "\(TunnelStage.snapshot())"] ))
            }
        }
    }

    /// Libbox 路径：必须够短（command.sock 全路径 <104，否则 bind invalid argument，
    /// 2026-12-27 真机 117 字符失败），且容器根目录本身不可写（home/sb 报 513），
    /// 故用 home/tmp（sock 约97）；失败再退 home/Library（sock 约101）。
    private func makeLibboxPaths() throws -> (base: String, working: String, temp: String) {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var lastError: Error?
        for base in [home + "/tmp", home + "/Library"] {
            do {
                let working = base + "/w"
                let temp = base + "/t"
                for dir in [base, working, temp] {
                    try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                }
                TunnelStage.write(stage: "basePath=\(base) len=\(base.count) sockLen=\(base.count + 13)")
                return (base, working, temp)
            } catch {
                lastError = error
                TunnelStage.write(stage: "basePath-failed \(base)", error: error.localizedDescription)
            }
        }
        throw lastError ?? NSError(domain: "FuyaoTunnel", code: 5,
            userInfo: [NSLocalizedDescriptionKey: "Libbox 路径创建失败"])
    }

    private func startService(config: String) throws {
        let paths = try makeLibboxPaths()
        let basePath = paths.base
        let workingPath = paths.working
        let tempPath = paths.temp
        let setupOptions = LibboxSetupOptions()
        setupOptions.basePath = basePath
        setupOptions.workingPath = workingPath
        setupOptions.tempPath = tempPath
        setupOptions.logMaxLines = 300
        setupOptions.debug = false
        setupOptions.oomKillerEnabled = true
        setupOptions.oomKillerDisabled = false
        setupOptions.oomMemoryLimit = 40 * 1024 * 1024
        TunnelStage.write(stage: "libbox-setup")
        var setupError: NSError?
        guard LibboxSetup(setupOptions, &setupError) else {
            throw setupError ?? NSError(domain: "FuyaoTunnel", code: 4,
                userInfo: [NSLocalizedDescriptionKey: "sing-box setup 失败"])
        }

        let platform = PlatformInterfaceImpl(tunnel: self)
        platformInterface = platform
        var serverError: NSError?
        guard let server = LibboxNewCommandServer(platform, platform, &serverError) else {
            throw serverError ?? NSError(domain: "FuyaoTunnel", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "创建 sing-box 服务失败"])
        }
        commandServer = server
        TunnelStage.write(stage: "command-server-start")
        try server.start()
        TunnelStage.write(stage: "service-start-or-reload")
        let override = LibboxOverrideOptions()
        override.autoRedirect = false
        let resolved = resolveRulesets(config: config, dir: basePath)
        do {
            try server.startOrReloadService(resolved, options: override)
        } catch {
            // 规则集文件异常绝不能让连接整体失败：剥掉 rule_set 与引用它的
            // 规则（兜底国内域名表还在）重试一次。
            TunnelStage.write(stage: "ruleset-retry", error: error.localizedDescription)
            TunnelBeacon.send("ruleset-retry")
            try server.startOrReloadService(stripRulesets(config: resolved), options: override)
        }
        server.writeMessage(4, message: "(packet-tunnel) sing-box started, version \(LibboxVersion())")
    }

    /// 把配置里的规则集占位符换成本地内嵌 .srs 路径；写出失败则剥掉规则集。
    private func resolveRulesets(config: String, dir: String) -> String {
        guard config.contains("__FY_GEOSITE_CN__") else { return config }
        guard let (geo, ip) = EmbeddedRulesets.write(to: dir) else {
            TunnelStage.write(stage: "ruleset-write-failed")
            return stripRulesets(config: config)
        }
        TunnelStage.write(stage: "ruleset-local")
        return config
            .replacingOccurrences(of: "__FY_GEOSITE_CN__", with: geo)
            .replacingOccurrences(of: "__FY_GEOIP_CN__", with: ip)
    }

    /// 剥掉 rule_set 定义及 route/dns 里引用 rule_set 的规则，关 cache_file。
    private func stripRulesets(config: String) -> String {
        guard let data = config.data(using: .utf8),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return config }
        if var route = root["route"] as? [String: Any] {
            route.removeValue(forKey: "rule_set")
            if let rules = route["rules"] as? [[String: Any]] {
                route["rules"] = rules.filter { $0["rule_set"] == nil }
            }
            root["route"] = route
        }
        if var dns = root["dns"] as? [String: Any],
           let rules = dns["rules"] as? [[String: Any]] {
            dns["rules"] = rules.filter { $0["rule_set"] == nil }
            root["dns"] = dns
        }
        root["experimental"] = ["cache_file": ["enabled": false]]
        guard let out = try? JSONSerialization.data(withJSONObject: root),
              let s = String(data: out, encoding: .utf8) else { return config }
        return s
    }

    private func stopService() {
        if let server = commandServer {
            try? server.closeService()
            server.close()
        }
        commandServer = nil
        platformInterface?.reset()
        platformInterface = nil
    }

    override func stopTunnel(with reason: NEProviderStopReason,
                             completionHandler: @escaping () -> Void) {
        TunnelStage.write(stage: "stopTunnel", error: "reason=\(reason.rawValue)")
        DispatchQueue.global().async { [weak self] in
            self?.stopService()
            completionHandler()
        }
    }

    override func handleAppMessage(_ messageData: Data,
                                   completionHandler: ((Data?) -> Void)?) {
        let text = TunnelStage.snapshot() + (lastError.isEmpty ? "" : " | lastError=\(lastError)")
        completionHandler?(text.data(using: .utf8))
    }

    override func sleep(completionHandler: @escaping () -> Void) {
        commandServer?.pause()
        completionHandler()
    }

    override func wake() {
        commandServer?.wake()
    }

    func reloadService() throws {
        let proto = protocolConfiguration as? NETunnelProviderProtocol
        guard let config = proto?.providerConfiguration?["config"] as? String,
              let server = commandServer else {
            throw NSError(domain: "FuyaoTunnel", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "服务未启动或配置缺失"])
        }
        let override = LibboxOverrideOptions()
        override.autoRedirect = false
        let dir = (try? makeLibboxPaths().base) ?? NSHomeDirectory() + "/tmp"
        try server.startOrReloadService(resolveRulesets(config: config, dir: dir), options: override)
    }

    func requestStop() {
        cancelTunnelWithError(nil)
    }
}

// MARK: - Libbox 平台接口

final class PlatformInterfaceImpl: NSObject, LibboxPlatformInterfaceProtocol, LibboxCommandServerHandlerProtocol {
    private weak var tunnel: PacketTunnelProvider?
    private var nwMonitor: NWPathMonitor?
    private var networkSettings: NEPacketTunnelNetworkSettings?

    init(tunnel: PacketTunnelProvider) {
        self.tunnel = tunnel
    }

    func reset() {
        nwMonitor?.cancel()
        nwMonitor = nil
        networkSettings = nil
    }

    // MARK: OpenTun

    func openTun(_ options: LibboxTunOptionsProtocol?, ret0_: UnsafeMutablePointer<Int32>?) throws {
        TunnelStage.write(stage: "openTun-entered")
        TunnelBeacon.send("openTun")
        guard let tunnel, let options else {
            throw NSError(domain: "FuyaoTunnel", code: 10,
                userInfo: [NSLocalizedDescriptionKey: "openTun 参数缺失"])
        }
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.mtu = NSNumber(value: options.getMTU() > 0 ? options.getMTU() : 1500)

        let inet4 = prefixes(options.getInet4Address())
        let inet6 = prefixes(options.getInet6Address())

        if !inet4.isEmpty {
            let ipv4 = NEIPv4Settings(addresses: inet4.map { $0.address() },
                                      subnetMasks: inet4.map { $0.mask() })
            if options.getAutoRoute() {
                let routes = prefixes(options.getInet4RouteAddress())
                ipv4.includedRoutes = routes.isEmpty
                    ? [NEIPv4Route.default()]
                    : routes.map { NEIPv4Route(destinationAddress: $0.address(), subnetMask: $0.mask()) }
                ipv4.excludedRoutes = prefixes(options.getInet4RouteExcludeAddress())
                    .map { NEIPv4Route(destinationAddress: $0.address(), subnetMask: $0.mask()) }
            }
            settings.ipv4Settings = ipv4
        }
        if !inet6.isEmpty {
            let ipv6 = NEIPv6Settings(addresses: inet6.map { $0.address() },
                                      networkPrefixLengths: inet6.map { NSNumber(value: $0.prefix()) })
            if options.getAutoRoute() {
                let routes = prefixes(options.getInet6RouteAddress())
                ipv6.includedRoutes = routes.isEmpty
                    ? [NEIPv6Route.default()]
                    : routes.map { NEIPv6Route(destinationAddress: $0.address(),
                                               networkPrefixLength: NSNumber(value: $0.prefix())) }
                ipv6.excludedRoutes = prefixes(options.getInet6RouteExcludeAddress())
                    .map { NEIPv6Route(destinationAddress: $0.address(),
                                       networkPrefixLength: NSNumber(value: $0.prefix())) }
            }
            settings.ipv6Settings = ipv6
        }

        var dnsServers: [String] = []
        if let iterator = try? options.getDNSServerAddress() {
            while iterator.hasNext() { dnsServers.append(iterator.next()) }
        }
        if dnsServers.isEmpty { dnsServers = ["1.1.1.1"] }
        let dns = NEDNSSettings(servers: dnsServers)
        dns.matchDomains = [""]
        settings.dnsSettings = dns

        if options.isHTTPProxyEnabled() {
            let proxy = NEProxySettings()
            let server = NEProxyServer(address: options.getHTTPProxyServer(),
                                       port: Int(options.getHTTPProxyServerPort()))
            proxy.httpServer = server
            proxy.httpsServer = server
            proxy.httpEnabled = true
            proxy.httpsEnabled = true
            settings.proxySettings = proxy
        }

        networkSettings = settings
        let semaphore = DispatchSemaphore(value: 0)
        var settingsError: Error?
        tunnel.setTunnelNetworkSettings(settings) { error in
            settingsError = error
            semaphore.signal()
        }
        semaphore.wait()
        if let settingsError {
            TunnelStage.write(stage: "setTunnelNetworkSettings-failed", error: settingsError.localizedDescription)
            throw settingsError
        }
        TunnelStage.write(stage: "tunnel-settings-applied")

        let tunFd = LibboxGetTunnelFileDescriptor()
        if tunFd >= 0 {
            ret0_?.pointee = tunFd
            return
        }
        if let fd = tunnel.packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32, fd >= 0 {
            ret0_?.pointee = fd
            return
        }
        TunnelStage.write(stage: "no-tun-fd", error: "LibboxGetTunnelFileDescriptor 和 packetFlow 都拿不到 fd")
        throw NSError(domain: "FuyaoTunnel", code: 11,
            userInfo: [NSLocalizedDescriptionKey: "拿不到 TUN 文件描述符"])
    }

    private func prefixes(_ iterator: LibboxRoutePrefixIteratorProtocol?) -> [LibboxRoutePrefix] {
        guard let iterator else { return [] }
        var result: [LibboxRoutePrefix] = []
        while iterator.hasNext() {
            if let item = iterator.next() { result.append(item) }
        }
        return result
    }

    // MARK: 接口监控

    func startDefaultInterfaceMonitor(_ listener: LibboxInterfaceUpdateListenerProtocol?) throws {
        guard let listener else { return }
        let monitor = NWPathMonitor()
        nwMonitor = monitor
        let semaphore = DispatchSemaphore(value: 0)
        var first = true
        monitor.pathUpdateHandler = { [weak self] path in
            self?.onPathUpdate(listener: listener, path: path)
            if first {
                first = false
                semaphore.signal()
            }
        }
        monitor.start(queue: DispatchQueue.global())
        _ = semaphore.wait(timeout: .now() + 3)
    }

    private func onPathUpdate(listener: LibboxInterfaceUpdateListenerProtocol, path: Network.NWPath) {
        listener.updateNetworkPath(path.status == .satisfied ? "satisfied" : "unsatisfied")
        guard path.status == .satisfied, let iface = path.availableInterfaces.first else {
            listener.updateDefaultInterface("", interfaceIndex: -1, isExpensive: false, isConstrained: false)
            return
        }
        listener.updateDefaultInterface(iface.name, interfaceIndex: Int32(iface.index),
                                        isExpensive: path.isExpensive, isConstrained: path.isConstrained)
    }

    func closeDefaultInterfaceMonitor(_ listener: LibboxInterfaceUpdateListenerProtocol?) throws {
        nwMonitor?.cancel()
        nwMonitor = nil
    }

    func getInterfaces() throws -> LibboxNetworkInterfaceIteratorProtocol {
        var interfaces: [LibboxNetworkInterface] = []
        var seen = Set<String>()
        if let path = nwMonitor?.currentPath, path.status != .unsatisfied {
            for iface in path.availableInterfaces where !iface.name.hasPrefix("utun") {
                let item = LibboxNetworkInterface()
                item.index = Int32(iface.index)
                item.mtu = 1500
                item.name = iface.name
                item.flags = 65 // IFF_UP | IFF_RUNNING
                switch iface.type {
                case .wifi: item.type = 1
                case .cellular: item.type = 2
                case .wiredEthernet: item.type = 3
                default: item.type = 0
                }
                item.metered = path.isExpensive
                interfaces.append(item)
                seen.insert(iface.name)
            }
        }
        if interfaces.isEmpty {
            // NWPathMonitor 还没回调时不能给内核空列表（auto_detect 会直接失败），
            // 用 getifaddrs 枚举真实物理接口兜底。
            var ifaddr: UnsafeMutablePointer<ifaddrs>?
            if getifaddrs(&ifaddr) == 0, let first = ifaddr {
                defer { freeifaddrs(ifaddr) }
                var ptr: UnsafeMutablePointer<ifaddrs>? = first
                while let cur = ptr {
                    let name = String(cString: cur.pointee.ifa_name)
                    let flags = Int32(cur.pointee.ifa_flags)
                    let family = cur.pointee.ifa_addr?.pointee.sa_family
                    if !name.hasPrefix("utun"), name != "lo0", !seen.contains(name),
                       flags & 0x1 != 0, family == UInt8(AF_INET) {
                        let item = LibboxNetworkInterface()
                        item.index = Int32(if_nametoindex(name))
                        item.mtu = 1500
                        item.name = name
                        item.flags = 65
                        item.type = name.hasPrefix("pdp_ip") ? 2 : 1
                        interfaces.append(item)
                        seen.insert(name)
                    }
                    ptr = cur.pointee.ifa_next
                }
            }
        }
        TunnelStage.write(stage: "getInterfaces", error: interfaces.map { $0.name }.joined(separator: ","))
        return NetworkInterfaceIterator(interfaces)
    }

    // MARK: 其余平台能力（不支持的明确抛错，不假装）

    func usePlatformAutoDetectInterfaceControl() -> Bool { false }
    func autoDetectInterfaceControl(_ fd: Int32) throws {}
    func underNetworkExtension() -> Bool { true }
    func underAppStore() -> Bool { false }
    func includeAllNetworks() -> Bool { false }
    func usePlatformBridge() -> Bool { false }
    func usePlatformShell() -> Bool { false }
    func tailscaleHostname() -> String { "" }
    func registerMyInterface(_ name: String?) {}
    func localDNSTransport() -> LibboxLocalDNSTransportProtocol? { nil }
    func readWIFIState() -> LibboxWIFIState? { LibboxWIFIState("", wifiBSSID: "") }

    func clearDNSCache() {
        guard let tunnel, let networkSettings else { return }
        tunnel.reasserting = true
        tunnel.setTunnelNetworkSettings(nil) { _ in
            tunnel.setTunnelNetworkSettings(networkSettings) { _ in
                tunnel.reasserting = false
            }
        }
    }

    private func notSupported(_ what: String) -> NSError {
        NSError(domain: "FuyaoTunnel", code: 20,
                userInfo: [NSLocalizedDescriptionKey: "\(what) 不支持"])
    }

    func findConnectionOwner(_ ipProtocol: Int32, sourceAddress: String?, sourcePort: Int32,
                             destinationAddress: String?, destinationPort: Int32) throws -> LibboxConnectionOwner {
        throw notSupported("findConnectionOwner")
    }
    func cancelNotification(_ identifier: String?, typeID: Int32) throws {}
    func sendNotification(_ notification: LibboxNotification?) throws {}
    func send(_ notification: LibboxNotification?) throws {}
    func usePlatformAutoDetectControl() -> Bool { false }
    func autoDetectControl(_ fd: Int32) throws {}
    func checkPlatformShell() throws { throw notSupported("shell") }
    func lookupSFTPServer(_ error: NSErrorPointer) -> String {
        error?.pointee = notSupported("sftp")
        return ""
    }
    func lookupUser(_ username: String?) throws -> LibboxPlatformUser { throw notSupported("lookupUser") }
    func readSystemSSHHostKey(_ error: NSErrorPointer) -> String {
        error?.pointee = notSupported("ssh")
        return ""
    }
    func createBridge(_ options: LibboxBridgeOptions?) throws -> LibboxBridgeSessionProtocol {
        throw notSupported("bridge")
    }
    func openShellSession(_ user: LibboxPlatformUser?, command: String?,
                          environ: LibboxStringIteratorProtocol?, term: String?,
                          rows: Int32, cols: Int32) throws -> LibboxShellSessionProtocol {
        throw notSupported("shell")
    }
    func startNeighborMonitor(_ listener: LibboxNeighborUpdateListenerProtocol?) throws {}
    func closeNeighborMonitor(_ listener: LibboxNeighborUpdateListenerProtocol?) throws {}

    // MARK: CommandServerHandler

    func serviceStop() throws { tunnel?.requestStop() }
    func serviceReload() throws { try tunnel?.reloadService() }
    func getSystemProxyStatus() throws -> LibboxSystemProxyStatus {
        let status = LibboxSystemProxyStatus()
        status.available = networkSettings?.proxySettings?.httpServer != nil
        status.enabled = networkSettings?.proxySettings?.httpEnabled ?? false
        return status
    }
    func setSystemProxyEnabled(_ enabled: Bool) throws {
        guard let tunnel, let networkSettings, let proxy = networkSettings.proxySettings else { return }
        proxy.httpEnabled = enabled
        proxy.httpsEnabled = enabled
        networkSettings.proxySettings = proxy
        let semaphore = DispatchSemaphore(value: 0)
        var applyError: Error?
        tunnel.setTunnelNetworkSettings(networkSettings) { error in
            applyError = error
            semaphore.signal()
        }
        semaphore.wait()
        if let applyError { throw applyError }
    }
    func connectSSHAgent(_ ret0_: UnsafeMutablePointer<Int32>?) throws { throw notSupported("ssh agent") }
    func triggerNativeCrash() throws { throw notSupported("crash") }
    func writeDebugMessage(_ message: String?) {
        if let message { NSLog("[sing-box] %@", message) }
    }
}

final class NetworkInterfaceIterator: NSObject, LibboxNetworkInterfaceIteratorProtocol {
    private let items: [LibboxNetworkInterface]
    private var index = 0
    init(_ items: [LibboxNetworkInterface]) { self.items = items }
    func hasNext() -> Bool { index < items.count }
    func next() -> LibboxNetworkInterface? {
        guard index < items.count else { return nil }
        defer { index += 1 }
        return items[index]
    }
}


