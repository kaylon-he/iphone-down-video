import Foundation
import UIKit
import WebKit

/// 持久化 Cookie 结构（解决 iOS WKWebView 重启后丢失会话 Cookie 及跨组件不同步的问题）。
private struct PersistedCookie: Codable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expiresAt: TimeInterval?
    let isSecure: Bool
    let isHTTPOnly: Bool

    init?(cookie: HTTPCookie) {
        self.name = cookie.name
        self.value = cookie.value
        self.domain = cookie.domain
        self.path = cookie.path
        self.expiresAt = cookie.expiresDate?.timeIntervalSince1970
        self.isSecure = cookie.isSecure
        self.isHTTPOnly = cookie.isHTTPOnly
    }

    func toHTTPCookie() -> HTTPCookie? {
        if let expiresAt, expiresAt < Date().timeIntervalSince1970 {
            return nil
        }
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path
        ]
        if let expiresAt {
            props[.expires] = Date(timeIntervalSince1970: expiresAt)
        }
        if isSecure {
            props[.secure] = "TRUE"
        }
        if isHTTPOnly {
            props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        }
        return HTTPCookie(properties: props)
    }
}

/// 共享 Cookie 持久化与内置 WKWebView 媒体嗅探器。
/// 当直接接口遇到风控/登录态要求时，利用用户已登录的 WKWebsiteDataStore.default() 加载页面并捕获视频流。
@MainActor
final class WebViewSniffer: NSObject {
    static let shared = WebViewSniffer()

    /// 所有 WKWebView（登录页 + 嗅探器）共享同一个进程池，确保登录态即时同步。
    let processPool = WKProcessPool()

    static let mobileSafariUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    private var hasRestoredCookies = false

