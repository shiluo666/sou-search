import Foundation
import Libbox
import Network
import NetworkExtension

/// sing-box (Libbox) 内核接入（v1.2）：主 App 经 providerConfiguration 传配置 JSON，
/// 扩展内启动 CommandServer，OpenTun 回调里设置系统隧道并把 tun fd 交给内核。
class PacketTunnelProvider: NEPacketTunnelProvider {
    private var commandServer: LibboxCommandServer?
    private var platformInterface: PlatformInterfaceImpl?
    private var lastError: String = ""
    private var stage: String = "init"

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping (Error?) -> Void) {
        let proto = protocolConfiguration as? NETunnelProviderProtocol
        let config = proto?.providerConfiguration?["config"] as? String
        guard let config, !config.isEmpty else {
            completionHandler(NSError(domain: "FuyaoTunnel", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "没有收到节点配置，请先在 App 里登录拉节点或手动导入并选中节点"]))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                self.stage = "starting"
                try self.startService(config: config)
                self.stage = "started"
                completionHandler(nil)
            } catch {
                self.lastError = error.localizedDescription
                NSLog("[FuyaoTunnel] start failed: %@", self.lastError)
                self.stopService()
                completionHandler(error)
            }
        }
    }

    private func startService(config: String) throws {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let basePath = home + "/Library/Caches/sing-box"
        let workingPath = basePath + "/working"
        let tempPath = NSTemporaryDirectory() + "sing-box"
        for dir in [basePath, workingPath, tempPath] {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        let setupOptions = LibboxSetupOptions()
        setupOptions.basePath = basePath
        setupOptions.workingPath = workingPath
        setupOptions.tempPath = tempPath
        setupOptions.logMaxLines = 3000
        setupOptions.debug = false
        setupOptions.oomKillerEnabled = true
        setupOptions.oomKillerDisabled = false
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
        try server.start()
        let override = LibboxOverrideOptions()
        override.autoRedirect = false
        try server.startOrReloadService(config, options: override)
        server.writeMessage(4, message: "(packet-tunnel) sing-box started, version \(LibboxVersion())")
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
        DispatchQueue.global().async { [weak self] in
            self?.stopService()
            completionHandler()
        }
    }

    override func handleAppMessage(_ messageData: Data,
                                   completionHandler: ((Data?) -> Void)?) {
        let text = lastError.isEmpty ? "stage=\(stage)" : "stage=\(stage) error=\(lastError)"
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
        try server.startOrReloadService(config, options: override)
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
        guard let tunnel, let options else {
            throw NSError(domain: "FuyaoTunnel", code: 10,
                userInfo: [NSLocalizedDescriptionKey: "openTun 参数缺失"])
        }
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.mtu = NSNumber(value: options.getMTU() > 0 ? options.getMTU() : 1280)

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
        if let settingsError { throw settingsError }

        let tunFd = LibboxGetTunnelFileDescriptor()
        if tunFd >= 0 {
            ret0_?.pointee = tunFd
            return
        }
        if let fd = tunnel.packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32, fd >= 0 {
            ret0_?.pointee = fd
            return
        }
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
        // 用 getifaddrs 枚举真实接口（地址/flags），不要给内核 flags=0、无地址的假接口，
        // 否则 auto_detect_interface 会选中一个看似 down 的接口导致出站绑定失败。
        var byName: [String: LibboxNetworkInterface] = [:]
        var addrs: [String: [String]] = [:]
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            defer { freeifaddrs(ifaddr) }
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = ptr {
                defer { ptr = cur.pointee.ifa_next }
                let name = String(cString: cur.pointee.ifa_name)
                if name.hasPrefix("utun") || name.hasPrefix("ipsec") { continue }
                let flags = Int32(cur.pointee.ifa_flags)
                if flags & Int32(IFF_UP) == 0 { continue }
                if byName[name] == nil {
                    let item = LibboxNetworkInterface()
                    item.name = name
                    item.index = Int32(if_nametoindex(name))
                    item.mtu = 1500
                    item.flags = flags
                    if name.hasPrefix("en") { item.type = 1 }
                    else if name.hasPrefix("pdp_ip") { item.type = 2 }
                    else if name == "lo0" { item.type = 0 }
                    else { item.type = 3 }
                    item.metered = name.hasPrefix("pdp_ip")
                    byName[name] = item
                }
                guard let sa = cur.pointee.ifa_addr else { continue }
                let family = sa.pointee.sa_family
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let len = family == UInt8(AF_INET6) ? socklen_t(MemoryLayout<sockaddr_in6>.size)
                                                   : socklen_t(MemoryLayout<sockaddr_in>.size)
                if getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    var addr = String(cString: host)
                    if let pct = addr.firstIndex(of: "%") { addr = String(addr[..<pct]) }
                    let prefix = family == UInt8(AF_INET6) ? 64 : 24
                    addrs[name, default: []].append("\(addr)/\(prefix)")
                }
            }
        }
        var interfaces: [LibboxNetworkInterface] = []
        for (name, item) in byName {
            item.addresses = StringArrayIterator(addrs[name] ?? [])
            interfaces.append(item)
        }
        if interfaces.isEmpty {
            // 兜底：用 NWPathMonitor 的可用接口，flags 给 UP|RUNNING
            if let path = nwMonitor?.currentPath, path.status != .unsatisfied {
                for iface in path.availableInterfaces where !iface.name.hasPrefix("utun") {
                    let item = LibboxNetworkInterface()
                    item.index = Int32(iface.index); item.mtu = 1500; item.name = iface.name
                    item.flags = Int32(IFF_UP | IFF_RUNNING)
                    switch iface.type {
                    case .wifi: item.type = 1
                    case .cellular: item.type = 2
                    case .wiredEthernet: item.type = 3
                    default: item.type = 0
                    }
                    item.metered = path.isExpensive
                    item.addresses = StringArrayIterator([])
                    interfaces.append(item)
                }
            }
        }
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


final class StringArrayIterator: NSObject, LibboxStringIteratorProtocol {
    private let items: [String]
    private var index = 0
    init(_ items: [String]) { self.items = items }
    func hasNext() -> Bool { index < items.count }
    func len() -> Int32 { Int32(items.count) }
    func next() -> String {
        guard index < items.count else { return "" }
        defer { index += 1 }
        return items[index]
    }
}
