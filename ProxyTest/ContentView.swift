import SwiftUI
import Network
import NetworkExtension
import UIKit

// 扶摇 Pro v1.4.8 build41（iOS）：修 mihomo 拿不到 TUN fd（扫 utun fd）+ 断开错误进日志 + 背景降负；登录扶摇账号自动下发节点、一键连接、节点测速排序、
// 自动选最快、规则/全局/直连、流量到期、日志；手动导入/订阅保留为备用。
// 视觉：液态玻璃版（v1.3.6 测速保真修复（物理网卡直连）；v1.3.5 流畅优先：真 Liquid Glass 只留连接球/底部导航/toast，
// 其余按钮卡片静态玻璃渐变无实时模糊；UI 整体缩小一档）——深墨绿光晕底、玻璃圆球连接钮、浮动胶囊导航。

// MARK: - 主题（深墨绿，紧凑协调）

enum FY {
    static let bg = Color(red: 0.016, green: 0.071, blue: 0.051)        // #04120D
    static let panel = Color(red: 0.035, green: 0.13, blue: 0.10).opacity(0.78)
    static let panel2 = Color(red: 0.05, green: 0.17, blue: 0.13).opacity(0.85)
    static let line = Color.white.opacity(0.20)
    static let accent = Color(red: 0.243, green: 0.902, blue: 0.659)    // #3EE6A8
    static let accentDeep = Color(red: 0.090, green: 0.710, blue: 0.498) // #17B57F
    static let accentSoft = Color(red: 0.561, green: 0.969, blue: 0.812)
    static let text = Color(red: 0.949, green: 1.0, blue: 0.973)        // #F2FFF8
    static let muted = Color(red: 0.871, green: 1.0, blue: 0.941).opacity(0.66)
    static let faint = Color(red: 0.871, green: 1.0, blue: 0.941).opacity(0.44)
    static let warn = Color(red: 1.0, green: 0.831, blue: 0.475)
    static let bad = Color(red: 1.0, green: 0.541, blue: 0.502)
}

/// 液态玻璃材质：iOS 26+ 用真 Liquid Glass（glassEffect 折射+边缘高光），
/// 低版本回退 ultraThinMaterial + 渐变高光描边。只做视觉，不改任何逻辑。
struct FYGlass: ViewModifier {
    var cornerRadius: CGFloat
    var strong: Bool = false
    func body(content: Content) -> some View {
        if strong {
            strongGlass(content)
        } else {
            lightGlass(content)
        }
    }

