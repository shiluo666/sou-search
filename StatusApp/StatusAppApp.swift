import SwiftUI
import ActivityKit
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func applicationWillTerminate(_ application: UIApplication) {
        // App 退出时结束灵动岛, 不残留 (被系统强杀时靠 staleDate 兜底)
        let sem = DispatchSemaphore(value: 0)
        Task {
            for a in Activity<StatusAttributes>.activities {
                await a.end(nil, dismissalPolicy: .immediate)
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 2)
    }
}

@main
struct StatusAppApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