    private var cookieStorageURL: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if !fm.fileExists(atPath: base.path) {
            try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        }
        return base.appendingPathComponent("persisted_cookies.json")
    }

    /// 将 WKWebsiteDataStore 中的 Cookie 持久化到磁盘，并同步到 HTTPCookieStorage.shared。
    func persistCookies() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let webCookies = await store.allCookies()
        let now = Date()

        // 合并现有磁盘快照，防止个别域名的会话 Cookie 尚未加载就被覆盖
        var merged: [String: PersistedCookie] = [:]
        for item in loadPersistedCookieRecords() {
            if let exp = item.expiresAt, exp < now.timeIntervalSince1970 { continue }
            merged[Self.cookieKey(domain: item.domain, path: item.path, name: item.name)] = item
        }

        for cookie in webCookies {
            if let exp = cookie.expiresDate, exp < now { continue }
            if let record = PersistedCookie(cookie: cookie) {
                merged[Self.cookieKey(domain: record.domain, path: record.path, name: record.name)] = record
            }
            HTTPCookieStorage.shared.setCookie(cookie)
        }

        let records = Array(merged.values)
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: cookieStorageURL, options: [.atomic])
        }
    }

    /// App 启动或执行解析/登录前，将持久化 Cookie 恢复到 WKWebsiteDataStore 与 HTTPCookieStorage。
    func restorePersistedCookiesIfNeeded(force: Bool = false) async {
        if hasRestoredCookies && !force { return }
        hasRestoredCookies = true

        let records = loadPersistedCookieRecords()
        guard !records.isEmpty else { return }

        let store = WKWebsiteDataStore.default().httpCookieStore
        let existing = await store.allCookies()
        let existingKeys = Set(existing.map { Self.cookieKey(domain: $0.domain, path: $0.path, name: $0.name) })

        for record in records {
            guard let cookie = record.toHTTPCookie() else { continue }
            HTTPCookieStorage.shared.setCookie(cookie)
            let key = Self.cookieKey(domain: cookie.domain, path: cookie.path, name: cookie.name)
            if !existingKeys.contains(key) || force {
                await setCookie(cookie, in: store)
            }
        }
    }

    /// 检查某个平台当前是否已有有效登录 Cookie。
    func isLoggedIn(platform: VideoPlatform) async -> Bool {
        await restorePersistedCookiesIfNeeded()
        switch platform {
        case .x:
            return await cookieValue(named: "auth_token", forDomains: ["x.com", "twitter.com"]) != nil
        case .youtube:
            let sapisid = await cookieValue(named: "SAPISID", forDomains: ["youtube.com", "google.com"])
            let secureSapisid = await cookieValue(named: "__Secure-3PAPISID", forDomains: ["youtube.com", "google.com"])
            let loginInfo = await cookieValue(named: "LOGIN_INFO", forDomains: ["youtube.com"])
            return sapisid != nil || secureSapisid != nil || loginInfo != nil
        case .douyin:
            let sid = await cookieValue(named: "sessionid", forDomains: ["douyin.com", "iesdouyin.com"])
            let sidSS = await cookieValue(named: "sessionid_ss", forDomains: ["douyin.com", "iesdouyin.com"])
            let csrf = await cookieValue(named: "passport_csrf_token", forDomains: ["douyin.com", "iesdouyin.com"])
            return sid != nil || sidSS != nil || csrf != nil
        case .generic:
            return false
        }
    }

    /// 获取指定域名列表下的某个 Cookie 值。
    func cookieValue(named name: String, forDomains domains: [String]) async -> String? {
        await restorePersistedCookiesIfNeeded()
        let cookies = await allAvailableCookies()
        let lowerDomains = domains.map { $0.lowercased() }
        for cookie in cookies where cookie.name == name {
            let cookieDomain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if lowerDomains.contains(where: { $0 == cookieDomain || $0.hasSuffix("." + cookieDomain) || cookieDomain.hasSuffix("." + $0) }) {
                if !cookie.value.isEmpty {
                    return cookie.value
                }
            }
        }
        return nil
    }

    /// 从 WKWebView 默认 Cookie 存储中提取对应域名的 Cookie Header（兼容 x.com / twitter.com 互通）。
    func cookieHeader(for url: URL) async -> String? {
        await restorePersistedCookiesIfNeeded()
        guard let host = url.host?.lowercased() else { return nil }
        let cookies = await allAvailableCookies()
        let candidateHosts = Self.aliasHosts(for: host)

        var seenNames = Set<String>()
        var pairs: [String] = []
        for cookie in cookies {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let matches = candidateHosts.contains { h in
                h == domain || h.hasSuffix("." + domain)
            }
            if matches, seenNames.insert(cookie.name).inserted {
                pairs.append("\(cookie.name)=\(cookie.value)")
            }
        }
        guard !pairs.isEmpty else { return nil }
        return pairs.joined(separator: "; ")
    }

    /// 后台无头 WKWebView 嗅探页面中的视频流（mp4 / m3u8 / douyinvod / twimg / googlevideo）。
    func sniff(
        url: URL,
        platform: VideoPlatform,
        timeoutSeconds: TimeInterval = 20
    ) async throws -> ParsedVideo {
        await restorePersistedCookiesIfNeeded()
        let session = SniffSession(url: url, platform: platform, timeoutSeconds: timeoutSeconds)
        let result = try await session.run()
        await persistCookies()
        return result
    }

    // MARK: - Private Cookie Helpers

    private func allAvailableCookies() async -> [HTTPCookie] {
        let now = Date()
        let storeCookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        var byKey: [String: HTTPCookie] = [:]
        for c in storeCookies {
            if let exp = c.expiresDate, exp < now { continue }
            byKey[Self.cookieKey(domain: c.domain, path: c.path, name: c.name)] = c
        }
        for record in loadPersistedCookieRecords() {
            guard let c = record.toHTTPCookie() else { continue }
            let key = Self.cookieKey(domain: c.domain, path: c.path, name: c.name)
            if byKey[key] == nil {
                byKey[key] = c
            }
        }
        return Array(byKey.values)
    }

    private func loadPersistedCookieRecords() -> [PersistedCookie] {
        guard let data = try? Data(contentsOf: cookieStorageURL),
              let records = try? JSONDecoder().decode([PersistedCookie].self, from: data) else {
            return []
        }
        return records
    }

    private func setCookie(_ cookie: HTTPCookie, in store: WKHTTPCookieStore) async {
        await withCheckedContinuation { continuation in
            store.setCookie(cookie) {
                continuation.resume()
            }
        }
    }

    private static func cookieKey(domain: String, path: String, name: String) -> String {
        "\(domain.lowercased())|\(path)|\(name)"
    }

    private static func aliasHosts(for host: String) -> [String] {
        if host == "twitter.com" || host.hasSuffix(".twitter.com") {
            return [host, "x.com", "api.x.com"]
        }
        if host == "x.com" || host.hasSuffix(".x.com") {
            return [host, "twitter.com", "api.twitter.com"]
        }
        return [host]
    }
}

