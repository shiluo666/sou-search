import WidgetKit
import SwiftUI

struct Entry: TimelineEntry {
    let date: Date
    let okCount: Int
    let totalSites: Int
    let sites: [(String, Bool)]
    let totalGB: Double
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(date: Date(), okCount: 6, totalSites: 6,
              sites: [("纪念站",true),("工具箱",true),("接码",true),("API",true),("监控",true),("机器人",true)],
              totalGB: 15.7)
    }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        Task { completion(await fetch()) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Task {
            let e = await fetch()
            completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(900))))
        }
    }
    func fetch() async -> Entry {
        var ok = 0, total = 0, list: [(String, Bool)] = [], gb = 0.0
        if let url = URL(string: "https://status.shiluo.net/api/sites"),
           let (data, _) = try? await URLSession.shared.data(from: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let arr = obj["sites"] as? [[String: Any]] {
            total = arr.count
            for s in arr {
                let name = (s["name"] as? String ?? "").components(separatedBy: " ").first ?? ""
                let good = s["ok"] as? Bool ?? false
                if good { ok += 1 }
                list.append((name, good))
            }
        }
        if let url = URL(string: "https://status.shiluo.net/api/traffic"),
           let (data, _) = try? await URLSession.shared.data(from: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var bytes = 0.0
            for k in ["qr", "sub"] {
                if let n = obj[k] as? [String: Any] {
                    bytes += (n["tx"] as? Double ?? 0) + (n["rx"] as? Double ?? 0)
                }
            }
            gb = bytes / 1e9
        }
        return Entry(date: Date(), okCount: ok, totalSites: total, sites: list, totalGB: gb)
    }
}

struct WidgetView: View {
    var entry: Entry
    @Environment(\.widgetFamily) var family
    let cyan = Color(red: 0.13, green: 0.83, blue: 0.93)
    let green = Color(red: 0.20, green: 0.90, blue: 0.55)
    var quotaPct: Double { min(100, entry.totalGB / 5000 * 100) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("失落监控").font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                Spacer()
                Text("\(entry.okCount)/\(entry.totalSites) 正常")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(entry.okCount == entry.totalSites && entry.totalSites > 0 ? green : .red)
            }
            if family == .systemMedium {
                HStack(spacing: 10) {
                    ForEach(Array(entry.sites.prefix(6).enumerated()), id: \.offset) { _, s in
                        VStack(spacing: 4) {
                            Circle().fill(s.1 ? green : Color.red).frame(width: 9, height: 9)
                            Text(s.0).font(.system(size: 10)).foregroundColor(.white.opacity(0.75)).lineLimit(1)
                        }.frame(maxWidth: .infinity)
                    }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(String(format: "%.2f GB", entry.totalGB))
                    .font(.system(size: family == .systemMedium ? 24 : 20, weight: .bold)).foregroundColor(.white)
                Text("/ 5TB").font(.system(size: 12)).foregroundColor(.white.opacity(0.6))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule().fill(cyan).frame(width: max(4, geo.size.width * CGFloat(quotaPct / 100)))
                }
            }.frame(height: 6)
            Text(String(format: "本月额度已用 %.2f%%", quotaPct))
                .font(.system(size: 11)).foregroundColor(.white.opacity(0.65))
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color(red: 0.05, green: 0.07, blue: 0.20),
                                            Color(red: 0.10, green: 0.05, blue: 0.25)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StatusWidget", provider: Provider()) { entry in
            WidgetView(entry: entry)
        }
        .configurationDisplayName("失落监控")
        .description("6站状态与本月流量额度")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

import ActivityKit

func rateText(_ b: Double) -> String {
    if b >= 1e6 { return String(format: "%.1f MB/s", b / 1e6) }
    if b >= 1e3 { return String(format: "%.0f KB/s", b / 1e3) }
    return String(format: "%.0f B/s", b)
}

struct StatusLiveActivity: Widget {
    let cyan = Color(red: 0.13, green: 0.83, blue: 0.93)
    let purple = Color(red: 0.65, green: 0.45, blue: 0.98)
    let pink = Color(red: 0.96, green: 0.45, blue: 0.71)
    let green = Color(red: 0.20, green: 0.90, blue: 0.55)
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StatusAttributes.self) { context in
            // 锁屏：左右安全边距 18，右列 trailing 对齐成一条竖线
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("失落监控").font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                    HStack(spacing: 6) {
                        Circle().fill(context.state.okCount == context.state.totalSites ? green : Color.red)
                            .frame(width: 8, height: 8)
                        Text("\(context.state.okCount)/\(context.state.totalSites) 站正常 · \(String(format: "%.2f GB", context.state.totalGB))")
                            .font(.system(size: 13)).foregroundColor(.white.opacity(0.75))
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 5) {
                    Text("↓ \(rateText(context.state.rxRate))").foregroundColor(cyan)
                    Text("↑ \(rateText(context.state.txRate))").foregroundColor(pink)
                }
                .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                .frame(alignment: .trailing)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .activityBackgroundTint(Color(red: 0.05, green: 0.07, blue: 0.20))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                // v3：expanded 三区全部加水平 padding，文字收进岛内不贴边/不跑出
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("失落监控").font(.system(size: 15, weight: .bold))
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Circle().fill(context.state.okCount == context.state.totalSites ? green : Color.red)
                                .frame(width: 8, height: 8)
                            Text("\(context.state.okCount)/\(context.state.totalSites) 站正常")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(context.state.okCount == context.state.totalSites ? green : .red)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                    .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 5) {
                        Text("↓ \(rateText(context.state.rxRate))").foregroundColor(cyan)
                        Text("↑ \(rateText(context.state.txRate))").foregroundColor(pink)
                    }
                    .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 10)
                    .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    let pct = min(100, context.state.totalGB / 5000 * 100)
                    VStack(alignment: .leading, spacing: 7) {
                        Divider().background(Color.white.opacity(0.18))
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("本月流量").font(.system(size: 13))
                                .foregroundColor(.white.opacity(0.75))
                            Spacer(minLength: 12)
                            Text("\(String(format: "%.2f GB", context.state.totalGB)) / 5 TB")
                                .font(.system(size: 14, weight: .bold)).foregroundColor(.white)
                                .monospacedDigit().lineLimit(1)
                                .frame(alignment: .trailing)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.16))
                                Capsule().fill(LinearGradient(colors: [cyan, purple],
                                                              startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(4, geo.size.width * CGFloat(pct / 100)))
                            }
                        }.frame(height: 5)
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("CPU \(Int(context.state.cpuPct.rounded()))% · 内存 \(Int(context.state.memPct.rounded()))% · 延迟 \(context.state.latencyMs)ms")
                                .font(.system(size: 12)).foregroundColor(.white.opacity(0.6))
                                .monospacedDigit().lineLimit(1)
                            Spacer(minLength: 12)
                            Text(String(format: "已用 %.1f%%", pct))
                                .font(.system(size: 12)).foregroundColor(.white.opacity(0.6))
                                .monospacedDigit().lineLimit(1)
                                .frame(alignment: .trailing)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                }
            } compactLeading: {
                Image(systemName: "waveform.path.ecg").foregroundColor(cyan)
            } compactTrailing: {
                Text("↓\(rateText(context.state.rxRate))")
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(cyan)
                    .monospacedDigit().lineLimit(1)
            } minimal: {
                Image(systemName: "waveform.path.ecg").foregroundColor(cyan)
            }
        }
    }
}

@main
struct StatusWidgetBundle: WidgetBundle {
    var body: some Widget {
        StatusWidget()
        StatusLiveActivity()
    }
}
