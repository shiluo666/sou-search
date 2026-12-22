import ActivityKit
import Foundation

struct StatusAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var rxRate: Double
        var txRate: Double
        var okCount: Int
        var totalSites: Int
        var totalGB: Double
        var cpuPct: Double
        var memPct: Double
        var latencyMs: Int
    }
    var title: String
}
