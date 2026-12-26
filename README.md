# 扶摇Pro 合一版一期 · iOS

基于现有 `proxy-app`（SwiftUI + PacketTunnel + Libbox sing-box）复制改名而来，
显示名「扶摇Pro」，bundle id `com.shiluo.fuyaopro`，隧道 `com.shiluo.fuyaopro.tunnel`。
深墨绿紧凑版：正文 13–14pt、标题 ≤15pt。

## 一期功能

- 登录页：扶摇官网账号（邮箱+密码）登录。官网登录强制 Turnstile 人机验证，
  登录页内嵌 Turnstile 组件取 token 后 `POST https://fuyao888.top/api/login`；
  组件加载不出来时有「网页登录」兜底（网页登录后点「我已登录」，App 读取
  `fy_xb` Cookie 换账号）。密码不落盘，登录态存钥匙串。
- 登录后自动拉订阅 `GET /sub/{subToken}`（base64 节点）解析 VLESS/Hy2 等节点；
  订阅链接不展示、不复制。启动时用 `GET /api/me`（Cookie）刷新流量/到期+节点，
  登录失效会提示重新登录、节点先保留。
- 首页：套餐名/生效状态、剩余流量进度条、到期日（剩几天）、一键连接、
  规则/全局/直连切换（已连接时自动重连生效）、当前节点延迟、全部测速、
  自动选最快开关。
- 节点页：搜索、全部测速（TCP 连接延迟，6 并发，3 秒超时）、按延迟排序、
  点选切换（已连接自动重连）、长按测速/删除；手动节点可看二维码/复制，
  扶摇下发节点不提供复制/二维码。Hy2 是 UDP，延迟为同机同端口 TCP 参考值。
- 日志页：登录/拉节点/连接/测速/模式切换等 App 侧日志（本地保留 200 条），
  可复制/清空，可查隧道扩展最近错误。内核逐条连接日志一期未接。
- 我的：账号刷新、官网续费入口、手动备用（导入/订阅管理/清空手动节点）、
  VPN 状态/删配置、退出登录（清钥匙串+扶摇节点，手动节点保留）。
- 手动导入保留为备用：粘贴/扫码/相册识别节点或订阅，未登录也能进手动模式。
  工程里不写死任何账号、密码、节点、订阅链接（旧示例节点已删）。

## 工程结构

- `FuyaoPro/` 主 App：`ContentView.swift`（界面/Store/测速/VPN/日志）、
  `FuyaoAPI.swift`（官网接口/钥匙串/Turnstile/网页登录）、
  `SingBoxConfig.swift`（节点链接转 sing-box 配置，沿用旧版）、`QRCode.swift`
- `FuyaoTunnel/` PacketTunnel 扩展（Libbox 内核，沿用旧版，仅改名/报错文案）
- `icons/icon-1024.png(.b64)` 深墨绿「扶」图标，CI 里还原进 Assets
- `.github/workflows/build-ipa.yml` macOS 未签名打包（ad-hoc 签名嵌
  packet-tunnel entitlement，与旧 ProxyTest 打包同法），产出 `FuyaoPro.ipa`
  并发 Release。仓库根可以是 `ios/` 或上一层 `fuyao-pro/`（脚本自动定位工程）；
  但 Actions 只认仓库根的 `.github/workflows/`，以 `fuyao-pro/` 为根时
  需把 workflow 文件移到根目录 `.github/workflows/` 再推。

## 构建（还差一步）

本机 Linux 无 Xcode，未能本地编译验证。推到 GitHub 后 Actions 自动构建，
或在 Mac 上用 Xcode 打开 `FuyaoPro.xcodeproj` 直接 Run/Archive。
IPA 未签名，需用户自签（全能签等）安装，签名证书需带 Packet Tunnel 能力。

## 待真机验证

- Turnstile 组件在 WKWebView 里能否正常出验证（sitekey 绑 fuyao888.top 域名，
  已用该域名作 baseURL）；不行就走网页登录兜底，并考虑官网加 App 专用登录接口。
- 登录后节点下发、流量/到期数字、连接、测速、模式切换重连的真机表现。
