import SwiftUI
import NetworkExtension

// 扶摇诊断：同 bundleId/同 entitlements/扩展带 Libbox，测扩展死在哪一步。阶段0不调用Libbox；阶段1只LibboxSetup；阶段2直连配置全流程。
// 判定写死：只有 NEVPNStatus 变为 connected 才 PASS；保存成功不算。
final class DiagTester: ObservableObject {
    @Published var statusText: String = "未知"
    @Published var verdict: String = ""
    @Published var logs: [String] = []

    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?
    private var timeoutWork: DispatchWorkItem?
    private var sawConnected = false
    private var testing = false
    private var currentStage = -1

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

    private func beacon(stage: Int) {
        var comps = URLComponents(string: "https://status.shiluo.net/fuyao-beacon")!
        comps.queryItems = [
            URLQueryItem(name: "src", value: "fuyao-diag-app"),
            URLQueryItem(name: "stage", value: "\(stage)"),
            URLQueryItem(name: "v", value: "1.0.7"),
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
                self.verdict = "✅ 阶段\(self.currentStage) PASS"
                self.log("✅ 阶段\(self.currentStage) PASS 真连上了")
                self.log("截图后点「断开并删除配置」，再测下一阶段")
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

    func start(stage: Int) {
        verdict = ""
        sawConnected = false
        testing = true
        currentStage = stage
        log("—— 开始阶段\(stage) ——")
        logIDs()
        guard let extID = embeddedExtensionID() else {
            log("❌ 包内没找到隧道扩展，无法测试")
            verdict = "❌ FAIL 包内无扩展"
            return
        }
        beacon(stage: stage)
        log("信标已发（src=fuyao-diag-app stage=\(stage)）")
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.log("读取配置失败：\((error as NSError).domain) code=\((error as NSError).code) \(error.localizedDescription)")
                    return
                }
                let own = managers?.first {
                    ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == extID
                        || $0.localizedDescription == "扶摇诊断"
                }
                let m = own ?? NETunnelProviderManager()
                let proto = NETunnelProviderProtocol()
                proto.providerBundleIdentifier = extID
                proto.serverAddress = "10.0.0.1"
                proto.providerConfiguration = ["stage": NSNumber(value: stage)]
                m.protocolConfiguration = proto
                m.localizedDescription = "扶摇诊断"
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
                            self.verdict = "❌ 阶段\(stage) FAIL 配置保存失败"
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
                                    self.verdict = "❌ 阶段\(stage) FAIL 未连上（20 秒超时）"
                                    self.log("❌ 阶段\(stage) FAIL 20 秒内未 connected")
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
                        || $0.localizedDescription == "扶摇诊断"
                }
                if own.isEmpty {
                    self.log("没有可删除的「扶摇诊断」配置")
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
    @StateObject private var tester = DiagTester()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("扶摇诊断").font(.title2).bold()
            Text("依次测阶段0/1/2，每阶段等 connected 或 FAIL，断开删除后再测下一阶段")
                .font(.footnote).foregroundColor(.secondary)
            HStack {
                Text("VPN 状态").bold()
                Text(tester.statusText)
            }
            if !tester.verdict.isEmpty {
                Text(tester.verdict).font(.headline)
            }
            Button { tester.start(stage: 0) } label: {
                Text("阶段0：只起隧道（不调用 Libbox）").frame(maxWidth: .infinity).padding(.vertical, 6)
            }.buttonStyle(.borderedProminent)
            Button { tester.start(stage: 1) } label: {
                Text("阶段1：只做 LibboxSetup").frame(maxWidth: .infinity).padding(.vertical, 6)
            }.buttonStyle(.borderedProminent)
            Button { tester.start(stage: 2) } label: {
                Text("阶段2：直连配置全流程启动内核").frame(maxWidth: .infinity).padding(.vertical, 6)
            }.buttonStyle(.borderedProminent)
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