    // 真 Liquid Glass 只给底部导航/连接球/toast 等少数悬浮元素：
    // 全屏每张卡都 glassEffect + 大阴影是真机卡顿元凶（2026-12-28）。
    @ViewBuilder
    private func strongGlass(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // Glass/glassEffect 是 iOS 26 SDK 类型，旧 SDK（Xcode 16.4）编译期不存在，
        // @available 挡不住类型检查，必须编译条件包住（Swift 6.2 = Xcode 26）。
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // interactive：触摸时玻璃有液态形变/高光跟随（底部导航、连接球、toast）。
            // 背景只留极淡一层，让 glassEffect 能折射到后面的光晕背景，
            // 之前 0.13 的实色渐变垫在玻璃下把折射压没了，看着不像液态。
            content
                .background(
                    LinearGradient(colors: [Color.white.opacity(0.05),
                                            Color.white.opacity(0.01)],
                                   startPoint: .top, endPoint: .bottom),
                    in: shape)
                .glassEffect(.regular.interactive(), in: shape)
                .overlay(shape.stroke(
                    LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.12),
                                            Color.white.opacity(0.28)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: .black.opacity(0.20), radius: 6, y: 3)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.30), lineWidth: 1))
                .shadow(color: .black.opacity(0.20), radius: 6, y: 3)
        }
        #else
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.stroke(Color.white.opacity(0.30), lineWidth: 1))
            .shadow(color: .black.opacity(0.20), radius: 6, y: 3)
        #endif
    }

    // 普通卡片（第二轮）：真背景模糊 + 高通透渐变 + 边缘高光 + 内发光。
    // ultraThinMaterial 让后面流动的光雾透进来并被柔化，不再是灰色半透明矩形；
    // 不叠大阴影控制离屏成本，背景 Canvas 30fps 下真机以流畅为验收。
    @ViewBuilder
    private func lightGlass(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    // 第三轮：暗色通透玻璃（不用 ultraThinMaterial，避免灰蒙蒙）
                    LinearGradient(colors: [Color(red: 0.04, green: 0.16, blue: 0.12).opacity(0.55),
                                            Color(red: 0.02, green: 0.09, blue: 0.07).opacity(0.62),
                                            Color(red: 0.01, green: 0.05, blue: 0.04).opacity(0.68)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    // 顶部镜面高光（柔和，不做硬斜切）
                    LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.0)],
                                   startPoint: .top, endPoint: .center)
                }
                .clipShape(shape)
            }
            // 内发光：内缩一圈的柔描边
            .overlay(shape.inset(by: 1).stroke(
                LinearGradient(colors: [Color(red: 0.62, green: 1.0, blue: 0.88).opacity(0.22),
                                        Color.clear,
                                        Color(red: 0.24, green: 0.90, blue: 0.66).opacity(0.10)],
                               startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .overlay(shape.stroke(
                LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.14),
                                        Color.white.opacity(0.28)],
                               startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
    }
}

extension View {
    func fyCard(cornerRadius: CGFloat = 24) -> some View {
        modifier(FYGlass(cornerRadius: cornerRadius))
    }
    func fyGlassStrong(cornerRadius: CGFloat = 28) -> some View {
        modifier(FYGlass(cornerRadius: cornerRadius, strong: true))
    }
    /// 按钮真液态玻璃：iOS 26+ glassEffect interactive（触摸形变/高光跟随，
    /// 与官方 Liquid Glass 同一系统材质），低版本 ultraThinMaterial 回退。
    /// tint 非空时为染色玻璃（主按钮/选中态），prominent 时染色更实。
    func fyGlassButton(cornerRadius: CGFloat = 22, tint: Color? = nil,
                       prominent: Bool = false, interactive: Bool = true,
                       live: Bool = false) -> some View {
        modifier(FYGlassButton(cornerRadius: cornerRadius, tint: tint,
                               prominent: prominent, interactive: interactive,
                               live: live))
    }
    /// 输入框玻璃（非 interactive，避免打字时形变干扰）
    func fyGlassField(cornerRadius: CGFloat = 16) -> some View {
        modifier(FYGlassButton(cornerRadius: cornerRadius, tint: nil,
                               prominent: false, interactive: false))
    }
}

struct FYGlassButton: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color? = nil
    var prominent: Bool = false
    var interactive: Bool = true
    /// live=true 才用真 Liquid Glass（只给连接球等单个悬浮元素）；
    /// 普通按钮静态渐变模拟玻璃——每颗按钮一个 glassEffect + 阴影
    /// 是 v1.3.4 真机「卡无比」主因（2026-12-28 用户反馈）。
    var live: Bool = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if live {
            liveGlass(content, shape: shape)
        } else {
            content
                .background {
                    ZStack {
                        LinearGradient(colors: [Color.white.opacity(0.14),
                                                Color.white.opacity(0.05),
                                                Color.white.opacity(0.09)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        if let tint {
                            LinearGradient(colors: [tint.opacity(prominent ? 0.80 : 0.34),
                                                    tint.opacity(prominent ? 0.58 : 0.16)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        }
                        LinearGradient(colors: [Color.white.opacity(0.20), Color.white.opacity(0.0)],
                                       startPoint: .top, endPoint: .center)
                    }
                    .clipShape(shape)
                }
                .overlay(shape.stroke(
                    LinearGradient(colors: [Color.white.opacity(0.48), Color.white.opacity(0.12),
                                            Color.white.opacity(0.24)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 1))
        }
    }
    @ViewBuilder
    private func liveGlass(_ content: Content, shape: RoundedRectangle) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                .background(
                    LinearGradient(colors: [Color.white.opacity(prominent ? 0.10 : 0.05),
                                            Color.white.opacity(0.01)],
                                   startPoint: .top, endPoint: .bottom),
                    in: shape)
                .glassEffect(glass, in: shape)
                .overlay(shape.stroke(
                    LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.12),
                                            Color.white.opacity(0.28)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: .black.opacity(0.20), radius: 6, y: 3)
        } else {
            content
                .background {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        if let tint {
                            LinearGradient(colors: [tint.opacity(prominent ? 0.85 : 0.35),
                                                    tint.opacity(prominent ? 0.65 : 0.18)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        }
                    }
                    .clipShape(shape)
                }
                .overlay(shape.stroke(Color.white.opacity(0.32), lineWidth: 1))
        }
        #else
        content
            .background {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    if let tint {
                        LinearGradient(colors: [tint.opacity(prominent ? 0.85 : 0.35),
                                                tint.opacity(prominent ? 0.65 : 0.18)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .clipShape(shape)
            }
            .overlay(shape.stroke(Color.white.opacity(0.32), lineWidth: 1))
        #endif
    }
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var glass: Glass {
        var g: Glass = .regular
        if let tint { g = g.tint(tint.opacity(prominent ? 0.62 : 0.30)) }
        if interactive { g = g.interactive() }
        return g
    }
    #endif
}

/// 成组玻璃控件容器：iOS 26+ GlassEffectContainer 让相邻玻璃融合/形变过渡
/// （官方成组控件的液态效果），低版本原样排列。
struct FYGlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: () -> Content
    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

/// 玻璃按钮按压反馈：轻微缩放回弹，配合 interactive 玻璃的触摸形变
struct FYPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(.easeOut(duration: 0.12),
                       value: configuration.isPressed)
    }
}

// MARK: - Logo（频道头像版，取 App 图标图，登录页与首页头共用）

struct FuyaoLogoView: View {
    var size: CGFloat
    var cornerRadius: CGFloat

    var body: some View {
        Group {
            if let img = Self.appIconImage {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Text("扶")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundColor(FY.bg)
                    .frame(width: size, height: size)
                    .background(FY.accent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }

    private static let appIconImage: UIImage? = {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let name = files.last else { return nil }
        for cand in [name + "@3x", name + "@2x", name] {
            if let path = Bundle.main.path(forResource: cand, ofType: "png"),
               let img = UIImage(contentsOfFile: path) {
                // 降采样到显示尺寸，避免大图每帧缩放
                return img.preparingThumbnail(of: CGSize(width: 144, height: 144)) ?? img
            }
        }
        return UIImage(named: name)
    }()
}

/// 三页共用真动态背景（第二轮）：mainView 只挂一份，切换只换前景、动画连续。
/// 移除几何斜线/规则光带：多层半透明青绿光雾（远景大团慢移扩散、
/// 中景极光光雾带由重叠柔光团沿慢速正弦交错流动、近景细粒子漂浮闪烁），
/// 三层速度不同形成纵深。Canvas+TimelineView 原生每帧重绘，非 GIF/静态图。
/// GeometryReader 锁屏尺寸+裁剪，防撑宽溢出撕裂。
struct FYBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var start = Date()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(colors: [Color(red: 0.016, green: 0.102, blue: 0.078),
                                        Color(red: 0.008, green: 0.055, blue: 0.043),
                                        Color(red: 0.004, green: 0.032, blue: 0.026)],
                               startPoint: .top, endPoint: .bottom)
                if reduceMotion || scenePhase != .active || ProcessInfo.processInfo.isLowPowerModeEnabled {
                    Canvas(opaque: true) { g, size in draw(g, size, 0) }
                } else {
                    // 只限背景光雾/粒子30fps，UI滚动/点击/导航保持系统高刷
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
                        Canvas(opaque: true) { g, size in
                            draw(g, size, ctx.date.timeIntervalSince(start))
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func draw(_ g: GraphicsContext, _ size: CGSize, _ t: Double) {
        let w = size.width, h = size.height
        g.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)),
               with: .color(Color(red: 0.008, green: 0.055, blue: 0.043)))
        // 远景光雾：大团、极慢、呼吸扩散（纵深底）
        mist(g, cx: w * (0.82 + 0.16 * sin(t * 0.11)), cy: h * (0.10 + 0.05 * cos(t * 0.09)),
             rx: w * (0.78 + 0.10 * sin(t * 0.07)), ry: h * 0.26, alpha: 0.20,
             color: Color(red: 0.06, green: 0.55, blue: 0.41))
        mist(g, cx: w * (0.08 + 0.12 * cos(t * 0.08 + 1)), cy: h * (0.68 + 0.07 * sin(t * 0.10)),
             rx: w * 0.72, ry: h * (0.30 + 0.05 * cos(t * 0.06)), alpha: 0.16,
             color: Color(red: 0.04, green: 0.42, blue: 0.33))
        mist(g, cx: w * (0.55 + 0.18 * sin(t * 0.06 + 2)), cy: h * (0.42 + 0.09 * cos(t * 0.075)),
             rx: w * 0.66, ry: h * 0.24, alpha: 0.10,
             color: Color(red: 0.06, green: 0.55, blue: 0.41))
        // 中景极光光雾带：重叠柔光团沿慢速波形交错流动扩散，无描边无几何线
        aurora(g, size, t, baseY: 0.24, amp: 0.075, speed: 0.16, phase: 0,
               alpha: 0.12, color: Color(red: 0.09, green: 0.75, blue: 0.57))
        aurora(g, size, t, baseY: 0.52, amp: 0.09, speed: 0.12, phase: 2.2,
               alpha: 0.08, color: Color(red: 0.24, green: 0.90, blue: 0.66))
        aurora(g, size, t, baseY: 0.80, amp: 0.06, speed: 0.19, phase: 4.4,
               alpha: 0.09, color: Color(red: 0.09, green: 0.75, blue: 0.57))
        // 近景光雾点缀（较快、较亮，仍柔）
        mist(g, cx: w * (0.72 + 0.13 * cos(t * 0.17)), cy: h * (0.30 + 0.06 * sin(t * 0.21)),
             rx: w * 0.40, ry: h * 0.13, alpha: 0.16 + 0.05 * sin(t * 0.5),
             color: Color(red: 0.35, green: 0.94, blue: 0.78))
        mist(g, cx: w * (0.22 + 0.10 * sin(t * 0.15 + 3)), cy: h * (0.88 + 0.04 * cos(t * 0.18)),
             rx: w * 0.44, ry: h * 0.14, alpha: 0.12,
             color: Color(red: 0.24, green: 0.90, blue: 0.66))
        // 右上弧形细光带（第三轮预览）：贝塞尔控制点随时间变形流动，细线+柔光
        arcBand(g, size, t)
        // 近景粒子：少量细腻，速度/明暗各不一致
        for i in 0..<16 {
            let seed = Double(i + 1)
            let bx = frac(sin(seed * 12.9898) * 43758.5453)
            let by = frac(sin(seed * 78.233) * 12543.123)
            let sp = 0.04 + frac(sin(seed * 3.7) * 913.7) * 0.12
            let x = bx * w + sin(t * sp * 3 + seed * 1.7) * 18
            let y = by * h + cos(t * sp * 2.2 + seed * 2.2) * 24
            let tw = 0.5 + 0.5 * sin(t * (0.3 + bx * 0.8) + seed * 3.1)
            let r = 0.6 + bx * 1.0
            let c = Color(red: 0.55, green: 1.0, blue: 0.88)
            g.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                   with: .color(c.opacity(0.20 + tw * 0.45)))
        }
    }

    private func arcBand(_ g: GraphicsContext, _ size: CGSize, _ t: Double) {
        let w=size.width, h=size.height
        let sway = CGFloat(sin(t*0.25))*18, lift = CGFloat(cos(t*0.18))*22
        var path = Path()
        path.move(to: CGPoint(x: w*0.18+sway*0.4, y: h*0.20+lift*0.5))
        path.addCurve(to: CGPoint(x: w*1.08, y: h*0.015+lift*0.3),
                      control1: CGPoint(x: w*0.52+sway, y: h*0.02+lift),
                      control2: CGPoint(x: w*0.82, y: h*0.01+lift*0.6))
        let c = Color(red:0.45, green:1.0, blue:0.85)
        g.stroke(path, with: .color(c.opacity(0.10+0.04*sin(t*0.4))), style: StrokeStyle(lineWidth: 10, lineCap: .round))
        g.stroke(path, with: .color(c.opacity(0.35+0.12*sin(t*0.4))), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        g.stroke(path, with: .color(Color.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1, lineCap: .round))
    }
    /// 椭圆柔光雾团（径向渐隐，边缘自然消散）
    private func mist(_ g: GraphicsContext, cx: CGFloat, cy: CGFloat,
                      rx: CGFloat, ry: CGFloat, alpha: Double, color: Color) {
        var ctx = g
        ctx.translateBy(x: cx, y: cy)
        ctx.scaleBy(x: 1, y: ry / max(rx, 1))
        ctx.fill(Path(ellipseIn: CGRect(x: -rx, y: -rx, width: rx * 2, height: rx * 2)),
                 with: .radialGradient(
                    Gradient(colors: [color.opacity(alpha), color.opacity(alpha * 0.45), .clear]),
                    center: .zero, startRadius: 0, endRadius: rx))
    }

    /// 一层极光光雾：9 个柔光团沿波形排列，位置/半径/明暗随时间连续变化，
    /// 交错扩散成流动光场；没有描边，所以不会出现规则光带/斜线。
    private func aurora(_ g: GraphicsContext, _ size: CGSize, _ t: Double,
                        baseY: CGFloat, amp: CGFloat, speed: Double, phase: Double,
                        alpha: Double, color: Color) {
        let w = size.width, h = size.height
        for i in 0..<6 {
            let u = Double(i) / 5
            let cx = w * CGFloat(-0.10 + 1.20 * u) + CGFloat(sin(t * speed * 2 + phase + u * 3)) * 22
            let cy = h * (baseY + amp * CGFloat(sin(u * 4.2 + t * speed * 2.4 + phase)))
                + CGFloat(cos(t * 0.14 + u * 5 + phase)) * 16
            let breathe = 0.75 + 0.35 * sin(t * 0.45 + u * 4 + phase)
            mist(g, cx: cx, cy: cy,
                 rx: w * 0.40 * CGFloat(0.9 + 0.2 * sin(t * 0.2 + u * 6)),
                 ry: h * 0.12, alpha: alpha * breathe, color: color)
        }
    }

    private func frac(_ v: Double) -> Double { v - floor(v) }
}

// MARK: - 日志

struct LogEntry: Codable, Identifiable {
    var id = UUID()
    var time: Date
    var text: String
    var timeText: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: time)
    }
}

final class LogStore: ObservableObject {
    static let shared = LogStore()
    @Published var entries: [LogEntry] = []
    private let key = "logs.v1"
    private let d = UserDefaults.standard

    init() {
        if let data = d.data(forKey: key),
           let list = try? JSONDecoder().decode([LogEntry].self, from: data) {
            entries = list
        }
    }

    func add(_ text: String) {
        DispatchQueue.main.async {
            self.entries.insert(LogEntry(time: Date(), text: text), at: 0)
            if self.entries.count > 200 { self.entries = Array(self.entries.prefix(200)) }
            let snapshot = self.entries
            DispatchQueue.global(qos: .utility).async {
                if let data = try? JSONEncoder().encode(snapshot) {
                    UserDefaults.standard.set(data, forKey: "logs.v1")
                }
            }
        }
    }

    func clear() {
        entries = []
        d.removeObject(forKey: key)
    }

    var plainText: String {
        entries.reversed().map { "[\($0.timeText)] \($0.text)" }.joined(separator: "\n")
    }
}

// MARK: - 数据模型

struct NodeItem: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var proto: String
    var address: String
    var host: String
    var port: Int
    var raw: String
    var recognized: Bool
    var source: String? = nil // "fuyao"=账号下发；订阅链接=手动订阅；nil=手动导入

    var isFuyao: Bool { source == "fuyao" }
    var sourceLabel: String {
        if isFuyao { return "扶摇" }
        if source != nil { return "订阅" }
        return "手动"
    }
}

final class Store: ObservableObject {
    @Published var nodes: [NodeItem] = []
    @Published var selectedID: String = ""
    @Published var subscriptions: [String] = []
    @Published var mode: String = "rule" // global / rule / direct
    @Published var session: FuyaoSession?
    @Published var manualMode: Bool = false
    @Published var sessionExpired: Bool = false
    @Published var latencies: [String: Int] = [:]
    /// 测速过但超时的节点（界面显示红色「超时」，与未测速的 -- ms 区分）
    @Published var timedOutIDs: Set<String> = []
    @Published var testingIDs: Set<String> = []
    @Published var isTestingAll: Bool = false
    @Published var autoFastest: Bool = false
    @Published var sortByLatency: Bool = false
    @Published var refreshing: Bool = false
    @Published var coreKind: CoreKind = CoreSelector.current
    @Published var autoCore: Bool = UserDefaults.standard.object(forKey: "coreAuto") as? Bool ?? true

    private let d = UserDefaults.standard

    init() {
        // 自动模式每次启动回 sing-box：上次试运行 mihomo 失败落盘的
        // coreEngine=mihomo 不能把用户永久卡在连不上的内核（v1.4.3 修复）。
        if autoCore, CoreSelector.current != .singBox {
            CoreSelector.current = .singBox
            coreKind = .singBox
        }
        if let data = d.data(forKey: "nodes.v2"),
           let list = try? JSONDecoder().decode([NodeItem].self, from: data) {
            nodes = list
        }
        selectedID = d.string(forKey: "selectedID") ?? (defaultNode?.id ?? "")
        subscriptions = d.stringArray(forKey: "subscriptions") ?? []
        mode = d.string(forKey: "mode") ?? "rule"
        manualMode = d.bool(forKey: "manualMode")
        autoFastest = d.bool(forKey: "autoFastest")
        sortByLatency = d.bool(forKey: "sortByLatency")
        session = KeychainStore.load()
        NotificationCenter.default.addObserver(forName: Notification.Name("FuyaoCoreSwitched"), object: nil, queue: .main) { [weak self] note in
            if let raw = note.object as? String, let k = CoreKind(rawValue: raw) { self?.coreKind = k }
        }
    }

    var selected: NodeItem? { nodes.first { $0.id == selectedID } }
    /// v1.4.13 默认节点不选 Hy2：Hy2 走 UDP 晚高峰易被过滤假连通，
    /// 默认优先 VLESS/Trojan/SS（TCP），全是 Hy2 才退回第一个。
    var defaultNode: NodeItem? {
        nodes.first { !$0.raw.lowercased().hasPrefix("hysteria2://") && !$0.raw.lowercased().hasPrefix("hy2://") } ?? nodes.first
    }
    var fuyaoCount: Int { nodes.filter { $0.isFuyao }.count }

    var displayNodes: [NodeItem] {
        guard sortByLatency else { return nodes }
        return nodes.sorted {
            let a = latencies[$0.id] ?? Int.max
            let b = latencies[$1.id] ?? Int.max
            if a != b { return a < b }
            return $0.name < $1.name
        }
    }

    func saveNodes() {
        if let data = try? JSONEncoder().encode(nodes) { d.set(data, forKey: "nodes.v2") }
    }
    func select(_ n: NodeItem) {
        selectedID = n.id
        d.set(selectedID, forKey: "selectedID")
    }
    func deleteNode(_ n: NodeItem) {
        nodes.removeAll { $0.id == n.id }
        latencies.removeValue(forKey: n.id)
        timedOutIDs.remove(n.id)
        if selectedID == n.id {
            selectedID = defaultNode?.id ?? ""
            d.set(selectedID, forKey: "selectedID")
        }
        saveNodes()
    }
    func addSubscription(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !subscriptions.contains(t) else { return }
        subscriptions.append(t)
        d.set(subscriptions, forKey: "subscriptions")
    }
    func deleteSubscription(_ s: String) {
        subscriptions.removeAll { $0 == s }
        d.set(subscriptions, forKey: "subscriptions")
    }
    func setMode(_ m: String) { mode = m; d.set(m, forKey: "mode") }
    func setAutoFastest(_ v: Bool) { autoFastest = v; d.set(v, forKey: "autoFastest") }
    func setSortByLatency(_ v: Bool) { sortByLatency = v; d.set(v, forKey: "sortByLatency") }
    func setManualMode(_ v: Bool) { manualMode = v; d.set(v, forKey: "manualMode") }
    /// 内核选择持久化；不可用内核（mihomo 筹备中）不落盘、不切换
    func setCoreKind(_ k: CoreKind) {
        guard k.isAvailable else { return }
        coreKind = k
        CoreSelector.current = k
        LogStore.shared.add("内核已选择：\(k.displayName)")
    }
    func setAutoCore(_ v: Bool) {
        autoCore = v
        d.set(v, forKey: "coreAuto")
        LogStore.shared.add(v ? "内核自动切换已开（默认 sing-box，三次双端点全失败才切另一内核试）" : "内核手动锁定：\(coreKind.displayName)，不自动切换")
    }
    func clearManualNodes() {
        nodes.removeAll { !$0.isFuyao }
        if selected == nil {
            selectedID = defaultNode?.id ?? ""
            d.set(selectedID, forKey: "selectedID")
        }
        saveNodes()
    }

    // MARK: 账号

    /// 登录成功后落盘并自动拉节点，返回提示语
    func applySession(_ s: FuyaoSession) async -> String {
        await MainActor.run {
            session = s
            sessionExpired = false
            setManualMode(false)
            KeychainStore.save(s)
        }
        LogStore.shared.add("登录成功：\(s.user.email)")
        return await refreshNodes()
    }

    /// 刷新账号信息（流量/到期）+ 节点，返回提示语
    func refreshAccountAndNodes() async -> String {
        guard let s = session else { return "还没登录" }
        await MainActor.run { refreshing = true }
        defer { Task { @MainActor in self.refreshing = false } }
        do {
            if let user = try await FuyaoAPI.me(cookieHeader: s.cookieHeader) {
                var updated = s
                updated.user = user
                updated.savedAt = Date()
                await MainActor.run {
                    session = updated
                    sessionExpired = false
                    KeychainStore.save(updated)
                }
            } else {
                await MainActor.run { sessionExpired = true }
                LogStore.shared.add("登录已失效，账号信息是上次缓存，请重新登录")
                return "登录已失效，请重新登录（节点先保留）"
            }
        } catch {
            LogStore.shared.add("刷新账号失败：\(error.localizedDescription)")
            return "刷新账号失败：\(error.localizedDescription)"
        }
        return await refreshNodes()
    }

    /// 只拉节点（登录后自动调用）
    func refreshNodes() async -> String {
        guard let s = session else { return "还没登录" }
        await MainActor.run { refreshing = true }
        defer { Task { @MainActor in self.refreshing = false } }
        do {
            let text = try await FuyaoAPI.fetchSubscriptionText(subToken: s.user.subToken)
            let count = await MainActor.run { replaceFuyaoNodes(text) }
            LogStore.shared.add("扶摇节点已更新：\(count) 个")
            return "节点已更新，共 \(count) 个"
        } catch {
            LogStore.shared.add("拉取节点失败：\(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    @discardableResult
    func replaceFuyaoNodes(_ text: String) -> Int {
        let oldSelectedRaw = selected?.raw
        var fresh: [NodeItem] = []
        var seen = Set<String>()
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let raw = line.trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty, !seen.contains(raw) else { continue }
            seen.insert(raw)
            var node = Store.parse(raw)
            guard node.recognized else { continue }
            node.source = "fuyao"
            fresh.append(node)
        }
        nodes.removeAll { $0.isFuyao }
        nodes = fresh + nodes
        if let raw = oldSelectedRaw, !raw.isEmpty,
           let again = nodes.first(where: { $0.raw == raw }) {
            select(again)
        } else if selected == nil, let first = defaultNode {
            select(first)
        }
        saveNodes()
        return fresh.count
    }

    func logout() {
        KeychainStore.clear()
        session = nil
        sessionExpired = false
        setManualMode(false)
        nodes.removeAll { $0.isFuyao }
        if selected == nil {
            selectedID = defaultNode?.id ?? ""
            d.set(selectedID, forKey: "selectedID")
        }
        saveNodes()
        LogStore.shared.add("已退出登录，扶摇节点已清除（手动节点保留）")
    }

    // MARK: 手动导入 / 订阅（备用）

    func importText(_ text: String, source: String? = nil) -> String {
        let lines = text.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "没有可导入的内容" }
        var addedNodes = 0, addedSubs = 0, unknown = 0, dup = 0
        for line in lines {
            let lower = line.lowercased()
            if source == nil && (lower.hasPrefix("http://") || lower.hasPrefix("https://")) {
                let existed = subscriptions.contains(line)
                addSubscription(line)
                if !existed { addedSubs += 1 } else { dup += 1 }
            } else {
                if nodes.contains(where: { $0.raw == line && !$0.raw.isEmpty }) {
                    dup += 1
                    continue
                }
                var node = Store.parse(line)
                if source != nil && !node.recognized { continue }
                node.source = source
                nodes.append(node); addedNodes += 1
                if !node.recognized { unknown += 1 }
                if selectedID.isEmpty || selected == nil { select(node) }
            }
        }
        saveNodes()
        var parts: [String] = []
        if addedNodes > 0 { parts.append("导入节点 \(addedNodes) 个") }
        if addedSubs > 0 { parts.append("添加订阅 \(addedSubs) 条") }
        if unknown > 0 { parts.append("其中 \(unknown) 条格式未识别，已原样保存") }
        if dup > 0 { parts.append("\(dup) 条已存在，跳过") }
        let msg = parts.isEmpty ? "没有新的可导入内容" : parts.joined(separator: "，")
        LogStore.shared.add(msg)
        return msg
    }

    func updateSubscription(_ sub: String) async -> String {
        guard let url = URL(string: sub) else { return "订阅链接格式不对" }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("FuyaoPro/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        let body: String
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return "订阅更新失败：服务器返回 \(http.statusCode)"
            }
            guard let text = String(data: data, encoding: .utf8) else {
                return "订阅更新失败：内容不是文本"
            }
            body = text
        } catch {
            return "订阅更新失败：\(error.localizedDescription)"
        }
        guard let decoded = Store.decodeSubscriptionBody(body) else {
            return "订阅更新失败：没解析出节点（可能是 Clash 格式订阅，暂不支持）"
        }
        let oldSelectedRaw = selected?.raw
        nodes.removeAll { $0.source == sub }
        let msg = importText(decoded, source: sub)
        if let raw = oldSelectedRaw, !raw.isEmpty,
           let again = nodes.first(where: { $0.raw == raw }) {
            select(again)
        }
        return "订阅已更新，\(msg)"
    }

    static func decodeSubscriptionBody(_ body: String) -> String? {
        SubscriptionParser.decodeBody(body)
    }

    static func parse(_ raw: String) -> NodeItem {
        let m = SubscriptionParser.parseNode(raw)
        return NodeItem(id: UUID().uuidString, name: m.name, proto: m.proto,
                        address: m.address, host: m.host, port: m.port,
                        raw: raw, recognized: m.recognized)
    }

    // MARK: 测速（TCP 连接延迟；Hy2 是 UDP，同机同端口 TCP 延迟作线路参考）

    func testOne(_ node: NodeItem, log: Bool = true) async {
        guard node.recognized, !node.host.isEmpty, node.port > 0 else { return }
        await MainActor.run { testingIDs.insert(node.id) }
        // Hy2 是 UDP，节点端口通常不听 TCP，拿它测 TCP 必然超时/假结果；
        // 改测同机 443 TCP 作线路延迟参考（v1.3.6）
        let scheme = node.raw.lowercased()
        let isHy2 = scheme.hasPrefix("hysteria2://") || scheme.hasPrefix("hy2://")
        let ms = await Store.tcpLatency(host: node.host, port: isHy2 ? 443 : node.port)
        await MainActor.run {
            testingIDs.remove(node.id)
            if let ms {
                latencies[node.id] = ms
                timedOutIDs.remove(node.id)
            } else {
                latencies.removeValue(forKey: node.id)
                timedOutIDs.insert(node.id)
            }
        }
        if log { LogStore.shared.add("测速「\(node.name)」：\(ms.map { "\($0) ms" } ?? "超时")") }
    }

    /// 批量测速，返回最快节点（自动选最快开启时已选中它）
    func testAll() async -> NodeItem? {
        let targets = nodes.filter { $0.recognized && !$0.host.isEmpty }
        guard !targets.isEmpty else { return nil }
        await MainActor.run { isTestingAll = true }
        defer { Task { @MainActor in self.isTestingAll = false } }
        var index = 0
        while index < targets.count {
            let chunk = Array(targets[index..<min(index + 3, targets.count)])
            await withTaskGroup(of: Void.self) { group in
                for node in chunk {
                    group.addTask { await self.testOne(node, log: false) }
                }
            }
            index += chunk.count
        }
        let fastest = targets
            .compactMap { node in latencies[node.id].map { (node, $0) } }
            .min { $0.1 < $1.1 }?.0
        if let fastest {
            LogStore.shared.add("测速完成，最快「\(fastest.name)」\(latencies[fastest.id] ?? 0) ms")
            if autoFastest { select(fastest) }
        } else {
            LogStore.shared.add("测速完成：全部超时（检查网络，或节点端口不通）")
        }
        return fastest
    }

    /// 物理网卡类型（wifi/cellular）。NWPathMonitor 必须 start 后才有路径，
    /// 旧版没 start 就读 currentPath 拿到空路径回退 .other，而 VPN 隧道
    /// 接口类型正是 .other，测速流量全被塞进当前隧道：嵌套连接大批超时、
    /// 个别被本地协议栈应答出 2-3ms 假延迟（2026-12-28 真机实锤，v1.3.6 修）。
    private static var cachedInterface: NWInterface.InterfaceType?
    private static var cachedInterfaceAt = Date.distantPast
    static func physicalInterfaceType() -> NWInterface.InterfaceType? {
        // v1.4.8：缓存永不失效会在 WiFi→蜂窝切换后绑错网卡、测速全超时；20秒过期重探
        if let cachedInterface, Date().timeIntervalSince(cachedInterfaceAt) < 20 { return cachedInterface }
        let monitor = NWPathMonitor()
        let sem = DispatchSemaphore(value: 0)
        var result: NWInterface.InterfaceType?
        monitor.pathUpdateHandler = { path in
            if path.usesInterfaceType(.wifi) { result = .wifi }
            else if path.usesInterfaceType(.cellular) { result = .cellular }
            else if path.usesInterfaceType(.wiredEthernet) { result = .wiredEthernet }
            sem.signal()
        }
        monitor.start(queue: DispatchQueue(label: "fy.path"))
        _ = sem.wait(timeout: .now() + 0.5)
        monitor.cancel()
        cachedInterface = result
        cachedInterfaceAt = Date()
        return result
    }

    /// 保真测速：物理网卡直连 TCP 握手计时（绕开已连接的隧道），
    /// 测 2 次取较小值压波动；超时重试一次；公网节点 <10ms 判测法失真丢弃
    /// （日本最快也要 25ms+，美国 120ms+，2-3ms 只可能是本地应答）。
    static func tcpLatency(host: String, port: Int, timeout: Double = 5) async -> Int? {
        var samples: [Int] = []
        for attempt in 0..<3 {
            if samples.count >= 2 { break }
            if attempt > 0 { try? await Task.sleep(nanoseconds: 150_000_000) }
            if let ms = await tcpOnce(host: host, port: port, timeout: timeout) {
                if ms < 10 && !isPrivateHost(host) { continue } // 失真样本，丢弃重试
                samples.append(ms)
            }
        }
        return samples.min()
    }

    private static func isPrivateHost(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "localhost" || h.hasPrefix("127.") || h.hasPrefix("10.")
            || h.hasPrefix("192.168.") || h.hasPrefix("172.16.") || h.hasPrefix("172.17.")
            || h.hasPrefix("172.18.") || h.hasPrefix("172.19.") || h.hasPrefix("172.2")
            || h.hasPrefix("172.30.") || h.hasPrefix("172.31.")
    }

    /// 物理网卡直连 DNS 解析（v1.4.8）：连接着隧道时系统 DNS 走隧道
    /// 198.18.0.2，隧道一假连通域名全解析失败、测速全超时（两内核同病）。
    /// 测速前先绑物理网卡向 223.5.5.5 查 A 记录，拿到 IP 再测 TCP。
    private static var dnsCache: [String: (ip: String, at: Date)] = [:]
    private static let dnsLock = NSLock()
    static func resolvePhysical(_ host: String) async -> String? {
        if host.range(of: #"^[0-9.]+$"#, options: .regularExpression) != nil { return host }
        dnsLock.lock()
        if let c = dnsCache[host], Date().timeIntervalSince(c.at) < 300 {
            dnsLock.unlock(); return c.ip
        }
        dnsLock.unlock()
        var q = Data([0x46, 0x59, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        for label in host.split(separator: ".") {
            q.append(UInt8(label.count)); q.append(Data(label.utf8))
        }
        q.append(contentsOf: [0x00, 0x00, 0x01, 0x00, 0x01])
        let ip: String? = await withCheckedContinuation { cont in
            let params = NWParameters.udp
            if let iface = Store.physicalInterfaceType() { params.requiredInterfaceType = iface }
            let conn = NWConnection(host: "223.5.5.5", port: 53, using: params)
            let lock = NSLock(); var done = false
            func finish(_ v: String?) {
                lock.lock(); if done { lock.unlock(); return }; done = true; lock.unlock()
                conn.cancel(); cont.resume(returning: v)
            }
            conn.stateUpdateHandler = { state in
                if case .ready = state {
                    conn.send(content: q, completion: .contentProcessed { _ in })
                    conn.receiveMessage { data, _, _, _ in
                        guard let data, data.count > 12 else { finish(nil); return }
                        let an = Int(data[6]) << 8 | Int(data[7])
                        var off = 12
                        while off < data.count, data[off] != 0 {
                            if data[off] & 0xC0 == 0xC0 { off += 1; break }
                            off += Int(data[off]) + 1
                        }
                        off += 5
                        for _ in 0..<an {
                            guard off + 10 <= data.count else { break }
                            if data[off] & 0xC0 == 0xC0 { off += 2 }
                            else { while off < data.count, data[off] != 0 { off += Int(data[off]) + 1 }; off += 1 }
                            guard off + 10 <= data.count else { break }
                            let type = Int(data[off]) << 8 | Int(data[off + 1])
                            let rdlen = Int(data[off + 8]) << 8 | Int(data[off + 9])
                            off += 10
                            if type == 1, rdlen == 4, off + 4 <= data.count {
                                finish("\(data[off]).\(data[off+1]).\(data[off+2]).\(data[off+3])")
                                return
                            }
                            off += rdlen
                        }
                        finish(nil)
                    }
                } else if case .failed = state { finish(nil) }
            }
            conn.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { finish(nil) }
        }
        if let ip {
            dnsLock.lock(); dnsCache[host] = (ip, Date()); dnsLock.unlock()
        }
        return ip
    }

    private static func tcpOnce(host rawHost: String, port: Int, timeout: Double) async -> Int? {
        guard port > 0, port <= 65535, let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return nil
        }
        let host = await resolvePhysical(rawHost) ?? rawHost
        return await withCheckedContinuation { cont in
            let params = NWParameters.tcp
            // 强制走物理网卡直连测速，绕开已连接的 VPN 隧道（拿不到物理
            // 网卡时不设 required，避免 .other 误绑隧道）
            if let iface = Store.physicalInterfaceType() {
                params.requiredInterfaceType = iface
            }
            params.prohibitExpensivePaths = false
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            let lock = NSLock()
            var finished = false
            let start = Date()
            func finish(_ value: Int?) {
                lock.lock()
                if finished { lock.unlock(); return }
                finished = true
                lock.unlock()
                conn.cancel()
                cont.resume(returning: value)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(Int(Date().timeIntervalSince(start) * 1000))
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                finish(nil)
            }
        }
    }
}

// MARK: - VPN

final class VPNManager: ObservableObject {
    @Published var status: NEVPNStatus = .invalid
    @Published var message: String = ""
    /// 点连接后立即置位，界面马上显示「连接中」，不等保存/启动回调
    @Published var pendingStart = false
    /// 本次连接成功时刻（首页连接时长计时；落盘以便 App 重开后仍按真实起点计）
    @Published var connectedSince: Date?
    private let connectedSinceKey = "vpn.connectedSince"
    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?
    // 自动切换内核：默认 sing-box，双端点三次全失败（跨度≥90秒）切另一内核试，
    // 试运行失败立即切回、冷却10分钟防横跳；手动锁定时不自动切。
    private var lastNode: NodeItem?
    private var lastMode: String = "rule"
    private var monitorTimer: Timer?
    private var badCount = 0
    private var firstBadAt: Date?
    private var cooldownUntil: Date = .distantPast
    private var trialCore: CoreKind?
    private var trialSince: Date?
    private var returnToMainAt: Date? // v1.4.9：mihomo 顶上后回 sing-box 主力复测时间
    private var probing = false
    private var probeFlip = false
    private var lastTrafficSample: (bytes: UInt64, at: Date)?
    private var lastHighTrafficLogAt: Date = .distantPast
    private var prewarmedConfigs: [String: String] = [:]
    private var switchStartedAt: Date?
    private var startGeneration = 0

    var isOn: Bool { pendingStart || status == .connected || status == .connecting || status == .reasserting }
    var statusText: String {
        if pendingStart && status != .connected { return "连接中…" }
        switch status {
        case .invalid: return "无配置"
        case .disconnected: return "未连接"
        case .connecting: return "连接中…"
        case .connected: return "已连接"
        case .reasserting: return "重连中…"
        case .disconnecting: return "断开中…"
        @unknown default: return "未知"
        }
    }

    init() {
        if autoCoreEnabled, CoreSelector.current != .singBox {
            CoreSelector.current = .singBox
        }
        let stored = UserDefaults.standard.double(forKey: connectedSinceKey)
        if stored > 0 { connectedSince = Date(timeIntervalSince1970: stored) }
        observer = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        load()
    }

    private func refresh() {
        let old = status
        status = manager?.connection.status ?? .invalid
        if old != status {
            LogStore.shared.add("VPN状态 \(old.rawValue)→\(status.rawValue)（\(statusText)）")
        }
        if status == .connected {
            pendingStart = false
            if let t = switchStartedAt {
                LogStore.shared.add("切核断流窗口约 \(String(format: "%.1f", Date().timeIntervalSince(t))) 秒（停旧隧道到新内核连上）")
                switchStartedAt = nil
            }
            startCoreMonitor()
            if connectedSince == nil {
                let stored = UserDefaults.standard.double(forKey: connectedSinceKey)
                let since = stored > 0 ? Date(timeIntervalSince1970: stored) : Date()
                connectedSince = since
                UserDefaults.standard.set(since.timeIntervalSince1970, forKey: connectedSinceKey)
            }
        }
        if manager != nil && (status == .disconnected || status == .invalid) {
            stopCoreMonitor()
            connectedSince = nil
            UserDefaults.standard.removeObject(forKey: connectedSinceKey)
        }
        // 状态常走 connecting→disconnecting→disconnected，只认 old==connecting
        // 会漏掉断开错误（v1.4.6 mihomo 失败日志只有「扩展无响应」就是这个坑）。
        if pendingStart && status == .disconnected && (old == .connecting || old == .reasserting) { // v1.4.11: 初始disconnected不误判失败
            pendingStart = false
            // 试运行/自动模式下非 sing-box 连接失败：立即切回 sing-box，
            // 不等试运行满60秒、不受冷却限制（v1.4.2 卡死根因之一）。
            if autoCoreEnabled, CoreSelector.current != .singBox, lastNode != nil {
                LogStore.shared.add("自动切换：\(CoreSelector.current.displayName) 连接失败，立即切回 sing-box")
                message = "mihomo 连接失败，已自动切回 sing-box 重连…"
                trialCore = nil; trialSince = nil; badCount = 0; firstBadAt = nil
                cooldownUntil = Date().addingTimeInterval(600)
                switchCore(to: .singBox)
                return
            }
            noteCoreBad(reason: "连接/重连失败")
            message = "连接失败，正在读取隧道错误…"
            // 读系统记录的断开错误：扩展失败时把 stage 写进 NSError 回传，
            // 进程已退出时这是唯一真实原因（不依赖 App Group）。
            if #available(iOS 16.0, *), let conn = manager?.connection {
                conn.fetchLastDisconnectError { [weak self] err in
                    DispatchQueue.main.async {
                        let sys = err.map { "系统断开错误 \(($0 as NSError).domain) code=\(($0 as NSError).code) \($0.localizedDescription)" }
                            ?? "系统无断开错误记录"
                        let hint = (err as NSError?)?.code == 12
                            ? "；扩展没被系统拉起，多半是签名证书/描述文件不带 Network Extension 能力，或签名时删了扩展/改了标识符"
                            : ""
                        let text = "连接失败：\(sys)\(hint)"
                        self?.message = text
                        LogStore.shared.add(text)
                    }
                }
            } else {
                fetchTunnelMessage { [weak self] text in
                    self?.message = text
                    LogStore.shared.add(text)
                }
            }
        }
    }

    /// 隧道扩展标识符必须跟随主 App 当前 bundleId：全能签重签会改 bundleId
    /// （扩展随之变成 <新id>.tunnel），写死 com.shiluo.fuyaopro.tunnel 时
    /// 系统找不到 provider，扩展根本不启动，只报 code=12 内部错误。
    static var appBundleID: String {
        Bundle.main.bundleIdentifier ?? "com.shiluo.fuyaopro"
    }
    static var providerBundleID: String {
        CoreSelector.current.providerBundleID(appBundleID: appBundleID)
    }

    static func ownManager(_ managers: [NETunnelProviderManager]?) -> NETunnelProviderManager? {
        // 只认自己的配置，绝不能拿 managers.first（可能是小火箭等其他 App 的 VPN）。
        // 旧版写死 id 的残留配置也接管过来，start 时会用动态 id 覆盖它。
        managers?.first {
            let pid = ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
            return CoreKind.isOwnProviderBundleID(pid, appBundleID: appBundleID)
                || (pid?.hasSuffix(".tunnel") == true && $0.localizedDescription == "扶摇Pro")
        }
    }

    func load() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            DispatchQueue.main.async {
                self?.manager = VPNManager.ownManager(managers)
                self?.refresh()
            }
        }
    }

    func toggle(node: NodeItem?, mode: String) {
        if isOn { stop() } else { start(node: node, mode: mode) }
    }

    func stop() {
        stopCoreMonitor()
        trialCore = nil; badCount = 0; firstBadAt = nil
        pendingStart = false
        connectedSince = nil
        UserDefaults.standard.removeObject(forKey: connectedSinceKey)
        manager?.connection.stopVPNTunnel()
        message = "已断开"
        LogStore.shared.add("已断开连接")
    }

    /// 已连接时切换节点/模式：先断开再按新配置连
    func reconnect(node: NodeItem?, mode: String) {
        guard isOn else { return }
        pendingStart = false
        manager?.connection.stopVPNTunnel()
        LogStore.shared.add("切换配置，正在重连…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.start(node: node, mode: mode)
        }
    }

    func start(node: NodeItem?, mode: String) {
        // v1.4.11 防重复start：信标实锤每次连接两次start（第二次覆盖配置重启隧道，
        // 自动模式测速慢）。连接中/已连接同节点同内核的重复start直接忽略；
        // 切核/换节点走switchCore/reconnect先停隧道，status已变不受影响。
        if pendingStart || status == .connecting || status == .reasserting {
            LogStore.shared.add("忽略重复连接请求（正在连接中）")
            return
        }
        badCount = 0; firstBadAt = nil; lastTrafficSample = nil
        lastNode = node; lastMode = mode
        // 切核预热：双核配置提前生成缓存，切换时零生成等待
        if let node {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var cache: [String: String] = [:]
                for kind in CoreKind.allCases {
                    if let plan = CoreEngines.engine(for: kind).makeLaunchPlan(
                        node: NodeModel(item: node), mode: RoutingMode(mode),
                        appBundleID: VPNManager.appBundleID) {
                        cache[kind.rawValue] = plan.providerConfiguration["config"] as? String
                    }
                }
                DispatchQueue.main.async { self?.prewarmedConfigs = cache }
            }
        }
        // 立即进入连接中状态，不等 loadAll/save/load 三段回调才动界面
        pendingStart = true
        startGeneration += 1
        let generation = startGeneration
        if let node { message = "正在连接「\(node.name)」" }
        // 连接看门狗：20秒未连上（含扩展无响应一直 connecting）就处置，
        // 自动模式下 mihomo 直接切回 sing-box，不再无限「连接中」。
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, generation == self.startGeneration,
                  self.pendingStart, self.status != .connected else { return }
            if self.autoCoreEnabled, CoreSelector.current != .singBox, self.lastNode != nil {
                LogStore.shared.add("自动切换：\(CoreSelector.current.displayName) 20秒未连上（扩展可能无响应），切回 sing-box")
                self.message = "mihomo 未响应，已自动切回 sing-box 重连…"
                self.trialCore = nil; self.trialSince = nil
                self.badCount = 0; self.firstBadAt = nil
                self.cooldownUntil = Date().addingTimeInterval(600)
                self.switchCore(to: .singBox)
            } else {
                self.pendingStart = false
                self.manager?.connection.stopVPNTunnel()
                self.message = "连接超时（20秒未连上），请重试或换节点"
                LogStore.shared.add(self.message)
            }
        }
        let proceed: ([NETunnelProviderManager]?) -> Void = { [weak self] managers in
            // 配置生成挪到后台队列：点连接瞬间主线程只置 pendingStart，
            // 不再同步拼配置卡住界面（v1.3.5）。
            DispatchQueue.global(qos: .userInitiated).async {
                let engine = CoreEngines.current
                let plan = node.flatMap { n -> CoreLaunchPlan? in
                    guard !n.raw.isEmpty else { return nil }
                    return engine.makeLaunchPlan(node: NodeModel(item: n),
                                                 mode: RoutingMode(mode),
                                                 appBundleID: VPNManager.appBundleID)
                }
                DispatchQueue.main.async {
                guard let self else { return }
                guard let node, let plan else {
                    self.pendingStart = false
                    self.message = "先登录拉节点，或手动导入并选中一个支持的节点（Hy2/VLESS/Trojan/SS）"
                    LogStore.shared.add(self.message)
                    return
                }
                let m = VPNManager.ownManager(managers) ?? NETunnelProviderManager()
                let proto = NETunnelProviderProtocol()
                proto.providerBundleIdentifier = plan.providerBundleID
                proto.serverAddress = plan.serverAddress
                proto.providerConfiguration = plan.providerConfiguration
                m.protocolConfiguration = proto
                m.localizedDescription = "扶摇Pro"
                m.isEnabled = true
                self.manager = m
                LogStore.shared.add("内核 \(plan.core.displayName)，App标识符 \(Bundle.main.bundleIdentifier ?? "?")，隧道标识符 \(plan.providerBundleID)")
                // 诊断信标（只报 bundleId 到自家服务器，区分扩展没拉起/拉起后死）
                if var comps = URLComponents(string: "https://status.shiluo.net/fuyao-beacon") {
                    comps.queryItems = [URLQueryItem(name: "src", value: "app"),
                                        URLQueryItem(name: "stage", value: "start"),
                                        URLQueryItem(name: "b", value: Bundle.main.bundleIdentifier ?? "?"),
                                        URLQueryItem(name: "core", value: plan.core.rawValue),
                                        URLQueryItem(name: "auto", value: self.autoCoreEnabled ? "1" : "0"),
                                        URLQueryItem(name: "mode", value: mode),
                                        URLQueryItem(name: "v", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.7")]
                    if let url = comps.url {
                        var req = URLRequest(url: url, timeoutInterval: 5)
                        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                        URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
                    }
                }
                m.saveToPreferences { [weak self] saveError in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if let saveError {
                            self.pendingStart = false
                            self.message = "保存失败：\((saveError as NSError).domain) code=\((saveError as NSError).code) \(saveError.localizedDescription)"
                            LogStore.shared.add(self.message)
                            return
                        }
                        m.loadFromPreferences { [weak self] _ in
                            DispatchQueue.main.async {
                                do {
                                    try m.connection.startVPNTunnel()
                                    self?.pollTunnelStage()
                                    self?.message = "正在连接「\(node.name)」"
                                    LogStore.shared.add("连接「\(node.name)」（\(mode) 模式）")
                                } catch {
                                    self?.pendingStart = false
                                    self?.message = "启动失败：\((error as NSError).domain) code=\((error as NSError).code) \(error.localizedDescription)"
                                    LogStore.shared.add(self?.message ?? "连接失败")
                                }
                                self?.refresh()
                            }
                        }
                    }
                }
                }
            }
        }
        if let cached = manager {
            proceed([cached])
        } else {
            NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
                DispatchQueue.main.async {
                    if let error {
                        self?.pendingStart = false
                        self?.message = "读取配置失败：\(error.localizedDescription)"
                        LogStore.shared.add(self?.message ?? "读取配置失败")
                        return
                    }
                    proceed(managers)
                }
            }
        }
    }

    private var pollCount = 0
    private var lastPollText = ""
    func pollTunnelStage() {
        pollCount = 0
        lastPollText = ""
        // 扩展进程拉起需要时间，立即问必回「无响应」误导排查，延后首问。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.pollOnce()
        }
    }
    private func pollOnce() {
        let live = manager?.connection.status ?? .invalid
        guard pollCount < 20, live == .connecting || live == .reasserting || live == .connected else { return }
        pollCount += 1
        fetchTunnelMessage { [weak self] text in
            guard let self else { return }
            let combined = text
            if combined != self.lastPollText {
                self.lastPollText = combined
                LogStore.shared.add("隧道状态 \(combined)")
            }
            if combined.contains("error=") {
                self.message = "隧道错误：\(combined)"
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.pollOnce() }
        }
    }

    /// 向隧道扩展要最近一次错误（扩展 handleAppMessage 返回 lastError）
    func fetchTunnelMessage(_ done: @escaping (String) -> Void) {
        fetchTunnelMessage(retries: 1, done)
    }
    private func fetchTunnelMessage(retries: Int, _ done: @escaping (String) -> Void) {
        guard let session = manager?.connection as? NETunnelProviderSession else {
            done("还没有 VPN 配置，先连接一次")
            return
        }
        do {
            try session.sendProviderMessage(Data("status".utf8)) { [weak self] data in
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !text.isEmpty { done("隧道最近错误：\(text)"); return }
                    // v1.4.13 空回复≠扩展退出：扩展 handleAppMessage 返回
                    // lastError，空即无错误记录（真机实锤显示无响应实际可用）。
                    // 先重试一次；仍空则以 VPN 状态/流量为准，不报进程退出。
                    if retries > 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            self.fetchTunnelMessage(retries: retries - 1, done)
                        }
                    } else if self.status == .connected || self.recentTrafficRate() > 0 {
                        done("隧道运行中，无错误记录")
                    } else {
                        done("隧道暂无错误记录（状态检查无回复，以实际流量为准）")
                    }
                }
            }
        } catch {
            done("读取隧道状态失败：\((error as NSError).domain) code=\((error as NSError).code) \(error.localizedDescription)")
        }
    }

    // MARK: 自动切换内核监测
    private var autoCoreEnabled: Bool {
        UserDefaults.standard.object(forKey: "coreAuto") as? Bool ?? true
    }
    private func startCoreMonitor() {
        guard monitorTimer == nil else { return }
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in // v1.4.11 探测300s，自动=手动不抢带宽
            self?.probeCore()
        }
    }
    private func stopCoreMonitor() {
        monitorTimer?.invalidate(); monitorTimer = nil
    }
    /// 物理网卡累计收发字节（en0/pdp_ip*，不含 utun/lo0）。
    private func physicalTrafficBytes() -> UInt64? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var total: UInt64 = 0
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let name = String(cString: cur.pointee.ifa_name)
            if (name == "en0" || name.hasPrefix("pdp_ip")),
               cur.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
               let data = cur.pointee.ifa_data?.assumingMemoryBound(to: if_data.self).pointee {
                total += UInt64(data.ifi_ibytes) + UInt64(data.ifi_obytes)
            }
            ptr = cur.pointee.ifa_next
        }
        return total > 0 ? total : nil
    }
    /// 近一个监测周期平均速率（B/s）；无样本返回 0。32 位计数回绕时按无样本处理。
    private func recentTrafficRate() -> Double {
        guard let bytes = physicalTrafficBytes() else { return 0 }
        let now = Date()
        defer { lastTrafficSample = (bytes, now) }
        guard let last = lastTrafficSample, bytes >= last.bytes else { return 0 }
        let dt = now.timeIntervalSince(last.at)
        guard dt > 1, dt < 300 else { return 0 }
        return Double(bytes - last.bytes) / dt
    }
    private func probeCore() {
        guard autoCoreEnabled, status == .connected, !probing else { return }
        // v1.4.11: 连接后5分钟内不探测（用户连上就测速，探测经隧道抢带宽）；
        // 无新鲜流量样本时只采样不探测（旧逻辑样本缺失返回0速率照样发探测）。
        if let since = connectedSince, Date().timeIntervalSince(since) < 300 {
            _ = recentTrafficRate(); return
        }
        if lastTrafficSample == nil { _ = recentTrafficRate(); return }
        // v1.4.5 测速优化（同 Windows 修法）：高流量（测速/下载把带宽占满）
        // 时探测必然被挤超时，不能据此判差切核——流量本身就证明隧道在工作。
        // 速率 >256KB/s（约2Mbps）跳过本轮判定并清零连续差计数。
        let rate = recentTrafficRate()
        if rate > 8 * 1024 { // v1.4.10: 有流量即跳过探测不抢带宽（测速Ping阶段流量小，原64KB阈值挡不住探测挤占）
            badCount = 0; firstBadAt = nil
            if Date().timeIntervalSince(lastHighTrafficLogAt) > 300 {
                lastHighTrafficLogAt = Date()
                LogStore.shared.add("内核监测：高流量中（约\(Int(rate / 1024))KB/s），跳过判定不切核")
            }
            return
        }
        // v1.4.9：mihomo 只是兼容顶上，满10分钟回 sing-box 主力复测，
        // 不因 mihomo 能连就长期停在慢核（真机自动模式 Ping417 实锤）。
        if let back = returnToMainAt, Date() >= back, CoreSelector.current == .mihomo {
            returnToMainAt = nil; badCount = 0; firstBadAt = nil
            cooldownUntil = Date().addingTimeInterval(600)
            LogStore.shared.add("自动切换：mihomo 顶上满10分钟，回 sing-box 主力复测")
            message = "自动切回 sing-box 主力内核…"
            switchCore(to: .singBox)
            return
        }
        probing = true
        // 双端点探测：任一通就算通；延迟高只记录、永不判差。
        // v1.4.2 单端点 gstatic + >1500ms 判差，4G 下误判切核。
        // v1.4.10: 单端点轮换（原双端点并发经隧道抢带宽）；失败才补测另一端点确认真断连
        let urls = [probeFlip ? "https://cp.cloudflare.com/generate_204" : "https://www.gstatic.com/generate_204"]
        probeFlip.toggle()
        let begin = Date()
        var remaining = urls.count
        var anyOK = false
        for u in urls {
            var req = URLRequest(url: URL(string: u)!, timeoutInterval: 6)
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            URLSession.shared.dataTask(with: req) { [weak self] _, resp, err in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if err == nil, (resp as? HTTPURLResponse)?.statusCode == 204 { anyOK = true }
                    remaining -= 1
                    guard remaining == 0 else { return }
                    self.probing = false
                    let ms = Int(Date().timeIntervalSince(begin) * 1000)
                    if anyOK {
                        self.badCount = 0; self.firstBadAt = nil
                        if let trial = self.trialCore, let since = self.trialSince,
                           Date().timeIntervalSince(since) >= 60 {
                            if trial == .mihomo {
                                self.returnToMainAt = Date().addingTimeInterval(600)
                                LogStore.shared.add("自动切换：mihomo 试运行通（\(ms)ms），先顶上，10分钟后回 sing-box 主力复测")
                            } else {
                                LogStore.shared.add("自动切换：\(trial.displayName) 试运行良好（\(ms)ms），保留")
                            }
                            self.trialCore = nil; self.trialSince = nil
                        }
                    } else {
                        self.noteCoreBad(reason: "双端点探测均失败")
                    }
                }
            }.resume()
        }
    }
    private func noteCoreBad(reason: String) {
        guard autoCoreEnabled, lastNode != nil else { return }
        // v1.4.9：冷却期内不计数，防冷却一结束就立刻切（抖动误切）。
        // 延迟高永不判差，只有双端点全失败（真断连）才进这里。
        if trialCore == nil, Date() < cooldownUntil { badCount = 0; firstBadAt = nil; return }
        // 试运行内核判定差：立即切回，不等满60秒
        if let trial = trialCore {
            let back: CoreKind = trial == .mihomo ? .singBox : .mihomo
            trialCore = nil; trialSince = nil; badCount = 0; firstBadAt = nil
            cooldownUntil = Date().addingTimeInterval(600)
            LogStore.shared.add("自动切换：\(trial.displayName) 试运行判定差（\(reason)），立即切回 \(back.displayName)，冷却10分钟")
            switchCore(to: back)
            return
        }
        if firstBadAt == nil { firstBadAt = Date() }
        badCount += 1
        LogStore.shared.add("内核监测判定差 \(badCount)/2：\(reason)（当前 \(CoreSelector.current.displayName)）")
        // 三次双端点全失败、跨度≥90秒才切，防单次网络抖动误判
        guard badCount >= 2, let first = firstBadAt,
              Date().timeIntervalSince(first) >= 120,
              Date() >= cooldownUntil else { return }
        let cur = CoreSelector.current
        let next: CoreKind = cur == .singBox ? .mihomo : .singBox
        badCount = 0; firstBadAt = nil
        trialCore = next; trialSince = Date()
        cooldownUntil = Date().addingTimeInterval(600)
        LogStore.shared.add("自动切换：\(cur.displayName) 三次判定差，切 \(next.displayName) 试运行")
        message = "当前内核不稳定，自动切换到 \(next.displayName) 试运行…"
        switchCore(to: next)
    }
    private func switchCore(to kind: CoreKind) {
        CoreSelector.current = kind
        NotificationCenter.default.post(name: Notification.Name("FuyaoCoreSwitched"), object: kind.rawValue)
        guard let node = lastNode else { return }
        // iOS 双扩展单活：系统层面必须停旧隧道再起新隧道，无法同隧道热切换；
        // 预热配置+缩短间隔把断流压到系统停起的最小窗口（真机实测为准）。
        switchStartedAt = Date()
        pendingStart = false // v1.4.11: 切核是显式重连，不被防重复start挡
        manager?.connection.stopVPNTunnel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.start(node: node, mode: self?.lastMode ?? "rule")
        }
    }

    func deleteConfig() {
        manager?.connection.stopVPNTunnel()
        manager?.removeFromPreferences { [weak self] error in
            DispatchQueue.main.async {
                if let error {
                    self?.message = "删除失败：\(error.localizedDescription)"
                } else {
                    self?.message = "已删除 VPN 配置"
                    self?.manager = nil
                    self?.refresh()
                }
                LogStore.shared.add(self?.message ?? "")
            }
        }
    }
}

