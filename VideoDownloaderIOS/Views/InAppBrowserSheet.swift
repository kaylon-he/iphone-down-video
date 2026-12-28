import SwiftUI
import WebKit

/// 内置登录浏览器：使用共享的 WKWebsiteDataStore.default() 与共享 WKProcessPool，
/// 并主动将 Cookie 持久化到本地磁盘，确保登录抖音 / YouTube / X 后重启 App 也不会掉登录态。
struct InAppBrowserSheet: View {
    let platform: VideoPlatform
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = BrowserController()
    @State private var isLoggedIn = false
    @State private var isReadyToLoad = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 登录状态提示条
                HStack(spacing: 8) {
                    Circle()
                        .fill(isLoggedIn ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(isLoggedIn ? "已检测到 \(platform.displayName) 登录态（会自动保存）" : "请在此登录 \(platform.displayName)，完成后点右上角「完成」")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                    if controller.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground))

                Divider()

                if isReadyToLoad {
                    WebViewRepresentable(
                        url: platform.loginURL,
                        controller: controller,
                        onNavigationCommitted: {
                            Task {
                                await WebViewSniffer.shared.persistCookies()
                                isLoggedIn = await WebViewSniffer.shared.isLoggedIn(platform: platform)
                            }
                        }
                    )
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在恢复登录状态…")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                Divider()

                // 底部浏览控制栏（支持返回/前进/刷新，方便 OAuth 跳转）
                HStack(spacing: 28) {
                    Button {
                        controller.goBack()
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.body.weight(.medium))
                            .frame(width: 40, height: 36)
                    }
                    .disabled(!controller.canGoBack)

                    Button {
                        controller.goForward()
                    } label: {
                        Image(systemName: "chevron.forward")
                            .font(.body.weight(.medium))
                            .frame(width: 40, height: 36)
                    }
                    .disabled(!controller.canGoForward)

                    Spacer()

                    Button {
                        controller.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.body.weight(.medium))
                            .frame(width: 40, height: 36)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color(.systemBackground))
            }
            .navigationTitle("登录 \(platform.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        Task {
                            await WebViewSniffer.shared.persistCookies()
                            onDismiss?()
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
            .task {
                await WebViewSniffer.shared.restorePersistedCookiesIfNeeded(force: true)
                isLoggedIn = await WebViewSniffer.shared.isLoggedIn(platform: platform)
                isReadyToLoad = true
            }
            .onDisappear {
                Task {
                    await WebViewSniffer.shared.persistCookies()
                    onDismiss?()
                }
            }
        }
    }
}

@MainActor
private final class BrowserController: ObservableObject {
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false

    weak var webView: WKWebView?

    func goBack() {
        webView?.goBack()
    }

    func goForward() {
        webView?.goForward()
    }

    func reload() {
        webView?.reload()
    }

    func syncState() {
        guard let webView else { return }
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isLoading = webView.isLoading
    }
}

private struct WebViewRepresentable: UIViewRepresentable {
    let url: URL
    @ObservedObject var controller: BrowserController
    let onNavigationCommitted: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, onNavigationCommitted: onNavigationCommitted)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.processPool = WebViewSniffer.shared.processPool
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = WebViewSniffer.mobileSafariUA

        controller.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let controller: BrowserController
        let onNavigationCommitted: () -> Void

        init(controller: BrowserController, onNavigationCommitted: @escaping () -> Void) {
            self.controller = controller
            self.onNavigationCommitted = onNavigationCommitted
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                controller.syncState()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                controller.syncState()
                onNavigationCommitted()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in
                controller.syncState()
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in
                controller.syncState()
            }
        }

        // 处理 OAuth / target="_blank" 弹窗，避免 X / Google 登录弹窗无响应
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
