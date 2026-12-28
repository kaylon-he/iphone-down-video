import Foundation

/// X / Twitter 纯客户端解析器：
/// 1. 解析 t.co 短链并提取 Tweet ID
/// 2. 依次尝试 FxTwitter / VxTwitter / Twitter Syndication 公开接口获取高清 MP4 直链
/// 3. 遇到受限/需登录推文时，自动降级到内置 WKWebView 嗅探（共享登录态）
enum XParser {
    private static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    static func parse(url: URL) async throws -> ParsedVideo {
        let resolvedURL: URL
        if url.host?.lowercased() == "t.co" {
            resolvedURL = (try? await resolveRedirect(url: url)) ?? url
        } else {
            resolvedURL = url
        }

        let normalizedURL = normalizeToXHost(resolvedURL)

        guard let tweetID = extractTweetID(from: normalizedURL) else {
            return try await WebViewSniffer.shared.sniff(url: normalizedURL, platform: .x, timeoutSeconds: 20)
        }

        if let parsed = try? await fetchViaFxTwitter(tweetID: tweetID, sourceURL: url) {
            return parsed
        }
        if let parsed = try? await fetchViaVxTwitter(tweetID: tweetID, sourceURL: url) {
            return parsed
        }
        if let parsed = try? await fetchViaSyndication(tweetID: tweetID, sourceURL: url) {
            return parsed
        }

        return try await WebViewSniffer.shared.sniff(url: normalizedURL, platform: .x, timeoutSeconds: 24)
    }

    /// 统一将 twitter.com / mobile.twitter.com / mobile.x.com 规范化为 x.com，
    /// 确保复用用户在内置浏览器登录 x.com 保存的 Cookie。
    private static func normalizeToXHost(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased() else {
            return url
        }
        if host == "twitter.com" || host == "www.twitter.com"
            || host == "mobile.twitter.com" || host == "mobile.x.com" {
            components.host = "x.com"
            return components.url ?? url
        }
        return url
    }