// MARK: - 登录页

struct LoginView: View {
    @ObservedObject var store: Store
    var onLoggedIn: (String) -> Void
    var onManual: () -> Void

    @State private var email = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var turnstileToken = ""
    @State private var turnstileStatus = "登录验证自动完成，人机验证仅作备用"
    @State private var resetSignal = 0
    @State private var busy = false
    @State private var errorText = ""
    @State private var showWebLogin = false

    var body: some View {
        ZStack {
            FYBackground()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    VStack(spacing: 8) {
                        FuyaoLogoView(size: 72, cornerRadius: 20)
                        Text("扶摇Pro").font(.system(size: 24, weight: .bold)).foregroundColor(FY.text)
                        Text("登录扶摇账号，节点自动下发，不用复制订阅")
                            .font(.system(size: 14)).foregroundColor(FY.muted)
                    }
                    .padding(.top, 36).padding(.bottom, 4)

                    VStack(spacing: 10) {
                        field(icon: "envelope", placeholder: "扶摇账号邮箱", text: $email, secure: false)
                        HStack(spacing: 8) {
                            Image(systemName: "lock").font(.system(size: 13)).foregroundColor(FY.muted)
                            Group {
                                if showPassword {
                                    TextField("密码", text: $password)
                                } else {
                                    SecureField("密码", text: $password)
                                }
                            }
                            .font(.system(size: 14)).foregroundColor(FY.text)
                            .textInputAutocapitalization(.never).disableAutocorrection(true)
                            Button { showPassword.toggle() } label: {
                                Image(systemName: showPassword ? "eye.slash" : "eye")
                                    .font(.system(size: 13)).foregroundColor(FY.muted)
                                    .frame(width: 30, height: 30)
                                    .fyGlassButton(cornerRadius: 15)
                            }
                            .buttonStyle(FYPressStyle())
                        }
                        .padding(.horizontal, 12).padding(.vertical, 11)
                        .fyGlassField(cornerRadius: 16)

                        TurnstileView(token: $turnstileToken, status: $turnstileStatus,
                                      resetSignal: resetSignal)
                            .frame(height: 72)
                            .background(FY.panel2, in: RoundedRectangle(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(FY.line, lineWidth: 1))
                        if !turnstileStatus.isEmpty {
                            Text(turnstileStatus)
                                .font(.system(size: 11))
                                .foregroundColor(turnstileToken.isEmpty ? FY.muted : FY.accent)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !errorText.isEmpty {
                            Text(errorText).font(.system(size: 12)).foregroundColor(FY.bad)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button { login() } label: {
                            HStack(spacing: 6) {
                                if busy { ProgressView().tint(FY.bg).scaleEffect(0.8) }
                                Text(busy ? "登录中…" : "登录并拉取节点")
                                    .font(.system(size: 16, weight: .bold))
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 15)
                            .fyGlassButton(cornerRadius: 18, tint: FY.accent, prominent: true)
                            .foregroundColor(Color(red: 0.016, green: 0.188, blue: 0.122))
                        }
                        .buttonStyle(FYPressStyle())
                        .disabled(busy)
                        .opacity(busy ? 0.7 : 1)
                    }
                    .padding(14).fyCard()

                    FYGlassGroup {
                        HStack(spacing: 10) {
                            Button { showWebLogin = true } label: {
                                Text("网页登录").font(.system(size: 13, weight: .semibold))
                                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                                    .fyGlassButton(cornerRadius: 20).foregroundColor(FY.accent)
                            }
                            .buttonStyle(FYPressStyle())
                            Button { onManual() } label: {
                                Text("手动导入（备用）").font(.system(size: 13, weight: .semibold))
                                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                                    .fyGlassButton(cornerRadius: 20).foregroundColor(FY.text)
                            }
                            .buttonStyle(FYPressStyle())
                        }
                    }
                    Button {
                        if let url = URL(string: FuyaoAPI.base) { UIApplication.shared.open(url) }
                    } label: {
                        Text("没有账号 / 续费套餐：去官网 fuyao888.top")
                            .font(.system(size: 12)).foregroundColor(FY.muted)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .fyGlassButton(cornerRadius: 16)
                    }
                    .buttonStyle(FYPressStyle())
                    Text("密码只发给扶摇官网校验，不保存在手机里；登录态存钥匙串")
                        .font(.system(size: 11)).foregroundColor(FY.muted)
                        .padding(.bottom, 24)
                }
                .padding(.horizontal, 16)
            }
        }
        .sheet(isPresented: $showWebLogin) {
            WebLoginView { cookie in
                busy = true
                errorText = ""
                Task {
                    do {
                        let s = try await FuyaoAPI.session(fromCookie: cookie)
                        let msg = await store.applySession(s)
                        await MainActor.run { busy = false; onLoggedIn(msg) }
                    } catch {
                        await MainActor.run {
                            busy = false
                            errorText = error.localizedDescription
                        }
                    }
                }
            }
        }
    }

    private func field(icon: String, placeholder: String, text: Binding<String>, secure: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 13)).foregroundColor(FY.muted)
            TextField(placeholder, text: text)
                .font(.system(size: 14)).foregroundColor(FY.text)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never).disableAutocorrection(true)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .fyGlassField(cornerRadius: 16)
    }

    private func login() {
        let mail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mail.contains("@"), !password.isEmpty else {
            errorText = "邮箱和密码都要填"
            return
        }
        busy = true
        errorText = ""
        Task {
            do {
                let s = try await FuyaoAPI.login(email: mail, password: password,
                                                 turnstileToken: turnstileToken)
                let msg = await store.applySession(s)
                await MainActor.run { busy = false; password = ""; onLoggedIn(msg) }
            } catch {
                await MainActor.run {
                    busy = false
                    errorText = error.localizedDescription
                    turnstileToken = ""
                    turnstileStatus = "登录验证自动完成，人机验证仅作备用"
                    resetSignal += 1
                }
                LogStore.shared.add("登录失败：\(error.localizedDescription)")
            }
        }
    }
}

