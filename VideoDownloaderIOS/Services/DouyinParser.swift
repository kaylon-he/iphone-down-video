import Foundation

/// 抖音纯客户端解析器：
/// 1. 跟随 v.douyin.com 短链重定向拿到 aweme_id
/// 2. 请求移动端分享页 iesdouyin.com/share/video/<id>/，从 window._ROUTER_DATA 提取无水印视频地址
/// 3. 若触发风控/登录墙，自动降级到内置 WKWebView 媒体嗅探
enum DouyinParser {
    private static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    static func parse(url: URL) async throws -> ParsedVideo {
        do {
            return try await parseViaSharePage(url: url)
        } catch let shareError {
            // 降级到内置 WKWebView 嗅探
            do {
                return try await WebViewSniffer.shared.sniff(url: url, platform: .douyin, timeoutSeconds: 20)
            } catch {
                // 抖音正常不需要登录，嗅探也失败时返回真实解析失败提示，避免误导用户去登录抖音
                if case ParserError.cancelled = error {
                    throw error
                }
                throw ParserError.noVideoFound("未能解析该抖音作品（\(shareError.localizedDescription)），请检查链接是否有效或点击重新解析")
            }
        }
    }

    private static func parseViaSharePage(url: URL) async throws -> ParsedVideo {
        let resolvedURL = try await resolveRedirect(url: url)
        guard let awemeId = extractAwemeID(from: resolvedURL) else {
            throw ParserError.noVideoFound("未能从抖音链接中提取作品 ID")
        }

        let resolvedStr = resolvedURL.absoluteString
        let isNoteOrSlides = resolvedStr.contains("/note/") || resolvedStr.contains("/slides/")
        let candidatePages: [String] = isNoteOrSlides
            ? [
                "https://www.iesdouyin.com/share/slides/\(awemeId)/",
                "https://www.iesdouyin.com/share/note/\(awemeId)/",
                "https://www.iesdouyin.com/share/video/\(awemeId)/"
            ]
            : [
                "https://www.iesdouyin.com/share/video/\(awemeId)/",
                "https://www.iesdouyin.com/share/note/\(awemeId)/",
                "https://www.iesdouyin.com/share/slides/\(awemeId)/"
            ]

        var matchedItem: [String: Any]?
        for pageStr in candidatePages {
            guard let shareURL = URL(string: pageStr) else { continue }
            var request = URLRequest(url: shareURL)
            request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
            request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
            if let cookie = await WebViewSniffer.shared.cookieHeader(for: shareURL) {
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
            request.timeoutInterval = 15

            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode),
                  let html = String(data: data, encoding: .utf8),
                  let routerJSON = extractRouterDataJSON(from: html),
                  let jsonObject = try? JSONSerialization.jsonObject(with: Data(routerJSON.utf8)) as? [String: Any],
                  let item = findAwemeItem(in: jsonObject) else {
                continue
            }
            matchedItem = item
            break
        }

        guard let item = matchedItem else {
            throw ParserError.noVideoFound("未能从抖音页面解析出作品数据")
        }

        let title = (item["desc"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = (item["author"] as? [String: Any])?["nickname"] as? String

        let headers: [String: String] = [
            "User-Agent": mobileUA,
            "Referer": "https://www.douyin.com/"
        ]

        // 优先识别抖音图文作品（item["images"]）
        if let images = item["images"] as? [[String: Any]], !images.isEmpty {
            var imageURLs: [URL] = []
            var seen = Set<String>()
            for img in images {
                guard let urlList = img["url_list"] as? [String], !urlList.isEmpty else { continue }
                // 优先选择 jpeg/jpg/png，否则取首条（支持 webp）
                let preferred = urlList.first(where: {
                    let lower = $0.lowercased()
                    return lower.contains(".jpeg") || lower.contains(".jpg") || lower.contains(".png")
                }) ?? urlList[0]
                if let mediaURL = URL(string: preferred), seen.insert(preferred).inserted {
                    imageURLs.append(mediaURL)
                }
            }

            if !imageURLs.isEmpty {
                let format = VideoFormat(
                    id: "dy-images",
                    label: "无水印图集 (\(imageURLs.count) 张)",
                    videoURL: imageURLs[0],
                    imageURLs: imageURLs,
                    streamKind: .imageSet,
                    headers: headers
                )
                return ParsedVideo(
                    sourceURL: url,
                    platform: .douyin,
                    mediaType: .images,
                    title: (title?.isEmpty == false ? title! : "抖音图集 \(awemeId)"),
                    author: author,
                    thumbnailURL: imageURLs.first,
                    duration: nil,
                    formats: [format]
                )
            }
        }

        guard let video = item["video"] as? [String: Any] else {
            throw ParserError.noVideoFound("未能从该抖音作品中提取视频或图片")
        }

        let durationMs = (video["duration"] as? Double) ?? Double((video["duration"] as? Int) ?? 0)
        let duration = durationMs > 0 ? durationMs / 1000.0 : nil

        var thumbnailURL: URL?
        if let cover = video["cover"] as? [String: Any],
           let urlList = cover["url_list"] as? [String],
           let first = urlList.first {
            thumbnailURL = URL(string: first)
        }

        var formats: [VideoFormat] = []
        var seenURLs = Set<String>()

        // 优先提取多码率列表
        if let bitRates = video["bit_rate"] as? [[String: Any]] {
            let sortedRates = bitRates.sorted {
                (($0["bit_rate"] as? Int) ?? 0) > (($1["bit_rate"] as? Int) ?? 0)
            }
            for (idx, br) in sortedRates.enumerated() {
                guard let playAddr = br["play_addr"] as? [String: Any],
                      let urls = playAddr["url_list"] as? [String],
                      let raw = urls.first else { continue }
                let noWatermark = raw.replacingOccurrences(of: "playwm", with: "play")
                guard let mediaURL = URL(string: noWatermark),
                      seenURLs.insert(noWatermark).inserted else { continue }
                let height = playAddr["height"] as? Int
                let width = playAddr["width"] as? Int
                let gear = (br["gear_name"] as? String) ?? ""
                let size = (playAddr["data_size"] as? Int64) ?? Int64((playAddr["data_size"] as? Int) ?? 0)
                let label = height != nil ? "\(height!)p 无水印 MP4" : (gear.isEmpty ? "无水印高清 #\(idx + 1)" : "\(gear) 无水印")
                formats.append(VideoFormat(
                    id: "dy-br-\(idx)",
                    label: label,
                    videoURL: mediaURL,
                    audioURL: nil,
                    streamKind: .directMP4,
                    width: width,
                    height: height,
                    fileSize: size > 0 ? size : nil,
                    headers: headers
                ))
            }
        }

        // 兜底 play_addr
        if let playAddr = video["play_addr"] as? [String: Any],
           let urls = playAddr["url_list"] as? [String],
           let raw = urls.first {
            let noWatermark = raw.replacingOccurrences(of: "playwm", with: "play")
            if let mediaURL = URL(string: noWatermark), seenURLs.insert(noWatermark).inserted {
                let height = playAddr["height"] as? Int
                let width = playAddr["width"] as? Int
                formats.insert(VideoFormat(
                    id: "dy-default",
                    label: height != nil ? "\(height!)p 无水印 MP4" : "默认无水印 MP4",
                    videoURL: mediaURL,
                    audioURL: nil,
                    streamKind: .directMP4,
                    width: width,
                    height: height,
                    fileSize: nil,
                    headers: headers
                ), at: 0)
            }
        }

        guard !formats.isEmpty else {
            throw ParserError.noVideoFound("未找到可下载的抖音视频流")
        }

        return ParsedVideo(
            sourceURL: url,
            platform: .douyin,
            title: (title?.isEmpty == false ? title! : "抖音视频 \(awemeId)"),
            author: author,
            thumbnailURL: thumbnailURL,
            duration: duration,
            formats: formats
        )
    }

    private static func resolveRedirect(url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12
        let (_, response) = try await URLSession.shared.data(for: request)
        return response.url ?? url
    }

    static func extractAwemeID(from url: URL) -> String? {
        let str = url.absoluteString
        let patterns = [
            #"/video/(\d{10,25})"#,
            #"/note/(\d{10,25})"#,
            #"/slides/(\d{10,25})"#,
            #"modal_id=(\d{10,25})"#,
            #"aweme_id=(\d{10,25})"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: str, range: NSRange(str.startIndex..<str.endIndex, in: str)),
               let range = Range(match.range(at: 1), in: str) {
                return String(str[range])
            }
        }
        return nil
    }

    private static func extractRouterDataJSON(from html: String) -> String? {
        let markers = ["window._ROUTER_DATA = ", "window._ROUTER_DATA="]
        for marker in markers {
            guard let startRange = html.range(of: marker) else { continue }
            let tail = html[startRange.upperBound...]
            if let endRange = tail.range(of: "</script>") {
                var jsonStr = String(tail[..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if jsonStr.hasSuffix(";") {
                    jsonStr.removeLast()
                }
                return jsonStr
            }
        }
        return nil
    }

    private static func findAwemeItem(in root: [String: Any]) -> [String: Any]? {
        guard let loaderData = root["loaderData"] as? [String: Any] else { return nil }
        for (_, value) in loaderData {
            guard let pageDict = value as? [String: Any] else { continue }
            if let videoInfoRes = pageDict["videoInfoRes"] as? [String: Any],
               let itemList = videoInfoRes["item_list"] as? [[String: Any]],
               let first = itemList.first {
                return first
            }
        }
        return nil
    }
}
