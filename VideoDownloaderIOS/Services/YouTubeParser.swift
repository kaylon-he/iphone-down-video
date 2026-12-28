import CryptoKit
import Foundation

/// YouTube 纯客户端解析器：
/// 1. 匿名客户端（ANDROID_VR / IOS）不携带网页 Cookie，避免触发风控误判
/// 2. 登录态客户端（TVHTML5）携带完整 Cookie + SAPISIDHASH 鉴权头，真正复用内置浏览器登录态
/// 3. 若仍触发风控/验证，降级到内置 WKWebView 直接从已登录的 m.youtube.com 页面提取 ytInitialPlayerResponse 与视频流
enum YouTubeParser {
    private static let playerEndpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!

    private struct ClientProfile {
        let name: String
        let clientName: String
        let clientVersion: String
        let clientHeaderID: String
        let userAgent: String
        let supportsWebCookies: Bool
        let extraContext: [String: Any]
    }

    private static let tvHTML5Profile = ClientProfile(
        name: "TVHTML5",
        clientName: "TVHTML5",
        clientVersion: "7.20250212.16.00",
        clientHeaderID: "7",
        userAgent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version",
        supportsWebCookies: true,
        extraContext: [
            "hl": "zh-CN",
            "gl": "US"
        ]
    )

    private static let androidVRProfile = ClientProfile(
        name: "ANDROID_VR",
        clientName: "ANDROID_VR",
        clientVersion: "1.65.10",
        clientHeaderID: "28",
        userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
        supportsWebCookies: false,
        extraContext: [
            "deviceMake": "Oculus",
            "deviceModel": "Quest 3",
            "osName": "Android",
            "osVersion": "12L",
            "androidSdkVersion": 32,
            "hl": "zh-CN",
            "gl": "US"
        ]
    )

