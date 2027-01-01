import SwiftUI
import UIKit

@main
struct LANCastApp: App {
    @StateObject private var server = CastServer()

    var body: some Scene {
        WindowGroup {
            ContentView(server: server)
                .preferredColorScheme(.dark)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = true
                }
        }
    }
}