    private static func fetchViaFxTwitter(tweetID: String, sourceURL: URL) async throws -> ParsedVideo {
        guard let apiURL = URL(string: "https://api.fxtwitter.com/status/\(tweetID)") else {
            throw ParserError.invalidURL
        }
        var request = URLRequest(url: apiURL)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tweet = json["tweet"] as? [String: Any] else {
            throw ParserError.noVideoFound("FxTwitter 未返回推文数据")
        }

        let text = (tweet["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = (tweet["author"] as? [String: Any])?["name"] as? String

        guard let media = tweet["media"] as? [String: Any] else {
            throw ParserError.noVideoFound("该推文不包含视频或图片")
        }

        let title = (text?.isEmpty == false ? String(text!.prefix(80)) : "X 作品 \(tweetID)")

        // 若无视频但有图片，支持解析 X 图集
        let videos = (media["videos"] as? [[String: Any]]) ?? []
        if videos.isEmpty, let photos = media["photos"] as? [[String: Any]], !photos.isEmpty {
            let photoURLs: [URL] = photos.compactMap { item in
                guard let raw = item["url"] as? String else { return nil }
                return URL(string: raw)
            }
            if !photoURLs.isEmpty {
                let format = VideoFormat(
                    id: "x-fx-photos",
                    label: "原图 (\(photoURLs.count) 张)",
                    videoURL: photoURLs[0],
                    imageURLs: photoURLs,
                    streamKind: .imageSet,
                    headers: ["User-Agent": mobileUA]
                )
                return ParsedVideo(
                    sourceURL: sourceURL,
                    platform: .x,
                    mediaType: .images,
                    title: title,
                    author: author,
                    thumbnailURL: photoURLs.first,
                    duration: nil,
                    formats: [format]
                )
            }
        }

        guard let firstVideo = videos.first else {
            throw ParserError.noVideoFound("该推文不包含视频或图片")
        }

        let thumbnailURL = (firstVideo["thumbnail_url"] as? String).flatMap(URL.init(string:))
        let duration = firstVideo["duration"] as? Double

        var formats: [VideoFormat] = []
        var seen = Set<String>()

        if let variants = firstVideo["variants"] as? [[String: Any]] {
            let mp4s = variants
                .filter { (($0["content_type"] as? String) ?? "").contains("mp4") }
                .sorted { (($0["bitrate"] as? Int) ?? 0) > (($1["bitrate"] as? Int) ?? 0) }

            for (idx, variant) in mp4s.enumerated() {
                guard let rawURL = variant["url"] as? String,
                      let videoURL = URL(string: rawURL),
                      seen.insert(rawURL).inserted else { continue }
                let bitrate = (variant["bitrate"] as? Int) ?? 0
                let label: String
                if idx == 0 {
                    label = bitrate > 0 ? "最高画质 MP4 (\(bitrate / 1000) kbps)" : "最高画质 MP4"
                } else {
                    label = bitrate > 0 ? "备选画质 MP4 (\(bitrate / 1000) kbps)" : "备选画质 #\(idx + 1)"
                }
                formats.append(VideoFormat(
                    id: "x-fx-\(idx)",
                    label: label,
                    videoURL: videoURL,
                    audioURL: nil,
                    streamKind: .directMP4,
                    width: firstVideo["width"] as? Int,
                    height: firstVideo["height"] as? Int,
                    fileSize: nil,
                    headers: ["User-Agent": mobileUA]
                ))
            }
        }

        if formats.isEmpty,
           let rawURL = firstVideo["url"] as? String,
           let videoURL = URL(string: rawURL) {
            formats.append(VideoFormat(
                id: "x-fx-default",
                label: "默认高清 MP4",
                videoURL: videoURL,
                audioURL: nil,
                streamKind: .directMP4,
                width: firstVideo["width"] as? Int,
                height: firstVideo["height"] as? Int,
                fileSize: nil,
                headers: ["User-Agent": mobileUA]
            ))
        }

        guard !formats.isEmpty else {
            throw ParserError.noVideoFound("未找到可下载的 X 视频流")
        }

        return ParsedVideo(
            sourceURL: sourceURL,
            platform: .x,
            title: title,
            author: author,
            thumbnailURL: thumbnailURL,
            duration: duration,
            formats: formats
        )
    }

    private static func fetchViaVxTwitter(tweetID: String, sourceURL: URL) async throws -> ParsedVideo {
        guard let apiURL = URL(string: "https://api.vxtwitter.com/Twitter/status/\(tweetID)") else {
            throw ParserError.invalidURL
        }
        var request = URLRequest(url: apiURL)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mediaExtended = json["media_extended"] as? [[String: Any]] else {
            throw ParserError.noVideoFound("VxTwitter 未返回媒体")
        }

        let videos = mediaExtended.filter {
            let type = ($0["type"] as? String)?.lowercased() ?? ""
            return type == "video" || type == "gif"
        }
        let text = (json["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = json["user_name"] as? String

        if videos.isEmpty {
            let imageURLs: [URL] = mediaExtended.compactMap { item in
                let type = (item["type"] as? String)?.lowercased() ?? ""
                guard type == "image", let raw = item["url"] as? String else { return nil }
                return URL(string: raw)
            }
            if !imageURLs.isEmpty {
                let format = VideoFormat(
                    id: "x-vx-photos",
                    label: "原图 (\(imageURLs.count) 张)",
                    videoURL: imageURLs[0],
                    imageURLs: imageURLs,
                    streamKind: .imageSet,
                    headers: ["User-Agent": mobileUA]
                )
                return ParsedVideo(
                    sourceURL: sourceURL,
                    platform: .x,
                    mediaType: .images,
                    title: (text?.isEmpty == false ? String(text!.prefix(80)) : "X 图片 \(tweetID)"),
                    author: author,
                    thumbnailURL: imageURLs.first,
                    duration: nil,
                    formats: [format]
                )
            }
        }

        guard let first = videos.first,
              let rawURL = first["url"] as? String,
              let videoURL = URL(string: rawURL) else {
            throw ParserError.noVideoFound("该推文不包含视频或图片")
        }

        let thumbnailURL = (first["thumbnail_url"] as? String).flatMap(URL.init(string:))
        let durationMs = (first["duration_millis"] as? Double) ?? 0

        let format = VideoFormat(
            id: "x-vx-0",
            label: "默认高清 MP4",
            videoURL: videoURL,
            audioURL: nil,
            streamKind: .directMP4,
            width: (first["size"] as? [String: Any])?["width"] as? Int,
            height: (first["size"] as? [String: Any])?["height"] as? Int,
            fileSize: nil,
            headers: ["User-Agent": mobileUA]
        )

        return ParsedVideo(
            sourceURL: sourceURL,
            platform: .x,
            title: (text?.isEmpty == false ? String(text!.prefix(80)) : "X 视频 \(tweetID)"),
            author: author,
            thumbnailURL: thumbnailURL,
            duration: durationMs > 0 ? durationMs / 1000.0 : nil,
            formats: [format]
        )
    }

    private static func fetchViaSyndication(tweetID: String, sourceURL: URL) async throws -> ParsedVideo {
        let token = computeSyndicationToken(tweetID: tweetID)
        guard let apiURL = URL(string: "https://cdn.syndication.twimg.com/tweet-result?id=\(tweetID)&lang=en&token=\(token)") else {
            throw ParserError.invalidURL
        }
        var request = URLRequest(url: apiURL)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mediaDetails = json["mediaDetails"] as? [[String: Any]],
              let firstVideo = mediaDetails.first(where: { $0["video_info"] != nil }),
              let videoInfo = firstVideo["video_info"] as? [String: Any],
              let variants = videoInfo["variants"] as? [[String: Any]] else {
            throw ParserError.noVideoFound("Syndication 接口未找到视频")
        }

        let mp4s = variants
            .filter { (($0["content_type"] as? String) ?? "").contains("mp4") }
            .sorted { (($0["bitrate"] as? Int) ?? 0) > (($1["bitrate"] as? Int) ?? 0) }

        let formats: [VideoFormat] = mp4s.enumerated().compactMap { idx, variant in
            guard let raw = variant["url"] as? String, let videoURL = URL(string: raw) else { return nil }
            let bitrate = (variant["bitrate"] as? Int) ?? 0
            return VideoFormat(
                id: "x-syn-\(idx)",
                label: idx == 0 ? "最高画质 MP4" : "备选画质 (\(bitrate / 1000) kbps)",
                videoURL: videoURL,
                audioURL: nil,
                streamKind: .directMP4,
                width: nil,
                height: nil,
                fileSize: nil,
                headers: ["User-Agent": mobileUA]
            )
        }

        guard !formats.isEmpty else {
            throw ParserError.noVideoFound("未找到 MP4 视频流")
        }

        let text = (json["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = (json["user"] as? [String: Any])?["name"] as? String
        let thumb = (firstVideo["media_url_https"] as? String).flatMap(URL.init(string:))
        let durationMs = (videoInfo["duration_millis"] as? Double) ?? 0

        return ParsedVideo(
            sourceURL: sourceURL,
            platform: .x,
            title: (text?.isEmpty == false ? String(text!.prefix(80)) : "X 视频 \(tweetID)"),
            author: author,
            thumbnailURL: thumb,
            duration: durationMs > 0 ? durationMs / 1000.0 : nil,
            formats: formats
        )
    }

    private static func resolveRedirect(url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10
        let (_, response) = try await URLSession.shared.data(for: request)
        return response.url ?? url
    }

    static func extractTweetID(from url: URL) -> String? {
        let str = url.absoluteString
        let pattern = #"/status(?:es)?/(\d{10,25})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: str, range: NSRange(str.startIndex..<str.endIndex, in: str)),
              let range = Range(match.range(at: 1), in: str) else {
            return nil
        }
        return String(str[range])
    }

    private static func computeSyndicationToken(tweetID: String) -> String {
        guard let idNum = Double(tweetID) else { return "0" }
        let value = (idNum / 1e15) * Double.pi
        return String(format: "%.6f", value).replacingOccurrences(of: ".", with: "")
    }
}