    private static let iosProfile = ClientProfile(
        name: "IOS",
        clientName: "IOS",
        clientVersion: "20.10.4",
        clientHeaderID: "5",
        userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_1 like Mac OS X;)",
        supportsWebCookies: false,
        extraContext: [
            "deviceMake": "Apple",
            "deviceModel": "iPhone16,2",
            "osName": "iPhone",
            "osVersion": "18.3.1.22D72",
            "hl": "zh-CN",
            "gl": "US"
        ]
    )

    static func parse(url: URL) async throws -> ParsedVideo {
        guard let videoID = extractVideoID(from: url) else {
            throw ParserError.invalidURL
        }

        // ANDROID_VR 返回的直链通常免 PO Token 且不易 403，无论是否登录都优先尝试；
        // 其次尝试带登录态鉴权的 TVHTML5 与 IOS 客户端，并做 1 字节探活过滤会返回 403 的流。
        let orderedProfiles: [ClientProfile] = [androidVRProfile, tvHTML5Profile, iosProfile]

        var lastError: Error?
        for profile in orderedProfiles {
            do {
                let parsed = try await fetchViaInnerTube(videoID: videoID, sourceURL: url, profile: profile)
                let verified = await filterPlayableFormats(in: parsed)
                if !verified.formats.isEmpty {
                    return verified
                }
                lastError = ParserError.networkFailed("YouTube 视频流返回 403，正在尝试其他线路")
            } catch {
                lastError = error
            }
        }

        // InnerTube 均失败或全部 403 时，降级到内置 WKWebView 嗅探（共享已登录的 Google/YouTube Cookie）
        let mobileURL = URL(string: "https://m.youtube.com/watch?v=\(videoID)") ?? url
        do {
            let sniffed = try await WebViewSniffer.shared.sniff(url: mobileURL, platform: .youtube, timeoutSeconds: 24)
            let verified = await filterPlayableFormats(in: sniffed)
            if !verified.formats.isEmpty {
                return verified
            }
            throw ParserError.networkFailed("YouTube 视频流均返回 403（当前节点或签名受限），请点击重新解析重试")
        } catch {
            throw error
        }
    }

    /// 对解析出的 YouTube 视频流做轻量探活（Range: bytes=0-0），过滤掉会返回 HTTP 403 的流，
    /// 保留真正可下载的直链或 HLS 清单。
    private static func filterPlayableFormats(in parsed: ParsedVideo) async -> ParsedVideo {
        guard !parsed.formats.isEmpty else { return parsed }

        var playable: [VideoFormat] = []
        var probedHostsAndKinds: [String: Bool] = [:]

        for format in parsed.formats {
            switch format.streamKind {
            case .hls:
                if await probeStreamURL(format.videoURL, headers: format.headers, isHLS: true) {
                    playable.append(format)
                }
            case .directMP4, .separateVideoAudio:
                let hasPot = format.videoURL.absoluteString.lowercased().contains("pot=")
                let cacheKey = "\(format.streamKind.rawValue)|\(hasPot)|\(format.headers["User-Agent"] ?? "")"
                let ok: Bool
                if let cached = probedHostsAndKinds[cacheKey] {
                    ok = cached
                } else {
                    let videoOK = await probeStreamURL(format.videoURL, headers: format.headers, isHLS: false)
                    if videoOK, let audioURL = format.audioURL {
                        ok = await probeStreamURL(audioURL, headers: format.headers, isHLS: false)
                    } else {
                        ok = videoOK
                    }
                    probedHostsAndKinds[cacheKey] = ok
                }
                if ok {
                    playable.append(format)
                }
            case .imageSet:
                playable.append(format)
            }
        }

        return ParsedVideo(
            sourceURL: parsed.sourceURL,
            platform: parsed.platform,
            mediaType: parsed.mediaType,
            title: parsed.title,
            author: parsed.author,
            thumbnailURL: parsed.thumbnailURL,
            duration: parsed.duration,
            formats: playable
        )
    }

    private static func probeStreamURL(_ url: URL, headers: [String: String], isHLS: Bool) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if !isHLS {
            request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                return (200..<400).contains(http.statusCode)
            }
            return false
        } catch {
            return false
        }
    }

    private static func fetchViaInnerTube(
        videoID: String,
        sourceURL: URL,
        profile: ClientProfile
    ) async throws -> ParsedVideo {
        var clientDict: [String: Any] = [
            "clientName": profile.clientName,
            "clientVersion": profile.clientVersion
        ]
        for (k, v) in profile.extraContext {
            clientDict[k] = v
        }

        let body: [String: Any] = [
            "videoId": videoID,
            "context": [
                "client": clientDict
            ],
            "contentCheckOk": true,
            "racyCheckOk": true
        ]

        var request = URLRequest(url: playerEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue(profile.clientHeaderID, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(profile.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.timeoutInterval = 18

        // 仅对支持网页登录态的客户端附加 Cookie + SAPISIDHASH，避免移动端客户端因携带网页 Cookie 被拒绝
        if profile.supportsWebCookies,
           let cookie = await WebViewSniffer.shared.cookieHeader(for: playerEndpoint) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
            let primarySapisid = await WebViewSniffer.shared.cookieValue(
                named: "SAPISID",
                forDomains: ["youtube.com", "google.com"]
            )
            let fallbackSapisid: String?
            if primarySapisid == nil {
                fallbackSapisid = await WebViewSniffer.shared.cookieValue(
                    named: "__Secure-3PAPISID",
                    forDomains: ["youtube.com", "google.com"]
                )
            } else {
                fallbackSapisid = nil
            }
            if let sapisid = primarySapisid ?? fallbackSapisid {
                let authHeader = computeSAPISIDHash(sapisid: sapisid, origin: "https://www.youtube.com")
                request.setValue(authHeader, forHTTPHeaderField: "Authorization")
                request.setValue("https://www.youtube.com", forHTTPHeaderField: "X-Origin")
                request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ParserError.networkFailed("YouTube 接口返回异常状态码")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParserError.noVideoFound("无法解析 YouTube 响应")
        }

        if let playability = json["playabilityStatus"] as? [String: Any],
           let status = playability["status"] as? String,
           status != "OK" {
            let reason = (playability["reason"] as? String) ?? "视频不可用或需要登录验证"
            if reason.localizedCaseInsensitiveContains("sign in") || reason.localizedCaseInsensitiveContains("bot") {
                throw ParserError.loginOrCaptchaRequired(.youtube, reason)
            }
            throw ParserError.noVideoFound("YouTube 无法播放：\(reason)")
        }

        let details = json["videoDetails"] as? [String: Any]
        let title = (details?["title"] as? String) ?? "YouTube 视频 \(videoID)"
        let author = details?["author"] as? String
        let duration = Double((details?["lengthSeconds"] as? String) ?? "")

        var thumbnailURL: URL?
        if let thumbObj = details?["thumbnail"] as? [String: Any],
           let thumbs = thumbObj["thumbnails"] as? [[String: Any]],
           let lastThumb = thumbs.last,
           let raw = lastThumb["url"] as? String {
            thumbnailURL = URL(string: raw)
        }

        guard let streamingData = json["streamingData"] as? [String: Any] else {
            throw ParserError.noVideoFound("YouTube 未返回可用视频流")
        }

        let downloadHeaders: [String: String] = [
            "User-Agent": profile.userAgent
        ]

        var resultFormats: [VideoFormat] = []

        // 1. 解析 adaptiveFormats：选出最高码率 AAC M4A 音频 + 各分辨率 H.264/HEVC MP4 视频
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
            let mp4Videos = adaptive.filter { item in
                let mime = (item["mimeType"] as? String)?.lowercased() ?? ""
                return mime.contains("video/mp4") && item["url"] is String
            }
            // 按分辨率去重，优先保留 H.264 (avc1) / HEVC (hvc1) 以便直接写入 iOS 相册
            var bestByHeight: [Int: [String: Any]] = [:]
            for item in mp4Videos {
                guard let height = item["height"] as? Int, height > 0 else { continue }
                let mime = (item["mimeType"] as? String)?.lowercased() ?? ""
                let isAppleFriendly = mime.contains("avc1") || mime.contains("hvc1")
                if let existing = bestByHeight[height] {
                    let existingMime = (existing["mimeType"] as? String)?.lowercased() ?? ""
                    let existingFriendly = existingMime.contains("avc1") || existingMime.contains("hvc1")
                    let curBitrate = (item["bitrate"] as? Int) ?? 0
                    let oldBitrate = (existing["bitrate"] as? Int) ?? 0
                    if (isAppleFriendly && !existingFriendly) || (isAppleFriendly == existingFriendly && curBitrate > oldBitrate) {
                        bestByHeight[height] = item
                    }
                } else {
                    bestByHeight[height] = item
                }
            }

            for height in bestByHeight.keys.sorted(by: >) {
                guard let item = bestByHeight[height],
                      let rawURL = item["url"] as? String,
                      let videoURL = URL(string: rawURL) else { continue }
                let width = item["width"] as? Int
                let itag = (item["itag"] as? Int) ?? height
                let size = Int64((item["contentLength"] as? String) ?? "")
                let qualityLabel = (item["qualityLabel"] as? String) ?? "\(height)p"
                resultFormats.append(VideoFormat(
                    id: "yt-adapt-\(itag)",
                    label: "\(qualityLabel) MP4 (自动合并音视频)",
                    videoURL: videoURL,
                    audioURL: audioURL,
                    streamKind: .separateVideoAudio,
                    width: width,
                    height: height,
                    fileSize: size,
                    headers: downloadHeaders
                ))
            }
        }

        // 2. 解析 muxed formats（单文件音视频合一 MP4，直下无需合并）
        let muxed = (streamingData["formats"] as? [[String: Any]]) ?? []
        for item in muxed.sorted(by: { (($0["height"] as? Int) ?? 0) > (($1["height"] as? Int) ?? 0) }) {
            let mime = (item["mimeType"] as? String)?.lowercased() ?? ""
            guard mime.contains("video/mp4"),
                  let rawURL = item["url"] as? String,
                  let videoURL = URL(string: rawURL) else { continue }
            let height = item["height"] as? Int
            let width = item["width"] as? Int
            let itag = (item["itag"] as? Int) ?? 18
            let qualityLabel = (item["qualityLabel"] as? String) ?? (height != nil ? "\(height!)p" : "标清")
            let size = Int64((item["contentLength"] as? String) ?? "")
            resultFormats.append(VideoFormat(
                id: "yt-muxed-\(itag)",
                label: "\(qualityLabel) MP4 (直下)",
                videoURL: videoURL,
                audioURL: nil,
                streamKind: .directMP4,
                width: width,
                height: height,
                fileSize: size,
                headers: downloadHeaders
            ))
        }

        // 3. HLS 清单兜底
        if let hlsRaw = streamingData["hlsManifestUrl"] as? String,
           let hlsURL = URL(string: hlsRaw) {
            resultFormats.append(VideoFormat(
                id: "yt-hls",
                label: "自动最佳画质 (HLS)",
                videoURL: hlsURL,
                audioURL: nil,
                streamKind: .hls,
                width: nil,
                height: nil,
                fileSize: nil,
                headers: downloadHeaders
            ))
        }

        guard !resultFormats.isEmpty else {
            throw ParserError.noVideoFound("YouTube 未提供可直接下载的 MP4/HLS 流")
        }

        return ParsedVideo(
            sourceURL: sourceURL,
            platform: .youtube,
            title: title,
            author: author,
            thumbnailURL: thumbnailURL,
            duration: duration,
            formats: resultFormats
        )
    }

    static func extractVideoID(from url: URL) -> String? {
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let v = components.queryItems?.first(where: { $0.name == "v" })?.value,
           v.count == 11 {
            return v
        }

        let host = url.host?.lowercased() ?? ""
        let pathParts = url.pathComponents.filter { $0 != "/" }

        if (host == "youtu.be" || host.hasSuffix(".youtu.be")), let first = pathParts.first, first.count == 11 {
            return first
        }

        if pathParts.count >= 2, ["shorts", "embed", "live", "v"].contains(pathParts[0].lowercased()) {
            let id = pathParts[1]
            if id.count == 11 { return id }
        }

        return nil
    }

    private static func computeSAPISIDHash(sapisid: String, origin: String) -> String {
        let timestamp = Int(Date().timeIntervalSince1970)
        let input = "\(timestamp) \(sapisid) \(origin)"
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(timestamp)_\(hex)"
    }
}
