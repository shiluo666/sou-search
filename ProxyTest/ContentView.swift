import SwiftUI
import NetworkExtension

final class VPNTester: ObservableObject {
    @Published var statusText = "未知"
    @Published var log = "点下面按钮开始测试。\n能弹出系统 VPN 添加确认、保存成功 = 证书带 packet-tunnel 权限。"
    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshStatus()
        }
        loadExisting()
    }

    private func describe(_ s: NEVPNStatus) -> String {
        switch s {
        case .invalid: return "invalid（无配置/无效）"
        case .disconnected: return "disconnected（未连接）"
        case .connecting: return "connecting（连接中）"
        case .connected: return "connected（已连接）"
        case .reasserting: return "reasserting（重连中）"
        case .disconnecting: return "disconnecting（断开中）"
        @unknown default: return "unknown(\(s.rawValue))"
        }
    }

    private func refreshStatus() {
        if let m = manager {
            statusText = describe(m.connection.status)
        } else {
            statusText = "无配置"
        }
    }

    private func append(_ s: String) {
        log += "\n" + s
    }

    func loadExisting() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.append("loadAllFromPreferences 失败: \(error.localizedDescription) | \(error)")
                    return
                }
                self.manager = managers?.first
                self.refreshStatus()
                self.append("已有 VPN 配置数量: \(managers?.count ?? 0)，当前状态: \(self.statusText)")
            }
        }
    }

    func addAndConnect() {
        log = "开始测试…"
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.append("❌ loadAllFromPreferences 失败: \(error.localizedDescription)\n原始错误: \(error)")
                    return
                }
                let m = managers?.first ?? NETunnelProviderManager()
                let proto = NETunnelProviderProtocol()
                proto.providerBundleIdentifier = "com.shiluo.proxytest.tunnel"
                proto.serverAddress = "127.0.0.1"
                proto.localizedDescription = "代理测试"
                m.protocolConfiguration = proto
                m.localizedDescription = "代理测试"
                m.isEnabled = true
                self.manager = m
                self.append("正在保存 VPN 配置（应弹出系统确认）…")
                m.saveToPreferences { [weak self] saveError in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if let saveError {
                            self.append("❌ 保存失败: \(saveError.localizedDescription)\n原始错误: \(saveError)\n→ 多半是证书不带 packet-tunnel 权限")
                            return
                        }
                        self.append("✅ 保存成功！证书带 packet-tunnel 权限。")
                        m.loadFromPreferences { [weak self] loadError in
                            DispatchQueue.main.async {
                                guard let self else { return }
                                if let loadError {
                                    self.append("⚠️ 重新加载失败: \(loadError.localizedDescription)\n原始错误: \(loadError)")
                                    return
                                }
                                do {
                                    try m.connection.startVPNTunnel()
                                    self.append("已发起连接，等待状态变为 connected…\n注意：测试隧道会黑洞流量，连上后请点「断开并删除配置」恢复上网。")
                                } catch {
                                    self.append("❌ startVPNTunnel 失败: \(error.localizedDescription)\n原始错误: \(error)")
                                }
                                self.refreshStatus()
                            }
                        }
                    }
                }
            }
        }
    }

    func disconnectAndDelete() {
        guard let m = manager else {
            append("没有可删除的配置")
            loadExisting()
            return
        }
        m.connection.stopVPNTunnel()
        m.removeFromPreferences { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.append("❌ 删除失败: \(error.localizedDescription)\n原始错误: \(error)")
                } else {
                    self.append("✅ 已断开并删除 VPN 配置")
                    self.manager = nil
                    self.refreshStatus()
                }
            }
        }
    }
}

struct ContentView: View {
    @StateObject private var tester = VPNTester()
    private let bg = Color(red: 0.957, green: 0.945, blue: 0.918) // #f4f1ea
    private let orange = Color(red: 0.851, green: 0.604, blue: 0.169)

    var body: some View {
        ZStack {
            bg.ignoresSafeArea()
            VStack(spacing: 12) {
                Text("代理测试").font(.system(size: 16, weight: .semibold))
                VStack(alignment: .leading, spacing: 4) {
                    Text("VPN 状态").font(.system(size: 14, weight: .semibold))
                    Text(tester.statusText).font(.system(size: 12)).foregroundColor(orange)
                    Text("com.shiluo.proxytest.tunnel").font(.system(size: 11)).foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.white)
                .cornerRadius(20)

                Button(action: { tester.addAndConnect() }) {
                    Text("添加 VPN 配置并连接").font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Color.white).cornerRadius(20)
                        .foregroundColor(Color(red: 0.753, green: 0.224, blue: 0.169))
                }
                Button(action: { tester.disconnectAndDelete() }) {
                    Text("断开并删除配置").font(.system(size: 14))
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Color.white).cornerRadius(20)
                        .foregroundColor(.primary)
                }

                ScrollView {
                    Text(tester.log)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .padding(14)
                .background(Color.white)
                .cornerRadius(20)
            }
            .padding(14)
        }
    }
}