// MARK: - 主界面

enum FYTab: String, CaseIterable {
    case home = "首页", nodes = "节点", unlock = "解锁", me = "我的"
    var icon: String {
        switch self {
        case .home: return "house"
        case .nodes: return "square.grid.2x2"
        case .unlock: return "lock.open"
        case .me: return "person.crop.circle"
        }
    }
}

struct ContentView: View {
    @StateObject private var store = Store()
    @StateObject private var vpn = VPNManager()
    @StateObject private var logs = LogStore.shared
    @State private var tab: FYTab = .home
    @State private var search = ""
    @State private var showImport = false
    @State private var showLoginAgain = false
    @State private var showLogs = false
    @State private var showCorePicker = false
    @State private var toast = ""
    @State private var qrDisplay: QRDisplayItem?
    @State private var updatingSub: String?
    @State private var newSub = ""
    @State private var didLaunchRefresh = false
    @State private var pulse = false
    // 解锁测试（同 Windows）：切节点/模式/断开自动清空，旧回调代次作废
    @State private var unlockResults: [String: UnlockResult] = [:]
    @State private var unlockRunning = false
    @State private var unlockLoc = ""
    @State private var unlockNodeName = ""
    @State private var unlockGen = 0
    @State private var tabDragX: CGFloat? = nil   // 底部导航拖动时手指 x（液态透镜跟随）

