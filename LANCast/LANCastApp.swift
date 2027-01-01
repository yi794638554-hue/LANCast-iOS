import SwiftUI
import UIKit
import Combine

@main
struct LANCastApp: App {
    @StateObject private var server = CastServer()

    var body: some Scene {
        WindowGroup {
            ContentView(server: server)
                .preferredColorScheme(.dark)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = true
                    server.refreshLocalAddress()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    // 从后台回来 / 切换 Wi-Fi 后重新读取本机 IP
                    server.refreshLocalAddress()
                }
        }
    }
}
