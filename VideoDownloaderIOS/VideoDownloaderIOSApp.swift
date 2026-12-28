import SwiftUI

@main
struct VideoDownloaderIOSApp: App {
    @StateObject private var manager = DownloadManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(manager)
                .task {
                    await WebViewSniffer.shared.restorePersistedCookiesIfNeeded()
                }
        }
    }
}