    var body: some View {
        Group {
            if store.session == nil && !store.manualMode {
                LoginView(store: store, onLoggedIn: { msg in
                    tab = .home
                    showToast(msg)
                }, onManual: {
                    store.setManualMode(true)
                    LogStore.shared.add("进入手动导入模式（未登录）")
                })
            } else {
                mainView
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showImport) {
            ImportView { text in showToast(store.importText(text)) }
        }
        .sheet(item: $qrDisplay) { item in QRDisplayView(item: item) }
        .sheet(isPresented: $showLogs) {
            ZStack {
                FYBackground()
                VStack(spacing: 0) {
                    HStack {
                        Text("日志").font(.system(size: 17, weight: .bold)).foregroundColor(FY.text)
                        Spacer()
                        Button { showLogs = false } label: {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                                .foregroundColor(FY.muted)
                                .frame(width: 32, height: 32).fyGlassButton(cornerRadius: 16)
                        }
                    }
                    .padding(.bottom, 10)
                    logsPage
                }
                .padding(.horizontal, 14).padding(.top, 16)
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showCorePicker) {
            CorePickerView(store: store) { msg in showToast(msg) }
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showLoginAgain) {
            LoginView(store: store, onLoggedIn: { msg in
                showLoginAgain = false
                showToast(msg)
            }, onManual: { showLoginAgain = false })
        }
        .onChange(of: vpn.message) { msg in
            if !msg.isEmpty { showToast(msg) }
        }
        .onChange(of: vpn.status) { s in
            if s == .disconnected || s == .invalid { resetUnlock() }
        }
        .task {
            guard !didLaunchRefresh else { return }
            didLaunchRefresh = true
            if store.session != nil {
                let msg = await store.refreshAccountAndNodes()
                LogStore.shared.add("启动刷新：\(msg)")
                if store.sessionExpired { showToast(msg) }
            }
        }
    }

    private func showToast(_ s: String) {
        withAnimation { toast = s }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
            withAnimation { if toast == s { toast = "" } }
        }
    }

    private var mainView: some View {
        ZStack {
            FYBackground()
            VStack(spacing: 0) {
                if tab == .home { header }
                Group {
                    switch tab {
                    case .home: homePage
                    case .nodes: nodesPage
                    case .unlock: unlockPage
                    case .me: mePage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
        }
        // 底部导航用 overlay(alignment:.bottom) 只占底部一条，
        // 不再用全屏 VStack{Spacer} 覆盖层——那层会拦截下方内容的滚动手势，
        // 表现为页面下半部分划不动。
        .overlay(alignment: .bottom) {
            tabBar.padding(.horizontal, 28).padding(.bottom, 10)
        }
        .overlay(alignment: .bottom) {
            if !toast.isEmpty {
                Text(toast).font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .fyGlassStrong(cornerRadius: 24)
                    .foregroundColor(FY.text)
                    .padding(.bottom, 86)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            FuyaoLogoView(size: 34, cornerRadius: 11)
            VStack(alignment: .leading, spacing: 2) {
                Text("扶摇Pro").font(.system(size: 15, weight: .semibold)).foregroundColor(FY.text)
                Text(store.session?.user.email ?? "手动模式（未登录）")
                    .font(.system(size: 12)).foregroundColor(FY.muted).lineLimit(1)
            }
            Spacer()
            Button { refreshAll() } label: {
                Group {
                    if store.refreshing {
                        ProgressView().tint(FY.accent).scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 17, weight: .semibold)).foregroundColor(FY.text)
                    }
                }
                .frame(width: 36, height: 36).fyGlassButton(cornerRadius: 18)
            }
            .disabled(store.refreshing)
            Button { showImport = true } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .semibold)).foregroundColor(FY.text)
                    .frame(width: 36, height: 36).fyGlassButton(cornerRadius: 18)
            }
        }
        .padding(.bottom, 10)
    }

    private func refreshAll() {
        guard store.session != nil else {
            showToast("手动模式没有账号可刷新，去「我的」登录扶摇账号")
            return
        }
        Task {
            let msg = await store.refreshAccountAndNodes()
            await MainActor.run { showToast(msg) }
        }
    }

    // MARK: 首页