@MainActor
private final class SniffSession: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private let targetURL: URL
    private let platform: VideoPlatform
    private let timeoutSeconds: TimeInterval

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<ParsedVideo, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var capturedCandidates: [SniffedCandidate] = []
    private var capturedYouTubeVideoURLs: [URL] = []
    private var capturedYouTubeAudioURLs: [URL] = []
    private var capturedYouTubeHLSURLs: [URL] = []
    private var capturedYouTubeFormats: [VideoFormat] = []
    private var capturedImages: [URL] = []
    private var pageTitle: String?
    private var pageAuthor: String?
    private var posterURL: URL?
    private var durationSeconds: Double?
    private var finished = false
    private var finalizeScheduled = false

    struct SniffedCandidate {
        let url: URL
        let kind: MediaStreamKind
        let score: Int
        let bitrate: Int
    }

    init(url: URL, platform: VideoPlatform, timeoutSeconds: TimeInterval) {
        self.targetURL = url
        self.platform = platform
        self.timeoutSeconds = timeoutSeconds
    }

    func run() async throws -> ParsedVideo {
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                self.startWebView()
            }
        } onCancel: {
            Task { @MainActor in
                self.complete(with: .failure(ParserError.cancelled))
            }
        }
    }

    private func startWebView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.processPool = WebViewSniffer.shared.processPool
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let userContent = WKUserContentController()
        userContent.add(self, name: "mediaSniffer")
        userContent.addUserScript(WKUserScript(
            source: Self.hookScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        config.userContentController = userContent

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.navigationDelegate = self
        webView.customUserAgent = WebViewSniffer.mobileSafariUA
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false

        // 挂载到当前窗口视图层级，避免 iOS 对离屏 WKWebView 节流 JS 或阻止媒体加载
        if let keyWindow = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: { $0.isKeyWindow }) {
            webView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            keyWindow.addSubview(webView)
        }

        self.webView = webView

        var request = URLRequest(url: targetURL)
        request.timeoutInterval = timeoutSeconds
        webView.load(request)

        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.timeoutSeconds ?? 20) * 1_000_000_000))
            guard let self, !self.finished else { return }
            self.finalizeFromCaptured()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let title = webView.title, !title.isEmpty {
            pageTitle = title
        }
        // 触发页面中 video 标签与播放器初始数据扫描
        webView.evaluateJavaScript(Self.scanDomScript, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if capturedCandidates.isEmpty && capturedYouTubeFormats.isEmpty && capturedImages.isEmpty {
            complete(with: .failure(ParserError.networkFailed(error.localizedDescription)))
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !finished, let body = message.body as? [String: Any] else { return }

        if let title = body["title"] as? String, !title.isEmpty {
            pageTitle = title
        }
        if let author = body["author"] as? String, !author.isEmpty {
            pageAuthor = author
        }
        if let poster = body["poster"] as? String, let url = URL(string: poster) {
            posterURL = url
        }
        if let dur = body["duration"] as? Double, dur.isFinite, dur > 0 {
            durationSeconds = dur
        }

        // 处理 YouTube 页面内直接提取到的 ytInitialPlayerResponse JSON
        if let ytJSON = body["ytPlayerResponse"] as? [String: Any] {
            handleYouTubePlayerResponse(ytJSON)
        }

        // 处理 X GraphQL 响应中提取到的图片列表
        if let imgList = body["imageURLs"] as? [String] {
            for raw in imgList {
                if let u = URL(string: raw), !capturedImages.contains(u) {
                    capturedImages.append(u)
                }
            }
        }

        if let rawURL = body["url"] as? String {
            let bitrate = (body["bitrate"] as? Int) ?? 0
            if platform == .youtube, handleYouTubeSniffedURL(rawURL) {
                return
            }
            if let candidate = classifyMediaURL(rawURL, bitrate: bitrate) {
                if !capturedCandidates.contains(where: { $0.url == candidate.url }) {
                    capturedCandidates.append(candidate)
                }
                if candidate.score >= 80 {
                    scheduleQuickFinalize()
                }
            }
        }
    }

    /// 专门处理 m.youtube.com 播放时发出的带 PO Token (pot=) 的 googlevideo.com / HLS 流。
    private func handleYouTubeSniffedURL(_ raw: String) -> Bool {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: cleaned),
              let host = url.host?.lowercased(),
              host.contains("googlevideo.com") else {
            return false
        }
        let lower = cleaned.lowercased()

        // HLS 清单（manifest.googlevideo.com 或 .m3u8）
        if host.contains("manifest.googlevideo.com") || lower.contains(".m3u8") {
            if !capturedYouTubeHLSURLs.contains(url) {
                capturedYouTubeHLSURLs.append(url)
            }
            scheduleQuickFinalize(delayNanoseconds: 1_500_000_000)
            return true
        }

        guard lower.contains("videoplayback") else { return false }

        // 清理分段参数（range/rn/rbuf/ump/srfvp），保留 pot/n/sig/expire 等鉴权参数以支持完整下载
        let fullURL = stripStreamingRangeParams(from: url)
        let fullLower = fullURL.absoluteString.lowercased()
        let hasPot = fullLower.contains("pot=")

        if fullLower.contains("mime=audio%2fmp4") || fullLower.contains("mime=audio/mp4") {
            if !capturedYouTubeAudioURLs.contains(fullURL) {
                if hasPot {
                    capturedYouTubeAudioURLs.insert(fullURL, at: 0)
                } else {
                    capturedYouTubeAudioURLs.append(fullURL)
                }
            }
        } else if fullLower.contains("mime=video%2fmp4") || fullLower.contains("mime=video/mp4") {
            // itag=18 / 22 是音视频合一的直链 MP4
            let isMuxed = fullLower.contains("itag=18") || fullLower.contains("itag=22")
            if isMuxed {
                let score = hasPot ? 100 : 88
                let candidate = SniffedCandidate(url: fullURL, kind: .directMP4, score: score, bitrate: 0)
                if !capturedCandidates.contains(where: { $0.url == fullURL }) {
                    capturedCandidates.append(candidate)
                }
                if hasPot {
                    scheduleQuickFinalize(delayNanoseconds: 1_500_000_000)
                }
            } else {
                if !capturedYouTubeVideoURLs.contains(fullURL) {
                    if hasPot {
                        capturedYouTubeVideoURLs.insert(fullURL, at: 0)
                    } else {
                        capturedYouTubeVideoURLs.append(fullURL)
                    }
                }
            }
        }

        // 如果已经同时捕获到视频轨和音频轨（且带 pot=），稍等 1.5s 即可结束
        if !capturedYouTubeVideoURLs.isEmpty && !capturedYouTubeAudioURLs.isEmpty {
            let videoHasPot = capturedYouTubeVideoURLs.first?.absoluteString.lowercased().contains("pot=") == true
            if videoHasPot {
                scheduleQuickFinalize(delayNanoseconds: 1_500_000_000)
            }
        }
        return true
    }

    private func stripStreamingRangeParams(from url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else {
            return url
        }
        let dropKeys: Set<String> = ["range", "rn", "rbuf", "ump", "srfvp", "alr"]
        components.queryItems = items.filter { !dropKeys.contains($0.name.lowercased()) }
        return components.url ?? url
    }

    private func scheduleQuickFinalize(delayNanoseconds: UInt64 = 1_800_000_000) {
        guard !finalizeScheduled else { return }
        finalizeScheduled = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard let self, !self.finished else { return }
            self.finalizeFromCaptured()
        }
    }

    private func handleYouTubePlayerResponse(_ json: [String: Any]) {
        if let details = json["videoDetails"] as? [String: Any] {
            if let t = details["title"] as? String, !t.isEmpty {
                pageTitle = t
            }
            if let a = details["author"] as? String, !a.isEmpty {
                pageAuthor = a
            }
            if let len = Double((details["lengthSeconds"] as? String) ?? ""), len > 0 {
                durationSeconds = len
            }
            if let thumbObj = details["thumbnail"] as? [String: Any],
               let thumbs = thumbObj["thumbnails"] as? [[String: Any]],
               let raw = thumbs.last?["url"] as? String,
               let url = URL(string: raw) {
                posterURL = url
            }
        }

        guard let streamingData = json["streamingData"] as? [String: Any] else { return }
        let headers: [String: String] = [
            "User-Agent": WebViewSniffer.mobileSafariUA,
            "Referer": "https://m.youtube.com/"
        ]

        var formats: [VideoFormat] = []

        // 1. adaptiveFormats (MP4 视频 + M4A 音频)
        let adaptive = (streamingData["adaptiveFormats"] as? [[String: Any]]) ?? []
        let bestAudioURL: URL? = adaptive
            .filter { item in
                let mime = (item["mimeType"] as? String)?.lowercased() ?? ""
                return mime.contains("audio/mp4") && item["url"] is String
            }
            .sorted { (($0["bitrate"] as? Int) ?? 0) > (($1["bitrate"] as? Int) ?? 0) }
            .first
            .flatMap { ($0["url"] as? String).flatMap(URL.init(string:)) }

        if let audioURL = bestAudioURL {
            var bestByHeight: [Int: [String: Any]] = [:]
            for item in adaptive {
                let mime = (item["mimeType"] as? String)?.lowercased() ?? ""
                guard mime.contains("video/mp4"), item["url"] is String,
                      let height = item["height"] as? Int, height > 0 else { continue }
                let isAppleFriendly = mime.contains("avc1") || mime.contains("hvc1")
                if let existing = bestByHeight[height] {
                    let oldMime = (existing["mimeType"] as? String)?.lowercased() ?? ""
                    let oldFriendly = oldMime.contains("avc1") || oldMime.contains("hvc1")
                    let curBr = (item["bitrate"] as? Int) ?? 0
                    let oldBr = (existing["bitrate"] as? Int) ?? 0
                    if (isAppleFriendly && !oldFriendly) || (isAppleFriendly == oldFriendly && curBr > oldBr) {
                        bestByHeight[height] = item
                    }
                } else {
                    bestByHeight[height] = item
                }
            }
            for height in bestByHeight.keys.sorted(by: >) {
                guard let item = bestByHeight[height],
                      let raw = item["url"] as? String,
                      let videoURL = URL(string: raw) else { continue }
                let itag = (item["itag"] as? Int) ?? height
                let label = (item["qualityLabel"] as? String) ?? "\(height)p"
                let size = Int64((item["contentLength"] as? String) ?? "")
                formats.append(VideoFormat(
                    id: "yt-web-adapt-\(itag)",
                    label: "\(label) MP4 (自动合并音视频)",
                    videoURL: videoURL,
                    audioURL: audioURL,
                    streamKind: .separateVideoAudio,
                    width: item["width"] as? Int,
                    height: height,
                    fileSize: size,
                    headers: headers
                ))
            }
        }

        // 2. muxed formats
        let muxed = (streamingData["formats"] as? [[String: Any]]) ?? []
        for item in muxed.sorted(by: { (($0["height"] as? Int) ?? 0) > (($1["height"] as? Int) ?? 0) }) {
            let mime = (item["mimeType"] as? String)?.lowercased() ?? ""
            guard mime.contains("video/mp4"),
                  let raw = item["url"] as? String,
                  let videoURL = URL(string: raw) else { continue }
            let height = item["height"] as? Int
            let itag = (item["itag"] as? Int) ?? 18
            let label = (item["qualityLabel"] as? String) ?? (height != nil ? "\(height!)p" : "标清")
            formats.append(VideoFormat(
                id: "yt-web-muxed-\(itag)",
                label: "\(label) MP4 (直下)",
                videoURL: videoURL,
                audioURL: nil,
                streamKind: .directMP4,
                width: item["width"] as? Int,
                height: height,
                fileSize: Int64((item["contentLength"] as? String) ?? ""),
                headers: headers
            ))
        }

        // 3. HLS
        if let hlsRaw = streamingData["hlsManifestUrl"] as? String,
           let hlsURL = URL(string: hlsRaw) {
            formats.append(VideoFormat(
                id: "yt-web-hls",
                label: "自动最佳画质 (HLS)",
                videoURL: hlsURL,
                audioURL: nil,
                streamKind: .hls,
                headers: headers
            ))
        }

        if !formats.isEmpty {
            capturedYouTubeFormats = formats
            // 不立即结束：继续等待几秒让 m.youtube.com 播放器生成带 pot= 的真实播放流或 HLS
        }
    }

    private func classifyMediaURL(_ raw: String, bitrate: Int) -> SniffedCandidate? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.hasPrefix("blob:"), !cleaned.hasPrefix("data:") else {
            return nil
        }
        guard let url = URL(string: cleaned),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }

        let lower = cleaned.lowercased()
        let host = url.host?.lowercased() ?? ""

        // 排除明显非视频资源
        if lower.contains(".jpg") || lower.contains(".jpeg") || lower.contains(".png")
            || lower.contains(".webp") || lower.contains(".css") || lower.contains(".js") {
            return nil
        }

        // 抖音视频流
        if host.contains("douyinvod.com") || host.contains("bytevcloudcdn.com") || lower.contains("/aweme/v1/play") {
            let score = lower.contains("playwm") ? 70 : 95
            return SniffedCandidate(url: url, kind: .directMP4, score: score, bitrate: bitrate)
        }

        // X / Twitter 视频流
        if host.contains("video.twimg.com") {
            if lower.contains(".mp4") {
                return SniffedCandidate(url: url, kind: .directMP4, score: 95, bitrate: bitrate)
            }
            if lower.contains(".m3u8") {
                return SniffedCandidate(url: url, kind: .hls, score: 85, bitrate: bitrate)
            }
        }

        // YouTube 视频流
        if host.contains("googlevideo.com") {
            if lower.contains("mime=video") || lower.contains("videoplayback") {
                return SniffedCandidate(url: url, kind: .directMP4, score: 85, bitrate: bitrate)
            }
        }

        // 通用 MP4 / M3U8
        if lower.contains(".mp4") {
            return SniffedCandidate(url: url, kind: .directMP4, score: 80, bitrate: bitrate)
        }
        if lower.contains(".m3u8") {
            return SniffedCandidate(url: url, kind: .hls, score: 75, bitrate: bitrate)
        }

        return nil
    }

    private func finalizeFromCaptured() {
        let cleanTitle = (pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "\(platform.displayName)视频"

        // YouTube：优先组装带 pot= 的实时播放流 / HLS，其次再回退到 ytInitialPlayerResponse
        if platform == .youtube {
            let ytHeaders: [String: String] = [
                "User-Agent": WebViewSniffer.mobileSafariUA,
                "Origin": "https://m.youtube.com",
                "Referer": "https://m.youtube.com/"
            ]
            var ytFormats: [VideoFormat] = []

            // 1. 已捕获的 HLS（通常自带有效鉴权，最稳不易 403）
            for (idx, hlsURL) in capturedYouTubeHLSURLs.prefix(2).enumerated() {
                ytFormats.append(VideoFormat(
                    id: "yt-sniff-hls-\(idx)",
                    label: idx == 0 ? "自动最佳画质 (HLS)" : "备选 HLS #\(idx + 1)",
                    videoURL: hlsURL,
                    audioURL: nil,
                    streamKind: .hls,
                    headers: ytHeaders
                ))
            }

            // 2. 已捕获的带 pot= 分离音视频流
            if let bestAudio = capturedYouTubeAudioURLs.first {
                for (idx, videoURL) in capturedYouTubeVideoURLs.prefix(3).enumerated() {
                    ytFormats.append(VideoFormat(
                        id: "yt-sniff-av-\(idx)",
                        label: idx == 0 ? "高清 MP4 (自动合并音视频)" : "备选画质 #\(idx + 1) (自动合并)",
                        videoURL: videoURL,
                        audioURL: bestAudio,
                        streamKind: .separateVideoAudio,
                        headers: ytHeaders
                    ))
                }
            }

            // 3. 已捕获的 muxed MP4
            for (idx, item) in capturedCandidates.sorted(by: { $0.score > $1.score }).prefix(2).enumerated() {
                ytFormats.append(VideoFormat(
                    id: "yt-sniff-muxed-\(idx)",
                    label: "MP4 直下",
                    videoURL: item.url,
                    audioURL: nil,
                    streamKind: item.kind,
                    headers: ytHeaders
                ))
            }

            // 4. 兜底合并 ytInitialPlayerResponse 提取出的格式（由 YouTubeParser 探活过滤 403）
            for f in capturedYouTubeFormats where !ytFormats.contains(where: { $0.videoURL == f.videoURL }) {
                ytFormats.append(f)
            }

            if !ytFormats.isEmpty {
                let parsed = ParsedVideo(
                    sourceURL: targetURL,
                    platform: platform,
                    title: cleanTitle,
                    author: pageAuthor,
                    thumbnailURL: posterURL,
                    duration: durationSeconds,
                    formats: ytFormats
                )
                complete(with: .success(parsed))
                return
            }
        }

        // 优先使用 YouTube 页面内提取的结构化流
        if !capturedYouTubeFormats.isEmpty {
            let parsed = ParsedVideo(
                sourceURL: targetURL,
                platform: platform,
                title: cleanTitle,
                author: pageAuthor,
                thumbnailURL: posterURL,
                duration: durationSeconds,
                formats: capturedYouTubeFormats
            )
            complete(with: .success(parsed))
            return
        }

        // 如果未捕获到视频但捕获到 X 图集
        if capturedCandidates.isEmpty && !capturedImages.isEmpty {
            let format = VideoFormat(
                id: "sniff-images",
                label: "原图 (\(capturedImages.count) 张)",
                videoURL: capturedImages[0],
                imageURLs: capturedImages,
                streamKind: .imageSet,
                headers: ["User-Agent": WebViewSniffer.mobileSafariUA]
            )
            let parsed = ParsedVideo(
                sourceURL: targetURL,
                platform: platform,
                mediaType: .images,
                title: cleanTitle,
                author: pageAuthor,
                thumbnailURL: capturedImages.first,
                duration: nil,
                formats: [format]
            )
            complete(with: .success(parsed))
            return
        }

        guard !capturedCandidates.isEmpty else {
            if platform == .x || platform == .youtube {
                complete(with: .failure(ParserError.loginOrCaptchaRequired(
                    platform,
                    "未在页面中捕获到视频流。请点击右上角「账号登录」登录对应平台后再重试。"
                )))
            } else {
                complete(with: .failure(ParserError.noVideoFound(
                    "未在页面中捕获到视频流，请检查链接是否有效或点击重新解析。"
                )))
            }
            return
        }

        let sorted = capturedCandidates.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.bitrate > $1.bitrate
        }
        var headers: [String: String] = [
            "User-Agent": WebViewSniffer.mobileSafariUA,
            "Referer": targetURL.absoluteString
        ]
        if platform == .douyin {
            headers["Referer"] = "https://www.douyin.com/"
        } else if platform == .x {
            headers["Referer"] = "https://x.com/"
        }

        let formats: [VideoFormat] = sorted.prefix(5).enumerated().map { index, item in
            let suffix = item.kind == .hls ? "HLS 流" : "MP4 直链"
            let brText = item.bitrate > 0 ? " \(item.bitrate / 1000) kbps" : ""
            let label = index == 0 ? "默认推荐 (\(suffix)\(brText))" : "备选流 #\(index + 1) (\(suffix)\(brText))"
            return VideoFormat(
                id: "sniff-\(index)",
                label: label,
                videoURL: item.url,
                audioURL: nil,
                streamKind: item.kind,
                width: nil,
                height: nil,
                fileSize: nil,
                headers: headers
            )
        }

        let parsed = ParsedVideo(
            sourceURL: targetURL,
            platform: platform,
            title: cleanTitle,
            author: pageAuthor,
            thumbnailURL: posterURL,
            duration: durationSeconds,
            formats: formats
        )
        complete(with: .success(parsed))
    }

    private func complete(with result: Result<ParsedVideo, Error>) {
        guard !finished else { return }
        finished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "mediaSniffer")
        webView?.removeFromSuperview()
        webView = nil
        continuation?.resume(with: result)
        continuation = nil
    }

    private static let hookScript = """
    (function() {
      function post(payload) {
        try {
          window.webkit.messageHandlers.mediaSniffer.postMessage(payload);
        } catch (e) {}
      }
      function report(url, extra) {
        if (!url || typeof url !== 'string') return;
        post(Object.assign({ url: url, title: document.title || '' }, extra || {}));
      }
      function extractXGraphQLMedia(obj) {
        if (!obj || typeof obj !== 'object') return;
        try {
          const stack = [obj];
          const images = [];
          while (stack.length > 0) {
            const cur = stack.pop();
            if (!cur || typeof cur !== 'object') continue;
            if (cur.video_info && Array.isArray(cur.video_info.variants)) {
              const dur = cur.video_info.duration_millis ? cur.video_info.duration_millis / 1000 : 0;
              cur.video_info.variants.forEach(function(v) {
                if (v && v.url) {
                  report(v.url, { bitrate: v.bitrate || 0, duration: dur });
                }
              });
            }
            if (cur.type === 'photo' && typeof cur.media_url_https === 'string') {
              images.push(cur.media_url_https);
            }
            if (Array.isArray(cur)) {
              for (let i = 0; i < cur.length; i++) stack.push(cur[i]);
            } else {
              for (const k in cur) {
                if (Object.prototype.hasOwnProperty.call(cur, k)) {
                  const val = cur[k];
                  if (val && typeof val === 'object') stack.push(val);
                }
              }
            }
          }
          if (images.length > 0) {
            post({ imageURLs: images, title: document.title || '' });
          }
        } catch (e) {}
      }
      const origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function(input, init) {
          const url = typeof input === 'string' ? input : (input && input.url) || '';
          try { if (url) report(url); } catch (e) {}
          const promise = origFetch.apply(this, arguments);
          try {
            if (url.indexOf('/youtubei/v1/player') !== -1) {
              promise.then(function(res) {
                res.clone().json().then(function(json) {
                  if (json && json.streamingData) {
                    post({ ytPlayerResponse: json });
                  }
                }).catch(function(){});
              }).catch(function(){});
            } else if (url.indexOf('/graphql/') !== -1 && (url.indexOf('Tweet') !== -1 || url.indexOf('Focal') !== -1)) {
              promise.then(function(res) {
                res.clone().json().then(function(json) {
                  extractXGraphQLMedia(json);
                }).catch(function(){});
              }).catch(function(){});
            }
          } catch (e) {}
          return promise;
        };
      }
      const origOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(method, url) {
        this._vdUrl = typeof url === 'string' ? url : '';
        try { if (this._vdUrl) report(this._vdUrl); } catch (e) {}
        return origOpen.apply(this, arguments);
      };
      const origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function() {
        this.addEventListener('load', function() {
          try {
            const u = this._vdUrl || '';
            if (u.indexOf('/graphql/') !== -1 && (u.indexOf('Tweet') !== -1 || u.indexOf('Focal') !== -1)) {
              const json = JSON.parse(this.responseText);
              extractXGraphQLMedia(json);
            } else if (u.indexOf('/youtubei/v1/player') !== -1) {
              const json = JSON.parse(this.responseText);
              if (json && json.streamingData) {
                post({ ytPlayerResponse: json });
              }
            }
          } catch (e) {}
        });
        return origSend.apply(this, arguments);
      };
      function scanVideos() {
        if (window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.streamingData) {
          post({ ytPlayerResponse: window.ytInitialPlayerResponse });
        }
        const videos = document.querySelectorAll('video');
        videos.forEach(function(v) {
          const extra = { poster: v.poster || '', duration: isFinite(v.duration) ? v.duration : 0 };
          if (v.currentSrc) report(v.currentSrc, extra);
          if (v.src) report(v.src, extra);
          v.querySelectorAll('source').forEach(function(s) {
            if (s.src) report(s.src, extra);
          });
        });
      }
      setInterval(scanVideos, 1200);
    })();
    """

    private static let scanDomScript = """
    (function() {
      if (window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.streamingData) {
        try {
          window.webkit.messageHandlers.mediaSniffer.postMessage({ ytPlayerResponse: window.ytInitialPlayerResponse });
        } catch (e) {}
      }
      const videos = document.querySelectorAll('video');
      videos.forEach(function(v) {
        try { v.muted = true; v.play().catch(function(){}); } catch (e) {}
        const extra = { poster: v.poster || '', duration: isFinite(v.duration) ? v.duration : 0, title: document.title || '' };
        if (v.currentSrc) window.webkit.messageHandlers.mediaSniffer.postMessage(Object.assign({ url: v.currentSrc }, extra));
        if (v.src) window.webkit.messageHandlers.mediaSniffer.postMessage(Object.assign({ url: v.src }, extra));
        v.querySelectorAll('source').forEach(function(s) {
          if (s.src) window.webkit.messageHandlers.mediaSniffer.postMessage(Object.assign({ url: s.src }, extra));
        });
      });
      // 触发移动端 YouTube 播放按钮，促使播放器生成带 pot= 的真实视频流
      const playSelectors = ['.ytp-large-play-button', '.player-control-play-pause-icon', 'button[aria-label*="Play"]', 'button[aria-label*="播放"]'];
      playSelectors.forEach(function(sel) {
        try {
          const btn = document.querySelector(sel);
          if (btn) btn.click();
        } catch (e) {}
      });
    })();
    """
}
