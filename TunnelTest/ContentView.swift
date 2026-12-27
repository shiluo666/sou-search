import SwiftUI
import NetworkExtension

// 最小隧道测试：只回答一个问题——签名后的 packet-tunnel 扩展能不能被系统拉起并连上。
// 判定写死：只有 NEVPNStatus 变为 connected 才 PASS；保存成功不算。
final class VPNTester: ObservableObject {
    @Published var statusText: String = "未知"
    @Published var verdict: String = ""
    @Published var logs: [String] = []

    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?
    private var timeoutWork: DispatchWorkItem?
    private var sawConnected = false
    private var testing = false

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    func log(_ msg: String) {
        let line = "[\(Self.timeFmt.string(from: Date()))] \(msg)"
        DispatchQueue.main.async { self.logs.append(line) }
    }

    /// 枚举包内 PlugIns 里扩展的实际 bundleId（签名后以这个为准，不写死猜测）
    func embeddedExtensionID() -> String? {
        guard let plugIns = Bundle.main.builtInPlugInsURL else { return nil }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: plugIns, includingPropertiesForKeys: nil)) ?? []
        for url in items where url.pathExtension == "appex" {
            if let bid = Bundle(url: url)?.bundleIdentifier {
                return bid
            }
        }
        return nil
    }

    func logIDs() {
        log("主 App bundleId：\(Bundle.main.bundleIdentifier ?? "?")")
        log("扩展 bundleId（包内枚举）：\(embeddedExtensionID() ?? "没找到扩展！")")
    }

    private func beacon() {
        var comps = URLComponents(string: "https://status.shiluo.net/fuyao-beacon")!
        comps.queryItems = [
            URLQueryItem(name: "src", value: "tunneltest-app"),
            URLQueryItem(name: "stage", value: "start"),
            URLQueryItem(name: "b", value: Bundle.main.bundleIdentifier ?? "?"),
        ]
        guard let url = comps.url else { return }
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
    }

    private func statusName(_ s: NEVPNStatus) -> String {
        switch s {
        case .invalid: return "invalid（无配置）"
        case .disconnected: return "disconnected（未连接）"
        case .connecting: return "connecting（连接中）"
        case .connected: return "connected（已连接）"
        case .reasserting: return "reasserting（重连中）"
        case .disconnecting: return "disconnecting（断开中）"
        @unknown default: return "unknown(\(s.rawValue))"
        }
    }

    private func watchStatus() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            guard let self, let m = self.manager else { return }
            let s = m.connection.status
            self.statusText = self.statusName(s)
            self.log("VPN 状态 → \(self.statusName(s))")
            if s == .connected && !self.sawConnected {
                self.sawConnected = true
                self.timeoutWork?.cancel()
                self.verdict = "✅ PASS 隧道真连上了"
                self.log("✅ PASS 隧道真连上了（证书/描述文件支持 packet-tunnel）")
                self.log("现在点「断开并删除配置」恢复上网，截图发回即可")
            }
            if s == .disconnected && self.testing && !self.sawConnected {
                self.fetchDisconnectError()
            }
        }
    }

    private func fetchDisconnectError() {
        guard let conn = manager?.connection else { return }
        if #available(iOS 16.0, *) {
            conn.fetchLastDisconnectError { [weak self] err in
                guard let self else { return }
                if let err {
                    let e = err as NSError
                    self.log("系统断开错误：domain=\(e.domain) code=\(e.code) \(e.localizedDescription)")
                } else {
                    self.log("系统无断开错误记录")
                }
            }
        }
    }

    func start() {
        verdict = ""
        sawConnected = false
        testing = true
        logIDs()
        guard let extID = embeddedExtensionID() else {
            log("❌ 包内没找到隧道扩展，无法测试")
            verdict = "❌ FAIL 包内无扩展"
            return
        }
        beacon()
        log("信标已发（src=tunneltest-app）")
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.log("读取配置失败：\((error as NSError).domain) code=\((error as NSError).code) \(error.localizedDescription)")
                    return
                }
                let own = managers?.first {
                    ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == extID
                        || $0.localizedDescription == "隧道测试"
                }
                let m = own ?? NETunnelProviderManager()
                let proto = NETunnelProviderProtocol()
                proto.providerBundleIdentifier = extID
                proto.serverAddress = "10.0.0.1"
                m.protocolConfiguration = proto
                m.localizedDescription = "隧道测试"
                m.isEnabled = true
                self.manager = m
                self.watchStatus()
                self.log("用扩展 id 作 providerBundleIdentifier：\(extID)")
                m.saveToPreferences { [weak self] saveError in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if let saveError {
                            let e = saveError as NSError
                            self.log("保存失败：domain=\(e.domain) code=\(e.code) \(e.localizedDescription)")
                            self.verdict = "❌ FAIL 配置保存失败"
                            return
                        }
                        self.log("保存成功（不等于连上），发起连接，等满 20 秒不要提前断开…")
                        m.loadFromPreferences { [weak self] _ in
                            DispatchQueue.main.async {
                                guard let self else { return }
                                do {
                                    try m.connection.startVPNTunnel()
                                    self.log("已调用 startVPNTunnel")
                                } catch {
                                    let e = error as NSError
                                    self.log("startVPNTunnel 抛错：domain=\(e.domain) code=\(e.code) \(e.localizedDescription)")
                                }
                                self.statusText = self.statusName(m.connection.status)
                                let work = DispatchWorkItem { [weak self] in
                                    guard let self, !self.sawConnected else { return }
                                    self.verdict = "❌ FAIL 未连上（20 秒超时）"
                                    self.log("❌ FAIL 20 秒内未 connected")
                                    self.fetchDisconnectError()
                                }
                                self.timeoutWork = work
                                DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
                            }
                        }
                    }
                }
            }
        }
    }

    func stopAndDelete() {
        testing = false
        timeoutWork?.cancel()
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let extID = self.embeddedExtensionID()
                let own = (managers ?? []).filter {
                    ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == extID
                        || $0.localizedDescription == "隧道测试"
                }
                if own.isEmpty {
                    self.log("没有可删除的「隧道测试」配置")
                    self.statusText = "invalid（无配置）"
                    return
                }
                for m in own {
                    m.connection.stopVPNTunnel()
                    m.removeFromPreferences { [weak self] err in
                        DispatchQueue.main.async {
                            if let err {
                                self?.log("删除配置失败：\(err.localizedDescription)")
                            } else {
                                self?.log("已断开并删除 VPN 配置")
                                self?.statusText = "invalid（无配置）"
                            }
                        }
                    }
                }
            }
        }
    }
}

struct ContentView: View {
    @StateObject private var tester = VPNTester()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("隧道测试").font(.title2).bold()
            Text("只测一件事：隧道能不能真连上（connected 才算）")
                .font(.footnote).foregroundColor(.secondary)
            HStack {
                Text("VPN 状态").bold()
                Text(tester.statusText)
            }
            if !tester.verdict.isEmpty {
                Text(tester.verdict).font(.headline)
            }
            Button {
                tester.start()
            } label: {
                Text("添加配置并连接").frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            Button(role: .destructive) {
                tester.stopAndDelete()
            } label: {
                Text("断开并删除配置").frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            ScrollView {
                Text(tester.logs.joined(separator: "\n"))
                    .font(.system(size: 12, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: .infinity)
            .padding(8)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(8)
        }
        .padding()
        .onAppear { tester.logIDs() }
    }
}