    private var homePage: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 11) {
                if store.sessionExpired {
                    banner("登录已失效，流量/到期是缓存数据", actionTitle: "重新登录") {
                        showLoginAgain = true
                    }
                }
                connectCard
                currentNodeCard
                modeCard
                trafficCard
                quickNodeCard
                Text("基于开源内核深度定制 · 节点由扶摇账号自动下发")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .padding(.bottom, 86)
            }
        }
    }

    private func banner(_ text: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 13)).foregroundColor(FY.warn)
            Text(text).font(.system(size: 12)).foregroundColor(FY.text)
            Spacer()
            Button(actionTitle, action: action)
                .font(.system(size: 12, weight: .semibold)).foregroundColor(FY.accent)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .fyGlassButton(cornerRadius: 14, tint: FY.accent)
                .buttonStyle(FYPressStyle())
        }
        .padding(12).fyCard()
    }

    /// 首页流量卡（预览「本月流量」）：服务端只有已用/总量，无上下行拆分，不造数据
    private var trafficCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let user = store.session?.user {
                HStack(spacing: 8) {
                    Text("本月流量")
                        .font(.system(size: 15, weight: .semibold)).foregroundColor(FY.text)
                    Spacer()
                    Text("\(formatGb(user.trafficUsedGb)) / \(formatGb(user.trafficTotalGb)) GB")
                        .font(.system(size: 15, weight: .bold)).foregroundColor(FY.text)
                }
                trafficBar(user)
                HStack(spacing: 8) {
                    Text("已用 \(formatGb(user.trafficUsedGb)) GB")
                    Spacer()
                    Text("到期 \(expiryShortText(user))")
                    Spacer()
                    Text("剩余 \(formatGb(user.trafficLeftGb)) GB")
                }
                .font(.system(size: 12)).foregroundColor(FY.muted)
            } else {
                manualModePrompt
            }
        }
        .padding(14).fyCard(cornerRadius: 22)
    }

    private var manualModePrompt: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("手动模式").font(.system(size: 14, weight: .semibold)).foregroundColor(FY.text)
                Text("登录扶摇账号后自动下发节点并显示流量/到期")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
            }
            Spacer()
            Button("登录") { showLoginAgain = true }
                .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.bg)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .fyGlassButton(cornerRadius: 16, tint: FY.accent, prominent: true)
                .buttonStyle(FYPressStyle())
        }
    }

    private func trafficBar(_ user: FuyaoUser) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(LinearGradient(colors: user.trafficFraction > 0.9 ? [FY.bad, FY.bad] : [FY.accentDeep, FY.accent, FY.accentSoft], startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width * CGFloat(user.trafficFraction))
            }
        }
        .frame(height: 10)
    }

    private func expiryShortText(_ user: FuyaoUser) -> String {
        guard let d = user.expiryDate else { return user.planActive ? "—" : "未开通" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// 我的页账号玻璃卡：头像 logo、邮箱、有效/未生效徽章（按真实状态）
    private var meAccountCard: some View {
        HStack(spacing: 13) {
            FuyaoLogoView(size: 40, cornerRadius: 12)
            if let user = store.session?.user {
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.email)
                        .font(.system(size: 16, weight: .semibold)).foregroundColor(FY.text)
                        .lineLimit(1)
                    Text("\(planDisplayLabel(user)) · \(user.planActive ? "有效期内" : "未开通/已到期")")
                        .font(.system(size: 12)).foregroundColor(FY.muted).lineLimit(1)
                }
                Spacer()
                Text(user.planActive ? "有效" : "未生效")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(user.planActive ? FY.accent : FY.warn)
                    .padding(.horizontal, 11).padding(.vertical, 5)
                    .background((user.planActive ? FY.accent : FY.warn).opacity(0.16), in: Capsule())
                    .overlay(Capsule().stroke((user.planActive ? FY.accent : FY.warn).opacity(0.45), lineWidth: 1))
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("手动模式").font(.system(size: 16, weight: .semibold)).foregroundColor(FY.text)
                    Text("未登录扶摇账号")
                        .font(.system(size: 12)).foregroundColor(FY.muted)
                }
                Spacer()
                Button("登录") { showLoginAgain = true }
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.bg)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .fyGlassButton(cornerRadius: 16, tint: FY.accent, prominent: true)
                    .buttonStyle(FYPressStyle())
            }
        }
        .padding(14).fyCard(cornerRadius: 24)
    }

    /// 我的页套餐流量卡（预览 400GB 大卡）
    private func mePlanCard(_ user: FuyaoUser) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(formatGb(user.trafficTotalGb))
                            .font(.system(size: 23, weight: .bold)).foregroundColor(FY.text)
                        Text("GB").font(.system(size: 15, weight: .semibold)).foregroundColor(FY.muted)
                    }
                    Text("套餐流量").font(.system(size: 12)).foregroundColor(FY.muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text("到期时间").font(.system(size: 12)).foregroundColor(FY.muted)
                    Text(expiryShortText(user))
                        .font(.system(size: 16, weight: .semibold)).foregroundColor(FY.text)
                }
            }
            trafficBar(user)
            HStack(spacing: 8) {
                Text("已用 \(formatGb(user.trafficUsedGb)) GB")
                Spacer()
                Text("\(store.fuyaoCount) 个扶摇节点")
                Spacer()
                Text("剩余 \(formatGb(user.trafficLeftGb)) GB")
            }
            .font(.system(size: 12)).foregroundColor(FY.muted)
        }
        .padding(14).fyCard(cornerRadius: 24)
    }

    private func planDisplayLabel(_ user: FuyaoUser) -> String {
        guard let label = user.planLabel else { return "未开通套餐" }
        // 服务端 plan 名与实际流量额度可能不一致（如管理员手动调额），以实际额度为准
        if user.trafficTotalGb > 0,
           let r = label.range(of: #"[0-9]+(\.[0-9]+)?\s*GB"#, options: .regularExpression) {
            return label.replacingCharacters(in: r, with: "\(formatGb(user.trafficTotalGb))GB")
        }
        return label
    }

    private func formatGb(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }

    private var connectCard: some View {
        VStack(spacing: 0) {
            Button { connectToggle() } label: {
                ZStack {
                    // 环境光晕（视觉中心）：柔和青绿光晕，已连接更亮
                    Circle()
                        .fill(RadialGradient(colors: [FY.accent.opacity(vpn.isOn ? 0.34 : 0.16), .clear],
                                             center: .center, startRadius: 10, endRadius: 105))
                        .frame(width: 210, height: 210)
                        .blur(radius: 18)
                    // 外圈玻璃环（多层玻璃结构）
                    Circle()
                        .fill(Color.white.opacity(0.05))
                        .frame(width: 132, height: 132)
                        .modifier(FYGlass(cornerRadius: 66, strong: true))
                    Circle()
                        .stroke(LinearGradient(colors: [Color.white.opacity(0.35), FY.accent.opacity(0.18)],
                                               startPoint: .top, endPoint: .bottom), lineWidth: 1)
                        .frame(width: 116, height: 116)
                    // 连接中脉冲圈
                    if vpn.pendingStart || vpn.status == .connecting || vpn.status == .reasserting {
                        Circle()
                            .stroke(FY.accent.opacity(0.55), lineWidth: 1.5)
                            .frame(width: 144, height: 144)
                    }
                    // 内球：染色液态玻璃（已连接薄荷绿染色、未连接清玻璃），触摸形变
                    Circle()
                        .fill(LinearGradient(
                            colors: vpn.isOn
                                ? [Color(red:0.03,green:0.20,blue:0.15).opacity(0.85), Color(red:0.01,green:0.08,blue:0.06).opacity(0.90)]
                                : [Color.white.opacity(0.08), Color.white.opacity(0.02)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 96, height: 96)
                        .fyGlassButton(cornerRadius: 48,
                                       tint: vpn.isOn ? FY.accentDeep : nil,
                                       prominent: false, live: true)
                        .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 1))
                        .overlay(
                            Ellipse().fill(RadialGradient(
                                    colors: [Color.white.opacity(vpn.isOn ? 0.40 : 0.24), .clear],
                                    center: .center, startRadius: 0, endRadius: 46))
                                .frame(width: 70, height: 40)
                                .offset(y: -25))
                        .shadow(color: vpn.isOn ? FY.accentDeep.opacity(0.45) : .black.opacity(0.35),
                                radius: 8, y: 5)
                    Image(systemName: "power")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundColor(vpn.isOn ? FY.accentSoft : .white.opacity(0.85))
                        .shadow(color: FY.accent.opacity(vpn.isOn ? 0.9 : 0), radius: 12, y: 0)
                }
                .frame(width: 146, height: 146)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(vpn.isOn ? "断开连接" : "连接")
            Text(vpn.statusText)
                .font(.system(size: 19, weight: .bold)).foregroundColor(FY.text)
                .padding(.top, 8)
            if vpn.status == .connected, let since = vpn.connectedSince {
                TimelineView(.periodic(from: since, by: 1)) { ctx in
                    Text("\(durationText(since: since, now: ctx.date)) · \(modeName)")
                        .font(.system(size: 14, design: .monospaced)).foregroundColor(FY.muted)
                }
                .padding(.top, 5)
            } else {
                Text(store.selected.map { "\($0.name) · \(modeHint)" } ?? "未选择节点，先去节点页选一个")
                    .font(.system(size: 14)).foregroundColor(FY.muted).lineLimit(1)
                    .padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var currentNodeCard: some View {
        Button { tab = .nodes } label: {
            HStack(spacing: 13) {
                regionChip(store.selected)
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前节点").font(.system(size: 12)).foregroundColor(FY.muted)
                    Text(store.selected?.name ?? "未选择")
                        .font(.system(size: 15, weight: .semibold)).foregroundColor(FY.text).lineLimit(1)
                }
                Spacer()
                if let sel = store.selected, let ms = store.latencies[sel.id] {
                    Text("\(ms) ms").font(.system(size: 16, weight: .bold))
                        .foregroundColor(latencyColor(ms))
                } else if let sel = store.selected, store.timedOutIDs.contains(sel.id) {
                    Text("超时").font(.system(size: 15, weight: .bold)).foregroundColor(FY.bad)
                } else {
                    Text("-- ms").font(.system(size: 14)).foregroundColor(FY.faint)
                }
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold))
                    .foregroundColor(FY.faint)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .fyGlassButton(cornerRadius: 22)
            .contentShape(RoundedRectangle(cornerRadius: 26))
        }
        .buttonStyle(FYPressStyle())
    }

    private func regionChip(_ node: NodeItem?) -> some View {
        let code = node.map { iconText($0) } ?? "--"
        let tint: Color = code == "JP" ? Color(red: 1, green: 0.45, blue: 0.45)
            : code == "US" ? Color(red: 0.45, green: 0.72, blue: 1) : FY.accent
        return Text(code)
            .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
            .frame(width: 38, height: 38)
            .background(LinearGradient(colors: [tint.opacity(0.55), tint.opacity(0.20)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
    }

    private func connectToggle() {
        if !vpn.isOn, let sel = store.selected, sel.isFuyao,
           let user = store.session?.user, !user.planActive {
            showToast("套餐未生效/已到期，节点可能连不上，先去官网续费")
            LogStore.shared.add("套餐未生效仍尝试连接「\(sel.name)」")
        }
        vpn.toggle(node: store.selected, mode: store.mode)
    }

    private var modeCard: some View {
        HStack(spacing: 0) {
            ForEach([("rule", "规则", "RULE"), ("global", "全局", "GLOBAL"), ("direct", "直连", "DIRECT")], id: \.0) { item in
                Button { switchMode(item.0) } label: {
                    VStack(spacing: 1) {
                        Text(item.1).font(.system(size: 14, weight: .semibold))
                        Text(item.2).font(.system(size: 10, weight: .semibold)).opacity(0.75)
                    }
                    .foregroundColor(store.mode == item.0 ? .white : FY.muted)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background {
                        if store.mode == item.0 {
                            Capsule()
                                .fill(Color.white.opacity(0.04))
                                .fyGlassButton(cornerRadius: 20, tint: FY.accent)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .fyCard(cornerRadius: 22)
        .animation(.easeOut(duration: 0.18), value: store.mode)
    }

    private var modeName: String {
        switch store.mode {
        case "global": return "全局模式"
        case "direct": return "直连模式"
        default: return "规则模式"
        }
    }

    private func durationText(since: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(since)))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    private var modeHint: String {
        switch store.mode {
        case "global": return "全部走节点"
        case "direct": return "全部直连"
        default: return "国内直连，国外走节点"
        }
    }

    private func switchMode(_ m: String) {
        guard store.mode != m else { return }
        resetUnlock()
        store.setMode(m)
        LogStore.shared.add("切换模式：\(m)")
        if vpn.isOn {
            vpn.reconnect(node: store.selected, mode: m)
            showToast("已切换模式，正在重连")
        } else {
            showToast("已切换：\(modeHint)")
        }
    }

    private var quickNodeCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("节点").font(.system(size: 13, weight: .semibold)).foregroundColor(FY.text)
                Text("共 \(store.nodes.count) 个").font(.system(size: 11)).foregroundColor(FY.muted)
                Spacer()
                Button { testAllNodes() } label: {
                    HStack(spacing: 5) {
                        if store.isTestingAll {
                            ProgressView().tint(FY.accent).scaleEffect(0.7)
                        } else {
                            Image(systemName: "bolt").font(.system(size: 12))
                        }
                        Text(store.isTestingAll ? "测速中" : "全部测速")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(FY.accent)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .fyGlassButton(cornerRadius: 14, tint: FY.accent)
                }
                .buttonStyle(FYPressStyle())
                .disabled(store.isTestingAll || store.nodes.isEmpty)
                Button { tab = .nodes } label: {
                    Text("全部").font(.system(size: 12, weight: .semibold)).foregroundColor(FY.muted)
                        .padding(.horizontal, 11).padding(.vertical, 7)
                        .fyGlassButton(cornerRadius: 14)
                }
                .buttonStyle(FYPressStyle())
            }
            if store.nodes.isEmpty {
                Text(store.session == nil ? "点右上角 + 手动导入，或登录扶摇账号自动下发"
                                           : "还没有节点，点右上角刷新拉取")
                    .font(.system(size: 12)).foregroundColor(FY.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                ForEach(Array(store.displayNodes.prefix(5))) { node in
                    nodeRow(node, compact: true)
                }
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("自动选最快").font(.system(size: 13)).foregroundColor(FY.text)
                    Text("测速后自动切到延迟最低的节点")
                        .font(.system(size: 11)).foregroundColor(FY.muted)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { store.autoFastest },
                                         set: { store.setAutoFastest($0) }))
                    .labelsHidden().tint(FY.accent)
            }
            .padding(.top, 2)
        }
        .padding(14).fyCard(cornerRadius: 22)
    }

    private func testAllNodes() {
        if vpn.isOn { showToast("测速走物理网卡直连，不经过当前节点") }
        Task {
            let before = store.selectedID
            let fastest = await store.testAll()
            await MainActor.run {
                if let fastest {
                    let ms = store.latencies[fastest.id] ?? 0
                    if store.autoFastest && fastest.id != before && vpn.isOn {
                        vpn.reconnect(node: fastest, mode: store.mode)
                        showToast("已切到最快「\(fastest.name)」\(ms) ms，正在重连")
                    } else {
                        showToast("最快「\(fastest.name)」\(ms) ms")
                    }
                } else {
                    showToast("测速全部超时，检查网络")
                }
            }
        }
    }

    private func latencyColor(_ ms: Int) -> Color {
        if ms < 120 { return FY.accent }
        if ms < 300 { return FY.warn }
        return FY.bad
    }

    // MARK: 节点页

    private var filteredNodes: [NodeItem] {
        if search.isEmpty { return store.displayNodes }
        return store.displayNodes.filter {
            $0.name.localizedCaseInsensitiveContains(search) ||
            $0.address.localizedCaseInsensitiveContains(search) ||
            $0.proto.localizedCaseInsensitiveContains(search)
        }
    }

    private var nodesPage: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 11) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("节点").font(.system(size: 22, weight: .bold)).foregroundColor(FY.text)
                        Text("\(store.nodes.count) 个节点 · 当前 \(store.selected?.name ?? "未选择")")
                            .font(.system(size: 13)).foregroundColor(FY.muted).lineLimit(1)
                    }
                    Spacer()
                    Button { showImport = true } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold)).foregroundColor(FY.text)
                            .frame(width: 44, height: 44).fyGlassButton(cornerRadius: 22)
                    }
                    .accessibilityLabel("手动导入")
                    Button { testAllNodes() } label: {
                        HStack(spacing: 5) {
                            if store.isTestingAll {
                                ProgressView().tint(FY.accent).scaleEffect(0.7)
                            } else {
                                Image(systemName: "bolt.fill").font(.system(size: 13))
                            }
                            Text(store.isTestingAll ? "测速中" : "测速")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundColor(FY.accent)
                        .padding(.horizontal, 18).frame(height: 44)
                        .fyGlassButton(cornerRadius: 22, tint: FY.accent)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isTestingAll || store.nodes.isEmpty)
                    .opacity(store.nodes.isEmpty ? 0.5 : 1)
                }
                .padding(.top, 8)

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundColor(FY.muted)
                        TextField("搜索节点", text: $search)
                            .font(.system(size: 13)).foregroundColor(FY.text)
                        if !search.isEmpty {
                            Button { search = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12)).foregroundColor(FY.muted)
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .fyGlassField(cornerRadius: 22)
                    Button { store.setSortByLatency(!store.sortByLatency) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down").font(.system(size: 11))
                            Text(store.sortByLatency ? "延迟排序中" : "按延迟排序")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundColor(store.sortByLatency ? FY.accent : FY.text)
                        .padding(.horizontal, 13).padding(.vertical, 10)
                        .fyGlassButton(cornerRadius: 22,
                                       tint: store.sortByLatency ? FY.accent : nil)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if filteredNodes.isEmpty {
                    VStack(spacing: 5) {
                        Text("还没有节点").font(.system(size: 13, weight: .semibold)).foregroundColor(FY.text)
                        Text(store.session == nil ? "登录扶摇账号自动下发，或点 + 手动导入"
                                                   : "去「我的」更新订阅重新拉取节点")
                            .font(.system(size: 11)).foregroundColor(FY.muted)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 24).fyCard()
                } else {
                    VStack(spacing: 0) {
                        ForEach(filteredNodes) { node in
                            nodeRow(node, compact: false, inGroup: true)
                            if node.id != filteredNodes.last?.id {
                                Divider().background(FY.line.opacity(0.55))
                                    .padding(.leading, 67).padding(.trailing, 13)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .fyCard(cornerRadius: 24)
                }
                Text("延迟为物理网卡直连实测（Hy2 测同机 443）· 长按节点：测速 / 二维码 / 复制 / 删除")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .padding(.top, 2).padding(.bottom, 86)
            }
        }
    }

    private func nodeRow(_ node: NodeItem, compact: Bool, inGroup: Bool = false) -> some View {
        let selected = node.id == store.selectedID
        return Button { selectNode(node) } label: {
            HStack(spacing: 10) {
                regionChip(node)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(node.name).font(.system(size: 14, weight: .semibold))
                            .foregroundColor(FY.text).lineLimit(1)
                        Text(node.sourceLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(node.isFuyao ? FY.accent : FY.muted)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(FY.panel2, in: Capsule())
                    }
                    Text(transportLabel(node))
                        .font(.system(size: 12)).foregroundColor(FY.muted).lineLimit(1)
                }
                Spacer()
                if store.testingIDs.contains(node.id) {
                    ProgressView().tint(FY.accent).scaleEffect(0.7)
                } else if let ms = store.latencies[node.id] {
                    Text("\(ms) ms").font(.system(size: 14, weight: .semibold))
                        .foregroundColor(latencyColor(ms))
                } else if store.timedOutIDs.contains(node.id) {
                    Text("超时").font(.system(size: 14, weight: .semibold)).foregroundColor(FY.bad)
                } else if node.recognized {
                    Text("-- ms").font(.system(size: 11)).foregroundColor(FY.muted)
                }
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold)).foregroundColor(FY.accentSoft)
                        .frame(width: 24, height: 24)
                        .background(FY.accent.opacity(0.22), in: Circle())
                        .overlay(Circle().stroke(FY.accent.opacity(0.55), lineWidth: 1))
                        .shadow(color: FY.accent.opacity(0.45), radius: 6)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, compact ? 8 : 10)
            .background {
                if selected {
                    // 选中：柔和绿色光晕（透光渐变+细描边+外光晕），非实心绿
                    RoundedRectangle(cornerRadius: 21, style: .continuous)
                        .fill(LinearGradient(colors: [FY.accent.opacity(0.20), FY.accent.opacity(0.07)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous)
                            .stroke(FY.accent.opacity(0.45), lineWidth: 1))
                        .shadow(color: FY.accent.opacity(0.28), radius: 10)
                } else if !compact && !inGroup {
                    RoundedRectangle(cornerRadius: 21, style: .continuous)
                        .fill(Color.white.opacity(0.045))
                        .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous)
                            .stroke(Color.white.opacity(0.10), lineWidth: 1))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 21))
        }
        .buttonStyle(FYPressStyle())
        .contextMenu {
            Button { selectNode(node) } label: { Label("设为当前节点", systemImage: "checkmark") }
            if node.recognized {
                Button { Task { await store.testOne(node) } } label: {
                    Label("测速", systemImage: "bolt")
                }
            }
            if !node.raw.isEmpty && !node.isFuyao {
                Button {
                    qrDisplay = QRDisplayItem(title: node.name, content: node.raw)
                } label: { Label("显示二维码", systemImage: "qrcode") }
                Button {
                    UIPasteboard.general.string = node.raw
                    showToast("节点链接已复制")
                } label: { Label("复制链接", systemImage: "doc.on.doc") }
            }
            Button(role: .destructive) {
                store.deleteNode(node)
                showToast(node.isFuyao ? "已删除，刷新后会重新下发" : "已删除「\(node.name)」")
            } label: { Label("删除节点", systemImage: "trash") }
        }
    }

    /// 副标题「协议 · 传输」按节点链接真实类型：Hy2 走 UDP，VLESS/Trojan 看 type
    /// 参数（默认 TCP），SS 双栈；查不到（未识别链接）才保留地址。
    private func transportLabel(_ node: NodeItem) -> String {
        guard node.recognized, let sep = node.raw.range(of: "://") else { return node.proto }
        let scheme = String(node.raw[..<sep.lowerBound]).lowercased()
        let type = URLComponents(string: node.raw)?.queryItems?
            .first { $0.name.lowercased() == "type" }?.value?.lowercased() ?? ""
        switch scheme {
        case "hysteria2", "hy2":
            return "\(node.proto) · UDP"
        case "vless", "trojan":
            let t = type == "ws" ? "WS" : type == "grpc" ? "gRPC" : "TCP"
            return "\(node.proto) · \(t)"
        case "ss":
            return "\(node.proto) · TCP/UDP"
        default:
            return node.proto
        }
    }

    private func selectNode(_ node: NodeItem) {
        guard node.id != store.selectedID else { return }
        resetUnlock()
        store.select(node)
        LogStore.shared.add("选择节点「\(node.name)」")
        if vpn.isOn {
            vpn.reconnect(node: node, mode: store.mode)
            showToast("已切换「\(node.name)」，正在重连")
        }
    }

    private func iconText(_ node: NodeItem) -> String {
        if node.name.contains("日本") { return "JP" }
        if node.name.contains("美国") || node.name.contains("美西") { return "US" }
        if node.name.contains("香港") { return "HK" }
        if node.name.contains("新加坡") { return "SG" }
        return String(node.proto.prefix(2)).uppercased()
    }

    // MARK: 解锁测试页（同 Windows v1.5.4-1.5.8）

    private func resetUnlock() {
        unlockGen += 1
        unlockResults = [:]
        unlockRunning = false
        unlockLoc = ""
        unlockNodeName = ""
    }

    private func runUnlock(onlyId: String? = nil) {
        guard vpn.status == .connected else {
            showToast("先连接节点再测解锁（未连接测的是本机出口）")
            return
        }
        guard !unlockRunning else { return }
        unlockGen += 1
        let gen = unlockGen
        unlockRunning = true
        unlockNodeName = store.selected?.name ?? ""
        if onlyId == nil { unlockResults = [:] }
        LogStore.shared.add("开始解锁测试\(onlyId == nil ? "" : "（单项）")：\(unlockNodeName)")
        Task {
            let loc = await UnlockTester.run(onlyId: onlyId) { id, result in
                DispatchQueue.main.async {
                    if gen == unlockGen { unlockResults[id] = result }
                }
            }
            await MainActor.run {
                guard gen == unlockGen else { return }
                unlockLoc = loc
                unlockRunning = false
                let sup = unlockResults.values.filter { $0.status == "supported" }.count
                LogStore.shared.add("解锁测试完成：支持 \(sup)/\(unlockResults.count)，出口地区 \(loc.isEmpty ? "未知" : loc)")
                showToast("解锁测试完成：支持 \(sup)/\(unlockResults.count)")
            }
        }
    }

    private var unlockPage: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 11) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("解锁测试").font(.system(size: 22, weight: .bold)).foregroundColor(FY.text)
                        Text(unlockRunning
                             ? "测试中…当前节点「\(unlockNodeName)」"
                             : (unlockResults.isEmpty
                                ? "连接节点后点「测试全部」，测当前节点出口能打开哪些服务"
                                : "节点「\(unlockNodeName)」· 出口 \(unlockLoc.isEmpty ? "未知" : unlockLoc) · 支持 \(unlockResults.values.filter { $0.status == "supported" }.count)/\(unlockResults.count)"))
                            .font(.system(size: 12)).foregroundColor(FY.muted)
                    }
                    Spacer()
                    Button { runUnlock() } label: {
                        HStack(spacing: 5) {
                            if unlockRunning { ProgressView().tint(FY.accent).scaleEffect(0.75) }
                            Text(unlockRunning ? "测试中…" : "测试全部")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .padding(.horizontal, 13).padding(.vertical, 9)
                        .fyGlassButton(cornerRadius: 18, tint: FY.accent)
                        .foregroundColor(FY.text)
                    }
                    .buttonStyle(FYPressStyle())
                    .disabled(unlockRunning)
                }
                .padding(.top, 10)
                if vpn.status != .connected {
                    Text("当前未连接：先去首页连接节点，再回来测。切节点/模式后旧结果会自动清空，需重新测。")
                        .font(.system(size: 12)).foregroundColor(FY.warn)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).fyCard(cornerRadius: 18)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                    GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(UnlockTester.services) { svc in
                        unlockCard(svc)
                    }
                }
                Text("判定口径同 Windows 版：能明确判定才报支持/不支持，判定不了报测试失败。规则模式下哔哩哔哩走直连、其余走节点。")
                    .font(.system(size: 11)).foregroundColor(FY.faint)
                    .padding(.bottom, 86)
            }
        }
    }

    private func unlockCard(_ svc: UnlockService) -> some View {
        let r = unlockResults[svc.id]
        let color: Color = r == nil ? FY.muted
            : (r!.status == "supported" ? FY.accent : (r!.status == "unsupported" ? FY.bad : FY.warn))
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(svc.name).font(.system(size: 13, weight: .semibold))
                    .foregroundColor(FY.text).lineLimit(1)
                Spacer()
                Button { runUnlock(onlyId: svc.id) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold)).foregroundColor(FY.muted)
                        .frame(width: 26, height: 26).fyGlassButton(cornerRadius: 13)
                }
                .buttonStyle(FYPressStyle())
                .disabled(unlockRunning)
                .accessibilityLabel("重新测试 \(svc.name)")
            }
            HStack(spacing: 6) {
                Text(unlockRunning && r == nil ? "测试中…" : (r?.label ?? "未测试"))
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(color)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(color.opacity(0.14), in: Capsule())
                if let region = r?.region, !region.isEmpty {
                    Text("● \(region)").font(.system(size: 12)).foregroundColor(FY.muted)
                }
            }
            Text(r == nil ? "点右上角可单项重测"
                 : (r!.detail.isEmpty
                    ? "测于 \(r!.at.formatted(date: .omitted, time: .shortened))"
                    : r!.detail))
                .font(.system(size: 11)).foregroundColor(FY.faint).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fyCard(cornerRadius: 20)
    }

    // MARK: 日志页

    private var logsPage: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        vpn.fetchTunnelMessage { msg in
                            LogStore.shared.add(msg)
                            showToast(msg)
                        }
                    } label: {
                        Text("查隧道状态").font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .fyGlassButton(cornerRadius: 20).foregroundColor(FY.accent)
                    }
                    Button {
                        UIPasteboard.general.string = logs.plainText
                        showToast("日志已复制")
                    } label: {
                        Text("复制日志").font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .fyGlassButton(cornerRadius: 20).foregroundColor(FY.text)
                    }
                    Button {
                        logs.clear()
                        showToast("日志已清空")
                    } label: {
                        Text("清空").font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .fyGlassButton(cornerRadius: 20).foregroundColor(FY.bad)
                    }
                }
                if logs.entries.isEmpty {
                    Text("还没有日志，登录、拉节点、连接、测速都会记在这里")
                        .font(.system(size: 12)).foregroundColor(FY.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14).fyCard(cornerRadius: 22)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(logs.entries) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                Text(entry.timeText)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(FY.muted)
                                Text(entry.text)
                                    .font(.system(size: 12)).foregroundColor(FY.text)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 7)
                            if entry.id != logs.entries.last?.id {
                                Divider().background(FY.line)
                            }
                        }
                    }
                    .padding(.horizontal, 13).padding(.vertical, 6).fyCard()
                }
                Text("隧道内核日志在系统扩展里，这里记录 App 侧操作与隧道最近错误")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .padding(.bottom, 86)
            }
        }
    }

    // MARK: 我的

    private var mePage: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 11) {
                Text("我的").font(.system(size: 22, weight: .bold)).foregroundColor(FY.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                if store.sessionExpired {
                    banner("登录已失效，流量/到期是缓存数据", actionTitle: "重新登录") {
                        showLoginAgain = true
                    }
                }
                meAccountCard
                if let user = store.session?.user {
                    mePlanCard(user)
                }

                groupCard {
                    iconRow(icon: "doc.text", title: "日志", sub: "连接与测速记录") { showLogs = true }
                    rowDivider
                    if store.session != nil {
                        iconRow(icon: "arrow.clockwise", title: "更新订阅",
                                sub: "流量、到期、节点一起更新",
                                trailing: lastRefreshText) { refreshAll() }
                        rowDivider
                        iconRow(icon: "cart", title: "去官网续费 / 买流量包", sub: "fuyao888.top") {
                            if let url = URL(string: FuyaoAPI.base) { UIApplication.shared.open(url) }
                        }
                    } else {
                        iconRow(icon: "person.crop.circle", title: "登录扶摇账号",
                                sub: "自动下发节点，显示流量/到期") { showLoginAgain = true }
                    }
                    rowDivider
                    iconRow(icon: "cpu", title: "内核选择",
                            sub: store.autoCore ? "自动切换（当前 \(store.coreKind.displayName)）" : "手动锁定 \(store.coreKind.displayName)") { showCorePicker = true }
                    rowDivider
                    toggleRow(icon: "bolt", title: "自动选最快",
                              sub: "测速后自动切到延迟最低的节点",
                              isOn: Binding(get: { store.autoFastest },
                                            set: { store.setAutoFastest($0) }))
                }

                sectionTitle("手动备用")
                groupCard {
                    iconRow(icon: "square.and.arrow.down", title: "手动导入节点 / 订阅",
                            sub: "粘贴、扫码、相册识别") { showImport = true }
                    rowDivider
                    iconRow(icon: "trash", title: "清空手动节点",
                            sub: "只删手动/订阅节点，扶摇节点保留") {
                        store.clearManualNodes()
                        showToast("手动节点已清空")
                    }
                }
                manualSubsCard

                sectionTitle("连接")
                groupCard {
                    iconRow(icon: "antenna.radiowaves.left.and.right", title: "VPN 状态",
                            sub: vpn.statusText) {
                        vpn.load()
                        showToast("状态已刷新：\(vpn.statusText)")
                    }
                    rowDivider
                    iconRow(icon: "xmark.shield", title: "删除 VPN 配置",
                            sub: "断开并移除系统里的配置") { vpn.deleteConfig() }
                }

                sectionTitle("关于")
                groupCard {
                    iconRow(icon: "info.circle", title: "关于扶摇Pro",
                            sub: "液态玻璃 · 多内核深度定制",
                            trailing: "v\(appVersionText)") {
                        showToast("登录自动订阅 · 测速 · 规则/全局/直连")
                    }
                    rowDivider
                    iconRow(icon: "doc.plaintext", title: "开源声明",
                            sub: "基于开源内核深度定制，保留原许可证") {
                        showToast("内核 sing-box / mihomo 均 GPL-3.0，可在内核选择里切换")
                    }
                    if store.session != nil {
                        rowDivider
                        iconRow(icon: "rectangle.portrait.and.arrow.right", title: "退出登录",
                                sub: "扶摇节点一并清除，手动节点保留", danger: true) {
                            if vpn.isOn { vpn.stop() }
                            store.logout()
                            tab = .home
                            showToast("已退出登录")
                        }
                    }
                }
                Color.clear.frame(height: 92)
            }
        }
    }

    private var appVersionText: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.7"
    }

    /// 上次账号刷新时间（session 落盘时刻），无记录不显示
    private var lastRefreshText: String? {
        guard let saved = store.session?.savedAt else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = Calendar.current.isDateInToday(saved) ? "'今天' HH:mm" : "MM-dd HH:mm"
        return f.string(from: saved)
    }

    private var rowDivider: some View {
        Divider().background(FY.line.opacity(0.55)).padding(.leading, 66)
    }

    private func groupCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        // 整组一整块真玻璃，行内透明——官方设置页的成组玻璃观感，
        // 长列表只渲染几块玻璃不卡滚动
        VStack(spacing: 0) { content() }
            .padding(.vertical, 4)
            .fyCard(cornerRadius: 24)
    }

    private func iconBadge(_ icon: String, danger: Bool = false) -> some View {
        Image(systemName: icon)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(danger ? FY.bad : FY.accent)
            .frame(width: 34, height: 34)
            .fyGlassButton(cornerRadius: 12, tint: danger ? FY.bad : FY.accent,
                           interactive: false)
    }

    private func iconRow(icon: String, title: String, sub: String,
                         trailing: String? = nil, danger: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                iconBadge(icon, danger: danger)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                        .foregroundColor(danger ? FY.bad : FY.text)
                    Text(sub).font(.system(size: 12)).foregroundColor(FY.muted).lineLimit(1)
                }
                Spacer()
                if let trailing {
                    Text(trailing).font(.system(size: 13)).foregroundColor(FY.muted)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.faint)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(FYPressStyle())
    }

    private func toggleRow(icon: String, title: String, sub: String,
                           isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            iconBadge(icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundColor(FY.text)
                Text(sub).font(.system(size: 12)).foregroundColor(FY.muted).lineLimit(1)
            }
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().tint(FY.accent)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s).font(.system(size: 12, weight: .semibold)).foregroundColor(FY.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
    }

    private var manualSubsCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("粘贴手动订阅链接 https://…", text: $newSub)
                    .font(.system(size: 13)).foregroundColor(FY.text)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                Button("添加") {
                    let t = newSub.trimmingCharacters(in: .whitespaces)
                    if t.isEmpty { showToast("先粘贴订阅链接") }
                    else { store.addSubscription(t); newSub = ""; showToast("订阅已添加") }
                }
                .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.accent)
                .padding(.horizontal, 13).padding(.vertical, 7)
                .fyGlassButton(cornerRadius: 14, tint: FY.accent)
            }
            .buttonStyle(FYPressStyle())
            ForEach(store.subscriptions, id: \.self) { sub in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(hostOf(sub)).font(.system(size: 13, weight: .semibold))
                            .foregroundColor(FY.text).lineLimit(1)
                        Text(sub).font(.system(size: 11)).foregroundColor(FY.muted).lineLimit(1)
                    }
                    Spacer()
                    Button { updateSub(sub) } label: {
                        if updatingSub == sub {
                            ProgressView().tint(FY.accent).scaleEffect(0.7)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13)).foregroundColor(FY.accent)
                        }
                    }
                    .frame(width: 32, height: 32)
                    .fyGlassButton(cornerRadius: 16, tint: FY.accent)
                    .buttonStyle(FYPressStyle())
                    .disabled(updatingSub != nil)
                    Button {
                        store.deleteSubscription(sub)
                        showToast("订阅已删除（已导入节点保留）")
                    } label: {
                        Image(systemName: "trash").font(.system(size: 13)).foregroundColor(FY.bad)
                            .frame(width: 32, height: 32)
                            .fyGlassButton(cornerRadius: 16, tint: FY.bad)
                    }
                    .buttonStyle(FYPressStyle())
                }
                .padding(.vertical, 2)
            }
            if store.subscriptions.isEmpty {
                Text("没有手动订阅，扶摇账号节点不需要手动订阅")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14).fyCard(cornerRadius: 22)
    }

    private func hostOf(_ s: String) -> String {
        URLComponents(string: s)?.host ?? "订阅"
    }

    private func updateSub(_ sub: String) {
        guard updatingSub == nil else { return }
        updatingSub = sub
        Task {
            let msg = await store.updateSubscription(sub)
            await MainActor.run {
                updatingSub = nil
                showToast(msg)
            }
        }
    }

    // MARK: 底部导航

    /// 底部液态玻璃导航：可点按，也可按住横向拖动——透镜跟随手指滑动，
    /// 松手吸附到最近页签（iOS 26 原生液态玻璃 tab bar 的手感）。
    /// 之前只有 Button 点按、透镜是静态渐变，所以「划不动、不是液态」。
    private var tabBar: some View {
        GeometryReader { geo in
            let barW = geo.size.width
            let itemW = (barW - 10) / CGFloat(FYTab.allCases.count)
            let selIdx = CGFloat(FYTab.allCases.firstIndex(of: tab) ?? 0)
            // 透镜 x：拖动时跟手指（钳制在栏内），否则停在选中项
            let lensX: CGFloat = {
                if let dx = tabDragX {
                    return min(max(dx - itemW / 2, 5), barW - 5 - itemW)
                }
                return 5 + selIdx * itemW
            }()
            ZStack(alignment: .topLeading) {
                // 液态透镜（真 glassEffect，拖动时形变跟随）
                tabLens
                    .frame(width: itemW, height: 42)
                    .offset(x: lensX, y: 5)
                HStack(spacing: 0) {
                    ForEach(FYTab.allCases, id: \.self) { t in
                        Button { tab = t } label: {
                            VStack(spacing: 2) {
                                Image(systemName: t.icon).font(.system(size: 18))
                                Text(t.rawValue).font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundColor(tab == t ? .white : FY.muted)
                            .frame(width: itemW, height: 42)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(5)
            }
            .frame(width: barW, height: 52)
            .fyGlassStrong(cornerRadius: 26)
            .contentShape(RoundedRectangle(cornerRadius: 26))
            .simultaneousGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .local)
                    .onChanged { v in
                        tabDragX = v.location.x
                        let idx = Int((v.location.x - 5) / itemW)
                        let clamped = min(max(idx, 0), FYTab.allCases.count - 1)
                        let target = FYTab.allCases[clamped]
                        if tab != target {
                            withAnimation(.easeOut(duration: 0.15)) {
                                tab = target
                            }
                        }
                    }
                    .onEnded { v in
                        let idx = Int((v.location.x - 5) / itemW)
                        let clamped = min(max(idx, 0), FYTab.allCases.count - 1)
                        withAnimation(.easeOut(duration: 0.18)) {
                            tab = FYTab.allCases[clamped]
                            tabDragX = nil
                        }
                    }
            )
            .animation(.easeOut(duration: 0.18), value: tab)
        }
        .frame(height: 52)
    }

    @ViewBuilder
    private var tabLens: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Capsule()
                .fill(Color.white.opacity(0.04))
                .glassEffect(.regular.tint(FY.accent.opacity(0.22)).interactive(), in: Capsule())
                .overlay(Capsule().stroke(
                    LinearGradient(colors: [Color.white.opacity(0.65), Color.white.opacity(0.15)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 9, y: 4)
        } else {
            Capsule()
                .fill(LinearGradient(colors: [Color.white.opacity(0.36),
                                              Color.white.opacity(0.15),
                                              FY.accent.opacity(0.22)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Capsule().stroke(Color.white.opacity(0.45), lineWidth: 1))
                .shadow(color: .black.opacity(0.30), radius: 10, y: 5)
        }
        #else
        Capsule()
            .fill(LinearGradient(colors: [Color.white.opacity(0.36),
                                          Color.white.opacity(0.15),
                                          FY.accent.opacity(0.22)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Capsule().stroke(Color.white.opacity(0.45), lineWidth: 1))
            .shadow(color: .black.opacity(0.30), radius: 10, y: 5)
        #endif
    }
}

// MARK: - 手动导入（备用）

struct ImportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var showScanner = false
    @State private var hint = ""
    var onImport: (String) -> Void

    var body: some View {
        ZStack {
            FYBackground()
            VStack(spacing: 11) {
                HStack {
                    Button("取消") { dismiss() }
                        .font(.system(size: 13)).foregroundColor(FY.muted)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .fyGlassButton(cornerRadius: 16)
                        .buttonStyle(FYPressStyle())
                    Spacer()
                    Text("手动导入").font(.system(size: 14, weight: .semibold)).foregroundColor(FY.text)
                    Spacer()
                    Button("导入") {
                        onImport(text)
                        dismiss()
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.accent)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .fyGlassButton(cornerRadius: 16, tint: FY.accent)
                    .buttonStyle(FYPressStyle())
                }
                Text("备用入口：粘贴节点链接（hysteria2://、vless://、trojan://、ss://）或订阅链接，一行一个；也可以扫码或相册识别。只保存在本机。")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Button { showScanner = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "qrcode.viewfinder").font(.system(size: 13))
                            Text("扫码导入").font(.system(size: 13, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .fyGlassButton(cornerRadius: 20).foregroundColor(FY.accent)
                    }
                    .buttonStyle(FYPressStyle())
                    PhotoQRButton { codes in
                        if codes.isEmpty {
                            hint = "这张图里没识别到二维码，换一张清晰的试试"
                        } else {
                            onImport(codes.joined(separator: "\n"))
                            dismiss()
                        }
                    }
                }
                if !hint.isEmpty {
                    Text(hint).font(.system(size: 11)).foregroundColor(FY.bad)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                TextEditor(text: $text)
                    .font(.system(size: 13)).foregroundColor(FY.text)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 170)
                    .padding(8)
                    .fyGlassField(cornerRadius: 18)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                Button {
                    if let s = UIPasteboard.general.string { text = s }
                } label: {
                    Text("从剪贴板粘贴").font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .fyGlassButton(cornerRadius: 20).foregroundColor(FY.accent)
                }
                .buttonStyle(FYPressStyle())
                Spacer()
            }
            .padding(14)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showScanner) {
            QRScannerView { code in
                onImport(code)
                dismiss()
            }
        }
    }
}

// MARK: - 内核选择（多内核第一阶段入口）

struct CorePickerView: View {
    @ObservedObject var store: Store
    var onToast: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showMihomoInfo = false

    var body: some View {
        ZStack {
            FYBackground()
            VStack(spacing: 8) {
                HStack {
                    Text("内核").font(.system(size: 17, weight: .bold)).foregroundColor(FY.text)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                            .foregroundColor(FY.muted)
                            .frame(width: 32, height: 32).fyGlassButton(cornerRadius: 16)
                    }
                }
                .padding(.bottom, 6)

                Button {
                    store.setAutoCore(true)
                    onToast("内核自动切换已开")
                    dismiss()
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动切换（推荐）").font(.system(size: 14, weight: .semibold)).foregroundColor(FY.text)
                            Text("各发挥所长：sing-box 速度延迟主力默认运行；三次全失败才切 mihomo 兼容顶上，恢复后切回。手动锁定则不切")
                                .font(.system(size: 11)).foregroundColor(FY.muted).multilineTextAlignment(.leading)
                        }
                        Spacer()
                        if store.autoCore {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundColor(FY.accent)
                        }
                    }
                    .padding(14)
                    .fyGlassButton(cornerRadius: 22, tint: store.autoCore ? FY.accent : nil)
                }
                .buttonStyle(FYPressStyle())

                ForEach(CoreKind.allCases, id: \.self) { kind in
                    Button {
                        if kind.isAvailable {
                            store.setCoreKind(kind)
                            store.setAutoCore(false)
                            onToast("手动锁定内核：\(kind.displayName)")
                            dismiss()
                        } else {
                            showMihomoInfo = true
                        }
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(kind.displayName)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(FY.text)
                                    if !kind.isAvailable {
                                        Text("筹备中")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(FY.warn)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(FY.panel2, in: Capsule())
                                    }
                                }
                                Text(kind.detail)
                                    .font(.system(size: 11)).foregroundColor(FY.muted)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            if !store.autoCore && store.coreKind == kind {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 18)).foregroundColor(FY.accent)
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11)).foregroundColor(FY.muted)
                            }
                        }
                        .padding(14)
                        .fyGlassButton(cornerRadius: 22,
                                       tint: !store.autoCore && store.coreKind == kind ? FY.accent : nil)
                    }
                    .buttonStyle(FYPressStyle())
                }

                Text("扶摇的节点解析、分流规则与调度是自研统一层，内核可插拔；sing-box 与 mihomo 单活切换，同一节点列表、订阅不用重拉。切换后重新点连接生效。")
                    .font(.system(size: 11)).foregroundColor(FY.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.top, 16)
        }
        .alert("内核说明", isPresented: $showMihomoInfo) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("mihomo 为裁剪版 Clash 生态内核，独立隧道扩展单活运行。")
        }
    }
}

// build retrigger 20261228

// build retrigger 20261229 appex signing
